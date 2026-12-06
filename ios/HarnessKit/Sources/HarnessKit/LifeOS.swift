import Foundation

/// Structured server metadata, rendered as text only; never executable content.
public enum LifeJSON: Codable, Hashable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([LifeJSON]), object([String: LifeJSON])
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([LifeJSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: LifeJSON].self)) }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
    public var text: String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
    }
}

public struct CaptureEntry: Codable, Hashable, Identifiable, Sendable {
    public var id, source, content, capturedAt, dedupeHash, state, updatedAt: String
    public var sourceURL, sourceTimestamp, validFrom, validUntil, summary, error, routedItemId, routedCardId: String?
    public var suggestedDestination: LifeJSON?
    public var quarantineFlags: [String]
    public var retryCount: Int
    enum CodingKeys: String, CodingKey {
        case id, source, content, state, summary, error
        case capturedAt = "captured_at", dedupeHash = "dedupe_hash", updatedAt = "updated_at"
        case sourceURL = "source_url", sourceTimestamp = "source_timestamp", validFrom = "valid_from", validUntil = "valid_until"
        case routedItemId = "routed_item_id", routedCardId = "routed_card_id", suggestedDestination = "suggested_destination"
        case quarantineFlags = "quarantine_flags", retryCount = "retry_count"
    }
}
public struct CaptureInput: Encodable, Sendable {
    public var source, content: String
    public var sourceURL, sourceTimestamp, validFrom, validUntil: String?
    public init(source: String = "paste", content: String, sourceURL: String? = nil, sourceTimestamp: String? = nil, validFrom: String? = nil, validUntil: String? = nil) {
        self.source = source; self.content = content; self.sourceURL = sourceURL
        self.sourceTimestamp = sourceTimestamp; self.validFrom = validFrom; self.validUntil = validUntil
    }
    enum CodingKeys: String, CodingKey {
        case source, content
        case sourceURL = "source_url", sourceTimestamp = "source_timestamp", validFrom = "valid_from", validUntil = "valid_until"
    }
}
public struct CaptureCreated: Codable, Sendable { public var capture: CaptureEntry; public var deduplicated: Bool }
public struct CaptureRouted: Codable, Sendable { public var capture: CaptureEntry; public var card: LearnedCard? }
public enum CaptureRoute: Encodable, Sendable {
    case item(String), memory(store: String, text: String?)
    enum CodingKeys: String, CodingKey { case kind, item_id, store, memory_text }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .item(let id): try c.encode("item", forKey: .kind); try c.encode(id, forKey: .item_id)
        case .memory(let store, let text):
            try c.encode("memory", forKey: .kind); try c.encode(store, forKey: .store); try c.encodeIfPresent(text, forKey: .memory_text)
        }
    }
}
public struct ResponseFeedback: Codable, Hashable, Identifiable, Sendable {
    public var id, messageId, runId, correction, createdAt, updatedAt: String
    public var rating: Int?
    public var privacyStripped: Bool
    enum CodingKeys: String, CodingKey {
        case id, rating, correction
        case messageId = "message_id", runId = "run_id", privacyStripped = "privacy_stripped", createdAt = "created_at", updatedAt = "updated_at"
    }
}
public struct MemoryCard: Codable, Hashable, Identifiable, Sendable {
    public var id, store, snippet, origin: String
    public var validFrom, validUntil, sourceConversationId, sourceRunId, sourceCaptureId, sourceFeedbackId: String?
    enum CodingKeys: String, CodingKey {
        case id, store, snippet, origin
        case validFrom = "valid_from", validUntil = "valid_until", sourceConversationId = "source_conversation_id"
        case sourceRunId = "source_run_id", sourceCaptureId = "source_capture_id", sourceFeedbackId = "source_feedback_id"
    }
}
public struct MemoryExport: Codable, Sendable { public var version: Int; public var data: [MemoryEntry] }
public struct MemoryPatch: Encodable, Sendable {
    public var content, store, status: String?
    public var validFrom, validUntil: PatchField<String>
    /// A project id makes it a project memory; `.null` makes it global again.
    public var projectId: PatchField<String>
    public init(content: String? = nil, store: String? = nil, status: String? = nil, validFrom: PatchField<String> = .omitted, validUntil: PatchField<String> = .omitted, projectId: PatchField<String> = .omitted) {
        self.content = content; self.store = store; self.status = status; self.validFrom = validFrom; self.validUntil = validUntil; self.projectId = projectId
    }
    enum CodingKeys: String, CodingKey { case content, store, status; case validFrom = "valid_from", validUntil = "valid_until", projectId = "project_id" }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(content, forKey: .content); try c.encodeIfPresent(store, forKey: .store); try c.encodeIfPresent(status, forKey: .status)
        try c.encodePatch(validFrom, forKey: .validFrom); try c.encodePatch(validUntil, forKey: .validUntil); try c.encodePatch(projectId, forKey: .projectId)
    }
}
public enum LifeDates {
    public static func parse(_ value: String?) -> Date? {
        guard let value else { return nil }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
    public static func encode(_ date: Date) -> String { ISO8601DateFormatter().string(from: date) }
    public static func isCurrent(from: String?, until: String?, at date: Date) -> Bool {
        (parse(from).map { date >= $0 } ?? true) && (parse(until).map { date < $0 } ?? true)
    }
}

extension HarnessClient {
    private struct LifeList<T: Decodable>: Decodable { let data: [T] }
    public func captures(state: String? = nil, limit: Int = 100) async throws -> [CaptureEntry] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let state, !state.isEmpty { q.append(.init(name: "state", value: state)) }
        return try await send(request("v1/captures", query: q), as: LifeList<CaptureEntry>.self).data
    }
    public func capture(_ id: String) async throws -> CaptureEntry { try await send(request("v1/captures/\(id)")) }
    public func addCapture(_ input: CaptureInput) async throws -> CaptureCreated { try await send(request("v1/captures", method: "POST", body: input)) }
    public func retryCapture(_ id: String) async throws -> CaptureEntry { try await send(request("v1/captures/\(id)/retry", method: "POST")) }
    public func deleteCapture(_ id: String) async throws { try await sendEmpty(request("v1/captures/\(id)", method: "DELETE")) }
    public func routeCapture(_ id: String, to route: CaptureRoute) async throws -> CaptureRouted { try await send(request("v1/captures/\(id)/route", method: "POST", body: route)) }
    public func feedback(messageId: String? = nil) async throws -> [ResponseFeedback] {
        try await send(request("v1/learning/feedback", query: messageId.map { [.init(name: "message_id", value: $0)] } ?? []), as: LifeList<ResponseFeedback>.self).data
    }
    public func saveFeedback(messageId: String, rating: Int?, correction: String) async throws -> ResponseFeedback {
        struct B: Encodable { let message_id: String; let rating: Int?; let correction: String }
        return try await send(request("v1/learning/feedback", method: "POST", body: B(message_id: messageId, rating: rating, correction: correction)))
    }
    public func proposeFeedback(_ id: String, store: String, intendedMemory: String?) async throws -> LearnedCard {
        struct B: Encodable { let store: String; let memory_text: String? }
        return try await send(request("v1/learning/feedback/\(id)/improvement", method: "POST", body: B(store: store, memory_text: intendedMemory)))
    }
    public func searchMemory(query: String, limit: Int = 30) async throws -> [MemoryCard] {
        try await send(request("v1/memory", query: [.init(name: "q", value: query), .init(name: "compact", value: "true"), .init(name: "limit", value: String(limit))]), as: LifeList<MemoryCard>.self).data
    }
    public func manageMemory(query: String = "", status: String = "active") async throws -> [MemoryEntry] {
        try await send(request("v1/memory", query: [.init(name: "q", value: query), .init(name: "status", value: status)]), as: LifeList<MemoryEntry>.self).data
    }
    public func memory(_ id: String) async throws -> MemoryEntry { try await send(request("v1/memory/\(id)")) }
    public func createMemory(_ body: MemoryPatch) async throws -> MemoryEntry { try await send(request("v1/memory", method: "POST", body: body)) }
    public func patchMemory(_ id: String, _ body: MemoryPatch) async throws -> MemoryEntry { try await send(request("v1/memory/\(id)", method: "PATCH", body: body)) }
    public func forgetMemory(_ id: String) async throws { try await sendEmpty(request("v1/memory/\(id)", method: "DELETE", query: [.init(name: "permanent", value: "true")])) }
    public func exportMemory() async throws -> MemoryExport { try await send(request("v1/memory/export")) }
}
