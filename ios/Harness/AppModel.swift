import Foundation
import HarnessKit
import Network
import Observation
import Security
import UIKit

/// How the app reaches the server.
enum ConnectionType: String, CaseIterable, Identifiable {
    case direct
    case cloudflareAccess
    case tailscale

    var id: String { rawValue }

    var title: String {
        switch self {
        case .direct: return "Direct"
        case .cloudflareAccess: return "Cloudflare Access"
        case .tailscale: return "Tailscale"
        }
    }
}

/// App-wide state: connection settings and the signed-in account (Keychain-backed).
@MainActor @Observable
final class AppModel {
    var serverURL: String = Keychain.get("serverURL") ?? "" {
        didSet {
            guard oldValue != serverURL else { return }
            if let old = HarnessServerAddress.url(oldValue), let new = HarnessServerAddress.url(serverURL),
               HarnessServerAddress.sameOrigin(old, new) { return }
            serviceTokenId = ""
            serviceTokenSecret = ""
        }
    }
    var serviceTokenId: String = Keychain.get("serviceTokenId") ?? ""
    var serviceTokenSecret: String = Keychain.get("serviceTokenSecret") ?? ""
    var connectionType: ConnectionType = {
        if let raw = Keychain.get("connectionType"), let type = ConnectionType(rawValue: raw) {
            return type
        }
        return (Keychain.get("serviceTokenId") ?? "").isEmpty ? .direct : .cloudflareAccess
    }()
    private var sessionToken: String? = Keychain.get("sessionToken")
    private var sessionServerURL: String? = Keychain.get("sessionServerURL") ?? Keychain.get("serverURL")
    private var authGeneration = UUID()
    private let transport = HarnessTransport()
    private(set) var connectionRouteLabel = "Not checked"

    private(set) var user: User?
    private(set) var models: [ModelInfo] = []
    private(set) var modelsLoaded = false
    private var acceptedAIScope = UserDefaults.standard.string(forKey: "aiConsentScopeV2") ?? ""
    var aiServices: [String] {
        Array(Set(models.map { model in
            let service = [model.group, model.provider].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " / ")
            return service.isEmpty ? model.id : service
        })).sorted()
    }
    private var aiScope: String {
        AIConsent.scope(server: sessionServerURL ?? "", user: user?.id ?? "", services: aiServices)
    }
    var aiConsentAccepted: Bool { user != nil && modelsLoaded && acceptedAIScope == aiScope }
    func acceptAIConsent() {
        guard user != nil, modelsLoaded else { return }
        acceptedAIScope = aiScope
        UserDefaults.standard.set(acceptedAIScope, forKey: "aiConsentScopeV2")
        syncShareCredentials()
    }
    private(set) var allModels: [ModelInfo]?
    /// Why the local models are missing from the list, when the engine is down.
    private(set) var modelsNote: String?
    var defaultModel = ""
    var lastError: String?
    /// Shown on the sign-in screen after something that signed the person out on purpose.
    var signInNotice: String?

    static let httpsOnly = "Use an https:// address. Burrow only connects to servers over a secure connection."
    var addressProblem: String {
        serverURL.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("http://") ? Self.httpsOnly : "Enter a valid server address."
    }

    // Autonomy: inbox badge, push registration, and where a notification tap should land.
    var unreadCount = 0
    var pushToken: String?
    var pushStatus: String?
    var pendingConversation: String?
    var showInbox = false
    var requestNewChat = false

    var isSignedIn: Bool { sessionToken != nil }

    #if DEBUG
    /// Simulator testing against a dev server without typing: launch with
    /// SIMCTL_CHILD_HARNESS_DEV_URL and SIMCTL_CHILD_HARNESS_DEV_TOKEN. Debug builds only; nothing is saved.
    init() {
        let env = ProcessInfo.processInfo.environment
        if let url = env["HARNESS_DEV_URL"], let token = env["HARNESS_DEV_TOKEN"], !url.isEmpty, !token.isEmpty {
            serverURL = url
            serviceTokenId = ""
            serviceTokenSecret = ""
            sessionToken = token
            sessionServerURL = url
        }
    }
    #endif

    /// Client for the signed-in user (nil until sign-in).
    var client: HarnessClient? {
        guard let sessionToken, let base, let address = sessionServerURL,
              let origin = HarnessServerAddress.url(address),
              HarnessServerAddress.sameOrigin(origin, base.credentials.baseURL) else { return nil }
        return base.with(sessionToken: sessionToken)
    }

    var accountKey: String { "\(sessionServerURL ?? "")|\(user?.id ?? "")|\(isSignedIn)" }

    /// Client without a session, for sign-in and registration.
    var base: HarnessClient? {
        guard let url = HarnessServerAddress.url(serverURL), url.scheme?.lowercased() == "https" else { return nil }
        let access = connectionType == .cloudflareAccess
        return HarnessClient(credentials: .init(baseURL: url,
                                                serviceTokenId: access ? serviceTokenId : nil,
                                                serviceTokenSecret: access ? serviceTokenSecret : nil), transport: transport)
    }

    var deviceName: String { UIDevice.current.name }

    func saveConnection() {
        Keychain.set("serverURL", serverURL)
        Keychain.set("connectionType", connectionType.rawValue)
        Keychain.set("serviceTokenId", serviceTokenId)
        Keychain.set("serviceTokenSecret", serviceTokenSecret)
        syncShareCredentials()
    }

    /// Give the share extension the current session (or take it away after sign-out).
    func syncShareCredentials() {
        ShareCredentials.save(aiConsentAccepted ? client?.credentials : nil)
    }

    /// An import opened from the share extension (`burrow://import/<id>`).
    var openImportId: String?

    /// Settings edits are staged; changing origin first removes credentials for the old server.
    func updateConnection(address: String, type: ConnectionType, tokenID: String, tokenSecret: String) throws {
        guard let url = HarnessServerAddress.url(address) else { throw HarnessError.http(400, "Enter a valid server address.") }
        guard url.scheme?.lowercased() == "https" else { throw HarnessError.http(400, Self.httpsOnly) }
        let changedOrigin = base.map { !HarnessServerAddress.sameOrigin($0.credentials.baseURL, url) } ?? true
        if changedOrigin { clearSession() }
        serverURL = url.absoluteString
        connectionType = type
        // Settings clears inherited tokens as soon as its staged origin changes.
        // These values are the credentials deliberately entered for the staged address.
        serviceTokenId = tokenID
        serviceTokenSecret = tokenSecret
        saveConnection()
        lastError = nil
        connectionRouteLabel = "Not checked"
    }

    /// Refresh transport without changing the saved preference or account identity.
    func refreshConnectionRoute(force: Bool = false) async {
        guard let base else { return }
        let route = await base.connectionRoute(refresh: force)
        guard !Task.isCancelled, self.base?.credentials == base.credentials else { return }
        connectionRouteLabel = routeLabel(route)
    }

    private func routeLabel(_ route: HarnessConnectionRoute) -> String {
        switch route {
        case .direct: "Direct (automatic)"
        case .tailscale: "Tailscale (automatic)"
        case .configured: "\(connectionType.title) (saved setting)"
        }
    }

    /// NWPathMonitor observes OS routing only; it never scans the local network.
    func observeNetwork() async {
        let monitor = NWPathMonitor()
        let changes = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            monitor.pathUpdateHandler = { _ in continuation.yield(()) }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "Harness.connection-path"))
        }
        for await _ in changes {
            guard !Task.isCancelled else { break }
            await refreshConnectionRoute(force: true)
        }
        monitor.cancel()
    }

    func testConnection() async -> String {
        guard let base else { return addressProblem }
        do {
            let route = await base.connectionRoute(refresh: true)
            let info = try await base.info()
            guard self.base?.credentials == base.credentials else { return "Connection settings changed. Check the saved connection again." }
            connectionRouteLabel = routeLabel(route)
            var message = "Connected to \(info.name) \(info.version). \(connectionRouteLabel)."
            if info.access == true {
                message += " Cloudflare Access accepted the service token."
            }
            if info.tailscale == true {
                message += " Tailscale accepted this device."
            }
            return message
        } catch let error as HarnessError {
            switch error {
            case .accessDenied:
                return "Cloudflare Access refused the request. Check the Client ID and Secret, and that the Access policy for them uses the Service Auth action."
            case .tailscaleRequired:
                return "The server only accepts Tailscale connections. Use its .ts.net address with Tailscale on."
            case .http(404, _), .invalidResponse:
                return "That address answered, but it isn't a Burrow server (or it's an older version)."
            default:
                return error.localizedDescription
            }
        } catch let error as URLError {
            switch error.code {
            case .cannotFindHost, .cannotConnectToHost, .timedOut, .notConnectedToInternet:
                let host = base.credentials.baseURL.host() ?? base.credentials.baseURL.absoluteString
                if connectionType == .tailscale {
                    return "Can't reach \(host). Is Tailscale connected on this iPhone?"
                }
                return "Can't reach \(host): \(error.localizedDescription)"
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return "Secure connection failed: \(error.localizedDescription)"
            default:
                return error.localizedDescription
            }
        } catch is DecodingError {
            return "That address answered, but it isn't a Burrow server (or it's an older version)."
        } catch {
            return error.localizedDescription
        }
    }

    func signIn(email: String, password: String) async {
        await grant { try await $0.login(email: email, password: password, deviceName: self.deviceName) }
    }

    func register(invite: String, email: String, name: String, password: String) async {
        await grant {
            try await $0.register(invite: invite, email: email, name: name, password: password, deviceName: self.deviceName)
        }
    }

    func grant(_ call: (HarnessClient) async throws -> SessionGrant) async {
        authGeneration = UUID()
        let attempt = authGeneration
        saveConnection()
        guard let base else { lastError = addressProblem; return }
        do {
            let g = try await call(base)
            guard attempt == authGeneration else { return }
            guard let current = self.base, current.credentials == base.credentials else {
                lastError = "Connection changed during sign-in. Sign in again."
                return
            }
            sessionToken = g.token
            sessionServerURL = base.credentials.baseURL.absoluteString
            Keychain.set("sessionToken", g.token)
            Keychain.set("sessionServerURL", sessionServerURL ?? "")
            user = g.user
            lastError = nil
            if !needsPasswordChange {
                await refreshModels()
                await refreshUnread()
                await enablePush()
            }
        } catch {
            guard attempt == authGeneration, self.base?.credentials == base.credentials else { return }
            lastError = error.localizedDescription
        }
    }

    func signOut() async {
        // Stop pushes to this phone for the account that is leaving.
        let previousClient = client
        clearSession()
        if let previousClient, let pushToken { try? await previousClient.unregisterDevice(token: pushToken) }
        if let previousClient { try? await previousClient.logout() }
    }

    /// Delete the account on the server, then forget the session here.
    func deleteAccount(password: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.deleteAccount(password: password)
            guard self.client?.credentials == client.credentials else { return false }
            clearSession()
            signInNotice = "Your account was deleted."
            return true
        } catch {
            report(error, from: client)
            return false
        }
    }

    private func clearSession() {
        authGeneration = UUID()
        sessionToken = nil
        sessionServerURL = nil
        user = nil
        models = []
        modelsLoaded = false
        allModels = nil
        defaultModel = ""
        pendingConversation = nil
        showInbox = false
        setUnread(0)
        Keychain.set("sessionToken", "")
        Keychain.set("sessionServerURL", "")
    }

    /// Old requests cannot sign out or alter a newer account session.
    func report(_ error: Error, from source: HarnessClient) {
        guard client?.credentials == source.credentials else { return }
        if let e = error as? HarnessError, e == .signedOut { clearSession() }
        if let e = error as? HarnessError, e == .passwordChangeRequired {
            // The root view swaps to the change-password screen.
            user?.mustChangePassword = true
            return
        }
        lastError = error.localizedDescription
    }

    /// An admin created the account or reset its password.
    var needsPasswordChange: Bool { user?.mustChangePassword == true }

    func changePassword(current: String, new: String) async -> Bool {
        guard let client else { return false }
        do {
            try await client.changePassword(current: current, new: new)
            guard self.client?.credentials == client.credentials else { return false }
            await refresh()
            return true
        } catch {
            report(error, from: client)
            return false
        }
    }

    func refresh() async {
        guard let client else { return }
        do {
            let me = try await client.me().user
            guard self.client?.credentials == client.credentials else { return }
            user = me
            if needsPasswordChange { return }
            await refreshModels()
            await refreshUnread()
            await enablePush()
        } catch { report(error, from: client) }
    }

    func refreshModels() async {
        guard let client else { return }
        do {
            let list = try await client.models()
            guard self.client?.credentials == client.credentials else { return }
            // Keep the server's order: it already lists the default and effort families sensibly.
            models = list.data
            modelsLoaded = true
            syncShareCredentials()
            modelsNote = list.engineError.map { "\($0) Claude and Codex still answer, using your own sign-in." }
            allModels = nil
            if let d = list.default, !d.isEmpty { defaultModel = d }
            if !models.contains(where: { $0.id == defaultModel }), let first = models.first { defaultModel = first.id }
        } catch { report(error, from: client) }
    }

    /// Every model the provider lists (`?all=1`), loaded once per refresh for "More Models…".
    func loadAllModels() async throws -> [ModelInfo] {
        if let allModels { return allModels }
        guard let client else { return [] }
        let list = try await client.models(all: true)
        guard self.client?.credentials == client.credentials else { return [] }
        allModels = list.data
        return list.data
    }

    /// What the server says about `model`, from the offered list or the full list once loaded.
    func modelInfo(for model: String) -> ModelInfo? { ModelCatalog.info(for: model, in: models, allModels ?? []) }

    /// The friendly name to show for a model id, with its effort when it is one of an effort family.
    func label(for model: String) -> String { (modelInfo(for: model) ?? ModelInfo(id: model)).choiceName }
}

/// Minimal generic-password Keychain wrapper.
enum Keychain {
    private static let service = "com.example.harness"

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func set(_ key: String, _ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
