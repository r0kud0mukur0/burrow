import HarnessKit
import SwiftUI

// MARK: - Folder picker

struct FolderPickerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversation: Conversation
    let onMoved: (Conversation) -> Void
    @State private var folders: [Folder] = []
    @State private var newName = ""
    @State private var errorText: String?
    @State private var busy = false
    @State private var discard = false

    var body: some View {
        List {
            Section {
                row(name: "No folder", id: nil, depth: 0)
                ForEach(ordered, id: \.0.id) { f, depth in row(name: f.name, id: f.id, depth: depth) }
            }
            if let errorText { Text(errorText).foregroundStyle(.red) }
            Section("New folder") {
                HStack {
                    TextField("Name", text: $newName)
                    Button("Create") { Task { await create() } }
                        .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .disabled(busy)
        .interactiveDismissDisabled(busy || !newName.isEmpty)
        .confirmationDialog("Discard folder name?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .navigationTitle("Move to folder")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if newName.isEmpty { dismiss() } else { discard = true } }.disabled(busy) } }
        .task { await load() }
    }

    /// Folders depth-first, so sub-folders sit under their parent.
    private var ordered: [(Folder, Int)] {
        var out: [(Folder, Int)] = []
        func walk(_ parent: String?, _ depth: Int) {
            for f in folders where f.parentId == parent {
                out.append((f, depth))
                walk(f.id, depth + 1)
            }
        }
        walk(nil, 0)
        return out
    }

    private func row(name: String, id: String?, depth: Int) -> some View {
        Button {
            Task { await move(to: id) }
        } label: {
            HStack {
                Label(name, systemImage: id == nil ? "tray" : "folder")
                    .padding(.leading, CGFloat(depth) * 16)
                Spacer()
                if conversation.folderId == id { Image(systemName: "checkmark") }
            }
        }
        .foregroundStyle(.primary)
    }

    private func load() async {
        guard let c = app.client else { return }
        do { folders = try await c.folders() } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }

    private func create() async {
        guard let c = app.client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let f = try await c.createFolder(name: newName.trimmingCharacters(in: .whitespaces))
            folders.append(f)
            newName = ""
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }

    private func move(to id: String?) async {
        guard let c = app.client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            onMoved(try await c.moveConversation(conversation.id, toFolder: id))
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

// MARK: - Tags

struct TagsEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversation: Conversation
    let onSaved: ([String]) -> Void
    @State private var text = ""
    @State private var confirmDiscard = false
    @State private var errorText: String?
    @State private var busy = false

    private var hasChanges: Bool {
        text != (conversation.tags ?? []).joined(separator: ", ")
    }

    private var parsedTags: [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    private var tagsValid: Bool {
        parsedTags.count <= 30 && parsedTags.allSatisfy { $0.count <= 64 }
    }

    var body: some View {
        Form {
            Section {
                TextField("work, ideas", text: $text)
                    .textInputAutocapitalization(.never)
            } footer: {
                Text("Separate tags with commas. Lower-cased, at most 30 tags of 64 characters.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Tags")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges || busy)
        .disabled(busy)
        .dismissKeyboardToolbar()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }.disabled(busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(busy || !tagsValid)
            }
        }
        .confirmationDialog("Discard tag changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .onAppear { text = (conversation.tags ?? []).joined(separator: ", ") }
    }

    private func save() async {
        guard let c = app.client else { return }
        guard tagsValid else { errorText = "Use at most 30 tags of 64 characters."; return }
        busy = true
        defer { busy = false }
        do {
            onSaved(try await c.setTags(conversation.id, tags: parsedTags))
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

// MARK: - Share link

struct ShareLinkView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversation: Conversation
    @State private var share: Share?
    @State private var loaded = false
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        Form {
            if let errorText {
                Text(errorText).foregroundStyle(.red)
                Button("Retry") { Task { await load() } }
            }
            if let share, let url = absolute(share.url) {
                Section {
                    Text(url.absoluteString).font(.callout).textSelection(.enabled)
                    ShareLink(item: url) { Label("Share link", systemImage: "square.and.arrow.up") }
                    Button { UIPasteboard.general.url = url } label: { Label("Copy", systemImage: "doc.on.doc") }
                } footer: {
                    Text("Snapshot from \(share.updatedAt.prefix(16).replacingOccurrences(of: "T", with: " ")).")
                }
                Section {
                    Button("Update snapshot") { Task { await create() } }
                    Button("Stop sharing", role: .destructive) { Task { await stop() } }
                }
            } else if loaded && errorText == nil {
                Section {
                    Button("Create link") { Task { await create() } }
                } footer: {
                    Text("Anyone who can reach this Burrow site and has the link can read a snapshot of this chat. Later messages are not included unless you update the link.")
                }
            } else if !loaded {
                HarnessProgressView(title: "Loading sharing settings…")
            }
        }
        .disabled(busy)
        .navigationTitle("Share")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { await load() }
    }

    private func absolute(_ s: String) -> URL? {
        workspaceAbsoluteURL(s, serverURL: app.serverURL)
    }

    private func load() async {
        guard let c = app.client, !busy else { return }
        busy = true
        errorText = nil
        defer { busy = false }
        do { share = try await c.share(of: conversation.id) } catch { errorText = error.localizedDescription; app.report(error, from: c) }
        loaded = true
    }

    private func create() async {
        guard let c = app.client, !busy else { return }
        busy = true
        errorText = nil
        defer { busy = false }
        do { share = try await c.createShare(conversation.id) } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }

    private func stop() async {
        guard let c = app.client, !busy else { return }
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            try await c.deleteShare(conversation.id)
            share = nil
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

// MARK: - Library (prompts and presets)

/// A grant target picked from the library.
struct LibraryGrantTarget: Identifiable {
    let resourceType: String
    let resourceId: String
    let title: String
    let readOnly: Bool
    var id: String { resourceType + "/" + resourceId }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var onStartChat: ((Preset) -> Void)? = nil
    @State private var prompts: [Prompt] = []
    @State private var presets: [Preset] = []
    @State private var addingPrompt = false
    @State private var addingPreset = false
    @State private var editingPrompt: Prompt?
    @State private var editingPreset: Preset?
    @State private var versions: Prompt?
    @State private var sharing: LibraryGrantTarget?
    @State private var deletingPrompt: Prompt?
    @State private var deletingPreset: Preset?
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                NavigationLink { ImportsListView() } label: {
                    Label("Imports", systemImage: "square.and.arrow.down.on.square")
                }
            } footer: {
                Text("Skills and MCP servers added from posts you shared.")
            }
            Section {
                if prompts.isEmpty {
                    if loaded { Text("No prompts yet. Create one to use /commands in chat.").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                ForEach(prompts) { p in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("/\(p.command)").font(.body.monospaced().bold())
                                Text(p.title).lineLimit(2)
                            }
                            if let tags = p.tags, !tags.isEmpty {
                                Text(tags.map { "#\($0)" }.joined(separator: " "))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            }
                            if !p.owned, let o = p.ownerName {
                                Text("Shared by \(o)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if p.owned { promptMenu(p) }
                    }
                    .swipeActions {
                        if p.owned {
                            Button("Delete", role: .destructive) { deletingPrompt = p }
                        }
                    }
                }
                Button { addingPrompt = true } label: { Label("New prompt", systemImage: "plus") }
            } header: {
                Text("Prompts")
            } footer: {
                Text("A /command inserts its content in the composer. Changing a title or content records a version.")
            }
            Section {
                if presets.isEmpty {
                    if loaded { Text("No presets yet. Create one to start chats with a model and system prompt.").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                ForEach(presets) { p in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).lineLimit(2)
                            Text(app.label(for: p.baseModel)).font(.caption).foregroundStyle(.secondary)
                            if !p.description.isEmpty {
                                Text(p.description).font(.callout).foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            if !p.owned, let o = p.ownerName {
                                Text("Shared by \(o)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        presetMenu(p)
                    }
                }
                Button { addingPreset = true } label: { Label("New preset", systemImage: "plus") }
            } header: {
                Text("Presets")
            } footer: {
                Text("A preset brings its model, system prompt and sampling parameters to a new chat.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Library")
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $addingPrompt) {
            NavigationStack { PromptEditorView(prompt: nil) { p in upsert(p) } }
        }
        .sheet(item: $editingPrompt) { p in
            NavigationStack { PromptEditorView(prompt: p) { updated in upsert(updated) } }
        }
        .sheet(item: $versions) { p in
            NavigationStack { PromptVersionsView(prompt: p) { Task { await load() } } }
        }
        .sheet(isPresented: $addingPreset) {
            NavigationStack { PresetEditorView(preset: nil) { p in upsert(p) } }
        }
        .sheet(item: $editingPreset) { p in
            NavigationStack { PresetEditorView(preset: p) { updated in upsert(updated) } }
        }
        .sheet(item: $sharing) { target in
            NavigationStack {
                GrantsView(resourceType: target.resourceType, resourceId: target.resourceId,
                          title: target.title, readOnly: target.readOnly)
            }
        }
        .confirmationDialog("Delete this prompt?", isPresented: Binding(
            get: { deletingPrompt != nil },
            set: { if !$0 { deletingPrompt = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let p = deletingPrompt { Task { await deletePrompt(p) } } }
        } message: {
            Text("The prompt is deleted for everyone it is shared with. Its versions go too.")
        }
        .confirmationDialog("Delete this preset?", isPresented: Binding(
            get: { deletingPreset != nil },
            set: { if !$0 { deletingPreset = nil } }
        ), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let p = deletingPreset { Task { await deletePreset(p) } } }
        } message: {
            Text("The preset is deleted for everyone it is shared with. Existing chats keep their settings.")
        }
    }

    private func promptMenu(_ p: Prompt) -> some View {
        Menu {
            Button("Edit", systemImage: "pencil") { editingPrompt = p }
            Button("History", systemImage: "clock.arrow.circlepath") { versions = p }
            Button("Share", systemImage: "person.badge.key") {
                sharing = LibraryGrantTarget(resourceType: "prompt", resourceId: p.id,
                                             title: "/\(p.command)", readOnly: false)
            }
            Button("Delete", systemImage: "trash", role: .destructive) { deletingPrompt = p }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Actions for /\(p.command)")
    }

    private func presetMenu(_ p: Preset) -> some View {
        Menu {
            if let onStartChat {
                Button("Start a chat", systemImage: "bubble.left.and.bubble.right") {
                    onStartChat(p)
                    dismiss()
                }
            }
            if p.owned {
                Button("Edit", systemImage: "pencil") { editingPreset = p }
                Button("Share", systemImage: "person.badge.key") {
                    sharing = LibraryGrantTarget(resourceType: "preset", resourceId: p.id,
                                                 title: p.name, readOnly: false)
                }
                Button("Delete", systemImage: "trash", role: .destructive) { deletingPreset = p }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Actions for \(p.name)")
    }

    private func load() async {
        guard let c = app.client else { return }
        let account = app.user?.id
        do {
            async let list = c.prompts()
            async let presets = c.presets()
            let (loadedPrompts, loadedPresets) = try await (list, presets)
            guard !Task.isCancelled, app.user?.id == account else { return }
            prompts = loadedPrompts
            self.presets = loadedPresets
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { prompts = []; presets = [] }
            errorText = error.localizedDescription
            app.report(error, from: c)
        }
        loaded = true
    }

    private func upsert(_ p: Prompt) {
        if let i = prompts.firstIndex(where: { $0.id == p.id }) { prompts[i] = p } else { prompts.append(p) }
    }

    private func upsert(_ p: Preset) {
        if let i = presets.firstIndex(where: { $0.id == p.id }) { presets[i] = p } else { presets.append(p) }
    }

    private func deletePrompt(_ p: Prompt) async {
        guard let c = app.client else { return }
        do {
            try await c.deletePrompt(p.id)
            prompts.removeAll { $0.id == p.id }
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }

    private func deletePreset(_ p: Preset) async {
        guard let c = app.client else { return }
        do {
            try await c.deletePreset(p.id)
            presets.removeAll { $0.id == p.id }
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

struct PromptEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let prompt: Prompt?
    let onSaved: (Prompt) -> Void
    @State private var command: String
    @State private var title: String
    @State private var content: String
    @State private var tags: String
    @State private var note = ""
    @State private var confirmDiscard = false
    @State private var busy = false
    @State private var errorText: String?

    init(prompt: Prompt?, onSaved: @escaping (Prompt) -> Void) {
        self.prompt = prompt
        self.onSaved = onSaved
        _command = State(initialValue: prompt?.command ?? "")
        _title = State(initialValue: prompt?.title ?? "")
        _content = State(initialValue: prompt?.content ?? "")
        _tags = State(initialValue: (prompt?.tags ?? []).joined(separator: ", "))
    }

    private var hasChanges: Bool {
        command != (prompt?.command ?? "") || title != (prompt?.title ?? "")
            || content != (prompt?.content ?? "") || tags != (prompt?.tags ?? []).joined(separator: ", ")
            || !note.isEmpty
    }

    private var parsedTags: [String] {
        tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    private var commandValid: Bool {
        let c = command.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "")
        guard let first = c.first, first.isASCII, first.isLetter || first.isNumber, c.count <= 64 else { return false }
        return c.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private var tagsValid: Bool {
        parsedTags.count <= 30 && parsedTags.allSatisfy { $0.count <= 64 }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 2) {
                    Text("/").foregroundStyle(.secondary)
                    TextField("command", text: $command)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                }
                TextField("Title", text: $title)
            } footer: {
                Text("Command uses letters, numbers, - and _ (at most 64).")
            }
            Section("Content") {
                TextField("Prompt text", text: $content, axis: .vertical).lineLimit(4...12)
            }
            Section {
                TextField("work, research", text: $tags)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Tags")
            } footer: {
                Text("Comma separated, lower-cased, at most 30 tags of 64 characters.")
            }
            if prompt != nil {
                Section("Change note") {
                    TextField("What changed?", text: $note)
                }
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle(prompt == nil ? "New prompt" : "Edit prompt")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges || busy)
        .disabled(busy)
        .dismissKeyboardToolbar()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }.disabled(busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(busy || !commandValid || title.trimmingCharacters(in: .whitespaces).isEmpty
                              || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !tagsValid)
            }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
    }

    private func save() async {
        guard let c = app.client else { return }
        let command = command.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "/", with: "").lowercased()
        let title = title.trimmingCharacters(in: .whitespaces)
        guard commandValid else { errorText = "Command must start with a letter or number and use only letters, numbers, _ and -."; return }
        guard !title.isEmpty else { errorText = "Enter a title."; return }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { errorText = "Enter the prompt content."; return }
        guard tagsValid else { errorText = "Use at most 30 tags of 64 characters."; return }
        busy = true
        defer { busy = false }
        do {
            if let prompt {
                let updated = try await c.updatePrompt(prompt.id, PromptPatch(
                    command: command == prompt.command ? nil : command,
                    title: title == prompt.title ? nil : title,
                    content: content == prompt.content ? nil : content,
                    tags: parsedTags == (prompt.tags ?? []) ? nil : parsedTags,
                    note: note.trimmingCharacters(in: .whitespaces).isEmpty ? nil : note.trimmingCharacters(in: .whitespaces)
                ))
                onSaved(updated)
            } else {
                onSaved(try await c.createPrompt(command: command, title: title, content: content, tags: parsedTags))
            }
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

struct PromptVersionsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let prompt: Prompt
    var onChanged: (() -> Void)? = nil
    @State private var versions: [PromptVersion] = []
    @State private var loaded = false
    @State private var restoring: PromptVersion?
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                if versions.isEmpty {
                    if loaded { Text("No versions yet.").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                ForEach(versions) { version in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(version.title).font(.headline).lineLimit(2)
                            Spacer(minLength: 8)
                            Text(shortDate(version.createdAt)).font(.caption).foregroundStyle(.secondary)
                        }
                        if !version.note.isEmpty {
                            Text(version.note).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                        DisclosureGroup("Content") {
                            Text(version.content)
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button("Restore this content") { restoring = version }
                            .font(.callout)
                            .disabled(busy)
                    }
                }
            } footer: {
                Text("Owner-only history, newest first. Restore replaces the current content and records a new version.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("/\(prompt.command)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task { await load() }
        .confirmationDialog("Restore this version?", isPresented: Binding(
            get: { restoring != nil },
            set: { if !$0 { restoring = nil } }
        ), titleVisibility: .visible) {
            Button("Restore") { if let v = restoring { Task { await restore(v) } } }
        } message: {
            Text("The current content is replaced. The previous content stays in history.")
        }
    }

    private func load() async {
        guard let c = app.client else { return }
        let account = app.user?.id
        do {
            let list = try await c.promptVersions(prompt.id)
            guard !Task.isCancelled, app.user?.id == account else { return }
            versions = list
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { versions = [] }
            errorText = error.localizedDescription
            app.report(error, from: c)
        }
        loaded = true
    }

    private func restore(_ version: PromptVersion) async {
        guard let c = app.client else { return }
        busy = true
        defer { busy = false; restoring = nil }
        do {
            _ = try await c.updatePrompt(prompt.id, PromptPatch(
                content: version.content,
                note: "restored version from \(shortDate(version.createdAt))"
            ))
            onChanged?()
            await load()
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

struct PresetEditorView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let preset: Preset?
    let onSaved: (Preset) -> Void
    @State private var name: String
    @State private var description: String
    @State private var baseModel: String
    @State private var systemPrompt: String
    @State private var temperature: String
    @State private var topP: String
    @State private var maxTokens: String
    @State private var extraParams: [String: MCPValue]
    @State private var confirmDiscard = false
    @State private var busy = false
    @State private var errorText: String?

    init(preset: Preset?, onSaved: @escaping (Preset) -> Void) {
        self.preset = preset
        self.onSaved = onSaved
        let params = preset?.params?.object ?? [:]
        _name = State(initialValue: preset?.name ?? "")
        _description = State(initialValue: preset?.description ?? "")
        _baseModel = State(initialValue: preset?.baseModel ?? "")
        _systemPrompt = State(initialValue: preset?.systemPrompt ?? "")
        _temperature = State(initialValue: params["temperature"].map(presetNumberText) ?? "")
        _topP = State(initialValue: params["top_p"].map(presetNumberText) ?? "")
        _maxTokens = State(initialValue: params["max_tokens"].map(presetNumberText) ?? "")
        _extraParams = State(initialValue: params.filter { !["temperature", "top_p", "max_tokens"].contains($0.key) })
    }

    private var hasChanges: Bool {
        name != (preset?.name ?? "") || description != (preset?.description ?? "")
            || baseModel != (preset?.baseModel ?? "") || systemPrompt != (preset?.systemPrompt ?? "")
            || temperature != (preset?.params?.object?["temperature"].map(presetNumberText) ?? "")
            || topP != (preset?.params?.object?["top_p"].map(presetNumberText) ?? "")
            || maxTokens != (preset?.params?.object?["max_tokens"].map(presetNumberText) ?? "")
    }

    private var models: [ModelInfo] {
        var list = app.models
        if !baseModel.isEmpty, !list.contains(where: { $0.id == baseModel }) {
            list.append(app.modelInfo(for: baseModel) ?? ModelInfo(id: baseModel))
        }
        return list
    }

    var body: some View {
        Form {
            Section {
                TextField("Preset name", text: $name)
                TextField("What is this preset for?", text: $description, axis: .vertical).lineLimit(2...4)
                if models.isEmpty {
                    TextField("Model id", text: $baseModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    Picker("Base model", selection: $baseModel) {
                        if baseModel.isEmpty { Text("Choose a model").tag("") }
                        ForEach(models) { model in Text(model.choiceName).tag(model.id) }
                    }
                }
            } footer: {
                Text("The model and system prompt apply to every reply in a chat started from this preset.")
            }
            Section("System prompt") {
                TextField("System prompt for every reply", text: $systemPrompt, axis: .vertical).lineLimit(4...10)
            }
            Section {
                DisclosureGroup("Advanced model settings") {
                Text("Creativity (temperature)").font(.subheadline)
                TextField("Temperature (0–2)", text: $temperature).keyboardType(.decimalPad)
                Text("Word choice range (top P)").font(.subheadline)
                TextField("Top P (0–1)", text: $topP).keyboardType(.decimalPad)
                Text("Maximum response length (tokens)").font(.subheadline)
                TextField("Max tokens (whole number)", text: $maxTokens).keyboardType(.numberPad)
                }
            } header: {
                Text("Response options")
            } footer: {
                Text("Leave a parameter empty to use the model default.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle(preset == nil ? "New preset" : "Edit preset")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges || busy)
        .disabled(busy)
        .dismissKeyboardToolbar()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }.disabled(busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(busy || !workspaceNameValid(name) || baseModel.isEmpty)
            }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
    }

    private func save() async {
        guard let c = app.client else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard workspaceNameValid(trimmed) else { errorText = "Enter a name of 1 to 200 characters."; return }
        guard !baseModel.isEmpty else { errorText = "Choose a base model."; return }
        var params = extraParams
        let temperatureText = temperature.trimmingCharacters(in: .whitespaces)
        if !temperatureText.isEmpty {
            guard let value = Double(temperatureText), (0...2).contains(value) else { errorText = "Temperature must be between 0 and 2."; return }
            params["temperature"] = .number(value)
        }
        let topPText = topP.trimmingCharacters(in: .whitespaces)
        if !topPText.isEmpty {
            guard let value = Double(topPText), (0...1).contains(value) else { errorText = "Top P must be between 0 and 1."; return }
            params["top_p"] = .number(value)
        }
        let maxTokensText = maxTokens.trimmingCharacters(in: .whitespaces)
        if !maxTokensText.isEmpty {
            guard let value = Int64(maxTokensText), value >= 1 else { errorText = "Max tokens must be a whole number of at least 1."; return }
            params["max_tokens"] = .integer(value)
        }
        busy = true
        defer { busy = false }
        do {
            if let preset {
                onSaved(try await c.updatePreset(preset.id, PresetPatch(
                    name: trimmed == preset.name ? nil : trimmed,
                    description: description == preset.description ? nil : description.trimmingCharacters(in: .whitespacesAndNewlines),
                    baseModel: baseModel == preset.baseModel ? nil : baseModel,
                    systemPrompt: systemPrompt == (preset.systemPrompt ?? "") ? nil : systemPrompt,
                    params: params
                )))
            } else {
                onSaved(try await c.createPreset(
                    name: trimmed,
                    description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                    baseModel: baseModel,
                    systemPrompt: systemPrompt.isEmpty ? nil : systemPrompt,
                    params: params.isEmpty ? nil : params
                ))
            }
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: c) }
    }
}

private func presetNumberText(_ value: MCPValue) -> String {
    switch value {
    case .integer(let i): return String(i)
    case .number(let d): return String(d)
    case .string(let s): return s
    default: return ""
    }
}

// MARK: - Slash prompt suggestions

/// The `/word` being typed at the end of the draft, if any.
func slashQuery(_ draft: String) -> String? {
    guard let r = draft.range(of: #"(^|\s)/([A-Za-z0-9_-]*)$"#, options: .regularExpression) else { return nil }
    let token = draft[r].trimmingCharacters(in: .whitespaces)
    return String(token.dropFirst()).lowercased()
}

/// Replaces the trailing `/word` with the prompt's content.
func applySlash(_ draft: String, _ prompt: Prompt) -> String {
    guard let r = draft.range(of: #"/[A-Za-z0-9_-]*$"#, options: .regularExpression) else { return draft }
    return draft.replacingCharacters(in: r, with: prompt.content)
}

func matchingPrompts(_ prompts: [Prompt], _ q: String) -> [Prompt] {
    let byCommand = prompts.filter { $0.command.lowercased().hasPrefix(q) }
    let byTitle = prompts.filter { !$0.command.lowercased().hasPrefix(q) && $0.title.lowercased().contains(q) }
    return Array((byCommand + byTitle).prefix(6))
}

struct SlashSuggestions: View {
    let prompts: [Prompt]
    let onPick: (Prompt) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(prompts) { p in
                Button { onPick(p) } label: {
                    HStack {
                        Text("/\(p.command)").font(.callout.monospaced().bold())
                        Text(p.title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if p.id != prompts.last?.id { Divider() }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
    }
}
