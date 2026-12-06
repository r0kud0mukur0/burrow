import Foundation

public struct ProjectExecution: Codable, Hashable, Sendable {
    public var state: String
    public var reason: String?
}

public struct ProjectAccess: Codable, Hashable, Sendable {
    public var role: String
    public var visibility: String
    public var canCreateChat: Bool
    public var canManageMembers: Bool
    public var canExecute: Bool
    enum CodingKeys: String, CodingKey { case role, visibility; case canCreateChat = "can_create_chat", canManageMembers = "can_manage_members", canExecute = "can_execute" }
}

public struct Project: Codable, Hashable, Identifiable, Sendable {
    public var access: ProjectAccess? = nil
    public var id: String
    public var name: String
    public var kind: String
    public var workspaceRoot: String
    public var agentSessionId: String?
    public var archived: Bool
    public var revision: Int
    public var mapFreshness: String
    public var createdAt: String
    public var updatedAt: String
    public var execution: ProjectExecution
    /// Custom instructions added to every chat in the project.
    public var instructions: String? = nil
    /// The documents Burrow keeps current in this project.
    public var documentSet: DocumentSet? = nil
    enum CodingKeys: String, CodingKey {
        case id, name, kind, archived, revision, execution, access, instructions
        case documentSet = "document_set"
        case workspaceRoot = "workspace_root", agentSessionId = "agent_session_id"
        case mapFreshness = "map_freshness", createdAt = "created_at", updatedAt = "updated_at"
    }
}

public struct ProjectDocument: Codable, Hashable, Sendable {
    public var path: String
    public var purpose: String
    public init(path: String, purpose: String = "") { self.path = path; self.purpose = purpose }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        purpose = try c.decodeIfPresent(String.self, forKey: .purpose) ?? ""
    }
}

/// "standard" is Burrow's default set, "custom" a list the person writes,
/// "off" means Burrow manages no documents in the project.
public struct DocumentSet: Codable, Hashable, Sendable {
    public var mode: String
    public var documents: [ProjectDocument]?
    public init(mode: String, documents: [ProjectDocument]? = nil) { self.mode = mode; self.documents = documents }
}

public struct ProjectCapability: Codable, Hashable, Sendable {
    public var available: Bool
    public var reason: String?
}

public struct ProjectCapabilities: Codable, Hashable, Sendable {
    public var sandbox: ProjectCapability
    public var agent: ProjectCapability
}

public struct ProjectPage: Decodable, Sendable {
    public var data: [Project]
    public var nextBefore: String?
    public var capabilities: ProjectCapabilities
    enum CodingKeys: String, CodingKey { case data, capabilities; case nextBefore = "next_before" }
}

public struct ProjectEvidence: Codable, Hashable, Sendable {
    public var source: String
    public var messageId: String?
    public var runId: String?
    public var observedAt: String
    public var tool: String?
    public var contentHash: String?
    enum CodingKeys: String, CodingKey {
        case source, tool
        case messageId = "message_id", runId = "run_id", observedAt = "observed_at", contentHash = "content_hash"
    }
}

public struct ProjectNode: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var projectId: String
    public var kind: String
    public var label: String
    public var description: String
    public var path: String?
    public var basis: String
    public var evidence: ProjectEvidence
    public var freshness: String
    public var updatedAt: String
    enum CodingKeys: String, CodingKey {
        case id, kind, label, description, path, basis, evidence, freshness
        case projectId = "project_id", updatedAt = "updated_at"
    }
}

public struct ProjectEdge: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var projectId: String
    public var fromId: String
    public var toId: String
    public var kind: String
    public var basis: String
    public var note: String
    public var evidence: ProjectEvidence
    public var freshness: String
    public var updatedAt: String
    enum CodingKeys: String, CodingKey {
        case id, kind, basis, note, evidence, freshness
        case projectId = "project_id", fromId = "from_id", toId = "to_id", updatedAt = "updated_at"
    }
}

public struct ProjectMap: Decodable, Sendable {
    public var project: Project
    public var nodes: [ProjectNode]
    public var edges: [ProjectEdge]
    public var complete: Bool
}

/// Only user-editable metadata. Observed evidence is assigned by the server.
public struct ProjectNodeDraft: Encodable, Equatable, Sendable {
    public var id: String
    public var kind: String
    public var label: String
    public var description: String
    public var path: String?
    public var basis: String
    public init(id: String = UUID().uuidString, kind: String = "feature", label: String = "", description: String = "", path: String? = nil, basis: String = "declared") {
        self.id = id; self.kind = kind; self.label = label; self.description = description; self.path = path; self.basis = basis
    }
    public init(_ node: ProjectNode) {
        self.init(id: node.id, kind: node.kind, label: node.label, description: node.description, path: node.path,
                  basis: node.basis == "inferred" ? "inferred" : "declared")
    }
}

public struct ProjectEdgeDraft: Encodable, Equatable, Sendable {
    public var id: String
    public var fromId: String
    public var toId: String
    public var kind: String
    public var basis: String
    public var note: String
    public init(id: String = UUID().uuidString, fromId: String = "", toId: String = "", kind: String = "depends_on", basis: String = "declared", note: String = "") {
        self.id = id; self.fromId = fromId; self.toId = toId; self.kind = kind; self.basis = basis; self.note = note
    }
    public init(_ edge: ProjectEdge) {
        self.init(id: edge.id, fromId: edge.fromId, toId: edge.toId, kind: edge.kind,
                  basis: edge.basis == "inferred" ? "inferred" : "declared", note: edge.note)
    }
    enum CodingKeys: String, CodingKey {
        case id, kind, basis, note
        case fromId = "from_id", toId = "to_id"
    }
}

public struct ProjectMapPatch: Encodable, Sendable {
    public var expectedRevision: Int
    public var upsertNodes: [ProjectNodeDraft]
    public var deleteNodeIds: [String]
    public var upsertEdges: [ProjectEdgeDraft]
    public var deleteEdgeIds: [String]
    public init(expectedRevision: Int, upsertNodes: [ProjectNodeDraft] = [], deleteNodeIds: [String] = [], upsertEdges: [ProjectEdgeDraft] = [], deleteEdgeIds: [String] = []) {
        self.expectedRevision = expectedRevision; self.upsertNodes = upsertNodes; self.deleteNodeIds = deleteNodeIds
        self.upsertEdges = upsertEdges; self.deleteEdgeIds = deleteEdgeIds
    }
    enum CodingKeys: String, CodingKey {
        case expectedRevision = "expected_revision", upsertNodes = "upsert_nodes", deleteNodeIds = "delete_node_ids"
        case upsertEdges = "upsert_edges", deleteEdgeIds = "delete_edge_ids"
    }
}

public struct ProjectImpact: Decodable, Sendable {
    public var projectId: String
    public var revision: Int
    public var nodeIds: [String]
    public var edges: [ProjectEdge]
    public var truncated: Bool
    public var incomplete: Bool
    public var freshness: String
    enum CodingKeys: String, CodingKey {
        case revision, edges, truncated, incomplete, freshness
        case projectId = "project_id", nodeIds = "node_ids"
    }
}

extension HarnessClient {
    public func projects(before: String? = nil, archived: Bool = false, limit: Int = 50) async throws -> ProjectPage {
        var query = [URLQueryItem(name: "archived", value: String(archived)), .init(name: "limit", value: String(min(200, max(1, limit))))]
        if let before { query.append(.init(name: "before", value: before)) }
        return try await send(request("v1/projects", query: query))
    }
    public func project(_ id: String) async throws -> Project { try await send(request("v1/projects/\(id)")) }
    public func createProject(name: String, kind: String, agentSessionId: String? = nil) async throws -> Project {
        struct Body: Encodable { let name, kind: String; let agent_session_id: String? }
        return try await send(request("v1/projects", method: "POST", body: Body(name: name, kind: kind, agent_session_id: agentSessionId)))
    }
    public func updateProject(_ id: String, expectedRevision: Int, name: String? = nil, archived: Bool? = nil, instructions: String? = nil, documentSet: DocumentSet? = nil) async throws -> Project {
        struct Body: Encodable { let expected_revision: Int; let name: String?; let archived: Bool?; let instructions: String?; let document_set: DocumentSet? }
        return try await send(request("v1/projects/\(id)", method: "PATCH", body: Body(expected_revision: expectedRevision, name: name, archived: archived, instructions: instructions, document_set: documentSet)))
    }
    public func projectConversations(_ id: String, before: String? = nil, archived: Bool = false) async throws -> ConversationPage {
        var query = [URLQueryItem(name: "limit", value: "50"), .init(name: "archived", value: String(archived))]
        if let before { query.append(.init(name: "before", value: before)) }
        return try await send(request("v1/projects/\(id)/conversations", query: query))
    }
    public func createProjectConversation(_ id: String, model: String?) async throws -> Conversation {
        struct Body: Encodable { let project_id: String; let model: String? }
        return try await send(request("v1/conversations", method: "POST", body: Body(project_id: id, model: model)))
    }
    public func projectMap(_ id: String) async throws -> ProjectMap { try await send(request("v1/projects/\(id)/map")) }
    public func updateProjectMap(_ id: String, _ patch: ProjectMapPatch) async throws -> ProjectMap {
        try await send(request("v1/projects/\(id)/map", method: "PATCH", body: patch))
    }
    public func projectImpact(_ id: String, nodeId: String, limit: Int = 100) async throws -> ProjectImpact {
        try await send(request("v1/projects/\(id)/impact", query: [.init(name: "node_id", value: nodeId), .init(name: "limit", value: String(min(200, max(1, limit))))]))
    }
}

public struct ProjectMember: Decodable, Identifiable, Sendable {
    public var userId:String
    public var email:String
    public var name:String
    public var visibility:String
    public var conversationIds:[String]
    public var id:String { userId }
    enum CodingKeys:String,CodingKey {case email,name,visibility;case userId="user_id",conversationIds="conversation_ids"}
}
public struct ProjectMembers: Decodable, Sendable {
    public var data:[ProjectMember]
    public var access:ProjectAccess
}
extension HarnessClient {
    public func projectMembers(_ id:String) async throws -> ProjectMembers {try await send(request("v1/projects/\(id)/members"))}
    public func shareProject(_ id:String,email:String,visibility:String,conversationIds:[String]) async throws {
        struct Body:Encodable {let email:String;let visibility:String;let conversation_ids:[String]}
        let _: ProjectMembers = try await send(request("v1/projects/\(id)/members",method:"POST",body:Body(email:email,visibility:visibility,conversation_ids:conversationIds)))
    }
    public func removeProjectMember(_ id:String,userId:String) async throws {try await sendEmpty(request("v1/projects/\(id)/members/\(userId)",method:"DELETE"))}
}

/// Counts from `GET /v1/projects/{id}/delete-preview` (owner only), shown before deleting a project.
public struct ProjectDeletePreview: Decodable, Hashable, Sendable {
    public var projectId: String
    public var name: String
    public var archived: Bool
    public var chats: Int
    public var artifacts: Int
    public var goals: Int
    public var knowledge: Int
    public var members: Int
    public var activeRuns: Int
    enum CodingKeys: String, CodingKey {
        case name, archived, chats, artifacts, goals, knowledge, members
        case projectId = "project_id", activeRuns = "active_runs"
    }

    /// What deleting does, in plain words, for the chosen chat handling.
    public func summary(deleteChats: Bool) -> [String] {
        func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }
        var gone: [String] = []
        if deleteChats && chats > 0 { gone.append(count(chats, "chat")) }
        if goals > 0 { gone.append(count(goals, "goal")) }
        if knowledge > 0 { gone.append(count(knowledge, "knowledge item")) }
        let list = gone.count < 2 ? gone.joined() : gone.dropLast().joined(separator: ", ") + " and " + gone[gone.count - 1]
        var lines = [gone.isEmpty ? "Deletes the project\u{2019}s instructions and map." : "Deletes \(list), along with the project\u{2019}s instructions and map."]
        if !deleteChats && chats > 0 { lines.append("\(count(chats, "chat")) will move to Chats.") }
        if artifacts > 0 { lines.append("\(count(artifacts, "artifact")) will stay in your Library.") }
        if members > 0 { lines.append(members == 1 ? "1 person will lose access." : "\(members) people will lose access.") }
        return lines
    }

    /// Friendly text for a failed preview or delete.
    public static func failureMessage(_ error: Error) -> String {
        if case HarnessError.http(let status, let message) = error {
            if status == 409 {
                let running = message.localizedCaseInsensitiveContains("in progress") || message.localizedCaseInsensitiveContains("reply")
                return running ? "A chat in this project is still replying. Stop the reply or wait for it to finish, then try again."
                    : "This project isn\u{2019}t archived any more. Archive it again before deleting it."
            }
            if status == 404 { return "This project no longer exists, or only its owner can delete it." }
        }
        return error.localizedDescription
    }
}

/// Result of `DELETE /v1/projects/{id}`.
public struct ProjectDeleteResult: Decodable, Hashable, Sendable {
    public var deleted: Bool
    public var chatsMoved: Int
    public var chatsDeleted: Int
    enum CodingKeys: String, CodingKey { case deleted; case chatsMoved = "chats_moved", chatsDeleted = "chats_deleted" }
}

extension HarnessClient {
    /// What deleting a project would remove. Owner only; others get 404.
    public func deleteProjectPreview(_ id: String) async throws -> ProjectDeletePreview {
        try await send(request("v1/projects/\(id)/delete-preview"))
    }
    /// Permanently delete an archived project. Chats move out of the project unless `deleteChats` is set.
    /// The server answers 409 while the project is active or a reply is running, and 404 for non-owners.
    public func deleteProject(_ id: String, deleteChats: Bool) async throws -> ProjectDeleteResult {
        try await send(request("v1/projects/\(id)", method: "DELETE", query: [.init(name: "chats", value: deleteChats ? "delete" : "move")]))
    }
}
