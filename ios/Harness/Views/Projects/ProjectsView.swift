import HarnessKit
import SwiftUI

struct ProjectsView: View {
    @Environment(AppModel.self) private var app
    @State private var rows: [Project] = []
    @State private var capabilities: ProjectCapabilities?
    @State private var nextBefore: String?
    @State private var archived = false
    @State private var loading = false
    @State private var loaded = false
    @State private var error: String?
    @State private var creating = false
    @State private var request = 0

    var body: some View {
        List {
            Section {
                Picker("Show projects", selection: $archived) {
                    Text("Active").tag(false)
                    Text("Archived").tag(true)
                }
            } footer: { Text("Keep related chats, files and feature notes together. Tools run on your server or connected workspace.") }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Retry") { Task { await load() } }.disabled(loading)
                }
            }
            ForEach(rows) { project in
                NavigationLink { ProjectDetailView(id: project.id, onDeleted: { rows.removeAll { $0.id == project.id }; Task { await load() } }) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(project.name).font(.headline)
                        if project.access?.role == "member" {
                            Text("Shared project").font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text(project.kind == "sandbox" ? "Private server project" : "Connected workspace").font(.subheadline)
                            Text(projectFreshness(project.mapFreshness)).font(.caption).foregroundStyle(.secondary)
                            if project.execution.state != "ready" { Text(project.execution.reason ?? project.execution.state.capitalized).font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            if loading { HarnessProgressView(title: "Loading projects…") }
            if loaded && !loading && rows.isEmpty && error == nil {
                ContentUnavailableView(archived ? "No archived projects" : "No projects yet", systemImage: "folder",
                    description: Text(archived ? "Archived projects remain readable here." : "Create a private project or connect an existing workspace."))
            }
            if nextBefore != nil { Button("Load more projects") { Task { await load(more: true) } }.disabled(loading) }
        }
        .navigationTitle("Projects")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("New project", systemImage: "plus") { creating = true }.disabled(capabilities == nil) }
        }
        .sheet(isPresented: $creating, onDismiss: { Task { await load() } }) {
            NavigationStack { ProjectCreateView(capabilities: capabilities) }
        }
        .task(id: "\(app.accountKey)|\(archived)") { rows = []; nextBefore = nil; loaded = false; await load() }
        .refreshable { await load() }
    }

    private func load(more: Bool = false) async {
        guard let client = app.client, !more || (!loading && nextBefore != nil) else { return }
        request += 1
        let current = request
        loading = true
        defer { if current == request { loading = false } }
        do {
            let page = try await client.projects(before: more ? nextBefore : nil, archived: archived)
            guard !Task.isCancelled, current == request, app.client?.credentials == client.credentials else { return }
            if more {
                let ids = Set(rows.map(\.id)); rows += page.data.filter { !ids.contains($0.id) }
            } else { rows = page.data }
            capabilities = page.capabilities; nextBefore = page.nextBefore; error = nil; loaded = true
        } catch {
            guard !Task.isCancelled, current == request, app.client?.credentials == client.credentials else { return }
            self.error = error.localizedDescription; loaded = true
        }
    }
}

private struct ProjectCreateView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let capabilities: ProjectCapabilities?
    @State private var name = ""
    @State private var kind = "sandbox"
    @State private var sessionId = ""
    @State private var sessions: [AgentSession] = []
    @State private var loadingSessions = false
    @State private var sessionsError: String?
    @State private var error: String?
    @State private var busy = false
    @State private var discard = false
    private var dirty: Bool { !name.isEmpty || kind != "sandbox" || !sessionId.isEmpty }

    var body: some View {
        Form {
            Section {
                Text("Project name").font(.subheadline)
                TextField("Project name", text: $name).accessibilityLabel("Project name")
                Picker("Starting point", selection: $kind) {
                    Text("New private project").tag("sandbox")
                    Text("Existing connected workspace").tag("agent")
                }
            } footer: { Text("Keep this project’s chats, files and feature map together.") }
            if kind == "sandbox" {
                Section {
                    Text("Files use a separate project folder in your account’s private server workspace.")
                    if capabilities?.sandbox.available == false {
                        Label("Execution is not available yet", systemImage: "pause.circle")
                        Text(capabilities?.sandbox.reason ?? "Your server does not currently provide a sandbox for this account.").foregroundStyle(.secondary)
                        Text("You can still plan and chat in this project.").font(.footnote)
                    } else { Text("The server starts its runtime when a tool needs it.").foregroundStyle(.secondary) }
                }
            } else {
                Section("Connected workspace") {
                    if loadingSessions { HarnessProgressView(title: "Loading workspaces…") }
                    if let sessionsError {
                        Text(sessionsError).foregroundStyle(.red)
                        Button("Retry workspaces") { Task { await loadSessions() } }
                    }
                    Picker("Workspace", selection: $sessionId) {
                        Text("Choose a workspace").tag("")
                        ForEach(sessions) { session in Text("\(session.host) · \(session.cwd)\(session.online ? "" : " · Offline")").tag(session.id) }
                    }
                    if sessions.isEmpty && !loadingSessions && sessionsError == nil {
                        Text("Connect your existing workspace with the Burrow agent first. Only your own connected workspaces are listed.").foregroundStyle(.secondary)
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .navigationTitle("New project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) { Button("Create") { Task { await create() } }.disabled(busy || !valid) }
        }
        .interactiveDismissDisabled(dirty || busy)
        .confirmationDialog("Discard project draft?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
        .task(id: kind) { if kind == "agent" { await loadSessions() } }
        .dismissKeyboardToolbar()
    }

    private var valid: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.unicodeScalars.count <= 120 && (kind == "sandbox" || !sessionId.isEmpty) }

    private func loadSessions() async {
        guard let client = app.client else { return }
        loadingSessions = true
        defer { loadingSessions = false }
        do {
            let rows = try await client.agentSessions()
            guard !Task.isCancelled, app.client?.credentials == client.credentials else { return }
            sessions = rows; sessionsError = nil
        } catch { if !Task.isCancelled { sessionsError = error.localizedDescription } }
    }

    private func create() async {
        guard valid, !busy, let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.createProject(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, agentSessionId: kind == "agent" ? sessionId : nil)
            guard app.client?.credentials == client.credentials else { return }
            dismiss()
        } catch { if app.client?.credentials == client.credentials { self.error = error.localizedDescription } }
    }
}

struct ProjectDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: ProjectModel
    @State private var settings = false
    @State private var addNode = false
    @State private var archivedChats = false
    @State private var chatBusy = false
    /// Called after the project is permanently deleted, before this screen closes.
    let onDeleted: (() -> Void)?
    init(id: String, onDeleted: (() -> Void)? = nil) { _model = State(initialValue: ProjectModel(id: id)); self.onDeleted = onDeleted }

    var body: some View {
        List {
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red); Button("Retry") { Task { await model.load(archivedChats: archivedChats) } }.disabled(model.loading) }
            }
            if model.revoked {
                ContentUnavailableView("Project unavailable", systemImage: "lock", description: Text("This project is no longer available to this account."))
            } else if let project = model.project {
                if project.access?.role != "member" { ProjectRuntimeSection(project: project) }
                Section {
                    if project.access?.role != "member" { NavigationLink("Project goals") { PlanView(projectId: project.id) } }
                    NavigationLink("Sharing") { ProjectSharingView(project: project) }
                }
                chatsSection(project)
                contextSection(project)
                if project.access?.role != "member" { mapSection(project) }
                Section {
                    if project.access?.role != "member" { Button("Project settings", systemImage: "slider.horizontal.3") { settings = true } }
                }
            } else if model.loading { HarnessProgressView(title: "Loading project…") }
        }
        .navigationTitle(model.project?.name ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.load(archivedChats: archivedChats) } }.disabled(model.loading) }
        .sheet(isPresented: $settings, onDismiss: { if model.deleted != nil { closeDeleted() } }) { if let project = model.project { NavigationStack { ProjectSettingsView(model: model, project: project) } } }
        .sheet(isPresented: $addNode) { NavigationStack { ProjectNodeEditor(model: model, node: nil) } }
        .onChange(of: model.revoked) { _, revoked in if revoked { settings = false; addNode = false } }
        // Deleting happens inside Project settings: close it first, then leave the deleted project.
        .onChange(of: model.deleted != nil) { _, gone in
            guard gone else { return }
            addNode = false
            if settings { settings = false } else { closeDeleted() }
        }
        .task(id: app.accountKey) { model.connect(app.client); await model.load() }
        .refreshable { await model.load(archivedChats: archivedChats) }
    }

    private func closeDeleted() {
        onDeleted?()
        dismiss()
    }

    private func chatsSection(_ project: Project) -> some View {
        Section {
            Button("New project chat", systemImage: "square.and.pencil") { Task { await newChat() } }.disabled(project.archived || chatBusy || project.access?.canCreateChat == false)
            Toggle("Show archived chats", isOn: $archivedChats)
                .onChange(of: archivedChats) { _, _ in Task { await loadChats() } }
            ForEach(model.chats) { chat in
                Button { app.pendingConversation = chat.id } label: {
                    VStack(alignment: .leading) {
                        Text(chat.displayTitle)
                        ChatRunBadge(conversationId: chat.id)
                        Text(app.label(for: chat.model)).font(.caption).foregroundStyle(.secondary)
                    }
                }.foregroundStyle(.primary)
            }
            if model.chats.isEmpty && !model.loading { Text("No \(archivedChats ? "archived " : "")chats in this project yet.").foregroundStyle(.secondary) }
            if model.nextBefore != nil { Button("Load older project chats") { Task { await loadChats(more: true) } }.disabled(chatBusy) }
            if chatBusy { HarnessProgressView(title: "Updating chats…") }
        } header: { Text("Shared chats") } footer: { Text("Continue these chats from web, iOS or CLI.") }
    }

    private func contextSection(_ project: Project) -> some View {
        let owner = project.access?.role != "member"
        return Section {
            if owner {
                NavigationLink { ProjectInstructionsView(model: model) } label: {
                    LabeledContent { Text((project.instructions ?? "").isEmpty ? "None" : "Set") } label: { Label("Instructions", systemImage: "text.quote") }
                }
                NavigationLink { ProjectDocumentsView(model: model) } label: {
                    LabeledContent { Text(ProjectDocumentsView.summary(project.documentSet)) } label: { Label("Documents", systemImage: "doc.text") }
                }
            }
            NavigationLink { ScopedArtifactsView(scope: .project(project.id)) } label: { Label("Artifacts", systemImage: "square.stack") }
            if owner {
                NavigationLink { ContextKnowledgeView(owner: .project(project.id)) } label: { Label("Knowledge", systemImage: "book") }
                NavigationLink { ProjectCodeGraphView(project: project, map: model.map) } label: { Label("Codebase diagram", systemImage: "point.3.filled.connected.trianglepath.dotted") }
                NavigationLink { ProjectIntegrationsView(projectId: project.id) } label: { Label("Skills & connectors", systemImage: "puzzlepiece.extension") }
                NavigationLink { CredentialsView(project: project.id, archived: project.archived) } label: { Label("Secrets & logins", systemImage: "key") }
            }
        } header: { Text("Project context") } footer: {
            if owner { Text("Instructions and knowledge apply to every chat in this project.") }
        }
    }

    private func mapSection(_ project: Project) -> some View {
        Section {
            Text(projectFreshness(project.mapFreshness)).font(.subheadline.weight(.semibold))
            Text("Known features and file connections. Some connections may be missing.").font(.footnote).foregroundStyle(.secondary)
            if let map = model.map {
                ForEach(["core", "feature", "file"], id: \.self) { kind in
                    DisclosureGroup(kind == "core" ? "Core" : kind == "feature" ? "Features" : "Files") {
                        ForEach(map.nodes.filter { $0.kind == kind }) { node in
                            NavigationLink { ProjectNodeView(model: model, nodeId: node.id) } label: { ProjectNodeRow(node: node) }
                        }
                    }
                }
                Button("Add feature or file", systemImage: "plus") { addNode = true }.disabled(!model.editable)
            }
        } header: { Text("Feature and file map") }
    }

    private func newChat() async {
        guard !chatBusy else { return }
        chatBusy = true
        defer { chatBusy = false }
        do { app.pendingConversation = try await model.createChat(model: app.defaultModel).id }
        catch { if !Task.isCancelled { model.error = error.localizedDescription } }
    }
    private func loadChats(more: Bool = false) async {
        guard !chatBusy else { return }
        chatBusy = true
        defer { chatBusy = false }
        do { try await model.loadChats(more: more, archived: archivedChats) }
        catch { if !Task.isCancelled { model.error = error.localizedDescription } }
    }
}

private struct ProjectRuntimeSection: View {
    let project: Project
    var body: some View {
        Section {
            Label(project.kind == "sandbox" ? "Runs on your private server workspace" : "Runs on the connected workspace", systemImage: "server.rack")
            LabeledContent("Availability", value: project.execution.state == "ready" ? "Available when needed" : project.execution.state.capitalized)
            if let reason = project.execution.reason { Text(reason).foregroundStyle(.secondary) }
            if project.archived { Text("Archived projects remain readable. Restore this project before starting new work or editing its map.").font(.footnote) }
            DisclosureGroup("Workspace details") {
                Text(project.workspaceRoot).font(.callout.monospaced()).textSelection(.enabled)
                Text("Project folders separate files. Shell commands still have the account’s existing workspace permissions.").font(.footnote).foregroundStyle(.secondary)
            }
        } header: { Text("Execution") }
    }
}

struct ProjectNodeRow: View {
    let node: ProjectNode
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(node.label)
            if let path = node.path { Text(path).font(.caption.monospaced()) }
            Text(projectFreshness(node.freshness)).font(.caption).foregroundStyle(.secondary)
        }
    }
}
