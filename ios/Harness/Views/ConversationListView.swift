import HarnessKit
import SwiftUI

struct ConversationListView: View {
    @Environment(AppModel.self) private var app
    @Environment(RemoteModel.self) private var remote
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var phoneTab = "Chats"
    @State private var phonePath: [String] = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var conversations: [Conversation] = []
    @State private var search = ""
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var feature: String?
    @AppStorage("projectSidebarSort") private var projectSort = "title"
    @State private var selection: String?
    @State private var showSettings = false
    @State private var showWorkspace = false
    @State private var showProjects = false
    @State private var libraryPage: LibraryPage?
    /// Imports still running or waiting for an answer, shown in the Library menu.
    @State private var importsPending = 0
    @State private var projects: [Project] = []
    @State private var selectedProject: Project?
    @AppStorage("chatSidebarGrouped") private var grouped = true
    @AppStorage("chatSidebarSort") private var sortOrder = "updated"
    @AppStorage("chatSidebarCompact") private var compact = false
    @State private var pinnedOnly = false
    @State private var folders: [Folder] = []
    @State private var presets: [Preset] = []
    @State private var tags: [TagCount] = []
    /// nil = all chats, "none" = chats outside folders, else a folder id.
    @State private var folderFilter: String?
    @State private var tagFilter: String?
    /// nil = all chats, "none" = personal chats, else a project id.
    @State private var projectFilter: String?
    @State private var activeOnly = false
    @State private var showArchived = false
    @State private var selecting = false
    @State private var selectedChats: Set<String> = []
    @State private var confirmBulkDelete = false
    @State private var moving: Conversation?
    @State private var tagging: Conversation?
    @State private var sharing: Conversation?
    @State private var deleting: Conversation?
    @State private var nextBefore: String?
    @State private var loading = false
    @State private var creating = false
    @State private var expandedProjects: Set<String> = []
    @State private var loadVersion = 0
    @State private var errorText: String?

    var body: some View {
        Group {
            if horizontalSizeClass == .compact { phoneNavigation }
            else { tabletNavigation }
        }
        .sheet(isPresented: $showProjects, onDismiss: { Task { await loadWorkspace() } }) {
            NavigationStack { ProjectsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showProjects = false } } } }
        }
        .sheet(item: $libraryPage, onDismiss: { Task { await loadImportCount() } }) { page in
            NavigationStack {
                switch page {
                case .artifacts: ArtifactListView()
                case .knowledge: KnowledgeListView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { libraryPage = nil } } }
                case .imports: ImportsListView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { libraryPage = nil } } }
                }
            }
        }
        .sheet(item: $selectedProject) { project in
            NavigationStack { ProjectDetailView(id: project.id, onDeleted: { selectedProject = nil; Task { await loadWorkspace(); await load() } }).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selectedProject = nil } } } }
        }
        .sheet(isPresented: $showSettings) { NavigationStack { SettingsView() } }
        .sheet(isPresented: Bindable(app).showInbox) { NavigationStack { InboxView() } }
        // A notification tap, inbox entry or job run asked for a conversation.
        .onChange(of: app.pendingConversation, initial: true) { _, id in
            guard let id else { return }
            showProjects = false
            libraryPage = nil
            selectedProject = nil
            showWorkspace = false
            showSettings = false
            app.showInbox = false
            openChat(id)
            app.pendingConversation = nil
        }
        .onChange(of: app.requestNewChat) { _, requested in
            if requested { app.requestNewChat = false; Task { await newChat() } }
        }
        .onChange(of: remote.conversationsVersion) { _, _ in Task { await load() } }
        .sheet(isPresented: $showWorkspace, onDismiss: { Task { await loadWorkspace() } }) {
            NavigationStack {
                WorkspaceHubView(onStartChat: { p in Task { await newChat(preset: p) } })
            }
        }
        .sheet(item: $moving, onDismiss: { Task { await loadWorkspace() } }) { c in
            NavigationStack { FolderPickerView(conversation: c) { updated in replace(updated) } }
        }
        .sheet(item: $tagging) { c in
            NavigationStack {
                TagsEditorView(conversation: c) { tags in
                    if let i = conversations.firstIndex(where: { $0.id == c.id }) { conversations[i].tags = tags }
                }
            }
        }
        .sheet(item: $sharing) { c in NavigationStack { ShareLinkView(conversation: c) } }
        .confirmationDialog("Delete chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let deleting { Button("Delete chat", role: .destructive) { Task { await delete(deleting) } } }
        } message: { Text("This removes the chat from your workspace. This cannot be undone in the app.") }
        .task(id: "\(search)|\(folderFilter ?? "")|\(tagFilter ?? "")|\(projectFilter ?? "")|\(activeOnly)|\(showArchived)") { endSelection(); await load() }
        .confirmationDialog("Delete \(selectedChats.count) chats?", isPresented: $confirmBulkDelete, titleVisibility: .visible) {
            Button("Delete chats", role: .destructive) { Task { await bulk(.delete) } }
        } message: { Text("This removes the selected chats from your workspace. This cannot be undone in the app.") }
        .task { await loadWorkspace() }
        .task(id: app.unreadCount) { await loadImportCount() }
    }

    private var phoneNavigation: some View {
        TabView(selection: $phoneTab) {
            NavigationStack(path: $phonePath) {
                chatList
                    .navigationTitle(selecting ? "\(selectedChats.count) selected" : showArchived ? "Archived chats" : "Chats")
                    .navigationBarTitleDisplayMode(selecting ? .inline : .large)
                    .searchable(text: $search, prompt: "Search chats")
                    .refreshable { await load() }
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            if selecting { Button("Done") { endSelection() } }
                            else { filters.labelStyle(.iconOnly) }
                        }
                        if !selecting {
                            ToolbarItemGroup(placement: .primaryAction) {
                                Button { app.showInbox = true } label: {
                                    Image(systemName: app.unreadCount > 0 ? "bell.badge" : "bell")
                                        .frame(minWidth: 44, minHeight: 44)
                                }
                                .accessibilityLabel(app.unreadCount > 0 ? "Notifications, \(app.unreadCount) unread" : "Notifications")
                                Menu {
                                    Button("Projects", systemImage: "folder") { showProjects = true }
                                    Button("Artifacts", systemImage: "square.stack") { libraryPage = .artifacts }
                                    Button("Knowledge", systemImage: "book") { libraryPage = .knowledge }
                                    Button(importsPending > 0 ? "Imports (\(importsPending))" : "Imports",
                                           systemImage: "square.and.arrow.down.on.square") { libraryPage = .imports }
                                } label: {
                                    Image(systemName: "books.vertical").frame(minWidth: 44, minHeight: 44)
                                        .overlay(alignment: .topTrailing) {
                                            if importsPending > 0 {
                                                Circle().fill(Color.orange).frame(width: 9, height: 9).offset(x: -6, y: 8)
                                            }
                                        }
                                }
                                    .accessibilityLabel(importsPending > 0 ? "Library, \(importsPending) imports need you" : "Library")
                                Button("New chat", systemImage: "square.and.pencil") { Task { await newChat() } }
                                    .disabled(creating).accessibilityIdentifier("new-personal-chat")
                                    .contextMenu {
                                        ForEach(projects.filter { !$0.archived && $0.access?.canCreateChat != false }) { project in
                                            Button("New chat in \(project.name)") { Task { await newChat(project: project) } }
                                        }
                                        ForEach(presets) { preset in
                                            Button(preset.name) { Task { await newChat(preset: preset) } }
                                        }
                                    }
                            }
                        }
                    }
                    .toolbar { if selecting { bulkBar } }
                    .navigationDestination(for: String.self) { id in
                        ChatView(conversationId: id, onTitle: { _ in Task { await load() } })
                            .id(id)
                    }
            }
            .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right") }.tag("Chats")
            NavigationStack { JobsView() }
                .tabItem { Label("Automations", systemImage: "clock.arrow.circlepath") }.tag("Automations")
            NavigationStack { LearningView() }
                .tabItem { Label("Memory", systemImage: "brain") }.tag("Memory")
            NavigationStack { MCPHomeView() }
                .tabItem { Label("Integrations", systemImage: "point.3.connected.trianglepath.dotted") }.tag("Integrations")
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag("Settings")
        }
    }

    @ToolbarContentBuilder private var bulkBar: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Button("Pin", systemImage: "pin") { Task { await bulk(.pin) } }.disabled(selectedChats.isEmpty)
            Spacer()
            Button(showArchived ? "Restore" : "Archive", systemImage: "archivebox") { Task { await bulk(.archive) } }.disabled(selectedChats.isEmpty)
            Spacer()
            Button("Delete", systemImage: "trash", role: .destructive) { confirmBulkDelete = true }.disabled(selectedChats.isEmpty)
        }
    }

    private var tabletNavigation: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            HStack(spacing: 0) {
                navigationRail
                Divider()
                chatList
            }
            .navigationTitle(selecting ? "\(selectedChats.count) selected" : folderTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { if selecting { bulkBar } }
            .searchable(text: $search)
            .refreshable { await load() }
            .toolbar {
                if selecting { ToolbarItem(placement: .topBarLeading) { Button("Done") { endSelection() } } }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Menu("New chat", systemImage: "square.and.pencil") {
                            Button("Personal chat") { Task { await newChat() } }
                            ForEach(projects.filter { !$0.archived && $0.access?.canCreateChat != false }) { project in Button(project.name) { Task { await newChat(project: project) } } }
                        }
                        Button("New project", systemImage: "folder.badge.plus") { showProjects = true }
                        if !presets.isEmpty {
                            Section("From a preset") {
                                ForEach(presets) { p in
                                    Button(p.name) { Task { await newChat(preset: p) } }
                                }
                            }
                        }
                    } label: {
                        Label("Create", systemImage: "plus")
                            .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
                    }.disabled(creating)
                }
            }
        } detail: {
            if let feature {
                // Split view already supplies navigation for its detail column.
                featureDestination(feature).id(feature)
            } else if let id = selection {
                // Its own stack so subagent conversations can be pushed on top.
                NavigationStack {
                    ChatView(conversationId: id, onTitle: { _ in Task { await load() } })
                }
                .id(id)
            } else {
                ContentUnavailableView("Pick a chat", systemImage: "text.bubble")
            }
        }
    }

    private var chatList: some View {
        List(selection: horizontalSizeClass == .compact ? nil : Binding<String?>(get: { selection }, set: { candidate in
            // Disclosure rows inherit their project's String ID from ForEach.
            // Only a conversation may become the selected chat.
            guard candidate == nil || conversations.contains(where: { $0.id == candidate }) || remote.sessions.contains(where: { $0.conversationId == candidate }) else { return }
            guard horizontalSizeClass != .compact else { return }
            selection=candidate
            // Compact navigation clears List selection when a feature opens.
            // Only choosing a chat should replace that feature destination.
            if candidate != nil { feature=nil }
        })) {
            if horizontalSizeClass != .compact {
                Section { HStack { filters; Spacer() }.buttonStyle(.borderless) }
            }
            if let errorText {
                Section {
                    Text(errorText).foregroundStyle(.red)
                    Button("Retry") { Task { await load(); await loadWorkspace() } }.disabled(loading)
                }
            }
            if !remote.sessions.isEmpty {
                Section("Remote sessions") {
                    ForEach(remote.sessions) { s in
                        NavigationLink(value: s.conversationId) { RemoteSessionRow(session: s) }
                    }
                }
            }
            if grouped {
                if visibleChats.contains(where: { $0.pinned }) {
                Section("Pinned") {
                    chatRows(visibleChats.filter { $0.pinned })
                }
                }
                if !pinnedOnly {
                    Section {
                        ForEach(projects.sorted { projectSort == "title" ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.updatedAt > $1.updatedAt }) { project in
                            HStack {
                            // Tap shows or hides the project's chats; touch and hold opens the project itself.
                            HStack {
                                Label(project.name, systemImage: "folder").foregroundStyle(.tint)
                                Spacer()
                                Image(systemName: expandedProjects.contains(project.id) ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .onTapGesture { if !expandedProjects.insert(project.id).inserted { expandedProjects.remove(project.id) } }
                            .onLongPressGesture(minimumDuration: 0.4) { selectedProject = project }
                            .sensoryFeedback(.impact, trigger: selectedProject?.id == project.id)
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint(expandedProjects.contains(project.id) ? "Hides this project's chats" : "Shows this project's chats")
                            .accessibilityAction(named: "Open project") { selectedProject = project }
                            if !project.archived && project.access?.canCreateChat != false {
                                Button { Task { await newChat(project: project) } } label: { Image(systemName: "plus").frame(minWidth: 44, minHeight: 44) }
                                    .buttonStyle(.borderless).accessibilityLabel("New chat in \(project.name)").disabled(creating)
                            }
                            }
                            .listRowBackground(Color.clear)
                            if expandedProjects.contains(project.id) {
                                chatRows(visibleChats.filter { !$0.pinned && $0.projectId == project.id })
                            }
                        }
                    } header: {
                        HStack { Text("Projects"); Spacer(); Menu { Picker("Sort projects", selection: $projectSort) { Text("Name").tag("title"); Text("Last updated").tag("updated") } } label: { Image(systemName: "slider.horizontal.3").frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("Projects display") }
                    }
                    Section {
                        chatRows(visibleChats.filter { chat in !chat.pinned && !projects.contains(where: { $0.id == chat.projectId }) })
                    } header: { HStack { Text("Recents"); Spacer(); displayOptions } }
                }
            } else { chatRows(visibleChats) }
            if loading { HarnessProgressView(title: "Loading chats…").listRowBackground(Color.clear) }
            else if conversations.isEmpty && remote.sessions.isEmpty && errorText == nil {
                ContentUnavailableView(showArchived ? "No archived chats" : search.isEmpty ? "No chats yet" : "No matching chats", systemImage: showArchived ? "archivebox" : "text.bubble",
                    description: Text(showArchived ? "Archived chats appear here. Restore one from its menu." : search.isEmpty ? "Start a new chat using the compose button." : "Try a different search or clear the filters."))
                .listRowBackground(Color.clear)
            }
            if nextBefore != nil { Button("Load older chats") { Task { await load(more: true) } }.disabled(loading) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(HarnessPalette.sidebar)
        .environment(\.defaultMinListRowHeight, 44)
    }

    private func openChat(_ id: String) {
        feature = nil
        if horizontalSizeClass == .compact {
            phoneTab = "Chats"
            phonePath = [id]
        } else {
            selection = id
            compactColumn = .detail
        }
    }

    private let destinations: [(String, String)] = [
        ("Projects", "folder"), ("Artifacts", "square.stack"),
        ("Knowledge", "book"), ("Imports", "square.and.arrow.down.on.square"), ("Automations", "clock"),
        ("Memory", "brain"), ("Integrations", "point.3.connected.trianglepath.dotted")
    ]
    private var navigationRail: some View {
        VStack(spacing: 8) {
            HarnessMark().padding(.top, 8)
            ScrollView {
                VStack(spacing: 4) {
                    railButton("Chats", icon: "bubble.left.and.bubble.right", selected: feature == nil) { feature=nil; compactColumn = .sidebar }
                    railButton("Notifications", icon: app.unreadCount > 0 ? "bell.badge" : "bell", selected: feature == "Inbox") { openFeature("Inbox") }
                    ForEach(destinations, id: \.0) { title, icon in
                        railButton(title, icon: icon, selected: feature == title) { openFeature(title) }
                    }
                }
            }.scrollIndicators(.hidden)
            railButton("Settings", icon: "gearshape", selected: feature == "Settings") { openFeature("Settings") }
        }.padding(.bottom, 8).frame(width: 56).background(HarnessPalette.sidebar)
    }
    private func openFeature(_ title: String) { feature = title; compactColumn = .detail }
    @ViewBuilder private func featureDestination(_ title: String) -> some View {
        Group {
            switch title {
            case "Projects": ProjectsView()
            case "Artifacts": ArtifactListView()
            case "Knowledge": KnowledgeListView()
            case "Imports": ImportsListView()
            case "Automations": JobsView()
            case "Memory": LearningView()
            case "Integrations": MCPHomeView()
            case "Inbox": InboxView()
            default: SettingsView()
            }
        }.background(HarnessPalette.canvas)
    }

    private func railButton(_ title: String, icon: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 20, weight: .medium))
                .frame(width: 44, height: 44)
                .background(selected ? Color.primary.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain).accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var displayOptions: some View {
        Menu {
            Toggle("Group by project", isOn: $grouped)
            Picker("Sort by", selection: $sortOrder) {
                Text("Last updated").tag("updated")
                Text("Date created").tag("created")
                Text("Name").tag("title")
            }
            Toggle("Only pinned chats", isOn: $pinnedOnly)
            Toggle("Compact rows", isOn: $compact)
            Button("Reset to defaults") { grouped = true; sortOrder = "updated"; pinnedOnly = false; compact = false }
            Text("Sorting applies to loaded chats")
        } label: {
            Label("Chat display", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }
    }

    private var visibleChats: [Conversation] {
        conversations.filter { chat in
            (!pinnedOnly || chat.pinned) && !remote.sessions.contains { $0.conversationId == chat.id }
        }.sorted { a, b in
            switch sortOrder {
            case "title": return a.displayTitle.localizedStandardCompare(b.displayTitle) == .orderedAscending
            case "created": return a.createdAt > b.createdAt
            default: return a.updatedAt > b.updatedAt
            }
        }
    }

    @ViewBuilder private func chatRows(_ chats: [Conversation]) -> some View {
        if selecting {
            ForEach(chats) { c in
                Button {
                    if !selectedChats.insert(c.id).inserted { selectedChats.remove(c.id) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: selectedChats.contains(c.id) ? "checkmark.circle.fill" : "circle")
                            .font(.title3).foregroundStyle(selectedChats.contains(c.id) ? Color.accentColor : .secondary)
                        Text(c.displayTitle).lineLimit(2).foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        ChatRunBadge(conversationId: c.id)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedChats.contains(c.id) ? .isSelected : [])
            }
        } else {
            chatLinks(chats)
        }
    }

    private func chatLinks(_ chats: [Conversation]) -> some View {
        ForEach(chats) { c in
            let isSelected = horizontalSizeClass != .compact && selection == c.id
            NavigationLink(value: c.id) {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.displayTitle)
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        if !compact && horizontalSizeClass != .compact {
                            Text(app.label(for: c.model)).font(.caption)
                                .foregroundStyle(isSelected ? Color.white.opacity(0.85) : Color.secondary)
                        }
                    }
                    if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    ChatRunBadge(conversationId: c.id)
                }
            }
            .swipeActions {
                Button("Delete", role: .destructive) { deleting = c }
                Button(c.archived ? "Restore" : "Archive", systemImage: "archivebox") { Task { await toggleArchive(c) } }
                    .tint(.accentColor)
            }
            .contextMenu {
                Button(c.archived ? "Restore chat" : "Archive chat", systemImage: "archivebox") { Task { await toggleArchive(c) } }
                Button(c.pinned ? "Unpin chat" : "Pin chat", systemImage: c.pinned ? "pin.slash" : "pin") {
                    Task { await togglePin(c) }
                }
                Button("Move to folder", systemImage: "folder") { moving = c }
                Button("Tags", systemImage: "tag") { tagging = c }
                Button("Share link", systemImage: "link") { sharing = c }
                Button("Select", systemImage: "checkmark.circle") { selecting = true; selectedChats = [c.id] }
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = c }
            }
            .listRowBackground(isSelected ? HarnessPalette.green : Color.clear)
        }
    }

    private var filters: some View {
        Menu {
            Section("Show") {
                Picker("Project", selection: $projectFilter) {
                    Label("All chats", systemImage: "tray.full").tag(String?.none)
                    Label("Personal chats", systemImage: "person").tag(String?.some("none"))
                    ForEach(projects.filter { !$0.archived }) { p in Label(p.name, systemImage: "folder").tag(String?.some(p.id)) }
                }.pickerStyle(.inline)
            }
            Section {
                Toggle("Only chats replying now", systemImage: "bolt.horizontal", isOn: $activeOnly)
                    .disabled(showArchived)
                Toggle("Show archived chats", systemImage: "archivebox", isOn: $showArchived)
                Button("Select chats…", systemImage: "checkmark.circle") { selecting = true; selectedChats = [] }
            }
            if !folders.isEmpty || folderFilter != nil {
                Picker(selection: $folderFilter) {
                    Text("Any folder").tag(String?.none)
                    Text("Not in a folder").tag(String?.some("none"))
                    ForEach(folders) { f in Text(f.name).tag(String?.some(f.id)) }
                } label: { Label("Folder", systemImage: "folder.badge.gearshape") }.pickerStyle(.menu)
            }
            if !tags.isEmpty || tagFilter != nil {
                Picker(selection: $tagFilter) {
                    Text("Any tag").tag(String?.none)
                    ForEach(tags) { t in Text("#\(t.tag)").tag(String?.some(t.tag)) }
                } label: { Label("Tag", systemImage: "tag") }.pickerStyle(.menu)
            }
            if filtersApplied { Button("Clear filters") { folderFilter = nil; tagFilter = nil; projectFilter = nil; activeOnly = false; showArchived = false } }
        } label: {
            Label(filtersApplied ? "Filters applied" : "Filter chats",
                  systemImage: filtersApplied ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        }
    }

    private var filtersApplied: Bool { folderFilter != nil || tagFilter != nil || projectFilter != nil || activeOnly || showArchived }

    private func endSelection() { selecting = false; selectedChats = [] }

    private enum BulkAction { case pin, archive, delete }

    private func bulk(_ action: BulkAction) async {
        guard let client = app.client else { return }
        let ids = selectedChats
        var failed = 0
        for id in ids {
            do {
                switch action {
                case .pin: replace(try await client.pinConversation(id, pinned: true))
                case .archive: _ = try await client.archiveConversation(id, archived: !showArchived); conversations.removeAll { $0.id == id }
                case .delete:
                    try await client.deleteConversation(id)
                    conversations.removeAll { $0.id == id }
                    if selection == id { selection = nil }
                }
            } catch { failed += 1; app.report(error, from: client) }
        }
        errorText = failed == 0 ? nil : "\(failed) of \(ids.count) chats could not be updated."
        endSelection()
    }

    private func load(more: Bool = false) async {
        guard let client = app.client, !more || (!loading && nextBefore != nil) else { return }
        loadVersion += 1
        let version = loadVersion
        loading = true
        defer { if version == loadVersion { loading = false } }
        let account = app.accountKey
        do {
            let page = try await client.conversations(search: search, folderId: folderFilter, tag: tagFilter, before: more ? nextBefore : nil,
                                                       projectId: projectFilter, active: activeOnly && !showArchived, archived: showArchived)
            guard !Task.isCancelled, app.accountKey == account, version == loadVersion else { return }
            if more {
                let ids = Set(conversations.map(\.id))
                conversations += page.data.filter { !ids.contains($0.id) }
            } else { conversations = page.data }
            nextBefore = page.nextBefore
            errorText = nil
        } catch {
            guard !Task.isCancelled, app.accountKey == account, version == loadVersion else { return }
            if workspaceIsMissing(error) { conversations = []; nextBefore = nil }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
    }

    private var folderTitle: String {
        if showArchived { return "Archived chats" }
        return switch folderFilter {
        case nil: "Chats"
        case "none": "No folder"
        case let id?: folders.first(where: { $0.id == id })?.name ?? "Chats"
        }
    }

    private func loadImportCount() async {
        guard let client = app.client, let rows = try? await client.imports() else { return }
        importsPending = importsNeedingYou(rows)
    }

    private func loadWorkspace() async {
        guard let client = app.client else { return }
        let account = app.accountKey
        async let projectList = client.projects(limit: 200)
        async let folderList = client.folders()
        async let presetList = client.presets()
        async let tagList = client.tags()
        do {
            let (f, p, t) = try await (folderList, presetList, tagList)
            guard !Task.isCancelled, app.accountKey == account else { return }
            folders = f
            presets = p
            tags = t
            if let tagFilter, !t.contains(where: { $0.tag == tagFilter }) { self.tagFilter = nil }
            if let folderFilter, folderFilter != "none", !f.contains(where: { $0.id == folderFilter }) {
                self.folderFilter = nil
            }
        } catch {
            guard !Task.isCancelled, app.accountKey == account else { return }
            if workspaceIsMissing(error) { folders = []; presets = []; tags = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        do {
            let page = try await projectList
            guard !Task.isCancelled, app.accountKey == account else { return }
            projects = page.data
            if let projectFilter, projectFilter != "none", !page.data.contains(where: { $0.id == projectFilter }) { self.projectFilter = nil }
        } catch {
            guard !Task.isCancelled, app.accountKey == account else { return }
            projects = []
            // Chats remain visible in Recents when project metadata is unavailable.
        }
    }

    private func replace(_ c: Conversation) {
        if let i = conversations.firstIndex(where: { $0.id == c.id }) {
            if let f = folderFilter, c.folderId != (f == "none" ? nil : f) {
                conversations.remove(at: i)
            } else {
                conversations[i] = c
            }
        }
    }

    private func newChat(preset: Preset? = nil, project: Project? = nil) async {
        guard project?.access?.canCreateChat != false, project?.archived != true else { return }
        guard let client = app.client, !creating else { return }
        creating = true
        defer { creating = false }
        let folder = folderFilter == "none" ? nil : folderFilter
        do {
            let c: Conversation
            if let project { c = try await client.createProjectConversation(project.id, model: app.defaultModel) }
            else { c = try await client.createConversation(model: preset == nil ? app.defaultModel : nil, presetId: preset?.id, folderId: folder) }
            guard app.client?.credentials == client.credentials else { return }
            // Live sync may have already inserted this chat while the POST was returning.
            loadVersion += 1
            loading = false
            conversations.removeAll { $0.id == c.id }
            conversations.insert(c, at: 0)
            openChat(c.id)
            showProjects = false
            selectedProject = nil
            showWorkspace = false
            errorText = nil
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func togglePin(_ c: Conversation) async {
        guard let client = app.client else { return }
        let account = app.accountKey
        do {
            let updated = try await client.pinConversation(c.id, pinned: !c.pinned)
            guard app.accountKey == account else { return }
            replace(updated)
        } catch {
            guard app.accountKey == account else { return }
            errorText = "Could not update this pin: \(error.localizedDescription)"
            app.report(error, from: client)
        }
    }

    private func toggleArchive(_ c: Conversation) async {
        guard let client = app.client else { return }
        let account = app.accountKey
        do {
            _ = try await client.archiveConversation(c.id, archived: !c.archived)
            guard app.accountKey == account else { return }
            if selection == c.id { selection = nil }
            await load()
        } catch {
            guard app.accountKey == account else { return }
            errorText = "Could not update this chat: \(error.localizedDescription)"
            app.report(error, from: client)
        }
    }

    private func delete(_ c: Conversation) async {
        guard let client = app.client else { return }
        do {
            try await client.deleteConversation(c.id)
            conversations.removeAll { $0.id == c.id }
            if selection == c.id { selection = nil }
            errorText = nil
        } catch { errorText = "Could not delete this chat: \(error.localizedDescription)"; app.report(error, from: client) }
    }
}


/// Library destinations reachable from the Chats toolbar on iPhone.
enum LibraryPage: String, Identifiable {
    case artifacts, knowledge, imports
    var id: String { rawValue }
}
