import HarnessKit
import SwiftUI

/// Friendly advisor name: the user's own subscription for claude/codex/kimi
/// ("claude.work:opus" is the work account), else the model's name.
@MainActor func advisorName(_ id: String, _ app: AppModel) -> String {
    let base = id.split(separator: "@", maxSplits: 1).first.map(String.init) ?? id
    let parts = base.split(separator: ":", maxSplits: 1).map(String.init)
    let head = (parts.first ?? "").split(separator: ".", maxSplits: 1).map(String.init)
    let names = ["claude": "Claude", "codex": "Codex", "kimi": "Kimi"]
    if let first = head.first, let name = names[first] {
        let account = head.count > 1 && head[1] != "main" ? "\(head[1]) account" : "your account"
        return parts.count > 1 ? "\(name) (\(account), \(parts[1]))" : "\(name) (\(account))"
    }
    return app.label(for: id)
}

/// "Answered after X failed (why)" when earlier advisors in the list failed.
@MainActor func fallbackNote(_ r: AdvisorReview, _ app: AppModel) -> String? {
    let failed = (r.attempts ?? []).filter { !$0.ok }
    guard !r.failed, !failed.isEmpty else { return nil }
    return "Answered after " + failed.map { "\(advisorName($0.model, app)) failed (\($0.error ?? "no answer"))" }.joined(separator: "; ") + "."
}

/// Opt-in advisor: a second model the user chooses gives a bounded, labeled
/// opinion on a reply the user picks. Advice is never applied, never
/// remembered, and always attributed to the model that wrote it.
struct AdvisorSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var settings: AdvisorSettings?
    @State private var models: AdvisorModels?
    @State private var modelsError: String?
    @State private var reviews: [AdvisorReview] = []
    @State private var error: String?

    var body: some View {
        Form {
            if let s = settings {
                Section {
                    Toggle("Advisor", isOn: enabledBinding)
                } footer: {
                    Text("A second model you choose can review a reply you pick. Opinions are labeled with the model that wrote them, tied to that exact reply, and never applied or remembered.")
                }
                Section {
                    if choices.isEmpty && s.chain.isEmpty {
                        Text("No advisors available — the server could not reach a model engine, and no Claude or Codex account can run here.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(0..<Self.slots.count, id: \.self) { i in
                            if i == 0 || !slot(i - 1).isEmpty {
                                Picker(Self.slots[i], selection: slotBinding(i)) {
                                    Text(i == 0 ? "Choose" : "None").tag("")
                                    let agents = models?.agents ?? []
                                    if !agents.isEmpty {
                                        Section("Your signed-in accounts") {
                                            ForEach(agents, id: \.id) { Text(label($0.id)).tag($0.id) }
                                        }
                                    }
                                    if let ids = models?.data, !ids.isEmpty {
                                        Section("Models on this server") {
                                            ForEach(ids, id: \.self) { Text(label($0)).tag($0) }
                                        }
                                    }
                                    let saved = slot(i)
                                    if !saved.isEmpty && !choices.contains(saved) {
                                        Text("\(label(saved)) (not available now)").tag(saved)
                                    }
                                }
                            }
                        }
                    }
                    if models?.engineError != nil {
                        Text("This server's own models aren't answering right now, so only your accounts are listed.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let modelsError { Text(modelsError).foregroundStyle(.red) }
                } header: {
                    Text("Advisors")
                } footer: {
                    Text("Burrow asks your first choice. If it fails, it asks the next one. Each review shows who answered and who failed. Claude and Codex use your own signed-in account and count against its usage.")
                }
                Section {
                    Stepper(value: maxTokensBinding, in: 256...8192, step: 256) { editing in
                        if !editing, let v = settings?.maxTokens { save { try await $0.updateAdvisorSettings(maxTokens: v) } }
                    } label: {
                        LabeledContent("Longest review", value: "\(s.maxTokens.formatted()) tokens")
                    }
                } header: {
                    Text("Limits")
                } footer: {
                    Text("One review per request, at most \(s.maxReviewsPerDay) a day. Reviews wait while the model is busy with your chats and start over if interrupted.")
                }
                Section("Recent advice") {
                    if reviews.isEmpty { Text("No advice yet.").foregroundStyle(.secondary) }
                    ForEach(reviews) { r in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Label("Advisor · \(advisorName(r.model, app))", systemImage: "person.bubble")
                                    .font(.callout.weight(.medium))
                                Spacer()
                                Text(r.createdAt.prefix(10)).font(.caption).foregroundStyle(.secondary)
                            }
                            if r.failed {
                                Label(r.error ?? "Advice failed.", systemImage: "exclamationmark.triangle")
                                    .font(.callout).foregroundStyle(.red)
                            } else {
                                Text(r.advice).font(.callout).lineLimit(3)
                                if let note = fallbackNote(r, app) { Text(note).font(.caption).foregroundStyle(.secondary) }
                            }
                            Text("Opinion only — nothing was applied or remembered.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } else if let error {
                Section { Text(error).foregroundStyle(.red) }
            } else {
                HarnessProgressView(title: "Loading advisor settings…")
            }
            if settings != nil, let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Advisor")
        .task { await load() }
        .refreshable { await load() }
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings?.enabled ?? false },
            set: { v in
                settings?.enabled = v
                save { try await $0.updateAdvisorSettings(enabled: v) }
            }
        )
    }

    static let slots = ["First choice", "If that fails", "If both fail"]

    private var choices: [String] { (models?.agents ?? []).map(\.id) + (models?.data ?? []) }

    private func slot(_ i: Int) -> String {
        let chain = settings?.chain ?? []
        return i < chain.count ? chain[i] : ""
    }

    private func label(_ id: String) -> String { advisorName(id, app) }

    /// Setting a slot rewrites the ordered list: a cleared slot drops the ones after it,
    /// and an advisor picked twice keeps only its first place.
    private func slotBinding(_ i: Int) -> Binding<String> {
        Binding(
            get: { slot(i) },
            set: { v in
                var chain = Array((settings?.chain ?? []).prefix(i))
                if !v.isEmpty {
                    chain.removeAll { $0 == v }
                    chain.append(v)
                    chain += (settings?.chain ?? []).dropFirst(i + 1).filter { $0 != v }
                }
                chain = Array(chain.prefix(Self.slots.count))
                settings?.models = chain
                settings?.model = chain.first
                save { try await $0.updateAdvisorChain(chain) }
            }
        )
    }

    private var maxTokensBinding: Binding<Int> {
        Binding(
            get: { settings?.maxTokens ?? 2048 },
            set: { settings?.maxTokens = $0 } // saved when the stepper editing ends
        )
    }

    private func save(_ patch: @escaping (HarnessClient) async throws -> AdvisorSettings) {
        Task {
            guard let client = app.client else { return }
            do { settings = try await patch(client); error = nil } catch { self.error = error.localizedDescription }
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            settings = try await client.advisorSettings()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
            return
        }
        do {
            models = try await client.advisorModels()
            modelsError = nil
        } catch {
            models = AdvisorModels(data: [], current: settings?.model ?? nil, enabled: settings?.enabled ?? false)
            modelsError = error.localizedDescription
        }
        reviews = (try? await client.advisorReviews(limit: 20)) ?? []
    }
}

/// One bounded opinion on a specific reply. The single allowed engine call runs
/// on appear; failures are shown with the server's reason and keep the state.
struct AdvisorReviewView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let messageId: String
    @State private var review: AdvisorReview?
    @State private var error: String?

    var body: some View {
        Group {
            if let r = review {
                List {
                    Section {
                        Label("Advisor · \(advisorName(r.model, app))", systemImage: "person.bubble")
                            .font(.callout.weight(.medium))
                        if r.failed {
                            Text(r.error ?? "Advice failed.").foregroundStyle(.red)
                        } else {
                            Text(r.advice).textSelection(.enabled)
                            if let note = fallbackNote(r, app) { Text(note).font(.footnote).foregroundStyle(.secondary) }
                        }
                    } footer: {
                        Text("Opinion only — nothing was applied or remembered.")
                    }
                }
            } else if let error {
                VStack(spacing: 12) {
                    Image(systemName: "person.bubble").font(.largeTitle).foregroundStyle(.secondary)
                    Text(error).foregroundStyle(.red).multilineTextAlignment(.center)
                    Button("Try again") { Task { await ask() } }
                        .frame(minWidth: 44, minHeight: 44)
                }
                .padding()
            } else {
                ProgressView("Asking the advisor…")
            }
        }
        .navigationTitle("Advisor")
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .task { await ask() }
    }

    private func ask() async {
        guard let client = app.client else { return }
        do {
            review = try await client.requestAdvisorReview(messageId: messageId)
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
