import HarnessKit
import Observation
import SwiftUI

/// Compact status shared by chat lists and the project's chat list.
struct ChatRunBadge: View {
    @Environment(RemoteModel.self) private var remote
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let conversationId: String

    var body: some View {
        if remote.activeChatRuns.isRunning(conversationId) {
            let waiting = remote.approvals(for: conversationId).contains { $0.isQuestion }
            let label = !remote.runStatusKnown ? "Reconnecting" : waiting ? "Needs answer" : "Working"
            HStack(spacing: 5) {
                if reduceMotion || !remote.runStatusKnown || waiting { Image(systemName: "hourglass") }
                else { ProgressView().controlSize(.mini) }
                Text(label)
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(remote.runStatusKnown ? label : "Reconnecting to check status")
            .accessibilityIdentifier("chat-run-\(conversationId)")
        }
    }
}

/// Live sync for the whole account: remote (CLI agent) sessions, approvals
/// waiting for an answer, and runs started on other devices.
@MainActor @Observable
final class RemoteModel {
    var sessions: [AgentSession] = []
    var approvals: [Approval] = []
    /// Bumped when a run starts on a conversation, so an open chat can attach to it.
    var runStarts: [String: Int] = [:]
    var activeChatRuns = ActiveChatRuns()
    var runStatusKnown = false
    /// Bumped when the conversation list should be refetched.
    var conversationsVersion = 0
    var lastError: String?
    var answering: Set<String> = []

    private var refreshTask: Task<Void, Never>?
    private var accountKey = ""
    private var generation = UUID()

    func activate(_ key: String) {
        guard accountKey != key else { return }
        accountKey = key
        generation = UUID()
        refreshTask?.cancel(); refreshTask = nil
        sessions = []; approvals = []; runStarts = [:]; answering = []; lastError = nil
        activeChatRuns = ActiveChatRuns(); runStatusKnown = false
    }

    func session(for conversationId: String) -> AgentSession? {
        sessions.first { $0.conversationId == conversationId }
    }

    func approvals(for conversationId: String) -> [Approval] {
        approvals.filter { $0.conversationId == conversationId }
    }

    /// Follow `/v1/events` until cancelled (sign-out or background grace expiry), reconnecting as needed.
    func run(app: AppModel) async {
        activate(app.accountKey)
        let current = generation
        defer { if current == generation { refreshTask?.cancel(); runStatusKnown = false } }
        runStatusKnown = false
        var attempt = 0
        while !Task.isCancelled, current == generation {
            guard let client = app.client else { return }
            await refresh(client)
            guard !Task.isCancelled, current == generation else { return }
            do {
                for try await ev in client.accountEvents() {
                    guard !Task.isCancelled, current == generation else { return }
                    attempt = 0
                    handle(ev, client: client)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, current == generation else { return }
                if let e = error as? HarnessError, e == .signedOut { app.report(error, from: client); return }
            }
            guard !Task.isCancelled, current == generation else { return }
            runStatusKnown = false
            attempt += 1
            try? await Task.sleep(for: .seconds(min(10, attempt)))
        }
    }

    private func handle(_ ev: AccountEvent, client: HarnessClient) {
        activeChatRuns.apply(ev)
        switch ev {
        case .hello(let runs, let approvals, _):
            runStatusKnown = true
            self.approvals = approvals
            conversationsVersion += 1
            for r in runs { runStarts[r.conversationId, default: 0] += 1 }
            refreshSoon(client)
        case .resync:
            refreshSoon(client)
            conversationsVersion += 1
        case .runStarted(_, let conversationId):
            runStarts[conversationId, default: 0] += 1
            conversationsVersion += 1
            refreshSoon(client)
        case .runEnded:
            conversationsVersion += 1
            refreshSoon(client)
        case .agentPresence, .agentUpdated:
            refreshSoon(client)
        case .conversationUpdated:
            conversationsVersion += 1
        case .approvalRequested(let a):
            if !approvals.contains(where: { $0.id == a.id }) { approvals.append(a) }
        case .approvalResolved(let id, _):
            approvals.removeAll { $0.id == id }
        case .unknown: break
        }
    }

    private func refreshSoon(_ client: HarnessClient) {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await refresh(client)
        }
    }

    func refresh(_ client: HarnessClient) async {
        let current = generation
        async let runsRefresh: Void = refreshRuns(client)
        do {
            async let newSessions = client.agentSessions()
            async let newApprovals = client.approvals()
            let (s, a) = try await (newSessions, newApprovals)
            guard !Task.isCancelled, current == generation else { return }
            sessions = s; approvals = a
        } catch {
            if !Task.isCancelled, current == generation { lastError = error.localizedDescription }
        }
        await runsRefresh
    }

    private func refreshRuns(_ client: HarnessClient) async {
        let current = generation
        let revision = activeChatRuns.revision
        do {
            let runs = try await client.activeRuns()
            guard !Task.isCancelled, current == generation else { return }
            activeChatRuns.replace(runs, ifRevisionMatches: revision)
        } catch {
            // Keep the live event state; the next resync or reconnect refreshes it.
        }
    }

    func answer(_ a: Approval, approve: Bool, always: String? = nil, client: HarnessClient) async {
        await resolve(a) { try await client.answer(a, approve: approve, always: always) }
    }

    func answerQuestion(_ a: Approval, answer: String?, client: HarnessClient) async {
        await resolve(a) { try await client.answerQuestion(a, answer: answer) }
    }

    private func resolve(_ a: Approval, send: () async throws -> Void) async {
        guard answering.insert(a.id).inserted else { return }
        let current = generation
        defer { if current == generation { answering.remove(a.id) } }
        lastError = nil
        do {
            try await send()
            guard current == generation else { return }
            HarnessHaptics.result(.success)
            approvals.removeAll { $0.id == a.id }
        } catch {
            guard current == generation else { return }
            HarnessHaptics.result(.error)
            if case .http(409, _) = error as? HarnessError {
                approvals.removeAll { $0.id == a.id }
                lastError = "Already answered on another device."
            } else {
                lastError = error.localizedDescription
            }
        }
    }

    func setMode(_ s: AgentSession, _ mode: String, client: HarnessClient) async {
        let current = generation
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i].mode = mode }
        do { try await client.setAgentMode(s.id, mode: mode) } catch { if current == generation { lastError = error.localizedDescription } }
        guard current == generation else { return }
        await refresh(client)
    }
}

/// Green when the computer's `burrow agent` is connected.
struct PresenceDot: View {
    let online: Bool
    var body: some View {
        Circle()
            .fill(online ? Color.green : Color.secondary.opacity(0.4))
            .frame(width: 9, height: 9)
            .accessibilityLabel(online ? "Online" : "Offline")
    }
}

struct RemoteSessionRow: View {
    @Environment(RemoteModel.self) private var remote
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let session: AgentSession

    var body: some View {
        HStack(spacing: 10) {
            PresenceDot(online: session.online)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.displayTitle).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var waiting: Int { remote.approvals(for: session.conversationId).count }

    private var status: String {
        if waiting > 0 { return "\(session.host) · \(waiting) waiting for you" }
        if session.activeRunId != nil { return "\(session.host) · working…" }
        return "\(session.host) · \(session.online ? "online" : "offline")"
    }
}

/// Shown at the top of a remote conversation: where it runs, presence, approval mode.
struct RemoteSessionBar: View {
    @Environment(AppModel.self) private var app
    @Environment(RemoteModel.self) private var remote
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let conversationId: String

    var body: some View {
        if let s = remote.session(for: conversationId) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                HStack(spacing: 10) {
                    PresenceDot(online: s.online)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Runs on \(s.host)").font(.subheadline.weight(.semibold))
                        Text(s.online ? s.cwd : "Offline — run burrow agent -c there")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2).truncationMode(.head)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                NavigationLink {
                    ToolApprovalSettingsView()
                } label: {
                    Label("Tool approvals", systemImage: "checkmark.shield")
                        .font(.caption)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Tool approvals")
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        } else {
            Label("Runs on your Burrow server", systemImage: "server.rack")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.vertical, 6)
        }
    }
}

/// Cards for actions waiting on this conversation: approve, deny, or always allow.
struct RemoteApprovalCards: View {
    @Environment(AppModel.self) private var app
    @Environment(RemoteModel.self) private var remote
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let conversationId: String

    var body: some View {
        let list = remote.approvals(for: conversationId)
        if !list.isEmpty || remote.lastError != nil {
            ScrollView {
            VStack(spacing: 8) {
                if let error = remote.lastError {
                    HStack(alignment: .top) {
                        Text(error).font(.callout).foregroundStyle(.red)
                        Button("Dismiss") { remote.lastError = nil }.frame(minHeight: 44)
                    }
                }
                ForEach(list) { a in
                    if a.isQuestion { UserQuestionCard(question: a) }
                    else { card(a) }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            }.frame(maxHeight: dynamicTypeSize.isAccessibilitySize ? 340 : 300)
        }
    }

    private func card(_ a: Approval) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Approval needed", systemImage: "hand.raised.fill")
                .font(.caption.weight(.bold)).foregroundStyle(.primary)
            Text(a.summary).font(.subheadline.weight(.semibold))
            ScrollView {
                Text(a.detail)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 140)
            .padding(8)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: HarnessShape.controlRadius))
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Button { act(a, true) } label: { Text("Approve").frame(maxWidth: .infinity) }
                    .buttonStyle(HarnessActionButtonStyle(prominent: true))
                Button(role: .destructive) { act(a, false) } label: { Text("Deny").frame(maxWidth: .infinity) }
                    .buttonStyle(HarnessActionButtonStyle())
                if !a.alwaysOptions.isEmpty {
                    Menu {
                        ForEach(a.alwaysOptions, id: \.scope) { o in
                            Button(o.label) { act(a, true, always: o.scope) }
                        }
                    } label: {
                        Text("Always…").frame(minWidth: 44, minHeight: 44)
                    }
                }
            }

            .disabled(remote.answering.contains(a.id))
            if remote.answering.contains(a.id) { HarnessProgressView(title: "Sending your answer…") }
        }
        .padding(HarnessShape.inset)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: HarnessShape.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: HarnessShape.cardRadius).strokeBorder(Color.orange.opacity(0.6)))
    }

    private func act(_ a: Approval, _ approve: Bool, always: String? = nil) {
        guard let c = app.client else { return }
        Task { await remote.answer(a, approve: approve, always: always, client: c) }
    }
}

/// A clarification stays separate from action approval controls.
struct UserQuestionCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModel.self) private var app
    @Environment(RemoteModel.self) private var remote
    @State private var selected: String?
    @State private var draft = ""
    let question: Approval

    private var answer: String {
        [selected ?? "", draft.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Question for you", systemImage: "questionmark.bubble")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(question.summary).font(.subheadline.weight(.semibold))
            ForEach(question.questionOptions, id: \.label) { option in
                Button { selected = selected == option.label ? nil : option.label } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: selected == option.label ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.label).font(.subheadline)
                            if !option.description.isEmpty { Text(option.description).font(.caption).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(minHeight: 44, alignment: .center).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected == option.label ? .isSelected : [])
            }
            TextField("Your answer or additional context", text: $draft, axis: .vertical)
                .lineLimit(2...5).textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("question-answer")
            let actionsLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            actionsLayout {
                Button("Continue") { send(answer) }
                    .buttonStyle(HarnessActionButtonStyle(prominent: true))
                    .disabled(answer.isEmpty || answer.unicodeScalars.count > 4000)
                Button("Skip question") { send(nil) }.buttonStyle(HarnessActionButtonStyle())
            }
            if remote.answering.contains(question.id) { HarnessProgressView(title: "Sending your answer…") }
        }
        .disabled(remote.answering.contains(question.id))
        .padding(HarnessShape.inset).background(.regularMaterial, in: RoundedRectangle(cornerRadius: HarnessShape.cardRadius))
    }

    private func send(_ text: String?) {
        guard let client = app.client else { return }
        Task { await remote.answerQuestion(question, answer: text, client: client) }
    }
}

/// Output of a tool that ran on a remote computer; open while it is running.
struct ToolOutputView: View {
    let output: String
    let running: Bool
    @State private var expanded: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { expanded ?? running }, set: { expanded = $0 })) {
            ScrollView {
                Text(output)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 200)
            .defaultScrollAnchor(.bottom)
        } label: {
            Text(running ? "Live output" : "Output").font(.caption).foregroundStyle(.secondary)
        }
    }
}
