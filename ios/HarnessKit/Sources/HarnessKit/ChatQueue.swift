import Foundation

public struct QueuedChatMessage: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let content: String
    public let attachments: [Attachment]
    public let status: String
}
public struct ChatQueueResponse: Decodable, Sendable {
    public let queued: Bool?
    public let queuedMessage: QueuedChatMessage?
    public let runId: String?
    enum CodingKeys: String, CodingKey { case queued; case queuedMessage = "queued_message"; case runId = "run_id" }
}
extension HarnessClient {
    public func queue(message: String, to conversation: String, attachments: [Attachment], idempotencyKey: String) async throws -> ChatQueueResponse {
        struct Body: Encodable { let content: String; let attachments: [Attachment]; let stream = false; let queue_if_busy = true }
        var req = try request("v1/conversations/\(conversation)/messages", method: "POST", body: Body(content: message, attachments: attachments))
        req.setValue(idempotencyKey, forHTTPHeaderField: "Idempotency-Key")
        return try await send(req)
    }
    public func removeQueuedMessage(_ id: String, conversation: String) async throws {
        try await sendEmpty(request("v1/conversations/\(conversation)/queue/\(id)", method: "DELETE"))
    }
    public func resumeQueuedMessages(conversation: String) async throws -> ChatQueueResponse {
        try await send(request("v1/conversations/\(conversation)/queue/resume", method: "POST"))
    }
}
