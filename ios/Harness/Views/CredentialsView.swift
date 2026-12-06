import SwiftUI
import HarnessKit

struct CredentialsView: View {
    var project: String? = nil
    var archived = false
    @Environment(AppModel.self) private var app
    @State private var credentials: [SavedCredential] = []
    @State private var allowed: Set<String> = []
    @State private var error: String?
    @State private var busy = false
    @State private var adding = false
    @State private var deleting: SavedCredential?
    var body: some View {
        List {
            Section {
                ForEach(credentials) { credential in
                    if let project {
                        Toggle(isOn: Binding(get: { allowed.contains(credential.id) }, set: { value in
                            Task { await grant(credential.id, project: project, allowed: value) }
                        })) { label(credential) }.disabled(busy || archived)
                    } else {
                        label(credential).swipeActions {
                            Button("Delete", role: .destructive) { deleting = credential }
                        }
                    }
                }
                if credentials.isEmpty { Text("No saved credentials.").foregroundStyle(.secondary) }
            } footer: {
                Text(project == nil ? "Save a key or login once. Grant access in project settings, then choose the server or website in chat. Secret values are never returned here." : "Only enabled credentials are available to this project's assistant. Choose their destination when you use them in chat.")
            }
            if let error { Section { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } } }
        }
        .navigationTitle(project == nil ? "Secrets & logins" : "Project secrets")
        .toolbar { Button { adding = true } label: { Label("Add secret", systemImage: "plus") }.disabled(archived) }
        .task(id: app.accountKey) { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding, onDismiss: { Task { await load() } }) { AddCredentialView() }
        .confirmationDialog("Delete \(deleting?.name ?? "credential")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete secret", role: .destructive) {
                if let id = deleting?.id { Task { await remove(id) } }
            }
        } message: { Text("This also removes access from every project.") }
    }
    private func label(_ credential: SavedCredential) -> some View {
        VStack(alignment: .leading) {
            Text(credential.name)
            Text(credential.typeLabel + (credential.config.username.map { " · \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func load() async {
        guard let client = app.client else { return }; let key = app.accountKey
        credentials = []; allowed = []
        do { let result = try await client.savedCredentials(project: project); guard key == app.accountKey else { return }
            credentials = result.data; allowed = Set(result.allowed ?? []); error = nil
        } catch { if key == app.accountKey { self.error = error.localizedDescription } }
    }
    private func grant(_ id: String, project: String, allowed: Bool) async {
        guard let client = app.client else { return }; let key = app.accountKey; busy = true; defer { busy = false }
        do { try await client.grantCredential(id, project: project, allowed: allowed); await load() }
        catch { if key == app.accountKey { self.error = error.localizedDescription } }
    }
    private func remove(_ id: String) async {
        guard let client = app.client else { return }; let key = app.accountKey
        do { try await client.deleteCredential(id); await load() }
        catch { if key == app.accountKey { self.error = error.localizedDescription } }
    }
}
private struct AddCredentialView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = "ssh"
    @State private var username = ""
    @State private var value = ""
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name, for example DEPLOY_KEY", text: $name)
                    Picker("Type", selection: $kind) {
                        Text("SSH private key").tag("ssh")
                        Text("SSH username & password").tag("ssh_password")
                        Text("Website login").tag("website")
                        Text("API key").tag("api")
                    }
                    if kind != "api" { TextField(kind == "ssh" ? "Username (optional)" : "Username", text: $username) }
                    if kind == "ssh" { TextEditor(text: $value).font(.body.monospaced()).frame(minHeight: 160).accessibilityLabel("SSH private key") }
                    else { SecureField(kind == "api" ? "API key" : "Password", text: $value) }
                } footer: { Text("No server or website is required. After saving, enable access in project settings and specify where to use it in chat.") }
                if let error { Text(error).foregroundStyle(.red) }
                Button("Save secret") { Task { await save() } }.disabled(busy || name.isEmpty || value.isEmpty || (["ssh_password", "website"].contains(kind) && username.isEmpty))
            }.textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("Add secret")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
        }
    }
    private func save() async {
        guard let client = app.client else { return }; let key = app.accountKey; busy = true; defer { busy = false }
        do { _ = try await client.saveCredential(name: name.trimmingCharacters(in: .whitespaces), kind: kind, username: kind == "api" ? "" : username, value: value); value = ""; dismiss() }
        catch { if key == app.accountKey { self.error = error.localizedDescription } }
    }
}
