import HarnessKit
import SwiftUI

struct ArtifactHistoryView: View {
    @Environment(\.dismiss) private var dismiss
    let model: ArtifactEditorModel
    @State private var rows: [ArtifactRevision] = []
    @State private var selected: ArtifactPresentation<ArtifactRevision>?
    @State private var restoring: ArtifactRevision?
    @State private var error: String?
    var body: some View {
        List {
            Text("Restoring creates a new revision. It never rewinds or deletes history.").font(.callout).foregroundStyle(.secondary)
            ForEach(rows, id: \.revision) { entry in
                Section("Revision \(entry.revision)") {
                    Text("\(entry.actorEmail) · \(artifactDate(entry.createdAt))").font(.callout)
                    Button("View document") { selected = .init(value: entry) }
                    Button("Restore revision \(entry.revision)") { restoring = entry }.disabled(!model.canEdit || model.saving)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            if let error = model.error { Text(error).foregroundStyle(.red) }
        }.navigationTitle("History").task(id: model.accountKey + "|" + model.id) { rows = []; selected = nil; restoring = nil; await load() }.refreshable { await load() }
        .onChange(of: model.revoked) { _, revoked in if revoked { rows = []; selected = nil; restoring = nil; dismiss() } }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $selected) { item in
            NavigationStack {
                ScrollView { Text(documentText(item.value)).font(.body.monospaced()).textSelection(.enabled).padding().frame(maxWidth: .infinity, alignment: .leading) }
                    .navigationTitle("Revision \(item.value.revision)")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { selected = nil } } }
            }
        }
        .confirmationDialog("Restore this revision?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }), titleVisibility: .visible) {
            Button("Restore and replace current draft", role: .destructive) { if let entry = restoring { Task { await model.restore(entry.revision); await load() } } }
        } message: { Text("The request expects current revision \(model.baseRevision). On success the historical document replaces your draft, including any unsaved edits. A conflict keeps your draft.") }
    }
    private func documentText(_ revision: ArtifactRevision) -> String {
        guard let data = try? ArtifactFile(json: revision.document).data else { return "Document unavailable" }
        return String(decoding: data, as: UTF8.self)
    }
    private func load() async {
        do { let value = try await model.client.artifactHistory(model.id); if !Task.isCancelled && !model.revoked { rows = value; error = nil } }
        catch { if !Task.isCancelled { self.error = error.localizedDescription; rows = [] } }
    }
}
