import AuthenticationServices
import HarnessKit
import Observation
import SwiftUI

/// Screen-owned work. Cancellation also prevents late results from changing state.
@MainActor @Observable final class MCPActivity {
    var busy = false
    var error: String?
    var accountError: HarnessError?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T, apply: @escaping @MainActor (T) -> Void) {
        cancel(); busy = true; error = nil
        let turn = generation
        task = Task {
            do { let result = try await work(); try Task.checkCancellation(); if turn == generation { apply(result) } }
            catch is CancellationError { }
            catch {
                if turn == generation && !Task.isCancelled {
                    self.error = error.localizedDescription
                    if let failure = error as? HarnessError, failure == .signedOut || failure == .passwordChangeRequired { accountError = failure }
                }
            }
            if turn == generation { busy = false; task = nil }
        }
    }
    func cancel() { generation += 1; task?.cancel(); task = nil; busy = false }
}
private struct MCPLifecycle: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let client: HarnessClient
    let activity: MCPActivity
    func body(content: Content) -> some View {
        content.onDisappear { activity.cancel() }
            .onChange(of: activity.accountError) { _, error in
                if let error, app.client?.credentials == client.credentials { activity.cancel(); app.report(error, from: client); dismiss() }
            }
            .onChange(of: app.client?.credentials) { _, credentials in
                if credentials != client.credentials { activity.cancel(); dismiss() }
            }
    }
}
extension View {
    func mcpLifecycle(_ client: HarnessClient, _ activity: MCPActivity) -> some View { modifier(MCPLifecycle(client: client, activity: activity)) }
}
struct MCPActivityRow: View {
    let activity: MCPActivity
    var body: some View {
        if activity.busy { ProgressView("Loading…") }
        if let error = activity.error { Text(error).foregroundStyle(.red).textSelection(.enabled).accessibilityLabel("Error: \(error)") }
    }
}
struct MCPOriginView: View {
    let origin: MCPOrigin
    var body: some View { VStack(alignment: .leading, spacing: 4) { Text(origin.name).font(.headline); Text("External connector content").foregroundStyle(.secondary) } }
}

/// How a connector is doing, in words a person can act on.
enum ConnectorHealth {
    case ready(Int), off, signIn, signingIn, needsKey, error, checking
    init(_ c: MCPConnector, signinAvailable: Bool) {
        if !c.enabled { self = .off; return }
        let err = c.lastError ?? ""
        if c.account?.connected == true { self = err.isEmpty ? .ready(c.tools.count) : .signIn; return }
        if c.account?.pending == true && !err.isEmpty { self = .signingIn; return }
        if err.isEmpty { self = c.checkedAt == nil ? .checking : .ready(c.tools.count); return }
        if err.contains("no secret named") { self = .needsKey; return }
        if c.transport == "http" && c.scope == "mine" && c.headers.isEmpty && signinAvailable { self = .signIn; return }
        self = .error
    }
    var label: String {
        switch self {
        case .ready(let n): n == 1 ? "Connected · 1 tool" : "Connected · \(n) tools"
        case .off: "Turned off"
        case .signIn: "Sign in needed"
        case .signingIn: "Finish signing in"
        case .needsKey: "Needs an API key"
        case .error: "Can't connect"
        case .checking: "Checking…"
        }
    }
    var color: Color {
        switch self {
        case .ready: .green
        case .off, .checking: .secondary
        case .signIn, .signingIn, .needsKey: .orange
        case .error: .red
        }
    }
    var needsAttention: Bool {
        switch self { case .signIn, .signingIn, .needsKey, .error: true; default: false }
    }
}

/// Everything needed to save an API key for a connector.
struct ConnectorKeyTarget: Identifiable {
    let id: String
    let name: String
    let header: String
    let host: String
    let connector: MCPConnector?
    let entry: MCPCatalogEntry?
    /// Connector name when it isn't the catalog id (another account: github_work).
    var server: String? = nil
}

/// github + "Work" → github_work (lowercase letters, digits and _, at most 32).
func accountConnectorName(_ id: String, _ label: String) -> String {
    let slug = label.lowercased().map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : "_" }
        .reduce(into: "") { s, c in if !(c == "_" && s.hasSuffix("_")) { s.append(c) } }
        .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    guard !slug.isEmpty else { return "" }
    var name = String("\(id)_\(slug)".prefix(32))
    while name.hasSuffix("_") { name.removeLast() }
    return name
}

/// Connect a connector to an account inside a sign-in sheet that closes by itself.
@MainActor enum ConnectorSignIn {
    /// Returns nil when connected, or a message to show.
    static func run(_ client: HarnessClient, _ connector: MCPConnector, webAuth: WebAuthenticationSession) async -> String? {
        do {
            let url = try await client.startMCPSignIn(connector.id, inApp: true)
            let back = try await webAuth.authenticate(using: url, callbackURLScheme: "harness")
            let items = URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if let error = items.first(where: { $0.name == "error" })?.value { return error }
            return nil
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// Integrations: what is connected, and one button to add more.
struct MCPHomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.webAuthenticationSession) private var webAuth
    @Environment(\.scenePhase) private var scenePhase
    @State private var connectors: [MCPConnector] = []
    @State private var catalog: [MCPCatalogEntry] = []
    @State private var signinAvailable = false
    @State private var approvals = 0
    @State private var inputs = 0
    @State private var loaded = false
    @State private var busy: String?
    @State private var errorText: String?
    @State private var keyFor: ConnectorKeyTarget?
    @State private var browsing = false

    var body: some View {
        List {
            if let errorText {
                Section {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    Button("Try again") { Task { await load() } }
                }
            }
            if let client = app.client, approvals + inputs > 0 {
                Section("Waiting on you") {
                    if approvals > 0 {
                        NavigationLink { MCPApprovalsView(client: client) } label: { badgeRow("hand.raised", "Approvals", approvals) }
                    }
                    if inputs > 0 {
                        NavigationLink { MCPElicitationListView(client: client) } label: { badgeRow("text.bubble", "Questions from connectors", inputs) }
                    }
                }
            }
            if let client = app.client {
                Section {
                    NavigationLink { MCPTaskListView(client: client) } label: { Label("Background tasks", systemImage: "list.bullet.clipboard") }
                    NavigationLink { MCPFilesView(client: client) } label: { Label("Shared files", systemImage: "doc.on.doc") }
                    NavigationLink { MCPConnectorListView(client: client, admin: app.user?.isAdmin == true, skills: true) } label: { Label("Skills from connectors", systemImage: "wand.and.stars") }
                } header: {
                    Text("Activity")
                } footer: {
                    Text("Burrow asks you before a connector does anything sensitive.")
                }
            }
            if !loaded && connectors.isEmpty && errorText == nil {
                Section { HarnessProgressView(title: "Loading integrations…") }
            } else if loaded && connectors.isEmpty && errorText == nil {
                Section {
                    ContentUnavailableView {
                        Label("Connect your apps", systemImage: "point.3.connected.trianglepath.dotted")
                    } description: {
                        Text("Let Burrow use tools from services like Linear, Notion or Sentry. Pick one, sign in, and you're done.")
                    } actions: {
                        Button("Browse integrations") { browsing = true }.buttonStyle(.borderedProminent).foregroundStyle(HarnessPalette.onAccent)
                    }
                }
            } else {
                Section {
                    Button { browsing = true } label: { Label("Add integration", systemImage: "plus.circle.fill") }
                }
                Section {
                    ForEach(connectors) { c in connectorRow(c) }
                } header: {
                    Text("Connected")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Integrations")
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { Task { await load() } } }
        .sheet(item: $keyFor, onDismiss: { Task { await load() } }) { target in NavigationStack { ConnectorKeyView(target: target) } }
        .sheet(isPresented: $browsing, onDismiss: { Task { await load() } }) {
            NavigationStack { ConnectorDirectoryView(catalog: catalog, connectors: connectors, signinAvailable: signinAvailable) }
        }
    }

    private func badgeRow(_ icon: String, _ title: String, _ n: Int) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text("\(n)").font(.callout.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 2)
                .background(Color.orange.opacity(0.2), in: Capsule())
        }
    }

    @ViewBuilder private func connectorRow(_ c: MCPConnector) -> some View {
        let h = ConnectorHealth(c, signinAvailable: signinAvailable)
        HStack(spacing: 12) {
            if let client = app.client {
                NavigationLink {
                    MCPConnectorDetailView(client: client, connector: c, admin: app.user?.isAdmin == true)
                } label: {
                    HStack(spacing: 12) {
                        ConnectorBadge(name: display(c.name))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(display(c.name))
                            HStack(spacing: 4) {
                                Circle().fill(h.color).frame(width: 7, height: 7).accessibilityHidden(true)
                                Text(h.label + (c.scope == "global" ? " · shared" : "")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            switch h {
            case .signIn, .signingIn:
                if c.scope == "mine" && signinAvailable { fixButton("Sign in", busy == c.id) { await signIn(c) } }
            case .needsKey:
                if c.scope == "mine" { fixButton("Add key", false) { keyFor = keyTarget(for: c) } }
            default: EmptyView()
            }
        }
    }

    private func fixButton(_ title: String, _ spinning: Bool, _ run: @escaping () async -> Void) -> some View {
        Group {
            if spinning { ProgressView() } else {
                Button(title) { Task { await run() } }.buttonStyle(.borderedProminent).foregroundStyle(HarnessPalette.onAccent).controlSize(.small)
            }
        }
    }

    private func display(_ name: String) -> String {
        catalog.first { $0.id == name }?.name ?? name.replacingOccurrences(of: "_", with: " ").capitalized
    }

    private func keyTarget(for c: MCPConnector) -> ConnectorKeyTarget {
        let entry = catalog.first { $0.id == c.name }
        return ConnectorKeyTarget(id: c.id, name: "\(c.name.uppercased())_API_KEY", header: entry?.keyHeader ?? "Authorization",
                                  host: URL(string: c.url ?? "")?.host() ?? "", connector: c, entry: entry)
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            async let list = client.mcpConnectorList()
            async let cat = client.mcpCatalog()
            let l = try await list
            connectors = l.servers.sorted { ($0.scope, $0.name) < ($1.scope, $1.name) }
            signinAvailable = l.signinAvailable
            catalog = (try? await cat) ?? catalog
            errorText = nil
        } catch { errorText = error.localizedDescription }
        approvals = (try? await client.approvals().count) ?? approvals
        inputs = (try? await client.mcpElicitations().count) ?? inputs
        loaded = true
    }

    private func signIn(_ c: MCPConnector) async {
        guard let client = app.client else { return }
        busy = c.id
        defer { busy = nil }
        errorText = await ConnectorSignIn.run(client, c, webAuth: webAuth)
        await load()
    }
}

/// A round letter badge standing in for a service's logo.
struct ConnectorBadge: View {
    let name: String
    var size: CGFloat = 34
    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
            .foregroundStyle(HarnessPalette.onAccent)
            .frame(width: size, height: size)
            .background(HarnessPalette.accent, in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Like the Claude desktop app: pick a service, sign in, done.
struct ConnectorDirectoryView: View {
    let catalog: [MCPCatalogEntry]
    let connectors: [MCPConnector]
    let signinAvailable: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var added: [String: MCPConnector] = [:]
    @State private var done: Set<String> = []
    @State private var busy: String?
    @State private var errorText: String?
    @State private var keyFor: ConnectorKeyTarget?
    @State private var custom = false
    @State private var search = ""
    @State private var anotherFor: MCPCatalogEntry?
    @State private var accountLabel = ""

    private var shown: [MCPCatalogEntry] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? catalog : catalog.filter { $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q) || ($0.category ?? "").lowercased().contains(q) }
    }

    /// Shown entries by category, in the server's order.
    private var groups: [(String, [MCPCatalogEntry])] {
        var order: [String] = []
        var by: [String: [MCPCatalogEntry]] = [:]
        for e in shown {
            let g = e.category ?? "Other"
            if by[g] == nil { order.append(g) }
            by[g, default: []].append(e)
        }
        return order.map { ($0, by[$0] ?? []) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let errorText {
                    Label(errorText, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                }
                if !signinAvailable {
                    Label("Account sign-in isn't turned on for this server yet.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(groups, id: \.0) { group in
                    Text(group.0).font(.headline).foregroundStyle(.secondary).padding(.top, 4)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                        ForEach(group.1) { e in card(e) }
                    }
                }
                if shown.isEmpty && !search.isEmpty {
                    Text("No integration matches “\(search)”.").foregroundStyle(.secondary)
                }
                Button { custom = true } label: { Label("Add a custom integration", systemImage: "wrench.and.screwdriver") }
                    .padding(.top, 4)
            }
            .padding()
        }
        .searchable(text: $search, prompt: "Search integrations")
        .navigationTitle("Add integration")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $keyFor) { target in NavigationStack { ConnectorKeyView(target: target) { done.insert(target.server == nil ? (target.entry?.id ?? target.id) : target.id) } } }
        .alert("Add another \(anotherFor?.name ?? "") account", isPresented: Binding(get: { anotherFor != nil }, set: { if !$0 { anotherFor = nil } })) {
            TextField("work", text: $accountLabel).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) { anotherFor = nil }
            Button("Continue") { if let e = anotherFor { let label = accountLabel; anotherFor = nil; Task { await addAccount(e, label: label) } } }
        } message: {
            Text("A short name for this account, such as work or personal.")
        }
        .sheet(isPresented: $custom) {
            if let client = app.client { NavigationStack { MCPConnectorCreateView(client: client, admin: app.user?.isAdmin == true) } }
        }
    }

    private func state(_ e: MCPCatalogEntry) -> (connected: Bool, existing: MCPConnector?) {
        let existing = added[e.id] ?? connectors.first { $0.name == e.id }
        if done.contains(e.id) { return (true, existing) }
        guard let c = existing else { return (false, nil) }
        if case .ready = ConnectorHealth(c, signinAvailable: signinAvailable) { return (true, c) }
        return (false, c)
    }

    private func card(_ e: MCPCatalogEntry) -> some View {
        let s = state(e)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                ConnectorBadge(name: e.name, size: 36)
                Spacer()
                if s.connected { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("Connected") }
            }
            Text(e.name).font(.headline)
            Text(e.description).font(.caption).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            if busy == e.id {
                ProgressView().frame(maxWidth: .infinity)
            } else if s.connected {
                Text("Connected").font(.callout.weight(.medium)).foregroundStyle(.tint).frame(maxWidth: .infinity)
                if e.auth != "none" {
                    Button("Add another account") { accountLabel = ""; anotherFor = e }.font(.caption).frame(maxWidth: .infinity)
                }
            } else if e.signIn && !signinAvailable {
                Text("Sign-in unavailable").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 34)
            } else {
                Button { Task { await connect(e, existing: s.existing) } } label: {
                    Text(e.signIn ? "Connect" : e.keyHeader != nil ? "Add key" : "Add").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).foregroundStyle(HarnessPalette.onAccent)
            }
        }
        .padding(12)
        .frame(minHeight: 190, alignment: .top)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    /// Connect a second account of a service under its own name, with its own key or sign-in.
    private func addAccount(_ e: MCPCatalogEntry, label: String) async {
        guard let client = app.client else { return }
        let name = accountConnectorName(e.id, label)
        guard !name.isEmpty, name != e.id else { errorText = "Use letters or digits for the account name."; return }
        errorText = nil
        if let header = e.keyHeader {
            keyFor = ConnectorKeyTarget(id: name, name: "\(name.uppercased())_API_KEY", header: header,
                                        host: URL(string: e.url)?.host() ?? "", connector: nil, entry: e, server: name)
            return
        }
        busy = e.id
        defer { busy = nil }
        do {
            let c = try await client.createMCPConnector(name: name, transport: "http", endpoint: e.url, scope: "mine")
            if e.signIn, let message = await ConnectorSignIn.run(client, c, webAuth: webAuth) { errorText = "\(e.name) (\(name)): \(message)"; return }
            _ = try await client.refreshMCPConnector(c.id)
        } catch { errorText = "\(e.name) (\(name)): \(error.localizedDescription)" }
    }

    private func connect(_ e: MCPCatalogEntry, existing: MCPConnector?) async {
        guard let client = app.client else { return }
        errorText = nil
        if let header = e.keyHeader {
            keyFor = ConnectorKeyTarget(id: existing?.id ?? e.id, name: "\(e.id.uppercased())_API_KEY", header: header,
                                        host: URL(string: e.url)?.host() ?? "", connector: existing, entry: e)
            return
        }
        busy = e.id
        defer { busy = nil }
        do {
            let c: MCPConnector
            if let existing { c = existing } else {
                c = try await client.createMCPConnector(name: e.id, transport: "http", endpoint: e.url, scope: "mine")
                added[e.id] = c
            }
            if e.signIn {
                if let message = await ConnectorSignIn.run(client, c, webAuth: webAuth) { errorText = "\(e.name): \(message)"; return }
            }
            let refreshed = try await client.refreshMCPConnector(c.id)
            added[e.id] = refreshed
            if case .ready = ConnectorHealth(refreshed, signinAvailable: signinAvailable) { done.insert(e.id) }
            else if let err = refreshed.lastError { errorText = "\(e.name): \(err)" }
        } catch { errorText = "\(e.name): \(error.localizedDescription)" }
    }
}

/// Save an API key as a sealed secret and point the connector at it.
struct ConnectorKeyView: View {
    let target: ConnectorKeyTarget
    var onSaved: () -> Void = {}
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        Form {
            Section {
                SecureField("Paste the API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: {
                Text(target.entry?.name ?? target.connector?.name ?? "Connector")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if let help = target.entry?.keyHelp, !help.isEmpty { Text(help) }
                    Text("Stored sealed on your server as \(target.name) and only ever sent to \(target.host). It is never shown again.")
                }
            }
            if let errorText { Text(errorText).foregroundStyle(.red) }
        }
        .navigationTitle("Add API key")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(busy || key.trimmingCharacters(in: .whitespaces).isEmpty || target.host.isEmpty)
            }
        }
    }

    private func save() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.putSecret(name: target.name, value: key.trimmingCharacters(in: .whitespacesAndNewlines), hosts: [target.host])
            if let c = target.connector {
                _ = try await client.refreshMCPConnector(c.id)
            } else if let e = target.entry {
                _ = try await client.createMCPConnector(name: target.server ?? e.id, transport: "http", endpoint: e.url, scope: "mine",
                                                       headerName: target.header, secretReference: "\(e.keyPrefix ?? ""){{secret:\(target.name)}}")
            }
            onSaved()
            dismiss()
        } catch { errorText = error.localizedDescription }
    }
}

struct MCPApprovalsView: View {
    let client: HarnessClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var activity = MCPActivity()
    @State private var rows: [Approval] = []
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            if rows.isEmpty && !activity.busy { Text("No pending approvals.").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                Section {
                    Text(row.summary).font(.headline)
                    Text(row.detail).font(.body.monospaced()).textSelection(.enabled)
                    Button("Approve once") { answer(row, approve: true) }.disabled(activity.busy)
                    Button("Deny", role: .destructive) { answer(row, approve: false) }.disabled(activity.busy)
                }
            }
        }.navigationTitle("Approvals").task { load() }
            .task(id: scenePhase) {
                while !Task.isCancelled && scenePhase == .active {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if !activity.busy { load() }
                }
            }.mcpLifecycle(client, activity)
    }
    private func load() { activity.run({ try await client.approvals() }) { rows = $0 } }
    private func answer(_ approval: Approval, approve: Bool) {
        activity.run({ try await client.answer(approval, approve: approve); return try await client.approvals() }) { rows = $0 }
    }
}

struct MCPTaskListView: View {
    let client: HarnessClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var activity = MCPActivity()
    @State private var rows: [MCPTask] = []
    @State private var cursor: MCPTaskCursor?
    @State private var loaded = false
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            if loaded && rows.isEmpty { Text("No connector tasks.").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                NavigationLink { MCPTaskDetailView(client: client, id: row.id) } label: {
                    VStack(alignment: .leading, spacing: 4) { Text(row.toolName); Text("\(row.serverName) · \(row.status)").foregroundStyle(.secondary) }
                }
            }
            if cursor != nil { Button("Load more") { load(more: true) }.disabled(activity.busy) }
        }.navigationTitle("Background tasks").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Refresh") { load() }.disabled(activity.busy) }
            .task { load() }
            .task(id: scenePhase) {
                while !Task.isCancelled && scenePhase == .active {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if !activity.busy && rows.contains(where: \.isActive) { refreshActive() }
                }
            }.mcpLifecycle(client, activity)
    }
    private func load(more: Bool = false) {
        let next = more ? cursor : nil
        activity.run({ try await client.mcpTasks(cursor: next) }) { page in rows = more ? rows + page.data : page.data; cursor = page.nextCursor; loaded = true }
    }
    private func refreshActive() {
        let snapshot = rows
        activity.run({
            var updated: [MCPTask] = []
            for row in snapshot { updated.append(row.isActive ? try await client.mcpTask(row.id) : row) }
            return updated
        }) { rows = $0 }
    }
}
struct MCPTaskDetailView: View {
    let client: HarnessClient
    let id: String
    @Environment(\.scenePhase) private var scenePhase
    @State private var activity = MCPActivity()
    @State private var row: MCPTask?
    @State private var result: MCPTaskResult?
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            if let row {
                Section { MCPOriginView(origin: row.origin); LabeledContent("Status", value: row.status); Text(row.statusMessage ?? "") }
                Section("Context") { Text("Run: \(row.runId ?? "—")"); Text("Conversation: \(row.conversationId ?? "—")"); Text("Expires: \(row.expiresAt ?? "—")") }.textSelection(.enabled)
                if let result {
                    Section(result.resultTruncated ? "Result preview — truncated" : "Result") {
                        Text(result.result?.display ?? result.resultPreview?.display ?? "No result yet.").font(.body.monospaced()).textSelection(.enabled)
                        if let error = result.error { Text(error.display).foregroundStyle(.red) }
                    }
                }
                if row.isActive && row.status != "cancel_requested" { Button("Request cancellation", role: .destructive) { cancel() }.disabled(activity.busy) }
                if row.status == "cancel_requested" { Text("Cancellation requested; waiting for connector confirmation.").foregroundStyle(.secondary) }
            }
        }.navigationTitle(row?.toolName ?? "Connector task").navigationBarTitleDisplayMode(.inline)
            .task { load() }.task(id: scenePhase) {
                while !Task.isCancelled && scenePhase == .active {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if !activity.busy && row?.isActive == true { load() }
                }
            }.mcpLifecycle(client, activity)
    }
    private func load() { activity.run({ (try await client.mcpTask(id), try await client.mcpTaskResult(id)) }) { row = $0.0; result = $0.1 } }
    private func cancel() { activity.run({ try await client.cancelMCPTask(id) }) { row = $0 } }
}

struct MCPElicitationListView: View {
    let client: HarnessClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var activity = MCPActivity()
    @State private var rows: [MCPElicitation] = []
    @State private var loaded = false
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            if loaded && rows.isEmpty { Text("No questions waiting.").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                NavigationLink { MCPFormView(client: client, id: row.id) } label: {
                    VStack(alignment: .leading, spacing: 6) { Text(row.serverName).font(.headline); Text(row.message); Text("Expires \(row.expiresAt)").foregroundStyle(.secondary) }
                }
            }
        }.navigationTitle("Questions from connectors").toolbar { Button("Refresh") { load() }.disabled(activity.busy) }
            .task { load() }.task(id: scenePhase) {
                while !Task.isCancelled && scenePhase == .active {
                    do { try await Task.sleep(for: .seconds(4)) } catch { return }
                    if !activity.busy { load() }
                }
            }.mcpLifecycle(client, activity)
    }
    private func load() { activity.run({ try await client.mcpElicitations() }) { rows = $0; loaded = true } }
}

struct MCPConnectorListView: View {
    let client: HarnessClient
    let admin: Bool
    var skills = false
    @State private var activity = MCPActivity()
    @State private var rows: [MCPConnector] = []
    @State private var creation: NewConnector?
    private struct NewConnector: Identifiable { let id = UUID() }
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            if rows.isEmpty && !activity.busy { Text("No connectors yet.").foregroundStyle(.secondary) }
            ForEach(rows) { row in
                NavigationLink {
                    if skills { MCPSkillsView(client: client, connector: row) }
                    else { MCPConnectorDetailView(client: client, connector: row, admin: admin) }
                } label: { VStack(alignment: .leading, spacing: 4) { Text(row.name); Text("\(row.scope == "mine" ? "Yours" : "Shared") · \(row.transport == "http" ? "On the web" : "In your workspace") · \(row.enabled ? "On" : "Off")").font(.caption).foregroundStyle(.secondary) } }
            }
        }.navigationTitle(skills ? "Skills from connectors" : "Connectors").navigationBarTitleDisplayMode(skills ? .inline : .automatic)
            .toolbar { if !skills { Button("Add", systemImage: "plus") { creation = NewConnector() } }; Button("Refresh") { load() }.disabled(activity.busy) }
            .sheet(item: $creation, onDismiss: { load() }) { _ in NavigationStack { MCPConnectorCreateView(client: client, admin: admin) } }
            .task { load() }.mcpLifecycle(client, activity)
    }
    private func load() { activity.run({ try await client.mcpConnectors() }) { rows = $0 } }
}
struct MCPConnectorDetailView: View {
    let client: HarnessClient
    let connector: MCPConnector
    let admin: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var activity = MCPActivity()
    @State private var updated: MCPConnector?
    @State private var delete = false
    private var row: MCPConnector { updated ?? connector }
    var body: some View {
        Form {
            MCPActivityRow(activity: activity)
            Section {
                LabeledContent("Status") { Text(ConnectorHealth(row, signinAvailable: true).label).foregroundStyle(ConnectorHealth(row, signinAvailable: true).color) }
                LabeledContent("Shared with", value: row.scope == "global" ? "Everyone" : "Just you")
                LabeledContent("Runs", value: row.transport == "http" ? "On the web" : "In your workspace")
                if row.account?.connected == true, let at = row.account?.connectedAt { LabeledContent("Signed in", value: String(at.prefix(10))) }
            }
            if let err = row.lastError, admin || row.scope == "mine" {
                Section("Last error") { Text(err).font(.caption.monospaced()).textSelection(.enabled) }
            }
            if row.scope == "mine" && row.transport == "http" {
                Section {
                    Button(row.account?.connected == true ? "Sign in again" : "Sign in with your account", systemImage: "person.crop.circle.badge.checkmark") {
                        Task {
                            activity.error = await ConnectorSignIn.run(client, row, webAuth: webAuth)
                            activity.run({ try await client.refreshMCPConnector(connector.id) }) { updated = $0 }
                        }
                    }.disabled(activity.busy)
                    if row.account != nil {
                        Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                            activity.run({ try await client.signOutMCP(connector.id); return try await client.refreshMCPConnector(connector.id) }) { updated = $0 }
                        }.disabled(activity.busy)
                    }
                } footer: { Text("Opens the service's own sign-in page; it closes by itself when you're connected.") }
            }
            if !row.tools.isEmpty {
                Section("Tools (\(row.tools.count))") {
                    ForEach(Array(row.tools.enumerated()), id: \.offset) { _, tool in
                        if case .object(let o) = tool {
                            VStack(alignment: .leading, spacing: 2) {
                                if case .string(let n) = o["name"] { Text(n).font(.callout.monospaced()) }
                                if case .string(let d) = o["description"] { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                            }
                        }
                    }
                }
            }
            Button("Refresh") { activity.run({ try await client.refreshMCPConnector(connector.id) }) { updated = $0 } }.disabled(activity.busy)
            if row.scope == "mine" { NavigationLink("Projects") { IntegrationScopeView(kind: "mcp", resourceId: row.id) } }
            if admin || row.scope == "mine" {
                Button(row.enabled ? "Disable" : "Enable") { let enabled = !row.enabled; activity.run({ try await client.setMCPConnector(connector.id, enabled: enabled) }) { updated = $0 } }.disabled(activity.busy)
                DisclosureGroup("Configuration") { Text(row.url ?? row.command ?? "No endpoint").textSelection(.enabled); Text("Header names: \(row.headers.joined(separator: ", "))") }
                Button("Delete connector", role: .destructive) { delete = true }.disabled(activity.busy)
            }
        }.navigationTitle(row.name).navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete \(row.name)?", isPresented: $delete, titleVisibility: .visible) {
                Button("Delete connector", role: .destructive) { activity.run({ try await client.deleteMCPConnector(connector.id) }) { dismiss() } }
            }.mcpLifecycle(client, activity)
    }
}
struct MCPConnectorCreateView: View {
    let client: HarnessClient
    let admin: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var activity = MCPActivity()
    @State private var name = ""
    @State private var endpoint = ""
    @State private var transport = "http"
    @State private var scope = "mine"
    @State private var headerName = ""
    @State private var reference = ""
    var body: some View {
        Form {
            MCPActivityRow(activity: activity)
            Section {
                LabeledContent("Name") { TextField("my_server", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled() }
                Picker("Transport", selection: $transport) { Text("HTTPS URL").tag("http"); Text("Program on your server").tag("stdio") }
                LabeledContent(transport == "http" ? "URL" : "Command") { TextField(transport == "http" ? "https://example.com/mcp" : "Command", text: $endpoint, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled() }
                if admin { Picker("Scope", selection: $scope) { Text("Just me").tag("mine"); Text("Everyone").tag("global") } }
            }
            Section {
                LabeledContent("Header name") { TextField("Authorization", text: $headerName).textInputAutocapitalization(.never).autocorrectionDisabled() }
                LabeledContent("Secret reference") { TextField("Bearer {{secret:NAME}}", text: $reference).textInputAutocapitalization(.never).autocorrectionDisabled() }
            } footer: { Text("Use a saved secret reference. Secret values are never returned in connector status.") }
            Button("Add connector") {
                let values = (name, transport, endpoint, scope, headerName, reference)
                activity.run({ try await client.createMCPConnector(name: values.0, transport: values.1, endpoint: values.2, scope: values.3, headerName: values.4, secretReference: values.5) }) { _ in dismiss() }
            }.disabled(activity.busy || name.isEmpty || endpoint.isEmpty)
        }.navigationTitle("Add connector").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }.mcpLifecycle(client, activity)
    }
}

struct MCPSkillsView: View {
    let client: HarnessClient
    let connector: MCPConnector
    @State private var activity = MCPActivity()
    @State private var rows: [MCPSkill] = []
    @State private var cursor: String?
    @State private var supported: Bool?
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            Text("External guidance from \(connector.name). Reading does not install a skill or grant permission to execute it.").foregroundStyle(.secondary)
            if supported == false { Text("This connector does not support remote skills.") }
            ForEach(rows) { skill in
                Section {
                    NavigationLink("Read skill") { MCPSkillReadView(client: client, server: connector.id, skill: skill) }
                    ForEach(skill.resources ?? []) { resource in NavigationLink(resource.uri) { MCPSkillReadView(client: client, server: connector.id, skill: skill, resource: resource.uri) } }
                } header: { Text(skill.name) } footer: { Text(skill.description) }
            }
            if cursor != nil { Button("Load more") { load() }.disabled(activity.busy) }
        }.navigationTitle("\(connector.name) skills").task { if supported == nil { load() } }.mcpLifecycle(client, activity)
    }
    private func load() { let next = cursor; activity.run({ try await client.mcpSkills(server: connector.id, cursor: next) }) { supported = $0.supported; rows += $0.data; cursor = $0.nextCursor } }
}
struct MCPSkillReadView: View {
    let client: HarnessClient
    let server: String
    let skill: MCPSkill
    var resource: String?
    @State private var activity = MCPActivity()
    @State private var result: MCPSkillRead?
    var body: some View {
        List {
            MCPActivityRow(activity: activity)
            if let result { MCPOriginView(origin: result.origin); Text("Verified resource · Read only").foregroundStyle(.secondary); Text(result.content).font(.body.monospaced()).textSelection(.enabled) }
        }.navigationTitle(skill.name).navigationBarTitleDisplayMode(.inline)
            .task { activity.run({ try await client.readMCPSkill(server: server, uri: skill.uri, resource: resource) }) { result = $0 } }.mcpLifecycle(client, activity)
    }
}
