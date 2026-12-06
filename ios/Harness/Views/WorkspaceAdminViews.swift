import HarnessKit
import SwiftUI

// MARK: - Shared helpers

/// Folders depth-first, so sub-folders sit under their parent. Cycles are impossible
/// through the API, but a corrupt response must not loop forever.
func workspaceOrderedFolders(_ folders: [Folder]) -> [(Folder, Int)] {
    let ids = Set(folders.map(\.id))
    var out: [(Folder, Int)] = []
    var seen: Set<String> = []
    func walk(_ parent: String?, _ depth: Int) {
        for f in folders where f.parentId == parent && !seen.contains(f.id) {
            seen.insert(f.id)
            out.append((f, depth))
            walk(f.id, depth + 1)
        }
    }
    walk(nil, 0)
    // Orphans whose parent is not visible are shown at the top level.
    for f in folders where !seen.contains(f.id) && (f.parentId == nil || !ids.contains(f.parentId!)) {
        seen.insert(f.id)
        out.append((f, 0))
        walk(f.id, 1)
    }
    return out
}

/// The folder itself and everything below it.
func workspaceDescendants(_ folders: [Folder], of id: String) -> Set<String> {
    var out: Set<String> = [id]
    var queue = [id]
    while let current = queue.popLast() {
        for f in folders where f.parentId == current && !out.contains(f.id) {
            out.insert(f.id)
            queue.append(f.id)
        }
    }
    return out
}

func workspaceAbsoluteURL(_ path: String, serverURL: String) -> URL? {
    guard let base = HarnessServerAddress.url(serverURL),
          let result = URL(string: path, relativeTo: base)?.absoluteURL,
          ["https", "http"].contains(result.scheme?.lowercased() ?? "") else { return nil }
    return result
}

func workspaceIsMissing(_ error: Error) -> Bool {
    if case HarnessError.http(403, _) = error { return true }
    if case HarnessError.http(404, _) = error { return true }
    return false
}

func workspaceUUID(_ text: String) -> Bool {
    UUID(uuidString: text.trimmingCharacters(in: .whitespaces)) != nil
}

func workspaceNameValid(_ name: String) -> Bool {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !n.isEmpty && n.count <= 200
}

func auditDetailText(_ detail: MCPValue?) -> String? {
    guard let detail, detail != .null else { return nil }
    switch detail {
    case .object(let map):
        let parts = map.sorted { $0.key < $1.key }.map { key, value in
            "\(key): \(auditValueText(value))"
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    case .array(let items):
        return items.map(auditValueText).joined(separator: ", ")
    default:
        return auditValueText(detail)
    }
}

private func auditValueText(_ value: MCPValue) -> String {
    switch value {
    case .null: return "none"
    case .bool(let b): return b ? "true" : "false"
    case .integer(let i): return String(i)
    case .number(let d): return String(d)
    case .string(let s): return s
    case .array(let items): return "[" + items.map(auditValueText).joined(separator: ", ") + "]"
    case .object(let map): return "{" + map.sorted { $0.key < $1.key }.map { "\($0.key): \(auditValueText($0.value))" }.joined(separator: ", ") + "}"
    }
}

// MARK: - Workspace hub

/// One place for the workspace surfaces that used to be web-only.
struct WorkspaceHubView: View {
    @Environment(\.dismiss) private var dismiss
    var onStartChat: ((Preset) -> Void)? = nil

    var body: some View {
        List {
            Section("Create and organize") {
                NavigationLink { ProjectsView() } label: { Label("Projects", systemImage: "folder.badge.gearshape") }
                NavigationLink { ArtifactListView() } label: { Label("Boards, sheets & dashboards", systemImage: "square.stack.3d.up") }
            }
            Section("Library") {
                NavigationLink { KnowledgeListView() } label: { Label("Documents", systemImage: "doc.text.magnifyingglass") }
                NavigationLink { LibraryView(onStartChat: onStartChat) } label: { Label("Prompts & presets", systemImage: "books.vertical") }
                NavigationLink { LearningView() } label: { Label("Memory & skills", systemImage: "brain") }
            }
            Section("Activity") {
                NavigationLink { InboxView() } label: { Label("Notifications", systemImage: "bell") }
                NavigationLink { JobsView() } label: { Label("Automations", systemImage: "clock.arrow.circlepath") }
            }
            Section("Chat organization") {
                NavigationLink { FolderManagementView() } label: { Label("Folders", systemImage: "folder") }
                NavigationLink { TagBrowserView() } label: { Label("Tags", systemImage: "tag") }
                NavigationLink { ShareListView() } label: { Label("Share links", systemImage: "link") }
            }
            Section {
                DisclosureGroup("Advanced tools") {
                NavigationLink { MCPHomeView() } label: { Label("Connectors & requests", systemImage: "point.3.connected.trianglepath.dotted") }
                NavigationLink { GroupListView() } label: { Label("Groups", systemImage: "person.3") }
                NavigationLink { GrantsBrowserView() } label: { Label("Access grants", systemImage: "person.badge.key") }
                }
            } footer: {
                Text("Tools run on your server or connected workspace. This device shows and controls the same work as web and CLI.")
            }
        }
        .navigationTitle("Personal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
}

// MARK: - Folders

struct FolderManagementView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var folders: [Folder] = []
    @State private var loaded = false
    @State private var creating = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                if folders.isEmpty {
                    if loaded {
                        Text("No folders yet. Create one to group chats without deleting anything.")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                ForEach(workspaceOrderedFolders(folders), id: \.0.id) { folder, depth in
                    NavigationLink {
                        FolderDetailView(folder: folder, folders: folders) { Task { await load() } }
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: folder.expanded ? "folder.fill" : "folder")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(folder.name)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if folder.expanded { Text("expanded").font(.caption).foregroundStyle(.secondary) }
                        }
                        .padding(.leading, CGFloat(depth) * 16)
                    }
                }
            } footer: {
                Text("Deleting a folder deletes its sub-folders. Chats inside move to \"No folder\"; no chat is deleted.")
            }
            Section {
                Button { creating = true } label: { Label("New folder", systemImage: "folder.badge.plus") }
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Folders")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $creating) {
            NavigationStack { FolderCreateView(folders: folders) { Task { await load() } } }
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            let list = try await client.folders()
            guard !Task.isCancelled, app.user?.id == account else { return }
            folders = list
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { folders = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }
}

struct FolderCreateView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let folders: [Folder]
    let onCreated: () -> Void
    @State private var name = ""
    @State private var parentId: String?
    @State private var confirmDiscard = false
    @State private var busy = false
    @State private var errorText: String?

    private var hasChanges: Bool { !name.isEmpty || parentId != nil }

    var body: some View {
        Form {
            Section {
                TextField("Folder name", text: $name)
                    .textInputAutocapitalization(.sentences)
                Picker("Parent", selection: $parentId) {
                    Text("No parent").tag(String?.none)
                    ForEach(workspaceOrderedFolders(folders), id: \.0.id) { folder, depth in
                        Text(String(repeating: "  ", count: depth) + folder.name).tag(String?.some(folder.id))
                    }
                }
            } footer: {
                Text("Names are 1 to 200 characters. A sub-folder can be moved later.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("New folder")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if hasChanges { confirmDiscard = true } else { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }
                    .disabled(busy || !workspaceNameValid(name))
            }
        }
        .confirmationDialog("Discard this folder?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
    }

    private func create() async {
        guard let client = app.client else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard workspaceNameValid(trimmed) else { errorText = "Enter a name of 1 to 200 characters."; return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.createFolder(name: trimmed, parentId: parentId)
            onCreated()
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

struct FolderDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let folders: [Folder]
    let onChanged: () -> Void
    @State private var folder: Folder
    @State private var name: String
    @State private var parentId: String?
    @State private var expanded: Bool
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var errorText: String?

    init(folder: Folder, folders: [Folder], onChanged: @escaping () -> Void) {
        self.folders = folders
        self.onChanged = onChanged
        _folder = State(initialValue: folder)
        _name = State(initialValue: folder.name)
        _parentId = State(initialValue: folder.parentId)
        _expanded = State(initialValue: folder.expanded)
    }

    private var hasChanges: Bool {
        name != folder.name || parentId != folder.parentId || expanded != folder.expanded
    }

    /// A folder cannot move into itself or one of its descendants.
    private var parentOptions: [Folder] {
        let blocked = workspaceDescendants(folders, of: folder.id)
        return workspaceOrderedFolders(folders).filter { !blocked.contains($0.0.id) }.map { $0.0 }
    }

    var body: some View {
        Form {
            Section {
                TextField("Folder name", text: $name)
                Picker("Parent", selection: $parentId) {
                    Text("No parent").tag(String?.none)
                    ForEach(parentOptions) { f in Text(f.name).tag(String?.some(f.id)) }
                }
                Toggle("Expanded", isOn: $expanded)
            } footer: {
                Text("Expanded is the disclosure state stored for this account. Moving a folder keeps its chats.")
            }
            Section {
                Button("Save changes") { Task { await save() } }
                    .disabled(busy || !hasChanges || !workspaceNameValid(name))
            }
            Section {
                Button("Delete folder", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Deletes this folder and its sub-folders. Their chats move to \"No folder\"; no chat is deleted.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle(folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") {
                    if hasChanges { confirmDiscard = true } else { dismiss() }
                }
            }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .confirmationDialog("Delete “\(folder.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("Its sub-folders are deleted too. Chats in them move to \"No folder\" and are not deleted.")
        }
    }

    private func save() async {
        guard let client = app.client else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard workspaceNameValid(trimmed) else { errorText = "Enter a name of 1 to 200 characters."; return }
        var patch = FolderPatch()
        if trimmed != folder.name { patch.name = trimmed }
        if parentId != folder.parentId {
            patch.parent = parentId.map(FolderParent.folder) ?? .none
        }
        if expanded != folder.expanded { patch.expanded = expanded }
        busy = true
        defer { busy = false }
        do {
            folder = try await client.updateFolder(folder.id, patch)
            name = folder.name
            parentId = folder.parentId
            expanded = folder.expanded
            errorText = nil
            onChanged()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func delete() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.deleteFolder(folder.id)
            onChanged()
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

// MARK: - Tags

struct TagBrowserView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var tags: [TagCount] = []
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                if tags.isEmpty {
                    if loaded {
                        Text("No tags yet. Add tags to a chat from its menu.")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                ForEach(tags) { tag in
                    NavigationLink { TagConversationsView(tag: tag.tag) } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Text("#\(tag.tag)").font(.body.monospaced())
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text("\(tag.count) chat\(tag.count == 1 ? "" : "s")")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Tags are lower-cased and limited to 30 per chat. Selecting one lists its chats; edit tags on a chat to change them.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Tags")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            let list = try await client.tags()
            guard !Task.isCancelled, app.user?.id == account else { return }
            tags = list
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { tags = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }
}

struct TagConversationsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let tag: String
    @State private var conversations: [Conversation] = []
    @State private var editing: Conversation?
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                if conversations.isEmpty {
                    if loaded {
                        Text("No chats carry #\(tag) right now.")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                ForEach(conversations) { c in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(c.displayTitle).lineLimit(2)
                        Text((c.tags ?? []).map { "#\($0)" }.joined(separator: " "))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Edit tags") { editing = c }
                            .font(.callout)
                    }
                }
            } footer: {
                Text("Editing tags replaces this chat's tag set. The chat itself is unchanged.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("#\(tag)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { c in
            NavigationStack { TagsEditorView(conversation: c) { _ in } }
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            let page = try await client.conversations(search: nil, folderId: nil, tag: tag)
            guard !Task.isCancelled, app.user?.id == account else { return }
            conversations = page.data
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { conversations = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }
}

// MARK: - Share links

struct ShareListView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var shares: [Share] = []
    @State private var loaded = false
    @State private var busy: String?
    @State private var revoking: Share?
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                if shares.isEmpty {
                    if loaded {
                        Text("No share links yet. Create one from a chat's Share link action.")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                ForEach(shares) { share in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(share.title ?? "Untitled chat").font(.headline).lineLimit(2)
                        Text("Snapshot \(shortDate(share.updatedAt))")
                            .font(.caption).foregroundStyle(.secondary)
                        if let url = workspaceAbsoluteURL(share.url, serverURL: app.serverURL) {
                            Text(url.absoluteString)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(nil)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack(spacing: 12) {
                            if let url = workspaceAbsoluteURL(share.url, serverURL: app.serverURL) {
                                Link("View", destination: url)
                            }
                            Button("Refresh snapshot") { Task { await refresh(share) } }
                                .disabled(busy != nil)
                            Button("Revoke", role: .destructive) { revoking = share }
                                .disabled(busy != nil)
                        }
                        .font(.callout)
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("A link is a read-only snapshot of the active branch. Refresh updates the snapshot and keeps the same link; revoke stops it working.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Share links")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog("Revoke this link?", isPresented: Binding(
            get: { revoking != nil },
            set: { if !$0 { revoking = nil } }
        ), titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { if let s = revoking { Task { await revoke(s) } } }
        } message: {
            Text("Anyone with the link will stop seeing the snapshot. The chat is not deleted.")
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            let list = try await client.shares()
            guard !Task.isCancelled, app.user?.id == account else { return }
            shares = list
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { shares = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }

    private func refresh(_ share: Share) async {
        guard let client = app.client else { return }
        busy = share.id
        defer { busy = nil }
        do {
            let updated = try await client.createShare(share.conversationId)
            if let i = shares.firstIndex(where: { $0.id == share.id }) { shares[i] = updated }
            errorText = nil
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func revoke(_ share: Share) async {
        guard let client = app.client else { return }
        busy = share.id
        defer { busy = nil; revoking = nil }
        do {
            try await client.deleteShare(share.conversationId)
            shares.removeAll { $0.id == share.id }
            errorText = nil
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

// MARK: - Groups

struct GroupListView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var summaries: [GroupSummary] = []
    @State private var adminGroups: [WorkspaceGroup] = []
    @State private var users: [AdminUser] = []
    @State private var loaded = false
    @State private var creating = false
    @State private var errorText: String?

    private var isAdmin: Bool { app.user?.isAdmin == true }

    var body: some View {
        List {
            Section {
                if summaries.isEmpty {
                    if loaded {
                        Text("No groups yet. An admin creates them below.")
                            .foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                ForEach(summaries) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(group.name).font(.headline).lineLimit(2)
                            Spacer(minLength: 8)
                            Text(group.member ? "Member" : "Not a member")
                                .font(.caption).foregroundStyle(group.member ? .primary : .secondary)
                        }
                        if !group.description.isEmpty {
                            Text(group.description).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } header: {
                Text("Your groups")
            } footer: {
                Text("Group membership controls which shared prompts, presets and knowledge bases you can read.")
            }
            if isAdmin {
                Section {
                    if adminGroups.isEmpty {
                        Text("No groups yet.").foregroundStyle(.secondary)
                    }
                    ForEach(adminGroups) { group in
                        NavigationLink {
                            AdminGroupDetailView(group: group, users: users) { Task { await load() } }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(group.name).lineLimit(2)
                                Text("\(group.members.count) member\(group.members.count == 1 ? "" : "s")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button { creating = true } label: { Label("New group", systemImage: "person.3.fill") }
                } header: {
                    Text("All groups")
                } footer: {
                    Text("Admins manage group names, descriptions and the full member set.")
                }
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Groups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $creating) {
            NavigationStack { AdminGroupCreateView { Task { await load() } } }
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            async let list = client.groups()
            let loadedSummaries = try await list
            guard !Task.isCancelled, app.user?.id == account else { return }
            summaries = loadedSummaries
            if isAdmin {
                async let all = client.adminGroups()
                async let people = client.adminUsers()
                let (groups, accounts) = try await (all, people)
                guard !Task.isCancelled, app.user?.id == account else { return }
                adminGroups = groups
                users = accounts
            }
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { summaries = []; adminGroups = []; users = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }
}

struct AdminGroupCreateView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onCreated: () -> Void
    @State private var name = ""
    @State private var description = ""
    @State private var confirmDiscard = false
    @State private var busy = false
    @State private var errorText: String?

    private var hasChanges: Bool { !name.isEmpty || !description.isEmpty }

    var body: some View {
        Form {
            Section {
                TextField("Group name", text: $name)
                TextField("Description", text: $description, axis: .vertical).lineLimit(2...4)
            } footer: {
                Text("Names are 1 to 200 characters. Members are added after the group exists.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("New group")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { Task { await create() } }
                    .disabled(busy || !workspaceNameValid(name))
            }
        }
        .confirmationDialog("Discard this group?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
    }

    private func create() async {
        guard let client = app.client else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard workspaceNameValid(trimmed) else { errorText = "Enter a name of 1 to 200 characters."; return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.adminCreateGroup(name: trimmed,
                                                 description: description.trimmingCharacters(in: .whitespacesAndNewlines))
            onCreated()
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

struct AdminGroupDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let users: [AdminUser]
    let onChanged: () -> Void
    @State private var group: WorkspaceGroup
    @State private var name: String
    @State private var description: String
    @State private var selected: Set<String>
    @State private var confirmDiscard = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var errorText: String?

    init(group: WorkspaceGroup, users: [AdminUser], onChanged: @escaping () -> Void) {
        self.users = users
        self.onChanged = onChanged
        _group = State(initialValue: group)
        _name = State(initialValue: group.name)
        _description = State(initialValue: group.description)
        _selected = State(initialValue: Set(group.members))
    }

    private var membersChanged: Bool { selected != Set(group.members) }
    private var detailsChanged: Bool { name != group.name || description != group.description }
    private var hasChanges: Bool { membersChanged || detailsChanged }

    var body: some View {
        Form {
            Section {
                TextField("Group name", text: $name)
                TextField("Description", text: $description, axis: .vertical).lineLimit(2...4)
                Button("Save details") { Task { await saveDetails() } }
                    .disabled(busy || !detailsChanged || !workspaceNameValid(name))
            }
            Section {
                if users.isEmpty {
                    Text("No users to add.").foregroundStyle(.secondary)
                }
                ForEach(users) { user in
                    Toggle(isOn: Binding(
                        get: { selected.contains(user.id) },
                        set: { on in if on { selected.insert(user.id) } else { selected.remove(user.id) } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(user.name).lineLimit(2)
                            Text(user.email).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Button("Save members") { Task { await saveMembers() } }
                    .disabled(busy || !membersChanged)
            } header: {
                Text("Members")
            } footer: {
                Text("Saving members replaces the whole set. A removed member loses group-managed access on the next read; their direct access is unchanged.")
            }
            Section {
                Button("Delete group", role: .destructive) { confirmDelete = true }
            } footer: {
                Text("Deletes the group and its group grants. Chats, prompts and knowledge bases are not deleted.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(hasChanges)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if hasChanges { confirmDiscard = true } else { dismiss() } }
            }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .confirmationDialog("Delete “\(group.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            Text("The group and its group grants are removed. Nothing else is deleted.")
        }
    }

    private func saveDetails() async {
        guard let client = app.client else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard workspaceNameValid(trimmed) else { errorText = "Enter a name of 1 to 200 characters."; return }
        busy = true
        defer { busy = false }
        do {
            group = try await client.adminUpdateGroup(group.id, GroupPatch(
                name: trimmed == group.name ? nil : trimmed,
                description: description == group.description ? nil : description.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
            name = group.name
            description = group.description
            errorText = nil
            onChanged()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func saveMembers() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            group = try await client.adminSetGroupMembers(group.id, userIds: selected.sorted())
            selected = Set(group.members)
            errorText = nil
            onChanged()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func delete() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.adminDeleteGroup(group.id)
            onChanged()
            dismiss()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

// MARK: - Grants

struct GrantsBrowserView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var kind = "prompt"
    @State private var prompts: [Prompt] = []
    @State private var presets: [Preset] = []
    @State private var knowledge: [KnowledgeBase] = []
    @State private var loaded = false
    @State private var errorText: String?

    private var isAdmin: Bool { app.user?.isAdmin == true }

    var body: some View {
        List {
            Section {
                Picker("Resource", selection: $kind) {
                    Text("Prompts").tag("prompt")
                    Text("Presets").tag("preset")
                    Text("Knowledge").tag("kb")
                }
                .pickerStyle(.segmented)
            }
            Section {
                if !loaded {
                    ProgressView()
                } else if kind == "prompt" {
                    let list = isAdmin ? prompts : prompts.filter(\.owned)
                    if list.isEmpty { Text(isAdmin ? "No prompts." : "No prompts you own.").foregroundStyle(.secondary) }
                    ForEach(list) { p in
                        NavigationLink {
                            GrantsView(resourceType: "prompt", resourceId: p.id,
                                       title: "/\(p.command)", readOnly: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("/\(p.command)").font(.body.monospaced().bold())
                                Text(p.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                if !p.owned, let owner = p.ownerName {
                                    Text("Shared by \(owner)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if kind == "preset" {
                    let list = isAdmin ? presets : presets.filter(\.owned)
                    if list.isEmpty { Text(isAdmin ? "No presets." : "No presets you own.").foregroundStyle(.secondary) }
                    ForEach(list) { p in
                        NavigationLink {
                            GrantsView(resourceType: "preset", resourceId: p.id,
                                       title: p.name, readOnly: false)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).lineLimit(2)
                                Text(app.label(for: p.baseModel)).font(.caption).foregroundStyle(.secondary)
                                if !p.owned, let owner = p.ownerName {
                                    Text("Shared by \(owner)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else {
                    let list = isAdmin ? knowledge : knowledge.filter { !$0.sharedWithMe }
                    if list.isEmpty { Text(isAdmin ? "No knowledge bases." : "No knowledge bases you own.").foregroundStyle(.secondary) }
                    ForEach(list) { kb in
                        NavigationLink {
                            GrantsView(resourceType: "kb", resourceId: kb.id,
                                       title: kb.name, readOnly: true)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kb.name).lineLimit(2)
                                Text("\(kb.fileCount) file\(kb.fileCount == 1 ? "" : "s")")
                                    .font(.caption).foregroundStyle(.secondary)
                                if kb.sharedWithMe, let owner = kb.ownerName {
                                    Text("Shared by \(owner)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } footer: {
                Text("Owners manage grants on their own prompts, presets and knowledge bases. Knowledge grants are read-only.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Access grants")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .task(id: kind) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        loaded = false
        do {
            switch kind {
            case "prompt": prompts = try await client.prompts()
            case "preset": presets = try await client.presets()
            default: knowledge = try await client.knowledgeBases()
            }
            guard !Task.isCancelled, app.user?.id == account else { return }
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { prompts = []; presets = []; knowledge = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }
}

struct GrantsView: View {
    @Environment(AppModel.self) private var app
    let resourceType: String
    let resourceId: String
    let title: String
    let readOnly: Bool
    @State private var grants: [Grant] = []
    @State private var groups: [GroupSummary] = []
    @State private var users: [AdminUser] = []
    @State private var principalType = "group"
    @State private var groupId = ""
    @State private var userId = ""
    @State private var userIdText = ""
    @State private var permission = "read"
    @State private var loaded = false
    @State private var busy = false
    @State private var removing: Grant?
    @State private var errorText: String?

    private var isAdmin: Bool { app.user?.isAdmin == true }

    private var canAdd: Bool {
        guard !busy else { return false }
        if principalType == "group" { return !groupId.isEmpty }
        if isAdmin { return !userId.isEmpty }
        return workspaceUUID(userIdText)
    }

    var body: some View {
        List {
            Section {
                if grants.isEmpty {
                    if loaded { Text("Not shared with anyone yet.").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                ForEach(grants) { grant in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(grant.principalName ?? grant.principalId)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            Text("\(grant.principalType == "group" ? "Group" : "User") · \(grant.permission)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Remove", role: .destructive) { removing = grant }
                            .font(.callout)
                    }
                }
            } footer: {
                Text(readOnly
                     ? "Knowledge grants are read-only. Group members see the base and its files; only the owner changes it."
                     : "Read lets a principal use the resource; write is accepted for prompts and presets only.")
            }
            Section {
                Picker("Principal", selection: $principalType) {
                    Text("Group").tag("group")
                    Text("User").tag("user")
                }
                .pickerStyle(.segmented)
                if principalType == "group" {
                    if groups.isEmpty {
                        Text("No groups yet. An admin creates groups in Personal → Groups.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Picker("Group", selection: $groupId) {
                            Text("Choose a group").tag("")
                            ForEach(groups) { g in Text(g.name).tag(g.id) }
                        }
                    }
                } else if isAdmin {
                    Picker("User", selection: $userId) {
                        Text("Choose a user").tag("")
                        ForEach(users) { u in Text(u.name.isEmpty ? u.email : "\(u.name) — \(u.email)").tag(u.id) }
                    }
                } else {
                    TextField("User ID", text: $userIdText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.callout.monospaced())
                    if !userIdText.isEmpty && !workspaceUUID(userIdText) {
                        Text("Enter the user's UUID.").font(.caption).foregroundStyle(.red)
                    }
                }
                if !readOnly {
                    Picker("Permission", selection: $permission) {
                        Text("Read").tag("read")
                        Text("Write").tag("write")
                    }
                    .pickerStyle(.segmented)
                }
                Button("Add grant") { Task { await add() } }
                    .disabled(!canAdd)
            } header: {
                Text("Add a grant")
            } footer: {
                Text("Only the owner or an admin can add grants. A direct user can remove their own grant to leave.")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog("Remove this grant?", isPresented: Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let g = removing { Task { await remove(g) } } }
        } message: {
            Text("Access through this grant is revoked on the next read. The resource is not deleted.")
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            async let list = client.grants(resourceType: resourceType, resourceId: resourceId)
            async let allGroups = client.groups()
            let (loadedGrants, loadedGroups) = try await (list, allGroups)
            guard !Task.isCancelled, app.user?.id == account else { return }
            grants = loadedGrants
            groups = loadedGroups
            if isAdmin {
                let people = try await client.adminUsers()
                guard !Task.isCancelled, app.user?.id == account else { return }
                users = people
            }
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { grants = []; groups = []; users = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }

    private func add() async {
        guard let client = app.client else { return }
        let principalId = principalType == "group" ? groupId : (isAdmin ? userId : userIdText.trimmingCharacters(in: .whitespaces))
        guard !principalId.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.createGrant(GrantRequest(
                resourceType: resourceType, resourceId: resourceId,
                principalType: principalType, principalId: principalId,
                permission: readOnly ? "read" : permission
            ))
            await load()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func remove(_ grant: Grant) async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false; removing = nil }
        do {
            try await client.deleteGrant(grant.id)
            grants.removeAll { $0.id == grant.id }
            errorText = nil
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

// MARK: - Admin audit

struct AuditListView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [AuditEntry] = []
    @State private var limit = 100
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
                Stepper("Show \(limit) entries", value: $limit, in: 1...500, step: 25)
            } footer: {
                Text("Newest first. The server returns at most 500 entries; there is no page cursor.")
            }
            Section {
                if entries.isEmpty {
                    if loaded { Text("No audit entries yet.").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(entry.action).font(.body.monospaced().bold())
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Text(shortDate(entry.createdAt)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("By \(entry.actorEmail ?? entry.actorId ?? "unknown")")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        if let target = entry.targetEmail ?? entry.targetUserId {
                            Text("Target \(target)")
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                        if let detail = auditDetailText(entry.detail) {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Audit")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshable { await load() }
        .task(id: limit) { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        let account = app.user?.id
        do {
            let list = try await client.adminAudit(limit: limit)
            guard !Task.isCancelled, app.user?.id == account else { return }
            entries = list
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.user?.id == account else { return }
            if workspaceIsMissing(error) { entries = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }
}
