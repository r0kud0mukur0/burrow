import HarnessKit
import SwiftUI

/// Subscriptions: sign in to Claude, Codex or Kimi inside the private workspace runtime.
struct CodingAgentsView: View {
    @Environment(AppModel.self) private var app
    @State private var providers: [ProviderStatus] = []
    @State private var loading = false
    @State private var error: String?
    @State private var busy: String?
    @State private var addingTo: String?
    @State private var newLabel = ""
    @State private var removing: ProviderStatus?
    @State private var installing: ProviderStatus?
    @State private var opened: String?

    /// One group per subscription, main account first.
    private var groups: [(provider: String, accounts: [ProviderStatus])] {
        var order: [String] = []
        var map: [String: [ProviderStatus]] = [:]
        for p in providers {
            if map[p.provider] == nil { order.append(p.provider) }
            map[p.provider, default: []].append(p)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    var body: some View {
        List {
            if loading && providers.isEmpty {
                Section { HarnessProgressView(title: "Checking your workspace…") }
            }
            ForEach(groups, id: \.provider) { group in
                Section {
                    ForEach(group.accounts) { p in row(p) }
                    if group.accounts.first?.installed == true {
                        Button("Add another account", systemImage: "plus.circle") { newLabel = ""; addingTo = group.provider }
                            .disabled(busy != nil)
                    }
                } header: {
                    Text(group.accounts.first?.providerName ?? group.provider)
                } footer: {
                    if let plan = group.accounts.first?.plan { Text("Uses your \(plan).") }
                }
            }
            if !providers.isEmpty {
                Section {} footer: {
                    Text("Use the plans you already pay for in chats, roles and projects. With more than one account, Burrow moves to the next one when an account hits its limit, or you can pick one account in a role. Your sign-in stays inside your own workspace; you finish signing in on the provider's website.")
                }
            }
            if let error {
                if error.contains("not enabled") {
                    Section { Text("Subscriptions aren't turned on for your account. Ask your server's admin to turn on the workspace.").foregroundStyle(.secondary) }
                } else {
                    Section { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } }
                }
            }
        }
        .navigationTitle("Subscriptions")
        .navigationDestination(item: $opened) { id in ProviderSignInView(name: id) }
        .refreshable { await load() }
        // Reload every time the screen shows, so a sign-in finished on the next screen appears here at once.
        .onAppear { Task { await load() } }
        .onChange(of: app.accountKey) { Task { await load() } }
        .alert("Add another account", isPresented: Binding(get: { addingTo != nil }, set: { if !$0 { addingTo = nil } })) {
            TextField("work", text: $newLabel)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) { addingTo = nil }
            Button("Add") { if let p = addingTo { Task { await add(p) } } }
        } message: {
            Text("Give it a short name, like work or personal (lowercase letters, numbers and _). You'll sign in to it next.")
        }
        .confirmationDialog("Remove \(removing?.displayName ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Sign out and remove", role: .destructive) { if let p = removing { Task { await remove(p) } } }
        } message: { Text("Burrow signs this account out and deletes its sign-in from your workspace. Roles that name it fall back to your other accounts.") }
        .confirmationDialog("Install \(installing?.providerName ?? "")?", isPresented: Binding(get: { installing != nil }, set: { if !$0 { installing = nil } }), titleVisibility: .visible) {
            Button("Install") { if let p = installing { Task { await install(p) } } }
        } message: { Text("Burrow downloads the official \(installing?.providerName ?? "") command-line tool from npm into your own workspace. It takes a minute or two.") }
    }

    @ViewBuilder private func row(_ p: ProviderStatus) -> some View {
        let label = HStack(spacing: 12) {
            Image(systemName: p.signedIn ? "checkmark.seal.fill" : "person.crop.circle.badge.questionmark")
                .foregroundStyle(p.signedIn ? HarnessPalette.accent : .secondary).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(p.isMainAccount ? "Main account" : (p.account ?? p.id))
                Text(busy == p.id ? "Working…" : summary(p)).font(.caption).foregroundStyle(.secondary)
            }
        }.frame(minHeight: 44)
        if !p.installed && p.installable == true {
            Button { installing = p } label: { label }
                .disabled(busy != nil)
                .accessibilityHint("Installs \(p.providerName) in your workspace")
        } else {
            NavigationLink { ProviderSignInView(name: p.id) } label: { label }
                .swipeActions {
                    if !p.isMainAccount {
                        Button("Remove", role: .destructive) { removing = p }
                    }
                }
                .contextMenu {
                    if !p.isMainAccount {
                        Button("Remove", systemImage: "trash", role: .destructive) { removing = p }
                    }
                }
        }
    }

    private func summary(_ p: ProviderStatus) -> String {
        if !p.installed { return p.installable == true ? "Not installed · tap to install" : "Not installed in your workspace" }
        if p.signedIn { return "Signed in" + (p.version.map { " · \($0)" } ?? "") }
        if p.login?.active == true { return "Sign-in in progress" }
        return "Not signed in"
    }

    private func load() async {
        guard let client = app.client else { return }
        loading = true; defer { loading = false }
        do { let value = try await client.codingAgents(); if !Task.isCancelled { providers = value; error = nil } }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func add(_ provider: String) async {
        let label = newLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        addingTo = nil
        guard let client = app.client, !label.isEmpty else { return }
        busy = provider; defer { busy = nil }
        do {
            let added = try await client.addSubscriptionAccount(provider, label: label)
            await load()
            opened = added.id
        } catch { self.error = error.localizedDescription }
    }

    private func remove(_ p: ProviderStatus) async {
        removing = nil
        guard let client = app.client else { return }
        busy = p.id; defer { busy = nil }
        do { try await client.removeSubscriptionAccount(p.id); await load() }
        catch { self.error = error.localizedDescription }
    }

    private func install(_ p: ProviderStatus) async {
        installing = nil
        guard let client = app.client else { return }
        busy = p.id; defer { busy = nil }
        do { _ = try await client.installSubscription(p.provider); await load() }
        catch { self.error = error.localizedDescription }
    }
}

struct ProviderSignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let name: String
    @State private var status: ProviderStatus?
    @State private var busy = false
    @State private var error: String?
    @State private var code = ""
    @State private var confirmSignOut = false
    @State private var showScreen = false
    @State private var justSignedIn = false
    @Environment(\.dismiss) private var dismiss

    private var login: ProviderLogin? { status?.login?.active == true ? status?.login : nil }

    var body: some View {
        Form {
            if justSignedIn, let status, status.signedIn {
                Section {
                    Label("You're signed in to \(status.displayName)", systemImage: "checkmark.circle.fill")
                        .font(.headline).foregroundStyle(HarnessPalette.accent)
                    Text("Burrow can now use \(status.displayName) in your projects and as a backup for Share to Burrow.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                }
            }
            if let status {
                Section {
                    LabeledContent("Status", value: status.signedIn ? "Signed in" : status.installed ? "Not signed in" : "Not installed")
                    if let v = status.version, !v.isEmpty { LabeledContent("Version", value: v) }
                    if !status.installed {
                        Text(status.installable == true ? "Not installed yet. Go back to Subscriptions and tap it to install." : "This agent isn't installed in your workspace yet. Ask your server's admin to add it.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if let d = status.detail, !d.isEmpty {
                        // Raw command output (often JSON): kept for troubleshooting, out of the way by default.
                        DisclosureGroup("Technical details") {
                            Text(d).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }.font(.footnote)
                    }
                }
                if let login { signInSteps(login) }
                else if status.installed {
                    Section {
                        Button(status.signedIn ? "Sign in with another account" : "Sign in", systemImage: "person.badge.key") { Task { await act { try await $0.startProviderLogin(name) } } }
                        if status.signedIn {
                            Button("Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmSignOut = true }
                        }
                    } footer: {
                        Text("Burrow starts the sign-in in your workspace and shows you a link. Open it, approve the sign-in, and paste any code the website gives you.")
                    }
                }
            } else if busy { HarnessProgressView(title: "Checking your workspace…") }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .navigationTitle(status?.displayName ?? ["claude": "Claude", "codex": "Codex", "kimi": "Kimi"][String(name.split(separator: ".").first ?? "")] ?? name.capitalized)
        .disabled(busy && status != nil)
        .confirmationDialog("Sign out of \(status?.displayName ?? name)?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { Task { await act { try await $0.providerLogout(name) } } }
        } message: { Text("Projects will not be able to use this agent until you sign in again.") }
        .task(id: app.accountKey) { await act { try await $0.codingAgent(name) } }
        // While a sign-in is running, refresh the screen every two seconds.
        .task(id: login != nil) {
            while login != nil && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, login != nil, let client = app.client else { return }
                if let value = try? await client.codingAgent(name) { apply(value) }
            }
        }
        .sensoryFeedback(.success, trigger: justSignedIn) { _, now in now }
    }

    /// A new status; a sign-in that just ended with the agent signed in is announced.
    private func apply(_ value: ProviderStatus) {
        let wasSigningIn = login != nil
        status = value
        if wasSigningIn && value.login?.active != true && value.signedIn { justSignedIn = true }
    }

    @ViewBuilder private func signInSteps(_ login: ProviderLogin) -> some View {
        Section {
            if login.urls.isEmpty { HarnessProgressView(title: "Waiting for the sign-in link…") }
            ForEach(login.urls, id: \.self) { link in
                if let url = URL(string: link) {
                    Button { openURL(url) } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Open sign-in page")
                                if let host = url.host() { Text(host).font(.caption).foregroundStyle(.secondary) }
                            }
                        } icon: { Image(systemName: "safari") }
                    }
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.string = link }
                }
            }
            if let c = login.code {
                LabeledContent("Code to enter") {
                    Text(c).font(.title3.monospaced().weight(.semibold)).textSelection(.enabled)
                }
                Button("Copy code", systemImage: "doc.on.doc") { UIPasteboard.general.string = c }
            }
        } header: { Text("1. Approve on the website") }
        Section {
            TextField("Paste the code from the website", text: $code, prompt: Text("Paste code"))
                .textInputAutocapitalization(.never).autocorrectionDisabled().font(.body.monospaced())
                .textContentType(.oneTimeCode).submitLabel(.send).onSubmit(sendCode)
            Button("Send code", systemImage: "paperplane", action: sendCode)
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } header: { Text("2. Paste the code if asked") } footer: {
            Text("Some sign-ins finish by themselves after you approve them. Others show a code on the website to paste here.")
        }
        Section {
            DisclosureGroup("Sign-in screen", isExpanded: $showScreen) {
                ScrollView(.horizontal) {
                    Text(login.screen.isEmpty ? "(empty)" : login.screen)
                        .font(.caption2.monospaced()).textSelection(.enabled).fixedSize()
                }
                HStack {
                    ForEach([("Up", "up", "arrow.up"), ("Down", "down", "arrow.down"), ("Enter", "enter", "return"), ("Esc", "escape", "escape")], id: \.1) { title, key, icon in
                        Button { Task { await act { try await $0.sendProviderKey(name, key: key) } } } label: {
                            Label(title, systemImage: icon).labelStyle(.iconOnly).frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered).accessibilityLabel(title)
                    }
                }
            }
            Button("Cancel sign-in", role: .destructive) { Task { await act(announce: false) { try await $0.cancelProviderLogin(name) } } }
        } footer: {
            Text("If the sign-in asks a question, open the screen and use the keys to answer it.")
        }
    }

    private func sendCode() {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        code = ""
        Task { await act { try await $0.sendProviderLogin(name, text: value) } }
    }

    private func act(announce: Bool = true, _ call: @escaping (HarnessClient) async throws -> ProviderStatus) async {
        guard let client = app.client else { return }
        busy = true; defer { busy = false }
        do { let value = try await call(client); if announce { apply(value) } else { status = value }; error = nil }
        catch { self.error = error.localizedDescription }
    }
}
