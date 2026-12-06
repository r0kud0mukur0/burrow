import HarnessKit
import SwiftUI

/// Ship requests: prepare a pull request from a connected workspace, review the
/// drafted text, publish it explicitly and watch the PR for up to seven days.
struct ShipView: View {
    var conversationId: String? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var requests: [ShipRequest] = []
    @State private var sessions: [AgentSession] = []
    @State private var creating = false
    @State private var loadVersion = 0
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Section { Text(error).font(.callout).foregroundStyle(.red) }
            }
            Section("Pull requests") {
                ForEach(requests) { req in
                    NavigationLink { ShipDetailView(request: req, onChange: { Task { await load() } }) } label: {
                        shipRow(req)
                    }
                }
                if requests.isEmpty {
                    Text(sessions.isEmpty ? "No publishing agent is connected to this chat. Connect a workspace agent to this conversation to prepare a pull request." : "Tap + to prepare a pull request. This includes all changes in the connected working tree, including other chats’ work.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Publish changes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .disabled(sessions.isEmpty)
                    .accessibilityLabel("New ship request")
            }
        }
        .sheet(isPresented: $creating) {
            NavigationStack {
                ShipPrepareSheet(sessions: sessions, onCreated: { Task { await load() } })
            }
        }
        .refreshable { await load() }
        .onAppear { Task { await load() } }
    }

    private func shipRow(_ req: ShipRequest) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(req.title.isEmpty ? "(draft)" : req.title).font(.body).lineLimit(2)
            Text([
                ShipView.statusLabel(req.status),
                req.session?.host ?? "",
                req.headBranch.isEmpty ? "" : "\(req.headBranch) → \(req.baseBranch)",
            ].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status {
        case "preparing": "Preparing…"
        case "ready": "Ready to publish"
        case "failed": "Failed"
        case "publishing": "Publishing…"
        case "uncertain": "Uncertain — check before retrying"
        case "published": "Published"
        case "cancelled": "Cancelled"
        default: status
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        loadVersion += 1
        let version = loadVersion
        do {
            async let r = client.shipRequests()
            async let s = client.agentSessions()
            let (rows, sess) = try await (r, s)
            try Task.checkCancellation()
            guard version == loadVersion, app.client?.credentials == client.credentials else { return }
            sessions = sess.filter { conversationId == nil || $0.conversationId == conversationId }
            requests = rows.filter { row in conversationId == nil || sessions.contains(where: { $0.id == row.sessionId }) }
            error = nil
        } catch is CancellationError {
            // A navigation transition can cancel a refresh without a request failure.
        } catch {
            guard !Task.isCancelled, version == loadVersion,
                  app.client?.credentials == client.credentials else { return }
            self.error = error.localizedDescription
        }
    }
}

/// Pick the workspace, base branch and an optional checks command.
private struct ShipPrepareSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let sessions: [AgentSession]
    let onCreated: () -> Void
    @State private var sessionId = ""
    @State private var base = ""
    @State private var checks = ""
    @State private var busy = false
    @State private var error: String?
    @State private var discard = false
    private var dirty: Bool { !base.isEmpty || !checks.isEmpty || (!sessionId.isEmpty && sessionId != sessions.first?.id) }

    var body: some View {
        Form {
            Section("Workspace") {
                Picker("Session", selection: $sessionId) {
                    ForEach(sessions) { s in
                        Text("\(s.host) — \(s.cwd)\(s.online ? "" : " (offline)")").tag(s.id)
                    }
                }
            }
            Section("Pull request") {
                TextField("Base branch (default: remote HEAD, e.g. main)", text: $base)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Checks command (optional, e.g. cargo test)", text: $checks)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .interactiveDismissDisabled(dirty || busy)
        .navigationTitle("New ship request")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Prepare") { Task { await create() } }.disabled(busy || sessionId.isEmpty)
            }
        }
        .onAppear { if sessionId.isEmpty { sessionId = sessions.first?.id ?? "" } }
        .confirmationDialog("Discard request draft?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .dismissKeyboardToolbar()
    }

    private func create() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.createShipRequest(sessionId: sessionId, baseBranch: base, checks: checks)
            onCreated()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// One request: review and edit the PR text, publish explicitly, monitor.
private struct ShipDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var request: ShipRequest
    let onChange: () -> Void
    @State private var title = ""
    @State private var body_ = ""
    @State private var base = ""
    @State private var confirmPublish = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var error: String?
    @State private var confirmDiscard = false

    init(request: ShipRequest, onChange: @escaping () -> Void) {
        _request = State(initialValue: request)
        _title = State(initialValue: request.title)
        _body_ = State(initialValue: request.body)
        _base = State(initialValue: request.baseBranch)
        self.onChange = onChange
    }

    private var dirty: Bool { title != request.title || body_ != request.body || base != request.baseBranch }

    private func accept(_ fresh: ShipRequest) {
        let keepDraft = dirty
        request = fresh
        if !keepDraft { title = fresh.title; body_ = fresh.body; base = fresh.baseBranch }
    }

    var body: some View {
        Form {
            if let error {
                Section {
                    Text(error).font(.callout).foregroundStyle(.red)
                    Button("Refresh request for review") { Task { await reload() } }
                }
            }
            if let e = request.error { Section { Text(e).font(.callout).foregroundStyle(.red) } }

            Section("Status") {
                LabeledContent("State", value: ShipView.statusLabel(request.status))
                if let s = request.session { LabeledContent("Workspace", value: "\(s.host)\(s.online ? "" : " (offline)")") }
                if !request.headBranch.isEmpty { LabeledContent("Branches", value: "\(request.headBranch) → \(request.baseBranch)") }
                if !request.headRevision.isEmpty { LabeledContent("Revision", value: String(request.headRevision.prefix(12))) }
                if !request.summary.isEmpty { Text(request.summary).font(.callout).foregroundStyle(.secondary) }
            }

            if request.isEditable {
                Section("PR text") {
                    Text("Title").font(.subheadline)
                    TextField("Title", text: $title)
                    Text("Base branch").font(.subheadline)
                    TextField("Base branch", text: $base)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Description").font(.subheadline)
                    TextEditor(text: $body_).frame(minHeight: 160).accessibilityLabel("Pull request description")
                    Button("Save text") { Task { await save() } }.disabled(busy || !dirty)
                }
            }

            if !request.checks.isEmpty {
                Section("Checks") { Text(request.checks).font(.caption).textSelection(.enabled) }
            }
            if !request.diffStat.isEmpty {
                Section("Diff stat") { Text(request.diffStat).font(.caption.monospaced()).textSelection(.enabled) }
            }

            if request.status == "published", let url = request.prUrl, let link = URL(string: url) {
                Section("Pull request") {
                    Link("Open PR #\(request.prNumber ?? 0)", destination: link)
                    if let m = request.monitor {
                        Toggle("Watch this PR", isOn: Binding(
                            get: { m.enabled },
                            set: { on in Task { await setMonitor(on) } },
                        ))
                        if m.enabled, let exp = m.expiresAt { Text("Watches until \(exp)").font(.caption).foregroundStyle(.secondary) }
                        if let err = m.lastError { Text(err).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }

            Section {
                if request.isEditable {
                    Button("Publish pull request") { confirmPublish = true }
                        .disabled(busy || dirty || request.headRevision.isEmpty)
                    if dirty { Text("Save your text before publishing or preparing again.").font(.footnote).foregroundStyle(.secondary) }
                    Button("Prepare again") { Task { await reprepare() } }.disabled(busy || dirty)
                }
                Button("Delete request", role: .destructive) { confirmDelete = true }
            }
        }
        .disabled(busy)
        .navigationTitle("Ship request")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(dirty || busy)
        .interactiveDismissDisabled(dirty || busy)
        .toolbar {
            if dirty || busy {
                ToolbarItem(placement: .cancellationAction) { Button("Back") { confirmDiscard = true }.disabled(busy) }
            }
        }
        .confirmationDialog("Discard unsaved pull request text?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
        }
        .dismissKeyboardToolbar()
        .confirmationDialog("Publish pull request?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish") { Task { await publish() } }
        } message: {
            Text("Opens a real pull request on \(request.repo.isEmpty ? "the origin remote" : request.repo): \(request.headBranch) → \(request.baseBranch), exactly at revision \(request.headRevision). If the workspace moved since this review, the publish refuses.")
        }
        .confirmationDialog("Delete this ship request?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await remove() } }
        } message: {
            Text("The prepared text and monitor state are removed. An open pull request on GitHub is not touched.")
        }
        // While the server prepares/publishes, refresh until it settles.
        .task(id: request.status) {
            while request.isBusy && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await reload()
            }
        }
    }

    private func reload() async {
        guard let client = app.client else { return }
        do {
            let fresh = try await client.shipRequest(request.id)
            guard !Task.isCancelled else { return }
            accept(fresh); error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func save() async {
        guard let client = app.client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            request = try await client.updateShipRequest(request.id, title: title, body: body_, baseBranch: base)
            title = request.title; body_ = request.body; base = request.baseBranch
            error = nil
            onChange()
        } catch { self.error = error.localizedDescription }
    }

    private func publish() async {
        guard let client = app.client, !dirty, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            accept(try await client.publishShipRequest(request))
            error = nil
            onChange()
        } catch { self.error = error.localizedDescription }
    }

    private func reprepare() async {
        guard let client = app.client, !busy, !dirty else { return }
        busy = true
        defer { busy = false }
        do {
            accept(try await client.reprepareShipRequest(request.id))
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func setMonitor(_ on: Bool) async {
        guard let client = app.client else { return }
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do { accept(try await client.shipMonitor(request.id, start: on)) } catch { self.error = error.localizedDescription }
    }

    private func remove() async {
        guard let client = app.client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.deleteShipRequest(request.id)
            onChange()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
