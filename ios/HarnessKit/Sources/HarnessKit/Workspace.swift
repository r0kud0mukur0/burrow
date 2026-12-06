import Foundation

// MARK: - Folders, prompts, presets, sharing

public struct Folder: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var parentId: String?
    public var name: String
    /// The sidebar disclosure state stored on the server.
    public var expanded: Bool
    public var createdAt: String?
    public var updatedAt: String?
    enum CodingKeys: String, CodingKey {
        case id, name, expanded
        case parentId = "parent_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct Prompt: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var command: String
    public var title: String
    public var content: String
    public var tags: [String]?
    public var owned: Bool
    public var ownerName: String?
    public var createdAt: String?
    public var updatedAt: String?
    enum CodingKeys: String, CodingKey {
        case id, command, title, content, tags, owned
        case ownerName = "owner_name"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct Preset: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var baseModel: String
    public var systemPrompt: String?
    /// Known sampling parameters only; the server rejects unknown keys.
    public var params: MCPValue?
    public var owned: Bool
    public var ownerName: String?
    public var createdAt: String?
    public var updatedAt: String?
    enum CodingKeys: String, CodingKey {
        case id, name, description, params, owned
        case baseModel = "base_model"
        case systemPrompt = "system_prompt"
        case ownerName = "owner_name"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct Share: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var conversationId: String
    public var token: String
    public var url: String
    public var title: String?
    public var createdAt: String?
    public var updatedAt: String
    enum CodingKeys: String, CodingKey {
        case id, token, url, title
        case conversationId = "conversation_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// One tag with the number of visible chats carrying it.
public struct TagCount: Codable, Hashable, Identifiable, Sendable {
    public var tag: String
    public var count: Int
    public var id: String { tag }
}

/// An owner-only prompt revision. Newest first from the server.
public struct PromptVersion: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var content: String
    public var note: String
    public var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, title, content, note
        case createdAt = "created_at"
    }
}

/// PATCH /v1/folders/{id}: `parent` distinguishes "leave it" from "move to top level".
public enum FolderParent: Sendable, Equatable {
    case unchanged
    case none
    case folder(String)
}

public struct FolderPatch: Encodable, Sendable {
    public var name: String?
    public var parent: FolderParent
    public var expanded: Bool?
    public init(name: String? = nil, parent: FolderParent = .unchanged, expanded: Bool? = nil) {
        self.name = name; self.parent = parent; self.expanded = expanded
    }
    enum CodingKeys: String, CodingKey { case name, expanded, parentId = "parent_id" }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(expanded, forKey: .expanded)
        switch parent {
        case .unchanged: break
        case .none: try c.encodeNil(forKey: .parentId)
        case .folder(let id): try c.encode(id, forKey: .parentId)
        }
    }
}

public struct PromptPatch: Encodable, Sendable {
    public var command: String?
    public var title: String?
    public var content: String?
    public var tags: [String]?
    public var note: String?
    public init(command: String? = nil, title: String? = nil, content: String? = nil,
                tags: [String]? = nil, note: String? = nil) {
        self.command = command; self.title = title; self.content = content; self.tags = tags; self.note = note
    }
}

public struct PresetPatch: Encodable, Sendable {
    public var name: String?
    public var description: String?
    public var baseModel: String?
    /// An empty string clears the stored system prompt.
    public var systemPrompt: String?
    public var params: [String: MCPValue]?
    public init(name: String? = nil, description: String? = nil, baseModel: String? = nil,
                systemPrompt: String? = nil, params: [String: MCPValue]? = nil) {
        self.name = name; self.description = description; self.baseModel = baseModel
        self.systemPrompt = systemPrompt; self.params = params
    }
    enum CodingKeys: String, CodingKey {
        case name, description, params
        case baseModel = "base_model"
        case systemPrompt = "system_prompt"
    }
}

public struct Providers: Codable, Sendable {
    public var password: Bool
    public var google: Bool
    /// Older servers leave this out.
    public var apple: Bool?
}

struct DataList<T: Decodable>: Decodable { let data: [T] }

/// A one-field body that keeps an explicit `null` (synthesized Encodable omits nil).
struct NullablePatch: Encodable {
    let key: String
    let value: String?
    struct K: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        try c.encode(value, forKey: K(stringValue: key))
    }
}

extension HarnessClient {
    // MARK: Google sign-in

    public static let oauthRedirect = "harness://oauth/callback"

    public func providers() async throws -> Providers { try await send(request("v1/auth/providers")) }

    /// `GET /oauth/authorize` for `ASWebAuthenticationSession` (PKCE S256).
    public func googleAuthorizeURL(state: String, codeChallenge: String, deviceName: String, invite: String?) -> URL {
        var comps = URLComponents(url: credentials.baseURL.appending(path: "oauth/authorize"), resolvingAgainstBaseURL: false)!
        var q: [URLQueryItem] = [
            .init(name: "provider", value: "google"),
            .init(name: "client_id", value: "ios"),
            .init(name: "redirect_uri", value: Self.oauthRedirect),
            .init(name: "state", value: state),
            .init(name: "code_challenge", value: codeChallenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "device_name", value: deviceName),
        ]
        if let invite, !invite.isEmpty { q.append(.init(name: "invite", value: invite)) }
        comps.queryItems = q
        return comps.url!
    }

    /// `POST /v1/auth/apple`: trade Apple's identity token (and one-time code) for a device session.
    public func appleSignIn(identityToken: String, nonce: String, authorizationCode: String?, name: String?,
                            deviceName: String, invite: String? = nil) async throws -> SessionGrant {
        struct B: Encodable {
            let identity_token, nonce: String
            let authorization_code, name, invite: String?
            let device_name: String
        }
        return try await send(request("v1/auth/apple", method: "POST",
                                      body: B(identity_token: identityToken, nonce: nonce, authorization_code: authorizationCode,
                                              name: name, invite: invite, device_name: deviceName)))
    }

    public func exchangeCode(_ code: String, verifier: String) async throws -> SessionGrant {
        struct B: Encodable { let grant_type, code, code_verifier, redirect_uri: String }
        return try await send(request("v1/auth/token", method: "POST",
                                      body: B(grant_type: "authorization_code", code: code, code_verifier: verifier,
                                              redirect_uri: Self.oauthRedirect)))
    }

    // MARK: Folders and tags

    public func folders() async throws -> [Folder] {
        try await send(request("v1/folders"), as: DataList<Folder>.self).data
    }

    public func createFolder(name: String, parentId: String? = nil) async throws -> Folder {
        struct B: Encodable { let name: String; let parent_id: String? }
        return try await send(request("v1/folders", method: "POST", body: B(name: name, parent_id: parentId)))
    }

    /// Rename, move, clear the parent, or persist the disclosure state.
    public func updateFolder(_ id: String, _ patch: FolderPatch) async throws -> Folder {
        try await send(request("v1/folders/\(id)", method: "PATCH", body: patch))
    }

    /// Sub-folders cascade; their chats move to "No folder" and no chat is deleted.
    public func deleteFolder(_ id: String) async throws {
        try await sendEmpty(request("v1/folders/\(id)", method: "DELETE"))
    }

    public func tags() async throws -> [TagCount] {
        try await send(request("v1/tags"), as: DataList<TagCount>.self).data
    }

    /// `folderId: nil` moves the chat out of its folder.
    public func moveConversation(_ id: String, toFolder folderId: String?) async throws -> Conversation {
        try await send(request("v1/conversations/\(id)", method: "PATCH",
                               body: NullablePatch(key: "folder_id", value: folderId)),
                       as: ConversationUpdate.self).conversation
    }

    public func setTags(_ id: String, tags: [String]) async throws -> [String] {
        struct B: Encodable { let tags: [String] }
        struct R: Decodable { let tags: [String] }
        return try await send(request("v1/conversations/\(id)/tags", method: "PUT", body: B(tags: tags)), as: R.self).tags
    }

    /// `folderId`: a folder id, `"none"` for chats outside folders, nil for all.
    /// `projectId`: a project id, `"none"` for personal chats, nil for all. `active`: only chats with a reply running.
    public func conversations(search: String?, folderId: String?, tag: String?, before: String? = nil,
                              projectId: String? = nil, active: Bool = false, archived: Bool = false) async throws -> ConversationPage {
        var q: [URLQueryItem] = []
        q.append(.init(name: "archived", value: archived ? "true" : "false"))
        if let projectId { q.append(.init(name: "project_id", value: projectId)) }
        if active { q.append(.init(name: "active", value: "true")) }
        if let search, !search.isEmpty { q.append(.init(name: "q", value: search)) }
        if let folderId { q.append(.init(name: "folder_id", value: folderId)) }
        if let tag { q.append(.init(name: "tag", value: tag)) }
        if let before { q.append(.init(name: "before", value: before)) }
        return try await send(request("v1/conversations", query: q))
    }

    // MARK: Prompts and presets

    public func prompts() async throws -> [Prompt] {
        try await send(request("v1/prompts"), as: DataList<Prompt>.self).data
    }

    public func createPrompt(command: String, title: String, content: String, tags: [String] = []) async throws -> Prompt {
        struct B: Encodable { let command, title, content: String; let tags: [String] }
        return try await send(request("v1/prompts", method: "POST",
                                      body: B(command: command, title: title, content: content, tags: tags)))
    }

    public func prompt(_ id: String) async throws -> Prompt {
        try await send(request("v1/prompts/\(id)"))
    }

    /// A changed title or content records a version; `note` explains the change.
    public func updatePrompt(_ id: String, _ patch: PromptPatch) async throws -> Prompt {
        try await send(request("v1/prompts/\(id)", method: "PATCH", body: patch))
    }

    public func deletePrompt(_ id: String) async throws {
        try await sendEmpty(request("v1/prompts/\(id)", method: "DELETE"))
    }

    /// Owner-only; a shared prompt's history is not visible to grantees.
    public func promptVersions(_ id: String) async throws -> [PromptVersion] {
        try await send(request("v1/prompts/\(id)/versions"), as: DataList<PromptVersion>.self).data
    }

    public func presets() async throws -> [Preset] {
        try await send(request("v1/presets"), as: DataList<Preset>.self).data
    }

    public func preset(_ id: String) async throws -> Preset {
        try await send(request("v1/presets/\(id)"))
    }

    public func createPreset(name: String, description: String = "", baseModel: String,
                             systemPrompt: String? = nil, params: [String: MCPValue]? = nil) async throws -> Preset {
        struct B: Encodable {
            let name, description, base_model: String
            let system_prompt: String?
            let params: [String: MCPValue]?
        }
        return try await send(request("v1/presets", method: "POST",
                                      body: B(name: name, description: description, base_model: baseModel,
                                              system_prompt: systemPrompt, params: params)))
    }

    public func updatePreset(_ id: String, _ patch: PresetPatch) async throws -> Preset {
        try await send(request("v1/presets/\(id)", method: "PATCH", body: patch))
    }

    public func deletePreset(_ id: String) async throws {
        try await sendEmpty(request("v1/presets/\(id)", method: "DELETE"))
    }

    /// A preset brings its own model and system prompt.
    public func createConversation(model: String?, presetId: String?, folderId: String?) async throws -> Conversation {
        struct B: Encodable { let model: String?; let preset_id: String?; let folder_id: String? }
        return try await send(request("v1/conversations", method: "POST",
                                      body: B(model: presetId == nil ? model : nil, preset_id: presetId, folder_id: folderId)))
    }

    // MARK: Share links

    public func share(of conversationId: String) async throws -> Share? {
        struct R: Decodable { let share: Share }
        do {
            return try await send(request("v1/conversations/\(conversationId)/share"), as: R.self).share
        } catch HarnessError.http(404, _) {
            return nil
        }
    }

    /// Creates the link, or refreshes the snapshot of the existing one with the same token.
    public func createShare(_ conversationId: String) async throws -> Share {
        struct R: Decodable { let share: Share }
        return try await send(request("v1/conversations/\(conversationId)/share", method: "POST"), as: R.self).share
    }

    public func deleteShare(_ conversationId: String) async throws {
        try await sendEmpty(request("v1/conversations/\(conversationId)/share", method: "DELETE"))
    }

    /// Every live link owned by this account, newest snapshot first.
    public func shares() async throws -> [Share] {
        try await send(request("v1/shares"), as: DataList<Share>.self).data
    }
}
