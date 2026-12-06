import Foundation

// Chat- and project-level context: pinned knowledge, custom instructions,
// the project codebase diagram, project integrations, and Claude/Codex sign-in.

/// A file or knowledge base pinned to a chat or a project.
public struct ContextPin: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// "file" or "knowledge"
    public var type: String
    public var refId: String
    public var name: String?
    public var status: String?
    public var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, type, name, status
        case refId = "ref_id", createdAt = "created_at"
    }
}

/// Where context lives.
public enum ContextOwner: Hashable, Sendable {
    case chat(String)
    case project(String)
    var path: String {
        switch self {
        case .chat(let id): "v1/conversations/\(id)/knowledge"
        case .project(let id): "v1/projects/\(id)/knowledge"
        }
    }
}

public struct Instructions: Codable, Sendable {
    public var instructions: String
    public var maxChars: Int
    /// "standard" or "off": the document set new projects start with.
    public var newProjectDocuments: String?
    public var standardDocuments: [ProjectDocument]?
    enum CodingKeys: String, CodingKey {
        case instructions, maxChars = "max_chars"
        case newProjectDocuments = "new_project_documents", standardDocuments = "standard_documents"
    }
}

// MARK: Code graph

public struct CodeFile: Codable, Hashable, Sendable {
    public var path: String
    public var lang: String
    public var lines: Int
}

public struct CodeEdge: Codable, Hashable, Sendable {
    public var from: String
    public var to: String
}

public struct CodeGraph: Codable, Sendable {
    public var rootName: String
    public var dirs: [String]
    public var files: [CodeFile]
    public var edges: [CodeEdge]
    public var truncated: Bool
    enum CodingKeys: String, CodingKey { case dirs, files, edges, truncated, rootName = "root_name" }
}

public struct CodeGraphResponse: Codable, Sendable {
    public var graph: CodeGraph?
    public var scannedAt: String?
    enum CodingKeys: String, CodingKey { case graph, scannedAt = "scanned_at" }
}

// MARK: Project integrations

public struct ProjectSkill: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var category: String
    public var description: String
    /// "project" (assigned to this project) or "all" (every project)
    public var scope: String
}

public struct ProjectConnector: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var transport: String
    public var global: Bool
    public var toolCount: Int
    public var lastError: String?
    public var scope: String
    enum CodingKeys: String, CodingKey {
        case id, name, transport, global, scope
        case toolCount = "tool_count", lastError = "last_error"
    }
}

public struct ProjectIntegrations: Codable, Sendable {
    public var skills: [ProjectSkill]
    public var connectors: [ProjectConnector]
}

// MARK: Coding agents (Claude Code, Codex)

public struct ProviderLogin: Codable, Hashable, Sendable {
    public var active: Bool
    public var screen: String
    public var urls: [String]
    public var code: String?
}

public struct ProviderStatus: Codable, Hashable, Identifiable, Sendable {
    public var provider: String
    /// "claude" for the main account, "claude.work" for a named one; use it in every provider call.
    public var key: String?
    /// "main" or the name given when the account was added.
    public var account: String?
    /// The server can install this CLI into the workspace when it's missing (Kimi).
    public var installable: Bool?
    public var installed: Bool
    public var version: String?
    public var signedIn: Bool
    public var detail: String?
    public var login: ProviderLogin?
    /// Display name and the plan it uses, sent by the server ("Kimi", "Kimi membership").
    public var name: String?
    public var plan: String?
    public var id: String { key ?? provider }
    public var isMainAccount: Bool { (account ?? "main") == "main" }
    public var providerName: String {
        if let name, !name.isEmpty { return name }
        return ["claude": "Claude", "codex": "Codex", "kimi": "Kimi"][provider] ?? provider.capitalized
    }
    public var displayName: String { isMainAccount ? providerName : "\(providerName) · \(account ?? "")" }
    enum CodingKeys: String, CodingKey {
        case provider, installed, version, detail, login, name, plan, account, installable
        case key = "id"
        case signedIn = "signed_in"
    }
}

extension HarnessClient {
    // Pinned knowledge

    public func pins(_ owner: ContextOwner) async throws -> [ContextPin] {
        try await send(request(owner.path), as: DataList<ContextPin>.self).data
    }

    /// `type`: "file" or "knowledge".
    public func pin(_ owner: ContextOwner, type: String, id: String) async throws -> [ContextPin] {
        struct B: Encodable { let type: String; let id: String }
        return try await send(request(owner.path, method: "POST", body: B(type: type, id: id)), as: DataList<ContextPin>.self).data
    }

    public func unpin(_ owner: ContextOwner, pinId: String) async throws {
        try await sendEmpty(request("\(owner.path)/\(pinId)", method: "DELETE"))
    }

    // Instructions

    public func instructions() async throws -> Instructions {
        try await send(request("v1/me/instructions"))
    }

    public func setInstructions(_ text: String) async throws -> Instructions {
        struct B: Encodable { let instructions: String }
        return try await send(request("v1/me/instructions", method: "PUT", body: B(instructions: text)))
    }

    /// Sets the document set new projects start with: "standard" or "off".
    public func setNewProjectDocuments(_ mode: String) async throws -> Instructions {
        struct B: Encodable { let new_project_documents: String }
        return try await send(request("v1/me/instructions", method: "PUT", body: B(new_project_documents: mode)))
    }

    // Codebase diagram and integrations

    public func codeGraph(projectId: String) async throws -> CodeGraphResponse {
        try await send(request("v1/projects/\(projectId)/codegraph"))
    }

    public func scanProject(_ projectId: String) async throws -> CodeGraphResponse {
        try await send(request("v1/projects/\(projectId)/scan", method: "POST"))
    }

    public func projectIntegrations(_ projectId: String) async throws -> ProjectIntegrations {
        try await send(request("v1/projects/\(projectId)/integrations"))
    }

    // Claude Code / Codex sign-in in the workspace runtime

    public func codingAgents() async throws -> [ProviderStatus] {
        try await send(request("v1/providers"), as: DataList<ProviderStatus>.self).data
    }

    public func codingAgent(_ name: String) async throws -> ProviderStatus {
        try await send(request("v1/providers/\(name)"))
    }

    public func startProviderLogin(_ name: String) async throws -> ProviderStatus {
        try await send(request("v1/providers/\(name)/login", method: "POST"))
    }

    /// Type one line (e.g. the code shown after the browser step) into the sign-in.
    public func sendProviderLogin(_ name: String, text: String) async throws -> ProviderStatus {
        struct B: Encodable { let text: String }
        return try await send(request("v1/providers/\(name)/login/input", method: "POST", body: B(text: text)))
    }

    /// `key`: enter, up, down or escape (for menus in the sign-in screen).
    public func sendProviderKey(_ name: String, key: String) async throws -> ProviderStatus {
        struct B: Encodable { let key: String }
        return try await send(request("v1/providers/\(name)/login/input", method: "POST", body: B(key: key)))
    }

    public func cancelProviderLogin(_ name: String) async throws -> ProviderStatus {
        try await send(request("v1/providers/\(name)/login", method: "DELETE"))
    }

    public func providerLogout(_ name: String) async throws -> ProviderStatus {
        try await send(request("v1/providers/\(name)/logout", method: "POST"))
    }

    /// Add another account of the same subscription ("work"); sign in to it next.
    public func addSubscriptionAccount(_ provider: String, label: String) async throws -> ProviderStatus {
        struct B: Encodable { let label: String }
        return try await send(request("v1/providers/\(provider)/accounts", method: "POST", body: B(label: label)))
    }

    /// Sign a named account out and remove it ("claude.work").
    public func removeSubscriptionAccount(_ id: String) async throws {
        struct Deleted: Decodable { let deleted: Bool }
        _ = try await send(request("v1/providers/\(id)", method: "DELETE"), as: Deleted.self)
    }

    /// Install a subscription's CLI into the workspace (Kimi).
    public func installSubscription(_ provider: String) async throws -> ProviderStatus {
        try await send(request("v1/providers/\(provider)/install", method: "POST"))
    }
}
