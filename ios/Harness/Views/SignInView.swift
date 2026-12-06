import AuthenticationServices
import SwiftUI
import UIKit

/// First screen: the user's own server, their account, and the connection type
/// (Direct, Cloudflare Access, or Tailscale).
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @State private var email = ""
    @State private var password = ""
    @State private var busy = false
    @State private var testing = false
    @State private var connectionResult: String?
    @State private var connectionSucceeded = false
    @State private var google = false
    @State private var apple = false
    @State private var appleNonce: String?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.webAuthenticationSession) private var webAuth

    var body: some View {
        @Bindable var app = app
        Form {
            Section {
                TextField("https://ai.example.com", text: $app.serverURL)
                    .accessibilityLabel("Server URL")
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                Button(testing ? "Testing connection…" : "Test connection") { Task { await testConnection() } }
                    .disabled(busy || testing || app.serverURL.trimmingCharacters(in: .whitespaces).isEmpty)
                if let connectionResult {
                    Label(connectionResult,
                          systemImage: connectionSucceeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(connectionSucceeded ? Color.green : Color.red)
                }
            } header: {
                Text("Server")
            } footer: {
                Text("The address of your Burrow server.")
            }

            Section("Account") {
                TextField("Email", text: $email)
                    .textContentType(.username)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                    .textContentType(.password)
            }

            Section {
                Picker("Connection type", selection: $app.connectionType) {
                    ForEach(ConnectionType.allCases) { type in
                        Text(type.title).tag(type)
                    }
                }
                switch app.connectionType {
                case .cloudflareAccess:
                    TextField("Client ID", text: $app.serviceTokenId)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Client Secret", text: $app.serviceTokenSecret)
                case .tailscale:
                    Text("Turn on Tailscale on this iPhone and use your server's .ts.net address.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Open Tailscale") {
                        if let url = URL(string: "tailscale://") {
                            UIApplication.shared.open(url)
                        }
                    }
                case .direct:
                    EmptyView()
                }
            } header: {
                Text("Connection type")
            } footer: {
                Text(connectionFooter)
            }

            if let notice = app.signInNotice {
                Section { Text(notice).foregroundStyle(.secondary) }
            }
            if let e = app.lastError {
                Section { Text(e).foregroundStyle(.red) }
            }

            Section {
                Button {
                    Task { await submit() }
                } label: {
                    HStack {
                        if busy { HarnessProgressView(title: "Signing in…") }
                        else { Text("Sign in") }
                    }
                }
                .disabled(busy || testing || app.serverURL.trimmingCharacters(in: .whitespaces).isEmpty || email.isEmpty || password.isEmpty)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Accounts are created by your server's admin.")
                    NavigationLink("Privacy") { PrivacyView() }.font(.footnote)
                }
            }

            if apple {
                Section {
                    SignInWithAppleButton(.continue) { request in
                        let raw = PKCE.random(32)
                        appleNonce = raw
                        request.requestedScopes = [.fullName, .email]
                        request.nonce = AppleNonce.hash(raw)
                    } onCompletion: { result in
                        switch result {
                        case .success(let auth):
                            guard let credential = auth.credential as? ASAuthorizationAppleIDCredential, let nonce = appleNonce else { return }
                            Task {
                                busy = true
                                defer { busy = false }
                                await app.signInWithApple(credential, nonce: nonce)
                            }
                        case .failure(let error):
                            if (error as? ASAuthorizationError)?.code != .canceled { app.lastError = error.localizedDescription }
                        }
                    }
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .frame(minHeight: 50)
                    .listRowInsets(EdgeInsets())
                    .disabled(busy)
                }
            }
            if google {
                Section {
                    Button {
                        Task { await continueWithGoogle() }
                    } label: {
                        Label("Continue with Google", systemImage: "person.badge.key")
                    }
                    .disabled(busy)
                } footer: {
                    Text("Uses the Google account linked to your account, or one with the same email.")
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Burrow")
        .task(id: app.serverURL) {
            let p = await app.signInProviders()
            google = p.google; apple = p.apple
        }
    }

    private var connectionFooter: String {
        switch app.connectionType {
        case .direct:
            return "Connect straight to the server on your network."
        case .cloudflareAccess:
            return "A Cloudflare Access service token for this server. Stored only in this device's Keychain."
        case .tailscale:
            return "Uses the Tailscale app on this iPhone. No service token is needed."
        }
    }

    private func testConnection() async {
        testing = true
        connectionResult = nil
        defer { testing = false }
        let message = await app.testConnection()
        connectionSucceeded = message.hasPrefix("Connected to ")
        connectionResult = message
    }

    private func continueWithGoogle() async {
        busy = true
        defer { busy = false }
        await app.signInWithGoogle(invite: nil) { url in
            try await webAuth.authenticate(using: url, callbackURLScheme: "harness")
        }
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        await app.signIn(email: email, password: password)
        if app.isSignedIn { password = "" }
    }
}
