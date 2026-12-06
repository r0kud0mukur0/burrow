import SwiftUI
import HarnessKit

/// The documents Burrow keeps current in one project: Burrow's standard set,
/// a custom list, or none. Only this project's chats get the rule.
struct ProjectDocumentsView: View {
    @Environment(AppModel.self) private var app
    let model: ProjectModel
    @State private var mode = "off"
    @State private var documents: [ProjectDocument] = []
    @State private var standard: [ProjectDocument] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var message: String?

    static func summary(_ set: DocumentSet?) -> String {
        switch set?.mode {
        case "standard": "Standard"
        case "custom": "\(set?.documents?.count ?? 0) custom"
        default: "None"
        }
    }

    private var saved: DocumentSet { model.project?.documentSet ?? DocumentSet(mode: "off") }
    private var dirty: Bool {
        guard loaded else { return false }
        if mode != saved.mode { return true }
        return mode == "custom" && cleaned != (saved.documents ?? [])
    }
    private var cleaned: [ProjectDocument] {
        documents.map { ProjectDocument(path: $0.path.trimmingCharacters(in: .whitespaces), purpose: $0.purpose.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.path.isEmpty }
    }

    var body: some View {
        Form {
            Section {
                Picker("Documents", selection: $mode) {
                    Text("Standard set").tag("standard")
                    Text("Custom list").tag("custom")
                    Text("None").tag("off")
                }
            } footer: {
                Text(mode == "off"
                     ? "Burrow doesn\u{2019}t manage documents here. Pick this when the project\u{2019}s own instructions already say which documents to keep."
                     : "Burrow creates any missing document and keeps each one current as part of every change, in this project only.")
            }
            if mode == "standard" {
                Section("Standard set") {
                    ForEach(standard, id: \.path) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.path).font(.body.monospaced())
                            Text(d.purpose).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if mode == "custom" {
                Section {
                    ForEach($documents.indices, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("docs/PRD.md", text: $documents[i].path)
                                .font(.body.monospaced())
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("What it holds", text: $documents[i].purpose, axis: .vertical)
                                .font(.callout)
                        }
                    }
                    .onDelete { documents.remove(atOffsets: $0) }
                    Button { documents.append(ProjectDocument(path: "")) } label: { Label("Add document", systemImage: "plus") }
                        .disabled(documents.count >= 30)
                    if documents.isEmpty {
                        Button("Start from the standard set") { documents = standard }
                    }
                } header: { Text("Custom list") } footer: {
                    Text("Paths are relative to the project, such as docs/PRD.md. Up to 30 documents.")
                }
            }
            if let message { Section { Text(message).foregroundStyle(message == "Saved." ? .secondary : Color.red) } }
        }
        .navigationTitle("Documents")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() }
                else { Button("Save") { Task { await save() } }.disabled(!dirty || (mode == "custom" && cleaned.isEmpty)) }
            }
        }
        .task(id: app.accountKey) {
            if !loaded {
                mode = saved.mode
                documents = saved.documents ?? []
                loaded = true
            }
            if let client = app.client, let value = try? await client.instructions() {
                standard = value.standardDocuments ?? []
            }
        }
    }

    private func save() async {
        guard let project = model.project else { return }
        busy = true; defer { busy = false }
        let set = DocumentSet(mode: mode, documents: mode == "custom" ? cleaned : nil)
        do {
            try await model.update(expectedRevision: project.revision, documentSet: set)
            documents = model.project?.documentSet?.documents ?? documents
            message = "Saved."
        } catch {
            message = projectConflict(error)
                ? "Someone else changed this project. Go back and open it again to see the latest version."
                : error.localizedDescription
        }
    }
}
