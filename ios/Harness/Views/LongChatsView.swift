import HarnessKit
import SwiftUI

/// Auto-compact: when a long chat is summarised, and whether details go to memory.
struct LongChatsView: View {
    @Environment(AppModel.self) private var app
    @State private var settings: LearningSettings?
    @State private var error: String?
    @State private var saving = false

    private let choices: [Double] = [0.5, 0.6, 0.7, 0.8, 0.9]

    var body: some View {
        Form {
            Section {
                Text("When a chat gets long, Burrow summarises the earlier part into key points and carries on from the summary, so the model keeps working. Your messages stay in the chat; only what the model reads is shortened. This happens on its own.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let s = settings {
                Section {
                    Picker("Summarise when the chat fills", selection: Binding(
                        get: { s.compactAt ?? -1 },
                        set: { v in Task { await save(at: v < 0 ? nil : v, reset: v < 0) } })) {
                        Text("Server default (\(percent(s.compactDefault ?? 0.5)))").tag(-1.0)
                        ForEach(choices + (s.compactAt.map { choices.contains($0) ? [] : [$0] } ?? []), id: \.self) { v in
                            Text(percent(v)).tag(v)
                        }
                    }
                } footer: {
                    Text("Share of the model's context window. Lower keeps chats fast; higher keeps more of the conversation word for word.")
                }
                Section {
                    Toggle("Save details for later to memory", isOn: Binding(
                        get: { s.compactMemories ?? true },
                        set: { v in Task { await save(memories: v) } }))
                        .disabled(!s.memoryEnabled)
                } footer: {
                    Text(s.memoryEnabled
                         ? "While summarising, Burrow keeps facts that don't matter to this chat but will later: decisions, names, numbers. In a project chat they go to that project's memory; otherwise to your memory."
                         : "Turn on memory in Memory → Learning options to use this.")
                }
            } else if error == nil {
                HarnessProgressView(title: "Loading…")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle("Long chats")
        .disabled(saving)
        .task(id: app.accountKey) { await load() }
    }

    private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }

    private func load() async {
        guard let client = app.client else { return }
        do { settings = try await client.learningSettings(); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func save(at: Double? = nil, reset: Bool = false, memories: Bool? = nil) async {
        guard let client = app.client else { return }
        saving = true; defer { saving = false }
        do {
            settings = try await client.updateCompactSettings(at: reset ? nil : at, resetToDefault: reset, saveMemories: memories)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
