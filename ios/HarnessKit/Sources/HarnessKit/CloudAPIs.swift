import Foundation

// MARK: - Cloud API connections (per user; the key is sealed on the server and never returned)

/// A service the user can connect, e.g. OpenRouter. `custom` is "Other (OpenAI-compatible)"
/// and has an empty `baseURL`: the user types the address.
public struct CloudAPIPreset: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var baseURL: String

    enum CodingKeys: String, CodingKey {
        case id, name
        case baseURL = "base_url"
    }

    public init(id: String, name: String, baseURL: String) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
    }

    /// True for "Other (OpenAI-compatible)", which needs an address.
    public var needsAddress: Bool { id == "custom" || baseURL.isEmpty }
}

/// One saved connection to a cloud model service.
public struct CloudAPIConnection: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Used in model ids: `api:<slug>/<model>`.
    public var slug: String
    public var name: String
    public var preset: String
    public var baseURL: String
    /// The key's last characters, e.g. "…abcd".
    public var keyHint: String
    /// The models the user kept; they appear in the model list.
    public var models: [String]
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, slug, name, preset, models
        case baseURL = "base_url"
        case keyHint = "key_hint"
        case updatedAt = "updated_at"
    }

    public init(id: String, slug: String, name: String, preset: String, baseURL: String,
                keyHint: String, models: [String], updatedAt: String? = nil) {
        self.id = id
        self.slug = slug
        self.name = name
        self.preset = preset
        self.baseURL = baseURL
        self.keyHint = keyHint
        self.models = models
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        slug = try c.decodeIfPresent(String.self, forKey: .slug) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        preset = try c.decodeIfPresent(String.self, forKey: .preset) ?? "custom"
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        keyHint = try c.decodeIfPresent(String.self, forKey: .keyHint) ?? ""
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    /// The model id the chat and roles use for one of this connection's models.
    public func modelId(_ model: String) -> String { "api:\(slug)/\(model)" }
}

/// `GET /v1/api-connections`.
public struct CloudAPIConnectionList: Codable, Sendable {
    /// False when an admin turned cloud APIs off for this server.
    public var enabled: Bool
    /// False when the server has no secrets key, so it can't store API keys.
    public var keysSupported: Bool
    public var presets: [CloudAPIPreset]
    public var connections: [CloudAPIConnection]

    enum CodingKeys: String, CodingKey {
        case enabled, presets, connections
        case keysSupported = "keys_supported"
    }

    public init(enabled: Bool, keysSupported: Bool, presets: [CloudAPIPreset], connections: [CloudAPIConnection]) {
        self.enabled = enabled
        self.keysSupported = keysSupported
        self.presets = presets
        self.connections = connections
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        keysSupported = try c.decodeIfPresent(Bool.self, forKey: .keysSupported) ?? true
        presets = try c.decodeIfPresent([CloudAPIPreset].self, forKey: .presets) ?? []
        connections = try c.decodeIfPresent([CloudAPIConnection].self, forKey: .connections) ?? []
    }
}

/// `DELETE /v1/api-connections/{id}`: roles that used it and what to fix.
public struct CloudAPIDeletion: Codable, Sendable {
    public var deleted: Bool
    public var rolesUsing: [String]
    public var warnings: [String]

    enum CodingKeys: String, CodingKey {
        case deleted, warnings
        case rolesUsing = "roles_using"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? true
        rolesUsing = try c.decodeIfPresent([String].self, forKey: .rolesUsing) ?? []
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
}

/// `POST /v1/api-connections/{id}/models`: every model the service lists, and the ones kept.
public struct CloudAPIModelDiscovery: Codable, Sendable {
    public var models: [String]
    public var kept: [String]

    public init(models: [String], kept: [String]) {
        self.models = models
        self.kept = kept
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        kept = try c.decodeIfPresent([String].self, forKey: .kept) ?? []
    }

    enum CodingKeys: String, CodingKey { case models, kept }
}

/// `GET/PUT /v1/admin/settings/cloud-apis`.
public struct CloudAPIAdminSettings: Codable, Sendable, Equatable {
    public var enabled: Bool

    public init(enabled: Bool) { self.enabled = enabled }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    enum CodingKeys: String, CodingKey { case enabled }
}

/// The most models one connection can keep (the server's limit).
public let cloudAPIMaxModels = 100

// MARK: - Roles (per user)

/// A named helper the assistant can ask (`@name`): what it's for, optional
/// instructions, and the models to try in order (the first answers, the rest are backups).
public struct AssistantRole: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    /// Lowercase, used as `@name`.
    public var name: String
    /// One line: what it's for (up to 200 characters).
    public var description: String
    /// Optional, up to 4000 characters.
    public var instructions: String
    /// 1–4 entries: `local`, an engine model id, `claude`/`codex[:model][@effort]`,
    /// or `api:<slug>/<model>[@effort]`.
    public var models: [String]
    /// `consult` (give advice) or `work` (work on the current project).
    public var mode: String
    public var position: Int
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case id, name, description, instructions, models, mode, position
        case updatedAt = "updated_at"
    }

    public init(id: String, name: String, description: String = "", instructions: String = "",
                models: [String], mode: String = AssistantRole.consult, position: Int = 0, updatedAt: String? = nil) {
        self.id = id
        self.name = name
        self.description = description
        self.instructions = instructions
        self.models = models
        self.mode = mode
        self.position = position
        self.updatedAt = updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        instructions = try c.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? Self.consult
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }

    public static let consult = "consult"
    public static let work = "work"
    /// The model entry for the local engine's default model.
    public static let localModel = "local"
    public static let maxModels = 4
    public static let maxDescription = 200
    public static let maxInstructions = 4000

    /// Whether `name` is a valid role name: `^[a-z][a-z0-9_-]{0,31}$`.
    public static func isValidName(_ name: String) -> Bool {
        let letters: ClosedRange<Unicode.Scalar> = "a"..."z"
        let digits: ClosedRange<Unicode.Scalar> = "0"..."9"
        let scalars = Array(name.unicodeScalars)
        guard let first = scalars.first, scalars.count <= 32, letters.contains(first) else { return false }
        return scalars.dropFirst().allSatisfy { letters.contains($0) || digits.contains($0) || $0 == "_" || $0 == "-" }
    }
}

/// `GET /v1/roles`.
public struct AssistantRoleList: Codable, Sendable {
    public var roles: [AssistantRole]
    public var warnings: [String]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roles = try c.decodeIfPresent([AssistantRole].self, forKey: .roles) ?? []
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }

    enum CodingKeys: String, CodingKey { case roles, warnings }
}

/// `POST`/`PATCH /v1/roles`: the saved role and anything to fix.
public struct AssistantRoleResult: Codable, Sendable {
    public var role: AssistantRole
    public var warnings: [String]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(AssistantRole.self, forKey: .role)
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }

    enum CodingKeys: String, CodingKey { case role, warnings }
}

/// `DELETE /v1/roles/{id}`.
public struct AssistantRoleDeletion: Codable, Sendable {
    public var deleted: Bool
    public var warnings: [String]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? true
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }

    enum CodingKeys: String, CodingKey { case deleted, warnings }
}

/// Fields to change on a role; nil leaves a field as it is.
public struct AssistantRolePatch: Encodable, Sendable {
    public var name: String?
    public var description: String?
    public var instructions: String?
    public var models: [String]?
    public var mode: String?
    public var position: Int?

    public init(name: String? = nil, description: String? = nil, instructions: String? = nil,
                models: [String]? = nil, mode: String? = nil, position: Int? = nil) {
        self.name = name
        self.description = description
        self.instructions = instructions
        self.models = models
        self.mode = mode
        self.position = position
    }
}

// MARK: - Endpoints

extension HarnessClient {
    public func cloudAPIConnections() async throws -> CloudAPIConnectionList {
        try await send(request("v1/api-connections"))
    }

    /// Add a connection. `baseURL` is required for the `custom` preset.
    public func createCloudAPIConnection(preset: String, name: String?, baseURL: String?,
                                         apiKey: String, models: [String] = []) async throws -> CloudAPIConnection {
        struct B: Encodable {
            let name: String?
            let preset: String
            let base_url: String?
            let api_key: String
            let models: [String]
        }
        return try await send(request("v1/api-connections", method: "POST",
                                      body: B(name: name, preset: preset, base_url: baseURL, api_key: apiKey, models: models)))
    }

    /// Change a connection; nil fields stay as they are. `apiKey` replaces the key.
    public func updateCloudAPIConnection(id: String, name: String? = nil, baseURL: String? = nil,
                                         apiKey: String? = nil, models: [String]? = nil) async throws -> CloudAPIConnection {
        struct B: Encodable {
            let name: String?
            let base_url: String?
            let api_key: String?
            let models: [String]?
        }
        return try await send(request("v1/api-connections/\(id)", method: "PATCH",
                                      body: B(name: name, base_url: baseURL, api_key: apiKey, models: models)))
    }

    public func deleteCloudAPIConnection(id: String) async throws -> CloudAPIDeletion {
        try await send(request("v1/api-connections/\(id)", method: "DELETE"))
    }

    /// Ask the service which models it offers (can be thousands).
    public func discoverCloudAPIModels(id: String) async throws -> CloudAPIModelDiscovery {
        try await send(request("v1/api-connections/\(id)/models", method: "POST"))
    }

    public func cloudAPIAdminSettings() async throws -> CloudAPIAdminSettings {
        try await send(request("v1/admin/settings/cloud-apis"))
    }

    public func updateCloudAPIAdminSettings(enabled: Bool) async throws -> CloudAPIAdminSettings {
        try await send(request("v1/admin/settings/cloud-apis", method: "PUT", body: CloudAPIAdminSettings(enabled: enabled)))
    }

    public func roles() async throws -> AssistantRoleList {
        try await send(request("v1/roles"))
    }

    public func createRole(name: String, description: String, instructions: String,
                           models: [String], mode: String) async throws -> AssistantRoleResult {
        struct B: Encodable {
            let name: String
            let description: String
            let instructions: String
            let models: [String]
            let mode: String
        }
        return try await send(request("v1/roles", method: "POST",
                                      body: B(name: name, description: description, instructions: instructions, models: models, mode: mode)))
    }

    public func updateRole(id: String, _ patch: AssistantRolePatch) async throws -> AssistantRoleResult {
        try await send(request("v1/roles/\(id)", method: "PATCH", body: patch))
    }

    public func deleteRole(id: String) async throws -> AssistantRoleDeletion {
        try await send(request("v1/roles/\(id)", method: "DELETE"))
    }
}
