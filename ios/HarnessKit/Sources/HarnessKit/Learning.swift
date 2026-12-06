import Foundation

// MARK: - Learning models (memory, skills, learned cards)

/// Something the learning loop saved or proposed ("Learned" card).
public struct LearnedCard: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// "memory" | "skill"
    public var kind: String
    public var action: String
    /// "applied" | "pending" | "rejected" | "undone" | "expired"
    public var status: String
    /// "agent" (a tool call in chat) | "review" (background) | "import" | "user"
    public var origin: String
    public var summary: String
    public var tainted: Bool
    public var taintReasons: [String]
    public var conversationId: String?
    public var skillName: String?
    public var createdAt: String
    public var proposal: LifeJSON?

    enum CodingKeys: String, CodingKey {
        case id, kind, action, status, origin, summary, tainted, proposal
        case taintReasons = "taint_reasons"
        case conversationId = "conversation_id"
        case skillName = "skill_name"
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        action = try c.decodeIfPresent(String.self, forKey: .action) ?? ""
        status = try c.decode(String.self, forKey: .status)
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? ""
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        tainted = try c.decodeIfPresent(Bool.self, forKey: .tainted) ?? false
        taintReasons = (try? c.decodeIfPresent([String].self, forKey: .taintReasons)) ?? []
        conversationId = try c.decodeIfPresent(String.self, forKey: .conversationId)
        skillName = try c.decodeIfPresent(String.self, forKey: .skillName)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        proposal = try c.decodeIfPresent(LifeJSON.self, forKey: .proposal)
    }

    public var isPending: Bool { status == "pending" }
    public var statusLabel: String {
        switch status {
        case "applied": "Saved"
        case "pending": "Needs approval"
        case "rejected": "Rejected"
        case "undone": "Undone"
        case "expired": "Expired"
        default: status
        }
    }
}

public struct CardList: Codable, Sendable {
    public var data: [LearnedCard]
    public var pending: Int
}

public struct MemoryEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// "user" (about the user) | "memory" (notes)
    public var store: String
    public var content: String
    /// "active" | "archived"
    public var status: String
    public var origin: String
    public var tainted: Bool
    public var createdAt: String
    public var validFrom, validUntil, sourceConversationId, sourceRunId, sourceCaptureId, sourceFeedbackId: String?
    /// Set for a project memory, which is only used in that project's chats.
    public var projectId: String?
    enum CodingKeys: String, CodingKey {
        case id, store, content, status, origin, tainted
        case createdAt = "created_at", projectId = "project_id"
        case validFrom = "valid_from", validUntil = "valid_until", sourceConversationId = "source_conversation_id"
        case sourceRunId = "source_run_id", sourceCaptureId = "source_capture_id", sourceFeedbackId = "source_feedback_id"
    }
}

public struct SkillGroup: Codable, Hashable, Identifiable, Sendable {
    public var key, name: String
    public var keywords: [String]
    public var everywhere: Bool
    public var projectIds: [String]
    public var skills: Int
    public var skillNames: [String]
    public var id: String { key }
    enum CodingKeys: String, CodingKey { case key, name, keywords, everywhere, skills; case projectIds = "project_ids", skillNames = "skill_names" }
}
public struct SkillGroupList: Codable, Sendable { public var data: [SkillGroup]; public var ungrouped: Int }
public struct SkillGroupSuggestion: Codable, Hashable, Identifiable, Sendable {
    public var id, projectId, projectName, toolGroup, groupName, reason, status: String
    public var skills: Int
    public var conversationId: String?
    enum CodingKeys: String, CodingKey {
        case id, reason, status, skills
        case projectId = "project_id", projectName = "project_name", toolGroup = "tool_group", groupName = "group_name", conversationId = "conversation_id"
    }
}

public struct Skill: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var category: String
    public var description: String
    public var triggers: [String]
    public var version: Int
    /// "active" | "stale" | "archived"
    public var state: String
    public var pinned: Bool
    public var locked: Bool
    public var origin: String
    public var tainted: Bool
    public var updatedAt: String
    enum CodingKeys: String, CodingKey {
        case id, name, category, description, triggers, version, state, pinned, locked, origin, tainted
        case updatedAt = "updated_at"
    }
}

public struct CatalogSkill: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var description: String
    public var source: String
    public var collection: String?
    public var featured: Bool
    public var license: String?
    public var installed: Bool
}

public struct SkillDetail: Codable, Sendable {
    public var skill: Skill
    public var files: [String]
    public var skillMd: String
    enum CodingKeys: String, CodingKey {
        case skill, files
        case skillMd = "skill_md"
    }
}

public struct SkillLedgerEntry: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var skillName: String
    public var version: Int
    public var actor: String
    public var action: String
    public var beforeHash: String?
    public var createdAt: String
    enum CodingKeys: String, CodingKey {
        case id, version, actor, action
        case skillName = "skill_name"
        case beforeHash = "before_hash"
        case createdAt = "created_at"
    }
}

public struct LearningSettings: Codable, Sendable, Equatable {
    public var memoryEnabled: Bool
    public var reviewEnabled: Bool
    public var autoApply: Bool
    public var lastCuratedAt: String?
    /// When a long chat is summarised, as a share of the context (nil = server default).
    public var compactAt: Double?
    /// The server's default for `compactAt`.
    public var compactDefault: Double?
    /// Keep details for later as (project) memories while summarising.
    public var compactMemories: Bool?
    enum CodingKeys: String, CodingKey {
        case memoryEnabled = "memory_enabled"
        case reviewEnabled = "review_enabled"
        case autoApply = "auto_apply"
        case lastCuratedAt = "last_curated_at"
        case compactAt = "compact_at"
        case compactDefault = "compact_default"
        case compactMemories = "compact_memories"
    }
}

// MARK: - Learning endpoints

extension HarnessClient {
    private struct DataList<T: Decodable>: Decodable { let data: [T] }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as: T.Type = T.self) async throws -> T {
        let (data, resp) = try await self.data(for: try request(path, query: query))
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func call<T: Decodable>(_ path: String, method: String, body: (any Encodable)? = nil, as: T.Type = T.self) async throws -> T {
        let (data, resp) = try await self.data(for: try request(path, method: method, body: body))
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func callEmpty(_ path: String, method: String) async throws {
        let (data, resp) = try await self.data(for: try request(path, method: method))
        try Self.check(resp, body: data)
    }

    // Cards

    public func learnedCards(status: String? = nil, conversationId: String? = nil, limit: Int = 100) async throws -> CardList {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let status { q.append(.init(name: "status", value: status)) }
        if let conversationId { q.append(.init(name: "conversation_id", value: conversationId)) }
        return try await get("v1/learning/cards", query: q)
    }

    /// `what`: "approve" | "reject" | "undo".
    public func decide(card id: String, _ what: String) async throws -> LearnedCard {
        try await call("v1/learning/cards/\(id)/\(what)", method: "POST")
    }

    // Settings

    public func learningSettings() async throws -> LearningSettings { try await get("v1/learning/settings") }

    public func updateLearningSettings(memoryEnabled: Bool? = nil, reviewEnabled: Bool? = nil, autoApply: Bool? = nil) async throws -> LearningSettings {
        struct B: Encodable { let memory_enabled: Bool?; let review_enabled: Bool?; let auto_apply: Bool? }
        return try await call("v1/learning/settings", method: "PATCH",
                              body: B(memory_enabled: memoryEnabled, review_enabled: reviewEnabled, auto_apply: autoApply))
    }

    /// Auto-compact: `at` nil resets to the server default (sent as null).
    public func updateCompactSettings(at: Double?, resetToDefault: Bool = false, saveMemories: Bool? = nil) async throws -> LearningSettings {
        struct B: Encodable {
            let at: Double?; let reset: Bool; let memories: Bool?
            enum K: String, CodingKey { case compact_at, compact_memories }
            func encode(to e: Encoder) throws {
                var c = e.container(keyedBy: K.self)
                if reset { try c.encodeNil(forKey: .compact_at) } else { try c.encodeIfPresent(at, forKey: .compact_at) }
                try c.encodeIfPresent(memories, forKey: .compact_memories)
            }
        }
        return try await call("v1/learning/settings", method: "PATCH", body: B(at: at, reset: resetToDefault, memories: saveMemories))
    }

    // Memory

    public func memories() async throws -> [MemoryEntry] {
        try await get("v1/memory", as: DataList<MemoryEntry>.self).data
    }

    public func addMemory(_ content: String, store: String) async throws -> MemoryEntry {
        struct B: Encodable { let content, store: String }
        return try await call("v1/memory", method: "POST", body: B(content: content, store: store))
    }

    public func updateMemory(_ id: String, content: String? = nil, status: String? = nil) async throws -> MemoryEntry {
        struct B: Encodable { let content: String?; let status: String? }
        return try await call("v1/memory/\(id)", method: "PATCH", body: B(content: content, status: status))
    }

    public func deleteMemory(_ id: String) async throws { try await callEmpty("v1/memory/\(id)", method: "DELETE") }

    // Skills

    public func skills(includeArchived: Bool = false) async throws -> [Skill] {
        try await get("v1/skills", query: [.init(name: "summary", value: "true")] + (includeArchived ? [.init(name: "archived", value: "true")] : []),
                      as: DataList<Skill>.self).data
    }

    public func skill(_ name: String) async throws -> SkillDetail { try await get("v1/skills/\(name)") }

    public struct SkillChange: Encodable, Sendable {
        public var skill_md: String?
        public var pinned: Bool?
        public var locked: Bool?
        public var state: String?
        public init(skillMd: String? = nil, pinned: Bool? = nil, locked: Bool? = nil, state: String? = nil) {
            self.skill_md = skillMd
            self.pinned = pinned
            self.locked = locked
            self.state = state
        }
    }

    public func updateSkill(_ name: String, _ change: SkillChange) async throws -> SkillDetail {
        try await call("v1/skills/\(name)", method: "PATCH", body: change)
    }

    public func deleteSkill(_ name: String) async throws { try await callEmpty("v1/skills/\(name)", method: "DELETE") }

    /// Ready-made skills offered by this server.
    public func skillCatalog(search: String? = nil) async throws -> [CatalogSkill] {
        let q = search.map { [URLQueryItem(name: "q", value: $0)] } ?? []
        return try await get("v1/skills/catalog", query: q, as: DataList<CatalogSkill>.self).data
    }

    /// Copy a catalog skill into your own skills, where it can be edited.
    public func installCatalogSkill(_ id: String) async throws -> SkillDetail {
        struct B: Encodable { let id: String }
        return try await call("v1/skills/catalog", method: "POST", body: B(id: id))
    }

    // Tool groups: skills for one tool, on everywhere or only in chosen projects.

    public func skillGroups() async throws -> SkillGroupList { try await get("v1/skills/groups") }

    /// Put ungrouped skills into groups by tool. Returns how many were grouped.
    public func autoGroupSkills() async throws -> Int {
        struct R: Decodable { let grouped: Int }
        struct E: Encodable {}
        return try await call("v1/skills/groups/auto", method: "POST", body: E(), as: R.self).grouped
    }

    /// On everywhere, or off except `projectIds`.
    public func setSkillGroup(_ key: String, everywhere: Bool, projectIds: [String] = [], name: String? = nil) async throws -> SkillGroup {
        struct B: Encodable { let everywhere: Bool; let project_ids: [String]; let name: String? }
        return try await call("v1/skills/groups/\(key)", method: "PUT", body: B(everywhere: everywhere, project_ids: everywhere ? [] : projectIds, name: name))
    }

    /// Put a skill in a group, or take it out (`nil`).
    public func setSkillGroup(skill name: String, group: String?) async throws {
        struct B: Encodable { let group: String? }
        struct R: Decodable {}
        _ = try await call("v1/skills/\(name)/group", method: "PUT", body: B(group: group), as: R.self)
    }

    public func skillGroupSuggestions(status: String? = "pending", project: String? = nil) async throws -> [SkillGroupSuggestion] {
        var q: [URLQueryItem] = []
        if let status { q.append(.init(name: "status", value: status)) }
        if let project { q.append(.init(name: "project", value: project)) }
        return try await get("v1/skills/groups/suggestions", query: q, as: DataList<SkillGroupSuggestion>.self).data
    }

    /// Accept (turn the group on for that project) or dismiss.
    public func decideSkillGroupSuggestion(_ id: String, accept: Bool) async throws -> SkillGroupSuggestion {
        struct E: Encodable {}
        return try await call("v1/skills/groups/suggestions/\(id)/\(accept ? "accept" : "dismiss")", method: "POST", body: E())
    }

    public func skillLedger(_ name: String? = nil) async throws -> [SkillLedgerEntry] {
        if let name { return try await get("v1/skills/\(name)/ledger", as: DataList<SkillLedgerEntry>.self).data }
        return try await get("v1/skills/ledger", query: [.init(name: "limit", value: "50")], as: DataList<SkillLedgerEntry>.self).data
    }

    /// Undo one skill change. A rolled-back create deletes the skill.
    public func rollback(ledgerEntry id: String) async throws {
        let (data, resp) = try await self.data(for: try request("v1/skills/ledger/\(id)/rollback", method: "POST"))
        try Self.check(resp, body: data)
    }

    // Live

    /// Cards as they are made or decided (background review, other devices). Runs until cancelled.
    public func learningEvents() -> AsyncThrowingStream<LearnedCard, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, resp) = try await self.bytes(for: try request("v1/learning/events", accept: "text/event-stream"))
                    if (resp as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) ?? true {
                        var body = Data()
                        for try await b in bytes { body.append(b) }
                        try Self.check(resp, body: body)
                    }
                    var parser = SSEParser()
                    for try await line in SSELineSplitter(bytes) {
                        guard let msg = parser.feed(line) else { continue }
                        guard msg.event == "learning.learned" || msg.event == "learning.updated" else { continue }
                        if let card = try? JSONDecoder().decode(LearnedCard.self, from: Data(msg.data.utf8)) {
                            continuation.yield(card)
                        }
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
