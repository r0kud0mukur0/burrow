import Foundation

/// Connection addresses and session scope share the same normalization.
public enum HarnessServerAddress {
    public static func url(_ text: String) -> URL? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        if !value.isEmpty, !value.contains("://") { value = "https://" + value }
        guard let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased() && port(lhs) == port(rhs)
    }
}

/// How the app reaches harness: the server, the Cloudflare Access service
/// token that gets past the gate, and this device's harness session token.
public struct HarnessCredentials: Sendable, Equatable {
    public var baseURL: URL
    /// Burrow device-session token (`hs_…`), from login or register. Nil before sign-in.
    public var sessionToken: String?
    /// Cloudflare Access service token (Zero Trust → Service Auth).
    public var serviceTokenId: String?
    public var serviceTokenSecret: String?

    public init(baseURL: URL, sessionToken: String? = nil,
                serviceTokenId: String? = nil, serviceTokenSecret: String? = nil) {
        self.baseURL = baseURL
        self.sessionToken = sessionToken
        self.serviceTokenId = serviceTokenId
        self.serviceTokenSecret = serviceTokenSecret
    }
}

public enum HarnessError: LocalizedError, Sendable, Equatable {
    case http(Int, String)
    /// Cloudflare Access refused the request (missing or wrong service token).
    case accessDenied
    /// The server only accepts requests through its Tailscale address.
    case tailscaleRequired
    /// The harness session is gone (signed out elsewhere, expired, revoked).
    case signedOut
    /// An admin set a temporary password; only a password change is allowed.
    case passwordChangeRequired
    case invalidResponse
    /// The network route changed after a request began; preserve the account session.
    case connectionChanged

    public var errorDescription: String? {
        switch self {
        case .http(let code, let msg):
            msg.isEmpty ? ([502, 503, 504].contains(code) ? "The server is temporarily unavailable. Try again shortly." : "Something went wrong on the server (error \(code)). Try again.") : msg
        case .accessDenied: "Cloudflare Access refused this device. Check the service token in Settings."
        case .tailscaleRequired: "The server only accepts Tailscale connections. Use its .ts.net address with Tailscale on."
        case .signedOut: "You were signed out. Sign in again."
        case .passwordChangeRequired: "Set a new password to continue."
        case .invalidResponse: "Unexpected response from the server."
        case .connectionChanged: "The connection changed. Reconnect to continue; your draft is kept."
        }
    }
}

public final class HarnessClient: Sendable {
    public let credentials: HarnessCredentials
    let session: URLSession
    let transport: HarnessTransport?
    /// For the remote-control extension in Remote.swift.
    var urlSession: URLSession { session }

    public init(credentials: HarnessCredentials, session: URLSession = .shared, transport: HarnessTransport? = nil) {
        self.credentials = credentials
        self.session = session
        self.transport = transport
    }

    public func with(sessionToken: String?) -> HarnessClient {
        var c = credentials
        c.sessionToken = sessionToken
        return HarnessClient(credentials: c, session: session, transport: transport)
    }

    // MARK: - Plumbing

    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [],
                 body: (any Encodable)? = nil, accept: String = "application/json",
                 headers: [String: String] = [:]) throws -> URLRequest {
        var comps = URLComponents(url: credentials.baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.setValue(accept, forHTTPHeaderField: "Accept")
        if let t = credentials.sessionToken { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let id = credentials.serviceTokenId, let secret = credentials.serviceTokenSecret, !id.isEmpty {
            req.setValue(id, forHTTPHeaderField: "CF-Access-Client-Id")
            req.setValue(secret, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        return req
    }

    static func check(_ resp: URLResponse, body: Data?) throws {
        guard let http = resp as? HTTPURLResponse else { throw HarnessError.invalidResponse }
        // Access answers a refused request with its login page (redirect) or 403 HTML.
        if http.url?.host()?.hasSuffix("cloudflareaccess.com") == true { throw HarnessError.accessDenied }
        guard (200..<300).contains(http.statusCode) else {
            let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let err = json?["error"] as? [String: Any]
            let msg = err?["message"] as? String ?? ""
            if err?["code"] as? String == "tailscale_required" { throw HarnessError.tailscaleRequired }
            if http.statusCode == 403 && err == nil { throw HarnessError.accessDenied }
            if http.statusCode == 401 { throw HarnessError.signedOut }
            if err?["code"] as? String == "password_change_required" { throw HarnessError.passwordChangeRequired }
            throw HarnessError.http(http.statusCode, msg)
        }
    }

    func send<T: Decodable>(_ req: URLRequest, as: T.Type = T.self) async throws -> T {
        let (data, resp) = try await self.data(for: req)
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    func sendEmpty(_ req: URLRequest) async throws {
        let (data, resp) = try await self.data(for: req)
        try Self.check(resp, body: data)
    }

    /// Checked request whose body may be empty (204) or JSON.
    func sendOptional<T: Decodable>(_ req: URLRequest, as: T.Type = T.self) async throws -> T? {
        let (data, resp) = try await self.data(for: req)
        try Self.check(resp, body: data)
        if (resp as? HTTPURLResponse)?.statusCode == 204 || data.isEmpty { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Accounts

    public func info() async throws -> ServerInfo { try await send(request("v1/info")) }

    public func login(email: String, password: String, deviceName: String) async throws -> SessionGrant {
        struct B: Encodable { let email, password, device_name: String }
        do {
            return try await send(request("v1/auth/login", method: "POST",
                                          body: B(email: email, password: password, device_name: deviceName)))
        } catch HarnessError.signedOut {
            throw HarnessError.http(401, "Email or password was not accepted. Check both and try again.")
        }
    }

    public func register(invite: String, email: String, name: String, password: String,
                         deviceName: String) async throws -> SessionGrant {
        struct B: Encodable { let invite, email, name, password, device_name: String }
        return try await send(request("v1/auth/register", method: "POST",
                                      body: B(invite: invite, email: email, name: name, password: password,
                                              device_name: deviceName)))
    }

    public func logout() async throws { try await sendEmpty(request("v1/auth/logout", method: "POST")) }

    public func me() async throws -> Me { try await send(request("v1/me")) }

    public func sessions() async throws -> [DeviceSession] {
        struct R: Decodable { let data: [DeviceSession] }
        return try await send(request("v1/auth/sessions"), as: R.self).data
    }

    /// Permanently delete this account, its chats, devices and sandbox.
    public func deleteAccount(password: String) async throws {
        // Google-only accounts have no password and confirm with their email instead.
        struct B: Encodable { let password: String; let confirm_email: String }
        try await sendEmpty(request("v1/me", method: "DELETE", body: B(password: password, confirm_email: password)))
    }

    public func revokeSession(_ id: String) async throws {
        try await sendEmpty(request("v1/auth/sessions/\(id)", method: "DELETE"))
    }

    /// Admin: a one-time code someone can register with.
    public func createInvite(role: String = "user", email: String? = nil) async throws -> Invite {
        struct B: Encodable { let role: String; let email: String? }
        return try await send(request("v1/admin/invites", method: "POST", body: B(role: role, email: email)))
    }

    // MARK: - Chat

    /// The offered models, or with `all` every model the provider lists.
    public func models(all: Bool = false) async throws -> ModelList {
        try await send(request("v1/models", query: all ? [.init(name: "all", value: "1")] : []))
    }

    public func conversations(before: String? = nil, search: String? = nil) async throws -> ConversationPage {
        var q: [URLQueryItem] = []
        if let before { q.append(.init(name: "before", value: before)) }
        if let search, !search.isEmpty { q.append(.init(name: "q", value: search)) }
        return try await send(request("v1/conversations", query: q))
    }

    public func createConversation(model: String?) async throws -> Conversation {
        struct B: Encodable { let model: String? }
        return try await send(request("v1/conversations", method: "POST", body: B(model: model)))
    }

    public func conversation(_ id: String) async throws -> ConversationDetail {
        try await send(request("v1/conversations/\(id)"))
    }

    public func renameConversation(_ id: String, title: String) async throws -> Conversation {
        struct B: Encodable { let title: String }
        return try await send(request("v1/conversations/\(id)", method: "PATCH", body: B(title: title)),
                              as: ConversationUpdate.self).conversation
    }

    public func pinConversation(_ id: String, pinned: Bool) async throws -> Conversation {
        struct Body: Encodable { let pinned: Bool }
        return try await send(request("v1/conversations/\(id)", method: "PATCH", body: Body(pinned: pinned)),
                              as: ConversationUpdate.self).conversation
    }

    public func archiveConversation(_ id: String, archived: Bool = true) async throws -> Conversation {
        struct Body: Encodable { let archived: Bool }
        return try await send(request("v1/conversations/\(id)", method: "PATCH", body: Body(archived: archived)),
                              as: ConversationUpdate.self).conversation
    }

    /// Show the newest branch through `messageId` (used by the ‹ › sibling switcher).
    public func selectBranch(_ conversationId: String, messageId: String) async throws -> [Message] {
        struct B: Encodable { let select_message: String }
        let u: ConversationUpdate = try await send(request("v1/conversations/\(conversationId)", method: "PATCH",
                                                           body: B(select_message: messageId)))
        return u.messages ?? []
    }

    public func deleteConversation(_ id: String) async throws {
        try await sendEmpty(request("v1/conversations/\(id)", method: "DELETE"))
    }

    public func cancelRun(_ runId: String) async throws {
        try await sendEmpty(request("v1/runs/\(runId)/cancel", method: "POST"))
    }

    // MARK: - Streams

    /// Send a message and stream the reply. The idempotency key makes a retry after
    /// a dropped connection return the same run instead of a second reply.
    public func send(message: String, to conversationId: String, model: String?, attachments: [Attachment] = [],
                     idempotencyKey: String = UUID().uuidString) -> AsyncThrowingStream<(Int, StreamEvent), Error> {
        struct Ref: Encodable { let type, id: String }
        struct B: Encodable { let content: String; let model: String?; let attachments: [Ref]? }
        let refs = attachments.isEmpty ? nil : attachments.map { Ref(type: $0.type, id: $0.id) }
        return stream {
            try self.request("v1/conversations/\(conversationId)/messages", method: "POST",
                             body: B(content: message, model: model, attachments: refs), accept: "text/event-stream",
                             headers: ["Idempotency-Key": idempotencyKey])
        }
    }

    public func regenerate(_ assistantMessageId: String, model: String?, idempotencyKey: String = UUID().uuidString) -> AsyncThrowingStream<(Int, StreamEvent), Error> {
        struct B: Encodable { let model: String? }
        return stream {
            try self.request("v1/messages/\(assistantMessageId)/regenerate", method: "POST",
                             body: B(model: model), accept: "text/event-stream", headers: ["Idempotency-Key": idempotencyKey])
        }
    }

    public func edit(_ userMessageId: String, content: String, model: String?, idempotencyKey: String = UUID().uuidString) -> AsyncThrowingStream<(Int, StreamEvent), Error> {
        struct B: Encodable { let content: String; let model: String? }
        return stream {
            try self.request("v1/messages/\(userMessageId)/edit", method: "POST",
                             body: B(content: content, model: model), accept: "text/event-stream", headers: ["Idempotency-Key": idempotencyKey])
        }
    }

    /// Follow a run from event `after` on (0 = from the start). Ends after `run.ended`.
    public func events(runId: String, after: Int) -> AsyncThrowingStream<(Int, StreamEvent), Error> {
        stream {
            try self.request("v1/runs/\(runId)/events", accept: "text/event-stream",
                             headers: after > 0 ? ["Last-Event-ID": String(after)] : [:])
        }
    }

    /// Events paired with their sequence number (0 when the server sent none).
    private func stream(_ make: @escaping @Sendable () throws -> URLRequest) -> AsyncThrowingStream<(Int, StreamEvent), Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, resp) = try await self.bytes(for: try make())
                    defer { bytes.task.cancel() }
                    if (resp as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) ?? true {
                        var body = Data()
                        for try await b in bytes { body.append(b) }
                        try Self.check(resp, body: body)
                    }
                    var parser = SSEParser()
                    for try await line in SSELineSplitter(bytes) {
                        guard let msg = parser.feed(line) else { continue }
                        let ev = try StreamEvent(event: msg.event, data: msg.data)
                        continuation.yield((msg.id.flatMap(Int.init) ?? 0, ev))
                        if case .toolCompleted(let id, _, _, _, _) = ev,
                           let obj = try? JSONSerialization.jsonObject(with: Data(msg.data.utf8)) as? [String: Any],
                           let output = (obj["output"] ?? obj["preview"]) as? String {
                            continuation.yield((0, .toolResult(id: id, output: output)))
                        }
                        if ev.isEnd { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
