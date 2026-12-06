import HarnessKit
import SwiftUI

/// Permanently deletes an archived project the user owns, after showing what will be lost.
/// On success `ProjectModel.deleted` is set and the project screen closes itself.
struct ProjectDeleteView: View {
    @Environment(\.dismiss) private var dismiss
    let model: ProjectModel
    @State private var preview: ProjectDeletePreview?
    @State private var deleteChats = false
    @State private var typedName = ""
    @State private var busy = false
    @State private var error: String?

    private var matches: Bool {
        guard let preview else { return false }
        return typedName.trimmingCharacters(in: .whitespacesAndNewlines) == preview.name
    }

    var body: some View {
        Form {
            if let preview {
                Section {
                    ForEach(preview.summary(deleteChats: deleteChats), id: \.self) { Text($0) }
                } header: { Text("What happens") } footer: { Text("This can\u{2019}t be undone.") }
                if preview.activeRuns > 0 {
                    Section {
                        Label("A chat in this project is still replying. Stop it, or wait for it to finish, before deleting.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                if preview.chats > 0 {
                    Section {
                        Picker("Chats", selection: $deleteChats) {
                            Text("Keep the chats (move them to Chats)").tag(false)
                            Text("Delete the chats too").tag(true)
                        }
                        .pickerStyle(.inline)
                        .labelsHidden()
                    } header: { Text("Chats (\(preview.chats))") } footer: {
                        Text(deleteChats ? "The chats are removed the same way as deleting a chat." : "The chats stay in your chat list, outside any project.")
                    }
                }
                Section {
                    TextField(preview.name, text: $typedName)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .accessibilityLabel("Type \(preview.name) to confirm")
                } header: { Text("Type \(preview.name) to confirm") }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section {
                    Button(role: .destructive) { Task { await delete() } } label: {
                        HStack {
                            Spacer()
                            if busy { ProgressView().padding(.trailing, 4); Text("Deleting\u{2026}") } else { Text("Delete Project").bold() }
                            Spacer()
                        }
                    }
                    .disabled(!matches || busy)
                }
            } else if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                HarnessProgressView(title: "Checking what\u{2019}s in this project\u{2026}")
            }
        }
        .navigationTitle("Delete Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
        .interactiveDismissDisabled(busy)
        .task { await load() }
        .dismissKeyboardToolbar()
    }

    private func load() async {
        error = nil
        do { preview = try await model.deletePreview() }
        catch is CancellationError {}
        catch { self.error = ProjectDeletePreview.failureMessage(error) }
    }

    private func delete() async {
        guard matches, !busy else { return }
        busy = true; error = nil
        do { try await model.delete(deleteChats: deleteChats) }
        catch is CancellationError { busy = false }
        catch { busy = false; self.error = ProjectDeletePreview.failureMessage(error) }
    }
}
