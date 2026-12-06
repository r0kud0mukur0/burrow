import HarnessKit
import SwiftUI

struct ArtifactListView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var rows: [Artifact] = []
    @State private var selected: Artifact?
    @State private var creating = false
    @State private var createdArtifact: Artifact?
    @State private var error: String?
    @State private var loading = false
    private var accountKey: String { app.serverURL + "|" + (app.user?.id ?? "") }
    var body: some View {
        List {
            Button("New artifact", systemImage: "plus") { creating = true }
            if loading && rows.isEmpty { ProgressView("Loading artifacts…") }
            ForEach(rows) { artifact in
                Button { selected = artifact } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(artifact.title).font(.headline).foregroundStyle(.primary)
                        Text("\(artifactKindName(artifact.kind)) · Revision \(artifact.revision) · \(artifact.access == .owner ? "Owner" : artifact.canEdit ? "Can edit" : "Read-only")")
                            .font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 4).frame(minHeight: 44, alignment: .leading)
                }.accessibilityHint("Open native editor")
            }
            if !loading && rows.isEmpty { Text("Create a whiteboard, sheet or dashboard.").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } }
        }.navigationTitle("Artifacts").refreshable { await load() }
        .toolbar { if isPresented { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } }
        .task(id: accountKey) { rows = []; selected = nil; await load() }
        .sheet(item: $selected, onDismiss: { Task { await load() } }) { ArtifactEditorView(artifactID: $0.id).id(accountKey) }
        .sheet(isPresented: $creating, onDismiss: { selected = createdArtifact; createdArtifact = nil }) { NavigationStack { NewArtifactView { value in await load(); createdArtifact = value } } }
    }
    private func load() async {
        guard let client = app.client else { rows = []; return }
        let key = accountKey; loading = true; defer { loading = false }
        do { let value = try await client.artifacts(); if !Task.isCancelled && key == accountKey { rows = value; error = nil } }
        catch { if !Task.isCancelled && key == accountKey { self.error = error.localizedDescription } }
    }
}

private struct NewArtifactView: View {
    @Environment(AppModel.self) private var app
    let created: (Artifact) async -> Void
    @State private var kind = ArtifactKind.whiteboard
    @State private var title = ""
    var body: some View {
        ArtifactForm(title: "New artifact", dirty: !title.isEmpty, save: {
            guard let client = app.client else { throw HarnessError.signedOut }
            let value = try await client.createArtifact(.init(kind: kind, title: title)); await created(value)
        }) {
            TextField("Title", text: $title)
            Picker("Kind", selection: $kind) { ForEach([ArtifactKind.whiteboard, .sheet, .dashboard], id: \.rawValue) { Text(artifactKindName($0)).tag($0) } }
            Text("Only you can access a new artifact until you share it with another account.").font(.callout).foregroundStyle(.secondary)
        }
    }
}
