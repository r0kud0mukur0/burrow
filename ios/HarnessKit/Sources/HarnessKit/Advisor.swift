import Foundation

// MARK: - Advisor (opt-in, read-only second opinion)

/// The user's advisor settings. Off by default; the model must be chosen from
/// the engine's discovered models — there is no default and no fallback.
public struct AdvisorSettings: Codable, Sendable, Equatable {
    public var enabled: Bool
    /// Chosen advisor model; nil means none chosen (advice is then unavailable).
    public var model: String?
    /// Advisors in the order they are tried (up to 3): engine model ids, or
    /// "claude" / "codex" for the user's own signed-in accounts.
    public var models: [String]?
    public var maxTokens: Int
    public var maxReviewsPerDay: Int
    public var updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case enabled, model, models
        case maxTokens = "max_tokens"
        case maxReviewsPerDay = "max_reviews_per_day"
        case updatedAt = "updated_at"
    }

    /// The advisors to try, in order (older servers only have `model`).
    public var chain: [String] {
        if let models, !models.isEmpty { return models }
        return model.map { [$0] } ?? []
    }
}

/// An account-based advisor the server can run (the user's Claude or Codex sign-in).
public struct AdvisorAgent: Codable, Sendable, Hashable {
    public var id: String
    public var name: String
}

/// Models the engine currently offers, plus the user's choice.
public struct AdvisorModels: Codable, Sendable {
    public var data: [String]
    public var agents: [AdvisorAgent]?
    public var current: String?
    public var chain: [String]?
    public var enabled: Bool
    /// Set when the server's own models could not be listed (accounts still are).
    public var engineError: String?

    enum CodingKeys: String, CodingKey {
        case data, agents, current, chain, enabled
        case engineError = "engine_error"
    }

    public init(data: [String], current: String?, enabled: Bool) {
        self.data = data
        self.current = current
        self.enabled = enabled
    }
}

/// One advisor tried for a review.
public struct AdvisorAttempt: Codable, Sendable, Hashable {
    public var model: String
    public var ok: Bool
    public var error: String?
}

/// One bounded, read-only opinion, attributed to the exact model that wrote it
/// and tied to the exact message/run revision it reviewed.
public struct AdvisorReview: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var conversationId: String
    public var messageId: String
    public var runId: String?
    /// The exact model that wrote this advice.
    public var model: String
    /// "done" | "failed"
    public var status: String
    public var advice: String
    public var error: String?
    /// The exact message/run revision that was reviewed.
    public var reviewed: LifeJSON?
    /// The token/call limits the review ran under.
    public var bounds: LifeJSON?
    /// Every advisor tried, in order; earlier failures show a fallback happened.
    public var attempts: [AdvisorAttempt]?
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, model, status, advice, error, reviewed, bounds, attempts
        case conversationId = "conversation_id"
        case messageId = "message_id"
        case runId = "run_id"
        case createdAt = "created_at"
    }

    public var failed: Bool { status == "failed" }
}

// MARK: - Advisor endpoints

extension HarnessClient {
    private struct AdvisorReviewList: Decodable { let data: [AdvisorReview] }

    private func advisorGet<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as: T.Type = T.self) async throws -> T {
        let (data, resp) = try await self.data(for: try request(path, query: query))
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func advisorCall<T: Decodable>(_ path: String, method: String, body: (any Encodable)? = nil, as: T.Type = T.self) async throws -> T {
        let (data, resp) = try await self.data(for: try request(path, method: method, body: body))
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    public func advisorSettings() async throws -> AdvisorSettings { try await advisorGet("v1/advisor/settings") }

    /// `model`: `.some(.some(m))` chooses `m` (must be one of the discovered models),
    /// `.some(.none)` clears the choice, `.none` leaves it unchanged.
    public func updateAdvisorSettings(enabled: Bool? = nil, model: String?? = nil,
                                      maxTokens: Int? = nil, maxReviewsPerDay: Int? = nil) async throws -> AdvisorSettings {
        struct B: Encodable {
            let enabled: Bool?
            let model: String??
            let maxTokens: Int?
            let maxReviewsPerDay: Int?
            enum CodingKeys: String, CodingKey {
                case enabled, model
                case maxTokens = "max_tokens"
                case maxReviewsPerDay = "max_reviews_per_day"
            }
            func encode(to encoder: any Encoder) throws {
                var c = encoder.container(keyedBy: CodingKeys.self)
                try c.encodeIfPresent(enabled, forKey: .enabled)
                if let model { try c.encode(model, forKey: .model) } // explicit null clears the choice
                try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
                try c.encodeIfPresent(maxReviewsPerDay, forKey: .maxReviewsPerDay)
            }
        }
        return try await advisorCall("v1/advisor/settings", method: "PATCH",
                                     body: B(enabled: enabled, model: model, maxTokens: maxTokens, maxReviewsPerDay: maxReviewsPerDay))
    }

    /// Replace the ordered advisor list (up to 3; empty clears it).
    public func updateAdvisorChain(_ models: [String]) async throws -> AdvisorSettings {
        struct B: Encodable { let models: [String] }
        return try await advisorCall("v1/advisor/settings", method: "PATCH", body: B(models: models))
    }

    public func advisorModels() async throws -> AdvisorModels { try await advisorGet("v1/advisor/models") }

    /// Ask the advisor for one bounded opinion on a message. A thrown error says
    /// exactly what to fix (advisor off, no model chosen, chosen model unavailable,
    /// daily cap reached, another review in flight).
    public func requestAdvisorReview(messageId: String) async throws -> AdvisorReview {
        struct B: Encodable { let message_id: String }
        return try await advisorCall("v1/advisor/reviews", method: "POST", body: B(message_id: messageId))
    }

    public func advisorReviews(messageId: String? = nil, conversationId: String? = nil, limit: Int = 50) async throws -> [AdvisorReview] {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if let messageId { q.append(.init(name: "message_id", value: messageId)) }
        if let conversationId { q.append(.init(name: "conversation_id", value: conversationId)) }
        return try await advisorGet("v1/advisor/reviews", query: q, as: AdvisorReviewList.self).data
    }

    public func advisorReview(id: String) async throws -> AdvisorReview { try await advisorGet("v1/advisor/reviews/\(id)") }
}
