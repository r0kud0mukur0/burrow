import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

struct ArtifactEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let artifactID: String
    @State private var model: ArtifactEditorModel?
    @State private var discard = false
    @State private var reload = false
    @State private var deleting = false
    @State private var history = false
    @State private var sharing = false
    @State private var rename = false
    @State private var copy = false
    @State private var titleInput = ""
    @State private var exportFile: ArtifactFile?
    @State private var exportType = UTType.json
    @State private var exporting = false
    @State private var importing = false
    @State private var imported: ArtifactDraft?
    @State private var confirmImport = false
    private var accountKey: String { app.serverURL + "|" + (app.user?.id ?? "") }
    var body: some View {
        NavigationStack {
            Group {
                if let model, model.accountKey == accountKey {
                    if dynamicTypeSize.isAccessibilitySize {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(spacing: 16) {
                                    status(model)
                                    editor(model) { proxy.scrollTo("artifact-sheet-value", anchor: .top) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .scrollDismissesKeyboard(.interactively)
                        }
                    } else {
                        VStack(spacing: 0) { status(model); editor(model) }
                    }
                } else { ProgressView("Loading artifact…") }
            }
            .navigationTitle(model?.artifact?.title ?? "Artifact").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { if model?.dirty == true { discard = true } else { dismiss() } }.disabled(model?.saving == true) }
                ToolbarItem(placement: .confirmationAction) { Button(model?.saving == true ? "Saving…" : "Save") { Task { await model?.save() } }.disabled(model?.canEdit != true || model?.dirty != true || model?.saving == true || model?.conflictRevision != nil) }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Actions", systemImage: "ellipsis.circle") {
                        Button("History") { history = true }.disabled(model?.artifact == nil)
                        Button("Sharing") { sharing = true }.disabled(model?.isOwner != true)
                        Button("Rename") { titleInput = model?.artifact?.title ?? ""; rename = true }.disabled(model?.isOwner != true)
                        Button("Save as new artifact") { titleInput = (model?.artifact?.title ?? "Artifact") + " copy"; copy = true }.disabled(model?.draft == nil)
                        Button("Export document JSON") { exportJSON() }.disabled(model?.draft == nil)
                        if model?.board != nil { Button("Export board SVG") { exportSVG() } }
                        Button("Import document JSON") { importing = true }.disabled(model?.canEdit != true)
                        Button("Reload latest") { reload = true }.disabled(model?.saving == true)
                        Button("Delete artifact", role: .destructive) { deleting = true }.disabled(model?.isOwner != true)
                    }
                }
            }
        }
        .interactiveDismissDisabled(model?.dirty == true || model?.saving == true)
        .task(id: accountKey) {
            history = false; sharing = false; imported = nil; exportFile = nil; titleInput = ""
            guard let client = app.client else { model = nil; return }
            let value = ArtifactEditorModel(client: client, id: artifactID, accountKey: accountKey); model = value; await value.load()
        }
        .task(id: "\(accountKey)|\(phase == .active)") {
            guard phase == .active else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard model?.accountKey == accountKey else { return }; await model?.refresh()
            }
        }
        .confirmationDialog("Discard this unsaved draft?", isPresented: $discard, titleVisibility: .visible) { Button("Discard and close", role: .destructive) { dismiss() } }
        .confirmationDialog("Reload the latest saved revision?", isPresented: $reload, titleVisibility: .visible) { Button("Reload and discard draft", role: .destructive) { Task { await model?.load() } } } message: { Text("Unsaved edits will be replaced only after the latest document loads successfully.") }
        .confirmationDialog("Permanently delete this artifact?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete artifact and history", role: .destructive) { Task { do { if let model { try await model.client.deleteArtifact(model.id); dismiss() } } catch { model?.error = error.localizedDescription } } } } message: { Text("This deletes the document, all revisions and member access.") }
        .alert("Rename artifact", isPresented: $rename) { TextField("Title", text: $titleInput); Button("Cancel", role: .cancel) {}; Button("Rename") { Task { do { try await model?.rename(titleInput) } catch { model?.error = error.localizedDescription } } } }
        .alert("Save as new artifact", isPresented: $copy) { TextField("Title", text: $titleInput); Button("Cancel", role: .cancel) {}; Button("Create copy") { Task { do { let result = try await model?.copy(title: titleInput); model?.error = result.map { "Created \($0.title). Your current draft is still open." } } catch { model?.error = error.localizedDescription } } } }
        .onChange(of: model?.revoked) { _, revoked in if revoked == true { history = false; sharing = false; imported = nil; exportFile = nil; titleInput = "" } }
        .sheet(isPresented: $history) { if let model { NavigationStack { ArtifactHistoryView(model: model) }.id(model.accountKey + "|" + model.id) } }
        .sheet(isPresented: $sharing) { if let model { NavigationStack { ArtifactSharingView(model: model) }.id(model.accountKey + "|" + model.id) } }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: exportType, defaultFilename: model?.artifact?.title ?? "artifact") { result in if case .failure(let error) = result { model?.error = error.localizedDescription } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let raw = try JSONDecoder().decode(ArtifactJSON.self, from: ArtifactFile.read(result.get()))
                guard var artifact = model?.artifact else { return }; artifact.document = raw
                let value = try ArtifactDraft(artifact)
                guard try value.json() == raw else { throw ArtifactEditorError("The JSON has unsupported document fields. Import a document exported by Burrow.") }
                imported = value; confirmImport = true
            } catch { model?.error = error.localizedDescription }
        }
        .confirmationDialog("Replace this draft with imported JSON?", isPresented: $confirmImport, titleVisibility: .visible) { Button("Replace draft", role: .destructive) { do { if let imported { try model?.change(imported) } } catch { model?.error = error.localizedDescription } } } message: { Text("Nothing reaches the server until you explicitly Save against the current revision.") }
    }
    @ViewBuilder private func editor(_ model: ArtifactEditorModel, selectCell: (() -> Void)? = nil) -> some View {
        if let artifact = model.artifact, model.draft != nil {
            switch artifact.kind {
            case .whiteboard: ArtifactWhiteboardView(model: model)
            case .sheet: ArtifactSheetView(model: model, onSelectCell: selectCell)
            case .dashboard: ArtifactDashboardView(model: model)
            }
        } else if model.loading { ProgressView("Loading artifact…") }
    }
    @ViewBuilder private func status(_ model: ArtifactEditorModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let artifact = model.artifact { Text("Revision \(model.baseRevision) · \(model.dirty ? "Unsaved draft" : "Saved") · \(artifact.canEdit ? "Can edit" : "Read-only")").font(.callout).foregroundStyle(.secondary) }
            if let revision = model.conflictRevision {
                Text("Revision \(revision) is now on the server. Your draft is retained; saving will not overwrite it automatically.").font(.callout)
                VStack(alignment: .leading) { Button("Reload latest") { reload = true }; Button("Keep draft") { model.error = nil }; Button("Save as new") { titleInput = (model.artifact?.title ?? "Artifact") + " copy"; copy = true } }.buttonStyle(.bordered)
            }
            if let error = model.error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
        }.fixedSize(horizontal: false, vertical: true).padding(.horizontal).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func exportJSON() { do { if let draft = model?.draft { exportFile = try ArtifactFile(json: draft.json()); exportType = .json; exporting = true } } catch { model?.error = error.localizedDescription } }
    private func exportSVG() { if let board = model?.board { exportFile = ArtifactFile(Data(artifactSVG(board).utf8)); exportType = .svg; exporting = true } }
}
