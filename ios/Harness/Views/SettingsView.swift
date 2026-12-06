import HarnessKit
import SwiftUI
import UserNotifications

/// Account, assistant options, devices, connection, admin tools and sign-out.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var confirmSignOut = false
    /// Imports still running or waiting for an answer.
    @State private var importsPending = 0

    var body: some View {
        Form {
            if let u = app.user {
                Section {
                    HStack(spacing: 14) {
                        Text(String(u.name.prefix(1)).uppercased())
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(HarnessPalette.onAccent)
                            .frame(width: 52, height: 52)
                            .background(HarnessPalette.accent.gradient, in: Circle())
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(u.name).font(.headline)
                            Text(u.email).font(.subheadline).foregroundStyle(.secondary)
                            if u.isAdmin { Text("Administrator").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
            Section {
                NavigationLink { GlobalInstructionsView() } label: { SettingsRow("Custom instructions", "text.quote") }
                NavigationLink { ToolApprovalSettingsView() } label: { SettingsRow("Tool approvals", "checkmark.shield") }
                NavigationLink { AdvisorSettingsView() } label: { SettingsRow("Advisor", "person.2.wave.2") }
                NavigationLink { RolesView() } label: { SettingsRow("Roles", "at") }
                NavigationLink { CloudAPIsView() } label: { SettingsRow("Cloud APIs", "cloud") }
                NavigationLink { CredentialsView() } label: { SettingsRow("Secrets & logins", "key") }
                NavigationLink { CodingAgentsView() } label: { SettingsRow("Subscriptions", "terminal") }
                NavigationLink { LongChatsView() } label: { SettingsRow("Long chats", "text.append") }
                NavigationLink { WhatsAppView() } label: { SettingsRow("WhatsApp", "message") }
                NavigationLink { ImportsListView().onDisappear { Task { await loadImportCount() } } } label: {
                    SettingsRow("Imports", "square.and.arrow.down.on.square")
                }
                .badge(importsPending)
                .accessibilityLabel(importsPending > 0 ? "Imports, \(importsPending) need you" : "Imports")
            } header: {
                Text("Assistant")
            } footer: {
                Text("Instructions apply to every chat. Roles are helpers the assistant can ask, like @advisor. Cloud APIs add models from your own OpenRouter, OpenAI or other key. Sign in to Claude or Codex so projects can use them. Imports lists the posts you shared to Burrow and the skills, integrations and connectors found in them.")
            }
            Section {
                NavigationLink { NotificationSettingsView() } label: { SettingsRow("Notifications", "bell.badge") }
                NavigationLink { DevicesSettingsView() } label: { SettingsRow("Signed-in devices", "iphone") }
                NavigationLink { ConnectionSettingsView() } label: { SettingsRow("Server connection", "network") }
            } header: {
                Text("This device")
            }
            if app.user?.isAdmin == true {
                Section {
                    NavigationLink { ServerConfigurationView() } label: { SettingsRow("Server configuration", "slider.horizontal.3") }
                    NavigationLink { AdminUsersView() } label: { SettingsRow("Users", "person.2") }
                    NavigationLink { ToolApprovalSettingsView(admin: true) } label: { SettingsRow("Tool approval policy", "checkmark.shield") }
                    NavigationLink { InviteSettingsView() } label: { SettingsRow("Invite someone", "envelope.badge") }
                    NavigationLink { AdminAutomationsView() } label: { SettingsRow("Automations for everyone", "clock.badge.exclamationmark") }
                    NavigationLink { AuditListView() } label: { SettingsRow("Audit log", "list.bullet.rectangle") }
                    NavigationLink { AdminFeedbackView() } label: { SettingsRow("Feedback", "exclamationmark.bubble") }
                    AdminCloudAPIsToggle()
                } header: {
                    Text("Admin")
                } footer: {
                    Text("Allow cloud APIs lets people on this server add their own keys for services like OpenRouter and OpenAI.")
                }
            }
            Section {
                Button { FeedbackCapture.present(app: app) } label: { SettingsRow("Send feedback", "exclamationmark.bubble") }
                    .tint(.primary)
                NavigationLink { MyFeedbackView() } label: { SettingsRow("Your feedback", "tray.full") }
            } header: {
                Text("Feedback")
            } footer: {
                Text("Tell the admins what to fix or improve. Shake your phone on any screen to send feedback with a screenshot of it.")
            }
            Section("About") {
                NavigationLink { PrivacyView() } label: { SettingsRow("Privacy", "hand.raised") }
                LabeledContent {
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                } label: {
                    SettingsRow("Version", "info.circle")
                }
            }
            if let e = app.lastError {
                Section { Text(e).foregroundStyle(.red) }
            }
            Section {
                Button("Sign out") { confirmSignOut = true }
                NavigationLink { DeleteAccountView() } label: { Text("Delete account").foregroundStyle(.red) }
            }
        }
        .navigationTitle("Settings")
        .task { await loadImportCount() }
        .toolbar { if isPresented { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } } }
        .confirmationDialog("Sign out of Burrow on this device?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await app.signOut(); dismiss() } }
        }
    }
}

/// Account preferences and administrator enforcement use the same server policy.
struct ToolApprovalSettingsView: View {
    @Environment(AppModel.self) private var app
    var admin = false
    @State private var settings: ToolApprovalSettings?
    @State private var selection = "manual"
    @State private var commands: Set<String> = []
    @State private var error: String?
    @State private var saving = false
    @State private var saved = false
    private var locked: Bool { !admin && settings?.enforcement != "user_choice" }

    var body: some View {
        Form {
            if let settings {
                Section {
                    Picker(admin ? "Policy for all users" : "Approval mode", selection: $selection) {
                        if admin { Text("Let users choose").tag("user_choice") }
                        Text(admin ? "Enforce Manual" : "Manual").tag("manual")
                        Text(admin ? "Enforce Auto" : "Auto").tag("auto")
                    }.disabled(locked || saving)
                    if locked { Text("Your administrator enforces \(settings.effectiveMode == "auto" ? "Auto" : "Manual") mode.").font(.footnote) }
                } footer: {
                    Text("Manual asks before tool actions. Auto runs permitted tools without prompting, including commands and file changes. Project access controls still apply. Questions always wait for your answer.")
                }
                Section {
                    if admin {
                        ForEach(settings.presets) { preset in
                            Toggle(isOn: Binding(get: { commands.contains(preset.command) }, set: { if $0 { commands.insert(preset.command) } else { commands.remove(preset.command) } })) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(preset.label)
                                    Text(preset.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                            }.disabled(saving)
                        }
                    } else if settings.safeCommands.isEmpty {
                        Text("No automatic commands configured by your administrator.").foregroundStyle(.secondary)
                    } else {
                        ForEach(settings.safeCommands, id: \.self) { Text($0).font(.caption.monospaced()).textSelection(.enabled) }
                    }
                } header: { Text("Automatic commands in Manual mode") }
                  footer: { Text("Only exact read-only presets are allowed. Added arguments, chained commands, scripts, and redirects still ask.") }
                if !locked {
                    Section {
                        Button { Task { await save() } } label: {
                            if saving { ProgressView("Saving…") } else { Text(saved ? "Saved" : "Save") }
                        }.disabled(saving)
                    } footer: { Text(admin ? "Applies to every user, including administrators, at the next tool call. Waiting requests still need an answer." : "Applies to all your devices at the next tool call. Waiting requests still need an answer.") }
                }
            } else if error == nil { ProgressView("Loading tool approvals…") }
            if let error {
                Section { Text(error).foregroundStyle(.red); Button("Reload") { Task { await load() } } }
            }
        }
        .navigationTitle(admin ? "Tool approval policy" : "Tool approvals")
        .task { await load() }
        .onChange(of: selection) { saved = false }
        .onChange(of: commands) { saved = false }
    }
    private func apply(_ value: ToolApprovalSettings) {
        settings = value; selection = admin ? value.enforcement : value.effectiveMode ?? "manual"; commands = Set(value.safeCommands)
    }
    private func load() async {
        guard let client = app.client else { return }; error = nil
        do { apply(try await client.toolApprovalSettings(admin: admin)) } catch { self.error = error.localizedDescription }
    }
    private func save() async {
        guard let client = app.client else { return }; saving = true; error = nil
        defer { saving = false }
        do {
            let result = try await (admin ? client.updateToolApprovalPolicy(enforcement: selection, commands: commands.sorted()) : client.updateToolApprovalMode(selection))
            apply(result); saved = true
        } catch { self.error = error.localizedDescription }
    }
}

/// Notification permission is asked for here, when the person chooses to turn it on.
struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var status: UNAuthorizationStatus?
    @State private var pushTest: String?
    @State private var asking = false

    var body: some View {
        Form {
            Section {
                switch status {
                case .authorized?, .provisional?, .ephemeral?:
                    LabeledContent("Notifications", value: app.pushToken == nil ? "Connecting…" : "On")
                case .denied?:
                    LabeledContent("Notifications", value: "Off")
                    Button("Open iOS Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                default:
                    Button(asking ? "Asking…" : "Turn on notifications") {
                        Task {
                            asking = true
                            await app.requestPush()
                            asking = false
                            await refreshStatus()
                        }
                    }
                    .disabled(asking)
                }
                if let st = app.pushStatus { Text(st).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text("Get told when an automation finishes. Results are also kept under the bell in Chats.")
            }
            if app.user?.isAdmin == true, app.pushToken != nil {
                Section {
                    Button("Send a test notification") { Task { await testPush() } }
                    if let pushTest { Text(pushTest).font(.footnote).foregroundStyle(.secondary) }
                } header: {
                    Text("Troubleshooting")
                }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refreshStatus() }
    }

    private func refreshStatus() async {
        status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    private func testPush() async {
        guard let client = app.client else { return }
        do {
            let r = try await client.testPush()
            pushTest = r.sent > 0 ? "Sent to \(r.sent) device\(r.sent == 1 ? "" : "s")." : (r.failed.first ?? "Nothing was sent.")
        } catch { pushTest = error.localizedDescription }
    }
}

struct DevicesSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var sessions: [DeviceSession] = []
    @State private var currentSession: String?
    @State private var signingOut: DeviceSession?

    var body: some View {
        Form {
            Section {
                ForEach(sessions) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.label)
                            Text(s.id == currentSession ? "This device" : lastSeen(s))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if s.id != currentSession {
                            Button("Sign out") { signingOut = s }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.red)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .swipeActions {
                        if s.id != currentSession {
                            Button("Sign out", role: .destructive) { signingOut = s }
                        }
                    }
                }
            } footer: {
                Text("Signing out a device removes its access right away.")
            }
        }
        .navigationTitle("Signed-in devices")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog("Sign out \(signingOut?.label ?? "this device")?", isPresented: Binding(
            get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }), titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { if let s = signingOut { Task { await revoke(s) } } }
        }
    }

    private func lastSeen(_ s: DeviceSession) -> String {
        guard let date = parseISO(s.lastSeenAt) else { return "Last seen \(s.lastSeenAt.prefix(10))" }
        return "Last seen " + date.formatted(.relative(presentation: .named))
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            async let me = client.me()
            async let list = client.sessions()
            currentSession = try await me.sessionId
            sessions = try await list
        } catch { app.report(error, from: client) }
    }

    private func revoke(_ s: DeviceSession) async {
        guard let client = app.client else { return }
        do {
            try await client.revokeSession(s.id)
            sessions.removeAll { $0.id == s.id }
        } catch { app.report(error, from: client) }
    }
}

struct InviteSettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var inviteCode: String?

    var body: some View {
        Form {
            Section {
                Button("Create invite code") { Task { await makeInvite() } }
                if let code = inviteCode {
                    Text(code).font(.callout.monospaced()).textSelection(.enabled)
                    ShareLink(item: code) { Label("Share", systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Text("Single use, valid for 7 days. They get their own chats.")
            }
        }
        .navigationTitle("Invite someone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func makeInvite() async {
        guard let client = app.client else { return }
        do { inviteCode = try await client.createInvite().code } catch { app.report(error, from: client) }
    }
}

/// Server address and how to reach it. Changes are staged until saved.
struct ConnectionSettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var type = ConnectionType.direct
    @State private var tokenID = ""
    @State private var tokenSecret = ""
    @State private var loaded = false
    @State private var notice: String?
    @State private var error: String?
    @State private var confirmServerChange = false
    @State private var confirmDiscard = false
    @State private var checking = false

    private var dirty: Bool {
        loaded && (address != app.serverURL || type != app.connectionType
            || tokenID != app.serviceTokenId || tokenSecret != app.serviceTokenSecret)
    }
    private var changingServer: Bool {
        guard let old = HarnessServerAddress.url(app.serverURL), let new = HarnessServerAddress.url(address) else { return false }
        return !HarnessServerAddress.sameOrigin(old, new)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Connected through", value: app.connectionRouteLabel)
            } footer: {
                Text("Burrow tries a direct connection first and falls back to your saved setting.")
            }
            Section("Server") {
                TextField("Server address", text: Binding(get: { address }, set: { value in
                    let sameOrigin = HarnessServerAddress.url(address).flatMap { old in
                        HarnessServerAddress.url(value).map { HarnessServerAddress.sameOrigin(old, $0) }
                    } ?? false
                    if !sameOrigin { tokenID = ""; tokenSecret = "" }
                    address = value
                }))
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("Connection type", selection: $type) {
                    ForEach(ConnectionType.allCases) { type in Text(type.title).tag(type) }
                }
            }
            if type == .cloudflareAccess {
                Section("Cloudflare Access service token") {
                    TextField("Client ID", text: $tokenID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client secret", text: $tokenSecret)
                }
            }
            if type == .tailscale {
                Section { Text("Use your server's .ts.net address with Tailscale on.").font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                Button("Save connection") {
                    if changingServer { confirmServerChange = true } else { save() }
                }
                .disabled(!dirty)
                Button(checking ? "Checking connection…" : "Check connection") {
                    Task {
                        checking = true
                        defer { checking = false }
                        let credentials = app.base?.credentials
                        let result = await app.testConnection()
                        guard credentials == app.base?.credentials else { return }
                        notice = result
                    }
                }
                .disabled(checking || dirty)
                if let error { Text(error).foregroundStyle(.red) }
                if let notice { Text(notice).foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Server connection")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(dirty)
        .toolbar {
            if dirty {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { confirmDiscard = true } }
            }
        }
        .confirmationDialog("Discard connection changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
        }
        .confirmationDialog("Connect to a different server?", isPresented: $confirmServerChange, titleVisibility: .visible) {
            Button("Change server and sign out", role: .destructive) { save() }
        } message: {
            Text("You'll be signed out here. Sign in to the new server to continue.")
        }
        .task {
            if !loaded {
                address = app.serverURL; type = app.connectionType
                tokenID = app.serviceTokenId; tokenSecret = app.serviceTokenSecret
                loaded = true
            }
        }
    }

    private func save() {
        do {
            try app.updateConnection(address: address, type: type, tokenID: tokenID, tokenSecret: tokenSecret)
            address = app.serverURL; tokenID = app.serviceTokenId; tokenSecret = app.serviceTokenSecret
            error = nil; notice = "Connection saved."
        } catch { self.error = error.localizedDescription }
    }
}

/// Account deletion: explain, confirm with the password (or email for Google-only accounts), then confirm again.
struct DeleteAccountView: View {
    @Environment(AppModel.self) private var app
    @State private var hasPassword: Bool?
    @State private var confirmation = ""
    @State private var confirmDelete = false
    @State private var deleting = false
    @FocusState private var focused: Bool

    private var ready: Bool {
        let value = confirmation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, hasPassword != nil else { return false }
        if hasPassword == false { return value.lowercased() == (app.user?.email ?? "").lowercased() }
        return true
    }

    var body: some View {
        Form {
            Section {
                Label("Your chats, projects, memories and skills", systemImage: "bubble.left.and.bubble.right")
                Label("Automations and their results", systemImage: "clock")
                Label("Connected accounts and saved keys", systemImage: "key")
                Label("Your sandbox and its files", systemImage: "shippingbox")
                Label("Every signed-in device", systemImage: "iphone")
            } header: {
                Text("This deletes")
            } footer: {
                Text("Deletion happens right away on your server and can't be undone.")
            }
            Section {
                switch hasPassword {
                case nil:
                    HarnessProgressView(title: "Checking your account…")
                case true?:
                    SecureField("Password", text: $confirmation)
                        .textContentType(.password)
                        .focused($focused)
                case false?:
                    TextField("Email address", text: $confirmation)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                }
            } header: {
                Text(hasPassword == false ? "Type your email to confirm" : "Enter your password to confirm")
            } footer: {
                if hasPassword == false, let email = app.user?.email {
                    Text("Your account signs in with Google, so confirm with \(email).")
                }
            }
            Section {
                Button(role: .destructive) {
                    focused = false
                    confirmDelete = true
                } label: {
                    if deleting { HarnessProgressView(title: "Deleting…") } else { Text("Delete account") }
                }
                .disabled(!ready || deleting)
            }
            if let e = app.lastError {
                Section { Text(e).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Delete account")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadAccount() }
        .confirmationDialog("Delete your account permanently?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) {
                Task {
                    deleting = true
                    _ = await app.deleteAccount(password: confirmation.trimmingCharacters(in: .whitespacesAndNewlines))
                    deleting = false
                }
            }
        } message: {
            Text("Everything listed will be removed. This can't be undone.")
        }
    }

    private func loadAccount() async {
        guard let client = app.client else { return }
        do { hasPassword = try await client.me().hasPassword ?? true } catch { hasPassword = true }
    }
}

/// A settings row: an icon on a coloured rounded square, like the Settings app.
extension SettingsView {
    func loadImportCount() async {
        guard let client = app.client, let rows = try? await client.imports() else { return }
        importsPending = importsNeedingYou(rows)
    }
}

struct SettingsRow: View {
    let title: String
    let icon: String
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 28
    init(_ title: String, _ icon: String) { self.title = title; self.icon = icon }
    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(HarnessPalette.onAccent)
                .frame(width: size, height: size)
                .background(HarnessPalette.accent, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
        }
    }
}
