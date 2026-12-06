import Foundation

// MARK: - Admin: user management and audit

public struct AdminUser: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var email: String
    public var name: String
    public var role: String
    public var disabled: Bool
    public var mustChangePassword: Bool?
    public var placeholder: Bool?
    public var googleLinked: Bool?
    public var lastLoginAt: String?
    public var messages30d: Int?
    public var tokens30d: Int?
    public var conversations: Int?
    public var isAdmin: Bool { role == "admin" }

    enum CodingKeys: String, CodingKey {
        case id, email, name, role, disabled, placeholder, conversations
        case mustChangePassword = "must_change_password"
        case googleLinked = "google_linked"
        case lastLoginAt = "last_login_at"
        case messages30d = "messages_30d"
        case tokens30d = "tokens_30d"
    }

    public var status: String {
        if disabled { return "Disabled" }
        if placeholder == true { return "Imported, not signed in" }
        if mustChangePassword == true { return "Temporary password" }
        return "Active"
    }
}

public struct AuditEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var actorId: String?
    public var actorEmail: String?
    public var action: String
    public var targetUserId: String?
    public var targetEmail: String?
    /// Changed fields as `[before, after]` pairs, or flags such as `generated_password`.
    public var detail: MCPValue?
    public var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, action, detail
        case actorId = "actor_id"
        case actorEmail = "actor_email"
        case targetUserId = "target_user_id"
        case targetEmail = "target_email"
        case createdAt = "created_at"
    }
}

/// Fields to change; nil fields are left out of the PATCH body.
public struct AdminUserPatch: Encodable, Sendable {
    public var name: String?
    public var email: String?
    public var role: String?
    public var disabled: Bool?
    public var mustChangePassword: Bool?
    public init(name: String? = nil, email: String? = nil, role: String? = nil, disabled: Bool? = nil,
                mustChangePassword: Bool? = nil) {
        self.name = name; self.email = email; self.role = role; self.disabled = disabled
        self.mustChangePassword = mustChangePassword
    }
    enum CodingKeys: String, CodingKey {
        case name, email, role, disabled
        case mustChangePassword = "must_change_password"
    }
}

extension HarnessClient {
    public func adminUsers(search: String? = nil) async throws -> [AdminUser] {
        var q: [URLQueryItem] = []
        if let search, !search.isEmpty { q.append(.init(name: "q", value: search)) }
        return try await send(request("v1/admin/users", query: q), as: DataList<AdminUser>.self).data
    }

    /// `password: nil` lets the server generate one; it comes back (once) as the second value.
    public func adminCreateUser(email: String, name: String, role: String, password: String?,
                                mustChange: Bool) async throws -> (AdminUser, String?) {
        struct B: Encodable { let email, name, role: String; let password: String?; let must_change_password: Bool }
        struct R: Decodable { let user: AdminUser; let password: String? }
        let r = try await send(request("v1/admin/users", method: "POST",
                                       body: B(email: email, name: name, role: role, password: password,
                                               must_change_password: mustChange)), as: R.self)
        return (r.user, r.password)
    }

    public func adminUpdateUser(_ id: String, _ patch: AdminUserPatch) async throws -> AdminUser {
        try await send(request("v1/admin/users/\(id)", method: "PATCH", body: patch))
    }

    /// Returns the generated password, or nil when `password` was given (204).
    public func adminResetPassword(_ id: String, password: String?, mustChange: Bool) async throws -> String? {
        struct B: Encodable { let password: String?; let must_change_password: Bool }
        struct R: Decodable { let password: String? }
        return try await sendOptional(request("v1/admin/users/\(id)/password", method: "POST",
                                              body: B(password: password, must_change_password: mustChange)),
                                      as: R.self)?.password
    }

    public func adminDeleteUser(_ id: String) async throws {
        try await sendEmpty(request("v1/admin/users/\(id)", method: "DELETE"))
    }

    public func adminAudit(limit: Int = 100) async throws -> [AuditEntry] {
        try await send(request("v1/admin/audit", query: [.init(name: "limit", value: String(limit))]),
                       as: DataList<AuditEntry>.self).data
    }

    /// Change your own password; also clears a temporary one set by an admin.
    public func changePassword(current: String, new: String) async throws {
        struct B: Encodable { let current: String; let new: String }
        try await sendEmpty(request("v1/me/password", method: "POST", body: B(current: current, new: new)))
    }
}
