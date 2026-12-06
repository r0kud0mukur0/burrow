import Foundation

// MARK: - Groups and access grants

/// A group as an admin sees it: the full member list.
public struct WorkspaceGroup: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var members: [String]
    public var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, name, description, members
        case createdAt = "created_at"
    }
}

/// A group as any signed-in user sees it, with their own membership.
public struct GroupSummary: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var member: Bool
}

/// A read or write grant on a preset, prompt or knowledge base.
public struct Grant: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var resourceType: String
    public var resourceId: String
    public var principalType: String
    public var principalId: String
    public var principalName: String?
    public var permission: String
    public var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, permission
        case resourceType = "resource_type"
        case resourceId = "resource_id"
        case principalType = "principal_type"
        case principalId = "principal_id"
        case principalName = "principal_name"
        case createdAt = "created_at"
    }
}

public struct GroupPatch: Encodable, Sendable {
    public var name: String?
    public var description: String?
    public init(name: String? = nil, description: String? = nil) {
        self.name = name; self.description = description
    }
}

public struct GrantRequest: Encodable, Sendable {
    public var resourceType: String
    public var resourceId: String
    public var principalType: String
    public var principalId: String
    public var permission: String
    public init(resourceType: String, resourceId: String, principalType: String,
                principalId: String, permission: String = "read") {
        self.resourceType = resourceType; self.resourceId = resourceId
        self.principalType = principalType; self.principalId = principalId
        self.permission = permission
    }
    enum CodingKeys: String, CodingKey {
        case resourceType = "resource_type"
        case resourceId = "resource_id"
        case principalType = "principal_type"
        case principalId = "principal_id"
        case permission
    }
}

extension HarnessClient {
    /// Groups visible to any signed-in user, to pick share targets.
    public func groups() async throws -> [GroupSummary] {
        try await send(request("v1/groups"), as: DataList<GroupSummary>.self).data
    }

    public func adminGroups() async throws -> [WorkspaceGroup] {
        try await send(request("v1/admin/groups"), as: DataList<WorkspaceGroup>.self).data
    }

    public func adminCreateGroup(name: String, description: String = "") async throws -> WorkspaceGroup {
        struct B: Encodable { let name, description: String }
        return try await send(request("v1/admin/groups", method: "POST",
                                      body: B(name: name, description: description)))
    }

    public func adminUpdateGroup(_ id: String, _ patch: GroupPatch) async throws -> WorkspaceGroup {
        try await send(request("v1/admin/groups/\(id)", method: "PATCH", body: patch))
    }

    public func adminDeleteGroup(_ id: String) async throws {
        try await sendEmpty(request("v1/admin/groups/\(id)", method: "DELETE"))
    }

    /// Replaces the whole member set; users not in `userIds` leave the group.
    public func adminSetGroupMembers(_ id: String, userIds: [String]) async throws -> WorkspaceGroup {
        struct B: Encodable { let user_ids: [String] }
        return try await send(request("v1/admin/groups/\(id)/members", method: "PUT",
                                      body: B(user_ids: userIds)))
    }

    /// Owner or admin. Knowledge bases are read-only.
    public func grants(resourceType: String, resourceId: String) async throws -> [Grant] {
        try await send(request("v1/grants", query: [
            .init(name: "resource_type", value: resourceType),
            .init(name: "resource_id", value: resourceId),
        ]), as: DataList<Grant>.self).data
    }

    public func createGrant(_ input: GrantRequest) async throws -> Grant {
        try await send(request("v1/grants", method: "POST", body: input))
    }

    public func deleteGrant(_ id: String) async throws {
        try await sendEmpty(request("v1/grants/\(id)", method: "DELETE"))
    }
}
