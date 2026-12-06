import Foundation

/// JSON with explicit null and boolean cases; form absence is represented by an omitted key.
public enum MCPValue: Codable, Hashable, Sendable {
    case null, bool(Bool), integer(Int64), number(Double), string(String), array([MCPValue]), object([String: MCPValue])
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int64.self) { self = .integer(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([MCPValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: MCPValue].self)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self { case .null: try c.encodeNil(); case .bool(let v): try c.encode(v); case .integer(let v): try c.encode(v); case .number(let v): try c.encode(v); case .string(let v): try c.encode(v); case .array(let v): try c.encode(v); case .object(let v): try c.encode(v) }
    }
    public subscript(key: String) -> MCPValue { object?[key] ?? .null }
    public var object: [String: MCPValue]? { if case .object(let v) = self { v } else { nil } }
    public var array: [MCPValue]? { if case .array(let v) = self { v } else { nil } }
    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var number: Double? { switch self { case .number(let v): v; case .integer(let v): Double(v); default: nil } }
    public var display: String {
        if let string { return string }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
}

public struct MCPOrigin: Codable, Hashable, Sendable {
    public let serverId, name: String
    public let kind, transport, scope: String?
}
public struct MCPTaskCursor: Codable, Hashable, Sendable {
    public let before, beforeId: String
    public init(before: String, beforeId: String) { self.before = before; self.beforeId = beforeId }
}
public struct MCPTaskPage: Codable, Sendable { public let data: [MCPTask]; public let nextCursor: MCPTaskCursor? }
public struct MCPTask: Codable, Hashable, Sendable, Identifiable {
    public let id, taskId, serverId, serverName, toolName, status, createdAt, updatedAt: String
    public let runId, conversationId, statusMessage, expiresAt: String?
    public let origin: MCPOrigin
    public let progress, resultPreview, error: MCPValue?
    public let resultTruncated, cancelRequested: Bool
    public var isActive: Bool { ["working", "input_required", "cancel_requested"].contains(status) }
}
public struct MCPTaskResult: Codable, Sendable {
    public let id, taskId, status, updatedAt: String
    public let result, resultPreview, error: MCPValue?
    public let resultTruncated: Bool
    public let origin: MCPOrigin
    public let untrusted: Bool
    public let authority: String
}
public struct MCPElicitation: Codable, Hashable, Sendable, Identifiable {
    public let elicitationId, serverId, serverName, mode, message, status, createdAt, expiresAt: String
    public let runId, conversationId, taskId, url: String?
    public let origin: MCPOrigin
    public let schema: MCPValue?
    public var id: String { elicitationId }
    public func isPending(at date: Date = .now) -> Bool {
        guard status == "pending", let expiry = Self.date(expiresAt) else { return false }
        return expiry > date
    }
    public static func date(_ value: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = f.date(from: value) { return date }
        f.formatOptions = [.withInternetDateTime]; return f.date(from: value)
    }
    public var safeURL: URL? {
        guard let url, let parsed = URL(string: url), ["https", "http"].contains(parsed.scheme?.lowercased() ?? ""), parsed.host != nil, parsed.user == nil, parsed.password == nil else { return nil }
        return parsed
    }
}
public enum MCPElicitationAction: String, Codable, Sendable { case accept, decline, cancel }
public struct MCPConnector: Codable, Hashable, Sendable, Identifiable {
    public let id, name, scope, transport: String
    public let enabled, trusted: Bool
    public let url, command, lastError, checkedAt: String?
    public let headers: [String]
    public let tools: [MCPValue]
    /// Account sign-in state, when this connector was ever signed in to.
    public let account: MCPAccount?
}
public struct MCPAccount: Codable, Hashable, Sendable {
    public let connected: Bool
    public let pending: Bool
    public let connectedAt, expiresAt: String?
}
/// A well-known connector people can add with one tap.
public struct MCPCatalogEntry: Codable, Hashable, Sendable, Identifiable {
    public let id, name, url, auth, description: String
    /// Group shown in the directory ("Development", "Design", ...).
    public var category: String?
    /// Put in front of the key in the header, such as "Bearer ".
    public var keyPrefix: String?
    /// Where to get the API key.
    public var keyHelp: String?
    public init(id: String, name: String, url: String, auth: String, description: String, category: String? = nil, keyPrefix: String? = nil, keyHelp: String? = nil) {
        self.id = id; self.name = name; self.url = url; self.auth = auth; self.description = description
        self.category = category; self.keyPrefix = keyPrefix; self.keyHelp = keyHelp
    }
    /// "oauth" (account sign-in), "none", or "key:<header name>".
    public var signIn: Bool { auth == "oauth" }
    public var keyHeader: String? { auth.hasPrefix("key:") ? String(auth.dropFirst(4)) : nil }
}
public struct MCPConnectorList: Sendable {
    public let servers: [MCPConnector]
    public let signinAvailable: Bool
}
public struct MCPSkillResource: Codable, Hashable, Sendable, Identifiable {
    public let uri, digest: String
    public let size: Int
    public var id: String { uri }
}
public struct MCPSkill: Codable, Hashable, Sendable, Identifiable {
    public let uri, name, description: String
    public let dynamic: Bool
    public let resources: [MCPSkillResource]?
    public var id: String { uri }
}
public struct MCPSkillPage: Codable, Sendable {
    public let supported: Bool
    public let status: String
    public let data: [MCPSkill]
    public let nextCursor: String?
    public let origin: MCPOrigin
}
public struct MCPSkillRead: Codable, Sendable {
    public let skill: MCPSkill
    public let resource: MCPSkillResource
    public let content: String
    public let origin: MCPOrigin
    public let untrusted: Bool
    public let authority: String
}

extension HarnessClient {
    private func mcpId(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw HarnessError.http(400, "Use the full UUID.") }; return id
    }
    /// All MCP operations have bounded responses, no redirects and no mutation retry.
    private func mcpData(_ req: URLRequest, limit: Int = 2 * 1024 * 1024) async throws -> Data {
        let (bytes, response) = try await self.bytes(for: req)
        guard response.expectedContentLength <= limit else { throw HarnessError.http(413, "Response exceeds the size limit.") }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < limit else { throw HarnessError.http(413, "Response exceeds the size limit.") }
            data.append(byte)
        }
        try Self.check(response, body: data)
        return data
    }
    private func mcpSend<T: Decodable>(_ req: URLRequest, as type: T.Type = T.self) async throws -> T {
        let data = try await mcpData(req)
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }
    public func mcpTasks(cursor: MCPTaskCursor? = nil, limit: Int = 50) async throws -> MCPTaskPage {
        var query = [URLQueryItem(name: "limit", value: String(max(1, min(limit, 100))))]
        if let cursor { query += [.init(name: "before", value: cursor.before), .init(name: "before_id", value: try mcpId(cursor.beforeId))] }
        return try await mcpSend(request("v1/mcp/tasks", query: query))
    }
    public func mcpTask(_ id: String) async throws -> MCPTask { try await mcpSend(request("v1/mcp/tasks/\(mcpId(id))")) }
    public func mcpTaskResult(_ id: String) async throws -> MCPTaskResult { try await mcpSend(request("v1/mcp/tasks/\(mcpId(id))/result")) }
    public func cancelMCPTask(_ id: String) async throws -> MCPTask { try await mcpSend(request("v1/mcp/tasks/\(mcpId(id))/cancel", method: "POST")) }
    public func mcpElicitations() async throws -> [MCPElicitation] {
        struct Page: Decodable { let data: [MCPElicitation] }
        return try await mcpSend(request("v1/mcp/elicitations"), as: Page.self).data
    }
    public func mcpElicitation(_ id: String) async throws -> MCPElicitation { try await mcpSend(request("v1/mcp/elicitations/\(mcpId(id))")) }
    public func answerMCPElicitation(_ id: String, action: MCPElicitationAction, content: [String: MCPValue]? = nil) async throws {
        struct Body: Encodable { let action: MCPElicitationAction; let content: [String: MCPValue]? }
        let req = try request("v1/mcp/elicitations/\(mcpId(id))/answer", method: "POST", body: Body(action: action, content: content))
        guard (req.httpBody?.count ?? 0) <= 65536 else { throw HarnessError.http(413, "Answer exceeds 64 KiB.") }
        _ = try await mcpData(req)
    }
    public func mcpConnectors() async throws -> [MCPConnector] { try await mcpConnectorList().servers }
    public func mcpConnectorList() async throws -> MCPConnectorList {
        struct Page: Decodable { let servers: [MCPConnector]; let signinAvailable: Bool? }
        let page = try await mcpSend(request("v1/mcp/servers"), as: Page.self)
        return MCPConnectorList(servers: page.servers, signinAvailable: page.signinAvailable ?? false)
    }
    public func mcpCatalog() async throws -> [MCPCatalogEntry] {
        struct Page: Decodable { let data: [MCPCatalogEntry] }
        return try await mcpSend(request("v1/mcp/catalog"), as: Page.self).data
    }
    /// Start account sign-in; open the returned page in the browser.
    /// `inApp`: the page opens in a sign-in sheet that closes on `harness://connector?...`.
    public func startMCPSignIn(_ id: String, inApp: Bool = false) async throws -> URL {
        struct Out: Decodable { let url: String }
        let query = inApp ? [URLQueryItem(name: "client", value: "app")] : []
        let out = try await mcpSend(request("v1/mcp/servers/\(mcpId(id))/signin", method: "POST", query: query), as: Out.self)
        guard let url = URL(string: out.url), url.scheme == "https" || url.scheme == "http" else { throw HarnessError.http(502, "The service returned an unusable sign-in link.") }
        return url
    }
    public func signOutMCP(_ id: String) async throws { _ = try await mcpData(request("v1/mcp/servers/\(mcpId(id))/signin", method: "DELETE")) }
    /// Save a sealed secret that may only be sent to `hosts`. The value is never returned.
    public func putSecret(name: String, value: String, hosts: [String]) async throws {
        let body: [String: MCPValue] = ["value": .string(value), "hosts": .array(hosts.map { .string($0) })]
        _ = try await mcpData(request("v1/me/secrets/\(name)", method: "PUT", body: body))
    }
    public func createMCPConnector(name: String, transport: String, endpoint: String, scope: String, headerName: String = "", secretReference: String = "") async throws -> MCPConnector {
        if !secretReference.isEmpty && !(secretReference.contains("{{secret:") && secretReference.contains("}}")) { throw HarnessError.http(400, "Use a saved secret reference, not a token value.") }
        guard headerName.isEmpty == secretReference.isEmpty else { throw HarnessError.http(400, "Provide both header name and secret reference.") }
        var body: [String: MCPValue] = ["name": .string(name), "transport": .string(transport), "scope": .string(scope), transport == "http" ? "url" : "command": .string(endpoint)]
        if !headerName.isEmpty { body["headers"] = .object([headerName: .string(secretReference)]) }
        return try await mcpSend(request("v1/mcp/servers", method: "POST", body: body))
    }
    public func setMCPConnector(_ id: String, enabled: Bool) async throws -> MCPConnector {
        try await mcpSend(request("v1/mcp/servers/\(mcpId(id))", method: "PATCH", body: ["enabled": enabled]))
    }
    public func refreshMCPConnector(_ id: String) async throws -> MCPConnector { try await mcpSend(request("v1/mcp/servers/\(mcpId(id))/refresh", method: "POST")) }
    public func deleteMCPConnector(_ id: String) async throws { _ = try await mcpData(request("v1/mcp/servers/\(mcpId(id))", method: "DELETE")) }
    public func mcpSkills(server: String, cursor: String? = nil) async throws -> MCPSkillPage {
        try await mcpSend(request("v1/mcp/servers/\(mcpId(server))/skills", query: cursor.map { [.init(name: "cursor", value: $0)] } ?? []))
    }
    public func readMCPSkill(server: String, uri: String, resource: String? = nil) async throws -> MCPSkillRead {
        var query = [URLQueryItem(name: "uri", value: uri)]; if let resource { query.append(.init(name: "resource", value: resource)) }
        return try await mcpSend(request("v1/mcp/servers/\(mcpId(server))/skills/read", query: query))
    }
    public func downloadMCPFile(_ id: String) async throws -> Data { try await mcpData(request("v1/files/\(mcpId(id))/content", accept: "application/octet-stream"), limit: 25 * 1024 * 1024) }
    public func uploadMCPFile(_ data: Data, filename: String) async throws -> FileInfo {
        guard data.count <= 25 * 1024 * 1024 else { throw HarnessError.http(413, "Files can be at most 25 MiB.") }
        let name = filename.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || ["\"", "\\", "/"].contains(String($0)) ? "_" : String($0) }.joined()
        let boundary = "harness-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body.append(data); body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var req = try request("v1/mcp/files", method: "POST", headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"])
        req.httpBody = body
        // FileInfo uses explicit snake-case CodingKeys, unlike MCP models.
        return try JSONDecoder().decode(FileInfo.self, from: await mcpData(req))
    }
}
