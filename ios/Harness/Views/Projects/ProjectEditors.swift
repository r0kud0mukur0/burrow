import HarnessKit
import SwiftUI

struct ProjectSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    let model: ProjectModel
    @State private var name: String
    @State private var originalName: String
    @State private var revision: Int
    @State private var busy = false
    @State private var error: String?
    @State private var conflict = false
    @State private var reviewed: Project?
    @State private var discard = false
    @State private var archiveConfirmation = false
    @State private var deleting = false
    init(model: ProjectModel, project: Project) {
        self.model = model
        _name = State(initialValue: project.name)
        _originalName = State(initialValue: project.name)
        _revision = State(initialValue: project.revision)
    }
    private var dirty: Bool { name != originalName }
    var body: some View {
        Form {
            Section {
                Text("Project name").font(.subheadline)
                TextField("Project name", text: $name).accessibilityLabel("Project name")
                Button("Save name") { Task { await save() } }.disabled(!dirty || conflict || !validName)
            }
            if let error { Text(error).foregroundStyle(.red) }
            if conflict {
                Section("Review the latest project") {
                    Text("Your name draft is kept. Reload the current project before applying changes.")
                    Button("Reload for review") { Task { await reload() } }
                    if let reviewed {
                        LabeledContent("Current name", value: reviewed.name)
                        Text(reviewed.archived ? "Currently archived" : "Currently active")
                        Button("Use latest name") { useReviewed(keepName: false) }
                        Button("Keep my name and use reviewed revision") { useReviewed(keepName: true) }
                    }
                }
            }
            if let project = model.project {
                Section {
                    Button(project.archived ? "Restore project" : "Archive project", role: project.archived ? nil : .destructive) { archiveConfirmation = true }
                        .disabled(dirty || conflict)
                    if dirty { Text("Save or discard your name change first.").font(.footnote) }
                } footer: { Text("Archiving stops new project work and map edits. Existing files, chats and map records stay available to read.") }
                if project.archived && project.access?.role != "member" {
                    Section {
                        Button("Delete Permanently\u{2026}", systemImage: "trash", role: .destructive) { deleting = true }
                            .disabled(dirty || conflict)
                    } footer: { Text("Removes the project for good. You can keep its chats.") }
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Project settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { if dirty { discard = true } else { dismiss() } }.disabled(busy) } }
        .interactiveDismissDisabled(dirty || busy)
        .confirmationDialog("Discard project name change?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
        .confirmationDialog(model.project?.archived == true ? "Restore this project?" : "Archive this project?", isPresented: $archiveConfirmation, titleVisibility: .visible) {
            Button(model.project?.archived == true ? "Restore" : "Archive") { Task { await archive() } }
        }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
        .sheet(isPresented: $deleting) { NavigationStack { ProjectDeleteView(model: model) } }
        .dismissKeyboardToolbar()
    }
    private var validName: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.unicodeScalars.count <= 120 }
    private func save() async {
        guard !busy, !conflict, validName else { return }
        busy = true; defer { busy = false }
        do {
            try await model.update(expectedRevision: revision, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
            originalName = model.project?.name ?? name; name = originalName; revision = model.project?.revision ?? revision; error = nil
        } catch { self.error = error.localizedDescription; conflict = projectConflict(error) }
    }
    private func archive() async {
        guard !busy, !dirty, !conflict, let project = model.project else { return }
        busy = true; defer { busy = false }
        do { try await model.update(expectedRevision: revision, archived: !project.archived); dismiss() }
        catch { self.error = error.localizedDescription; conflict = projectConflict(error) }
    }
    private func reload() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { reviewed = try await model.reloadMap().project }
        catch { self.error = error.localizedDescription }
    }
    private func useReviewed(keepName: Bool) {
        guard let reviewed else { return }
        revision = reviewed.revision; originalName = reviewed.name
        if !keepName { name = reviewed.name }
        conflict = false; error = nil; self.reviewed = nil
    }
}

struct ProjectNodeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: ProjectModel
    private let existing: Bool
    private let original: ProjectNodeDraft
    @State private var draft: ProjectNodeDraft
    @State private var revision: Int
    @State private var busy = false
    @State private var error: String?
    @State private var conflict = false
    @State private var reviewed: ProjectMap?
    @State private var discard = false

    init(model: ProjectModel, node: ProjectNode?) {
        self.model = model; existing = node != nil
        let initial = node.map(ProjectNodeDraft.init) ?? ProjectNodeDraft()
        original = initial
        _draft = State(initialValue: initial)
        _revision = State(initialValue: model.project?.revision ?? 0)
    }
    private var dirty: Bool { draft != original }
    private var valid: Bool {
        !draft.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.label.unicodeScalars.count <= 120
            && draft.description.unicodeScalars.count <= 5000
            && (draft.kind != "file" || (!(draft.path ?? "").isEmpty && (draft.path ?? "").unicodeScalars.count <= 512))
    }
    var body: some View {
        Form {
            Section("Your draft") {
                if original.kind == "core" { LabeledContent("Type", value: "Core") }
                else {
                    Picker("Type", selection: $draft.kind) { Text("Feature").tag("feature"); Text("File").tag("file") }
                        .onChange(of: draft.kind) { _, kind in if kind != "file" { draft.path = nil } }
                }
                Text("Name").font(.subheadline)
                TextField("Name", text: $draft.label, axis: .vertical).accessibilityLabel("Map item name")
                Text("What it does").font(.subheadline)
                TextField("Description", text: $draft.description, axis: .vertical).lineLimit(3...10).accessibilityLabel("Map item description")
                if draft.kind == "file" {
                    Text("File path inside the project").font(.subheadline)
                    TextField("e.g. src/login.swift", text: Binding(get: { draft.path ?? "" }, set: { draft.path = $0 }))
                        .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("Project-relative file path")
                    Text("Use a relative path. This records a map entry; it does not create or move the file.").font(.footnote).foregroundStyle(.secondary)
                }
                ProjectBasisPicker(basis: $draft.basis)
            }.disabled(!model.editable)
            if let error { Text(error).foregroundStyle(.red) }
            if conflict {
                ProjectConflictReview(busy: busy, reviewed: reviewed, reload: { Task { await reload() } }, accept: useReviewed) {
                    if let latest = reviewed?.nodes.first(where: { $0.id == draft.id }) {
                        Text("Current name: \(latest.label)")
                        Text(latest.description)
                        if let path = latest.path { Text(path).font(.callout.monospaced()) }
                    } else if reviewed != nil {
                        Text(existing ? "This item has been removed. Applying your draft would recreate it." : "Your new item has not been saved.")
                    }
                }
            }
            if !model.editable { Text("This project cannot be edited. Restore an archived project before saving.").foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .navigationTitle(existing ? "Edit map item" : "New map item")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } }.disabled(busy || !valid || conflict || !model.editable || (existing && !dirty)) }
        }
        .interactiveDismissDisabled(dirty || busy)
        .confirmationDialog("Discard map item draft?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
        .dismissKeyboardToolbar()
    }
    private func save() async {
        guard !busy, valid, !conflict, model.editable else { return }
        busy = true; defer { busy = false }
        do { try await model.save(.init(expectedRevision: revision, upsertNodes: [draft])); dismiss() }
        catch { self.error = error.localizedDescription; conflict = projectConflict(error); reviewed = nil }
    }
    private func reload() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { reviewed = try await model.reloadMap() }
        catch { self.error = error.localizedDescription }
    }
    private func useReviewed() {
        guard let reviewed, !reviewed.project.archived else { return }
        revision = reviewed.project.revision; conflict = false; error = nil; self.reviewed = nil
    }
}

struct ProjectEdgeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: ProjectModel
    private let existing: Bool
    private let original: ProjectEdgeDraft
    @State private var draft: ProjectEdgeDraft
    @State private var revision: Int
    @State private var busy = false
    @State private var error: String?
    @State private var conflict = false
    @State private var reviewed: ProjectMap?
    @State private var discard = false
    @State private var confirmDelete = false

    init(model: ProjectModel, edge: ProjectEdge?, fromId: String = "") {
        self.model = model; existing = edge != nil
        let initial = edge.map(ProjectEdgeDraft.init) ?? ProjectEdgeDraft(fromId: fromId)
        original = initial
        _draft = State(initialValue: initial)
        _revision = State(initialValue: model.project?.revision ?? 0)
    }
    private var dirty: Bool { draft != original }
    private var nodes: [ProjectNode] { model.map?.nodes ?? [] }
    private var valid: Bool {
        guard let from = nodes.first(where: { $0.id == draft.fromId }), let to = nodes.first(where: { $0.id == draft.toId }),
              from.id != to.id, draft.note.unicodeScalars.count <= 5000 else { return false }
        switch draft.kind {
        case "contains": return from.kind == "core" && to.kind == "feature"
        case "implements", "tests": return from.kind == "file" && (draft.kind == "tests" || to.kind != "file")
        case "depends_on": return from.kind != "core"
        default: return false
        }
    }
    var body: some View {
        Form {
            Section("Your relationship draft") {
                nodePicker("From", value: $draft.fromId)
                Picker("Relationship", selection: $draft.kind) {
                    ForEach(["contains", "implements", "depends_on", "tests"], id: \.self) { Text(projectRelation($0)).tag($0) }
                }
                nodePicker("To", value: $draft.toId)
                Text("Note").font(.subheadline)
                TextField("Why these are connected", text: $draft.note, axis: .vertical).lineLimit(3...8).accessibilityLabel("Relationship note")
                ProjectBasisPicker(basis: $draft.basis)
                Text("Core contains features. Files implement features or core, and can test other entries. Features and files can depend on other entries.").font(.footnote).foregroundStyle(.secondary)
                if !valid { Text("Choose two different entries with a supported relationship.").font(.footnote).foregroundStyle(.secondary) }
            }.disabled(!model.editable)
            if let error { Text(error).foregroundStyle(.red) }
            if conflict {
                ProjectConflictReview(busy: busy, reviewed: reviewed, reload: { Task { await reload() } }, accept: useReviewed) {
                    if let latest = reviewed?.edges.first(where: { $0.id == draft.id }) {
                        Text("Current relationship: \(projectRelation(latest.kind))")
                        Text("\(nodeLabel(latest.fromId)) → \(nodeLabel(latest.toId))")
                        Text(latest.note)
                    } else if reviewed != nil { Text(existing ? "This relationship was removed. Applying the draft would recreate it." : "This relationship has not been saved.") }
                }
            }
            if existing {
                Section { Button("Delete relationship", role: .destructive) { confirmDelete = true }.disabled(dirty || conflict || !model.editable) }
            }
        }
        .disabled(busy)
        .navigationTitle(existing ? "Edit relationship" : "New relationship")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } }.disabled(busy || !valid || conflict || !model.editable || (existing && !dirty)) }
        }
        .interactiveDismissDisabled(dirty || busy)
        .confirmationDialog("Discard relationship draft?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
        .confirmationDialog("Delete this relationship?", isPresented: $confirmDelete, titleVisibility: .visible) { Button("Delete", role: .destructive) { Task { await save(delete: true) } } }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
        .dismissKeyboardToolbar()
    }
    private func nodePicker(_ title: String, value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("Choose an entry").tag("")
            ForEach(nodes) { Text("\($0.label) · \($0.kind.capitalized)").tag($0.id) }
        }
    }
    private func nodeLabel(_ id: String) -> String { nodes.first(where: { $0.id == id })?.label ?? "Removed entry" }
    private func save(delete: Bool = false) async {
        guard !busy, !conflict, model.editable, delete || valid else { return }
        busy = true; defer { busy = false }
        do {
            let patch = delete ? ProjectMapPatch(expectedRevision: revision, deleteEdgeIds: [draft.id]) : ProjectMapPatch(expectedRevision: revision, upsertEdges: [draft])
            try await model.save(patch); dismiss()
        } catch { self.error = error.localizedDescription; conflict = projectConflict(error); reviewed = nil }
    }
    private func reload() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { reviewed = try await model.reloadMap() }
        catch { self.error = error.localizedDescription }
    }
    private func useReviewed() {
        guard let reviewed, !reviewed.project.archived else { return }
        revision = reviewed.project.revision; conflict = false; error = nil; self.reviewed = nil
    }
}

private struct ProjectBasisPicker: View {
    @Binding var basis: String
    var body: some View {
        Picker("Basis", selection: $basis) {
            Text("Description").tag("declared")
            Text("Working assumption").tag("inferred")
        }
        Text("Manual changes record what you describe or infer. They do not claim that a tool verified the files.").font(.footnote).foregroundStyle(.secondary)
    }
}

private struct ProjectConflictReview<Content: View>: View {
    let busy: Bool
    let reviewed: ProjectMap?
    let reload: () -> Void
    let accept: () -> Void
    @ViewBuilder let content: () -> Content
    var body: some View {
        Section("Changes need review") {
            Text("The map changed or this edit is no longer allowed. Your draft is kept. Reload and review before trying again.")
            Button("Reload for review", action: reload).disabled(busy)
            if let reviewed {
                Text("Current revision \(reviewed.project.revision)").font(.caption).foregroundStyle(.secondary)
                content()
                Button("Apply draft to reviewed revision", action: accept).disabled(reviewed.project.archived || busy)
                if reviewed.project.archived { Text("The project is archived. Restore it before editing the map.") }
            }
        }
    }
}
