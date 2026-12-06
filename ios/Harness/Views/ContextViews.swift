import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

// Chat- and project-level context: artifacts, pinned knowledge and custom
// instructions.

extension ContextOwner {
    var chatId: String? { if case .chat(let id) = self { id } else { nil } }
    var projectId: String? { if case .project(let id) = self { id } else { nil } }
    var noun: String { chatId != nil ? "chat" : "project" }
}

// MARK: Artifacts

struct ScopedArtifactsView: View {
    @Environment(AppModel.self) private var app
    let scope: ContextOwner
    @State private var rows: [Artifact] = []
    @State private var selected: Artifact?
    @State private var creating = false
    @State private var created: Artifact?
    @State private var error: String?
    @State private var loading = false

    var body: some View {
        List {
            Section {
                Button("New artifact", systemImage: "plus") { creating = true }
            } footer: {
                Text(scope.chatId != nil
                     ? "Artifacts made in this chat, by you or the assistant."
                     : "Artifacts made in this project or in any of its chats.")
            }
            if loading && rows.isEmpty { HarnessProgressView(title: "Loading artifacts…") }
            ForEach(rows) { artifact in
                Button { selected = artifact } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(artifact.title).font(.headline).foregroundStyle(.primary)
                        Text("\(artifactKindName(artifact.kind)) · Revision \(artifact.revision)")
                            .font(.callout).foregroundStyle(.secondary)
                    }.frame(minHeight: 44, alignment: .leading)
                }.accessibilityHint("Open the editor")
            }
            if !loading && rows.isEmpty && error == nil {
                Text("No artifacts in this \(scope.noun) yet.").foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } }
        }
        .navigationTitle(scope.chatId != nil ? "Chat artifacts" : "Project artifacts")
        .refreshable { await load() }
        .task(id: app.accountKey) { await load() }
        .sheet(item: $selected, onDismiss: { Task { await load() } }) { ArtifactEditorView(artifactID: $0.id) }
        .sheet(isPresented: $creating, onDismiss: { selected = created; created = nil }) {
            NavigationStack { ScopedNewArtifactView(scope: scope) { value in await load(); created = value } }
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        loading = true; defer { loading = false }
        do {
            let value = try await client.artifacts(conversationId: scope.chatId, projectId: scope.projectId)
            if !Task.isCancelled { rows = value; error = nil }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct ScopedNewArtifactView: View {
    @Environment(AppModel.self) private var app
    let scope: ContextOwner
    let created: (Artifact) async -> Void
    @State private var kind = ArtifactKind.whiteboard
    @State private var title = ""
    var body: some View {
        ArtifactForm(title: "New artifact", dirty: !title.isEmpty, save: {
            guard let client = app.client else { throw HarnessError.signedOut }
            let value = try await client.createArtifact(.init(kind: kind, title: title, conversationId: scope.chatId, projectId: scope.projectId))
            await created(value)
        }) {
            TextField("Title", text: $title)
            Picker("Kind", selection: $kind) {
                ForEach([ArtifactKind.whiteboard, .sheet, .dashboard], id: \.rawValue) { Text(artifactKindName($0)).tag($0) }
            }
            Text("It is kept with this \(scope.noun). Only you can open it until you share it.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

// MARK: Pinned knowledge

struct ContextKnowledgeView: View {
    @Environment(AppModel.self) private var app
    let owner: ContextOwner
    @State private var pins: [ContextPin] = []
    @State private var loading = false
    @State private var error: String?
    @State private var adding = false
    @State private var importing = false
    @State private var uploading = 0

    var body: some View {
        List {
            Section {
                if loading && pins.isEmpty { HarnessProgressView(title: "Loading knowledge…") }
                ForEach(pins) { pin in
                    HStack(spacing: 12) {
                        Image(systemName: pin.type == "file" ? "doc.text" : "books.vertical")
                            .foregroundStyle(HarnessPalette.accent).frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pin.name ?? "Unavailable").foregroundStyle(pin.name == nil ? .secondary : .primary)
                            Text(pin.type == "file" ? statusText(pin.status) : "Knowledge base").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(minHeight: 44)
                    .swipeActions { Button("Remove", role: .destructive) { Task { await remove(pin) } } }
                    .contextMenu { Button("Remove", systemImage: "pin.slash", role: .destructive) { Task { await remove(pin) } } }
                }
                if !loading && pins.isEmpty && error == nil {
                    Text("Nothing pinned yet.").foregroundStyle(.secondary)
                }
            } footer: {
                Text(owner.chatId != nil
                     ? "Burrow searches these for every reply in this chat."
                     : "Burrow searches these for every reply in every chat in this project.")
            }
            Section {
                Button("Add a file or knowledge base", systemImage: "plus") { adding = true }
                Button("Upload a document", systemImage: "arrow.up.doc") { importing = true }.disabled(uploading > 0)
                if uploading > 0 { HarnessProgressView(title: "Uploading…") }
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(owner.chatId != nil ? "Chat knowledge" : "Project knowledge")
        .refreshable { await load() }
        .task(id: app.accountKey) { await load() }
        .sheet(isPresented: $adding) {
            NavigationStack { PinPickerView(owner: owner, pinned: Set(pins.map(\.refId))) { pins = $0 } }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .plainText, .html, .json, .commaSeparatedText, .sourceCode, .text, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await upload(urls) } }
        }
    }

    private func statusText(_ status: String?) -> String {
        switch status {
        case "ready": "Document"
        case "processing", "pending": "Document · still processing"
        case "failed": "Document · could not be read"
        default: "Document"
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        loading = true; defer { loading = false }
        do { let value = try await client.pins(owner); if !Task.isCancelled { pins = value; error = nil } }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func remove(_ pin: ContextPin) async {
        guard let client = app.client else { return }
        do { try await client.unpin(owner, pinId: pin.id); pins.removeAll { $0.id == pin.id } }
        catch { self.error = error.localizedDescription }
    }

    private func upload(_ urls: [URL]) async {
        guard let client = app.client else { return }
        for url in urls {
            uploading += 1
            defer { uploading -= 1 }
            do {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= 25 << 20 else { throw HarnessError.http(413, "\(url.lastPathComponent) is larger than 25 MB.") }
                let data = try Data(contentsOf: url)
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                let file = try await client.upload(data, filename: url.lastPathComponent, mimeType: mime)
                pins = try await client.pin(owner, type: "file", id: file.id)
                error = nil
            } catch { self.error = "\(url.lastPathComponent): \(error.localizedDescription)" }
        }
    }
}

private struct PinPickerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let owner: ContextOwner
    @State var pinned: Set<String>
    let changed: ([ContextPin]) -> Void
    @State private var tab = "files"
    @State private var files: [FileInfo] = []
    @State private var bases: [KnowledgeBase] = []
    @State private var search = ""
    @State private var error: String?
    @State private var busy: String?

    var body: some View {
        List {
            Picker("Source", selection: $tab) {
                Text("Documents").tag("files")
                Text("Knowledge bases").tag("kbs")
            }.pickerStyle(.segmented).listRowBackground(Color.clear)
            if let error { Text(error).foregroundStyle(.red) }
            if tab == "files" {
                ForEach(files.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { f in
                    row(id: f.id, title: f.name, subtitle: f.status == "ready" ? nil : "Still processing", type: "file")
                }
                if files.isEmpty { Text("Upload documents in Settings › All knowledge, or from this screen.").foregroundStyle(.secondary) }
            } else {
                ForEach(bases.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { kb in
                    row(id: kb.id, title: kb.name, subtitle: "\(kb.fileCount) files", type: "knowledge")
                }
                if bases.isEmpty { Text("No knowledge bases yet.").foregroundStyle(.secondary) }
            }
        }
        .searchable(text: $search)
        .navigationTitle("Pin to this \(owner.noun)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task {
            guard let client = app.client else { return }
            do {
                async let f = client.files(kind: "document")
                async let k = client.knowledgeBases()
                (files, bases) = try await (f, k)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func row(id: String, title: String, subtitle: String?, type: String) -> some View {
        Button {
            guard !pinned.contains(id), busy == nil else { return }
            Task { await pin(type: type, id: id) }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                if busy == id { ProgressView() }
                else if pinned.contains(id) { Image(systemName: "checkmark").foregroundStyle(HarnessPalette.accent) }
                else { Image(systemName: "plus.circle").foregroundStyle(.secondary) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(pinned.contains(id) ? "Pinned" : "Not pinned")
    }

    private func pin(type: String, id: String) async {
        guard let client = app.client else { return }
        busy = id; defer { busy = nil }
        do {
            let pins = try await client.pin(owner, type: type, id: id)
            pinned.insert(id)
            changed(pins)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: Custom instructions

struct GlobalInstructionsView: View {
    @Environment(AppModel.self) private var app
    @State private var text = ""
    @State private var saved = ""
    @State private var limit = 8000
    @State private var loaded = false
    @State private var busy = false
    @State private var message: String?
    @State private var newProjectDocuments = "off"

    var body: some View {
        InstructionsForm(text: $text, limit: limit, dirty: loaded && text != saved, busy: busy, message: message,
                         footer: "Burrow follows these in every chat and project, together with any project instructions.",
                         placeholder: "For example: Answer in British English. Keep replies short unless I ask for detail.",
                         extra: AnyView(documentsSection)) {
            await save()
        }
        .navigationTitle("Custom instructions")
        .task(id: app.accountKey) {
            guard let client = app.client else { return }
            do {
                let value = try await client.instructions()
                text = value.instructions; saved = value.instructions; limit = value.maxChars; loaded = true
                newProjectDocuments = value.newProjectDocuments ?? "off"
            } catch { message = error.localizedDescription }
        }
    }

    private var documentsSection: some View {
        Section {
            Picker("Documents for new projects", selection: Binding(get: { newProjectDocuments }, set: { mode in Task { await setDocuments(mode) } })) {
                Text("None").tag("off")
                Text("Standard set").tag("standard")
            }
            .disabled(!loaded || busy)
        } footer: {
            Text("The document set a new project starts with. Change it for any project in that project\u{2019}s settings.")
        }
    }

    private func setDocuments(_ mode: String) async {
        guard let client = app.client else { return }
        let before = newProjectDocuments
        newProjectDocuments = mode
        do {
            let value = try await client.setNewProjectDocuments(mode)
            newProjectDocuments = value.newProjectDocuments ?? mode
        } catch { newProjectDocuments = before; message = error.localizedDescription }
    }

    private func save() async {
        guard let client = app.client else { return }
        busy = true; defer { busy = false }
        do {
            let value = try await client.setInstructions(text)
            text = value.instructions; saved = value.instructions; message = "Saved."
        } catch { message = error.localizedDescription }
    }
}

struct ProjectInstructionsView: View {
    let model: ProjectModel
    @State private var text = ""
    @State private var loaded = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        InstructionsForm(text: $text, limit: 8000, dirty: loaded && text != (model.project?.instructions ?? ""), busy: busy, message: message,
                         footer: "Burrow follows these in every chat in this project, after your own custom instructions.",
                         placeholder: "For example: This is a Rust 2024 workspace. Run cargo test before saying a change is done.") {
            await save()
        }
        .navigationTitle("Project instructions")
        .onAppear { if !loaded { text = model.project?.instructions ?? ""; loaded = true } }
    }

    private func save() async {
        guard let project = model.project else { return }
        busy = true; defer { busy = false }
        do {
            try await model.update(expectedRevision: project.revision, instructions: text)
            text = model.project?.instructions ?? text
            message = "Saved."
        } catch {
            message = projectConflict(error)
                ? "Someone else changed this project. Go back and open it again to see the latest version."
                : error.localizedDescription
        }
    }
}

private struct InstructionsForm: View {
    @Binding var text: String
    let limit: Int
    let dirty: Bool
    let busy: Bool
    let message: String?
    let footer: String
    let placeholder: String
    var extra: AnyView? = nil
    let save: () async -> Void

    var body: some View {
        Form {
            Section {
                ZStack(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(placeholder).foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5)
                            .accessibilityHidden(true)
                    }
                    TextEditor(text: $text)
                        .frame(minHeight: 220)
                        .accessibilityLabel("Instructions")
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(footer)
                    Text("\(text.count) of \(limit) characters")
                        .foregroundStyle(text.count > limit ? .red : .secondary)
                }
            }
            if let extra { extra }
            if let message { Section { Text(message).foregroundStyle(message == "Saved." ? .secondary : Color.red) } }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy { ProgressView() }
                else { Button("Save") { Task { await save() } }.disabled(!dirty || text.count > limit) }
            }
        }
    }
}
