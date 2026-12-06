import Foundation

// MARK: - In-app feedback (`/v1/feedback`, `/v1/admin/feedback`)

/// The part of a page or screen the feedback is about. On the web it is a
/// picked element; iOS sends none (it attaches a screenshot instead).
public struct FeedbackSection: Codable, Hashable, Sendable {
    public var selector: String
    public var text: String
    /// Sanitised outerHTML. Show it as text only, never render it.
    public var html: String
    public var rect: [String: Double]?

    public init(selector: String, text: String = "", html: String = "", rect: [String: Double]? = nil) {
        self.selector = selector; self.text = text; self.html = html; self.rect = rect
    }
}

public struct FeedbackImage: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String?
    public var mime: String?
    public var sizeBytes: Int?
    /// The author deleted the file.
    public var missing: Bool?
    /// API path for the bytes: `/v1/files/{id}/content` for the author,
    /// `/v1/admin/feedback/{feedback}/images/{id}` for admins.
    public var url: String

    enum CodingKeys: String, CodingKey {
        case id, name, mime, missing, url
        case sizeBytes = "size_bytes"
    }
}

public struct FeedbackAuthor: Codable, Hashable, Sendable {
    public var id: String
    public var email: String?
    public var name: String?
}

public struct FeedbackItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var createdAt: String
    public var updatedAt: String?
    public var message: String
    public var page: String
    /// `web`, `ios` or `cli`.
    public var client: String
    public var appVersion: String
    public var viewport: [String: Double]?
    public var section: FeedbackSection?
    public var imageIds: [String]
    public var images: [FeedbackImage]
    /// `new`, `seen` or `resolved`.
    public var status: String
    public var adminNote: String
    /// Admin views only.
    public var author: FeedbackAuthor?

    enum CodingKeys: String, CodingKey {
        case id, message, page, client, viewport, section, images, status, author
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case appVersion = "app_version"
        case imageIds = "image_ids"
        case adminNote = "admin_note"
    }

    public var statusLabel: String {
        switch status {
        case "new": return "Sent"
        case "seen": return "Seen"
        case "resolved": return "Resolved"
        default: return status
        }
    }
}

/// What the app sends with `POST /v1/feedback`.
public struct NewFeedback: Encodable, Sendable {
    public var message: String
    public var page: String
    public var client: String
    public var appVersion: String
    public var viewport: [String: Double]?
    public var section: FeedbackSection?
    public var imageIds: [String]

    public init(message: String, page: String, client: String = "ios", appVersion: String,
                viewport: [String: Double]? = nil, section: FeedbackSection? = nil, imageIds: [String] = []) {
        self.message = message; self.page = page; self.client = client; self.appVersion = appVersion
        self.viewport = viewport; self.section = section; self.imageIds = imageIds
    }

    enum CodingKeys: String, CodingKey {
        case message, page, client, viewport, section
        case appVersion = "app_version"
        case imageIds = "image_ids"
    }
}

public struct AdminFeedbackList: Decodable, Sendable {
    public var data: [FeedbackItem]
    /// Items per status: `new`, `seen`, `resolved`.
    public var counts: [String: Int]
    public var nextBefore: String?

    enum CodingKeys: String, CodingKey {
        case data, counts
        case nextBefore = "next_before"
    }
}

/// Fields to change; nil fields are left out of the PATCH body.
public struct FeedbackPatch: Encodable, Sendable {
    public var status: String?
    public var adminNote: String?
    public init(status: String? = nil, adminNote: String? = nil) { self.status = status; self.adminNote = adminNote }
    enum CodingKeys: String, CodingKey {
        case status
        case adminNote = "admin_note"
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodeIfPresent(adminNote, forKey: .adminNote)
    }
}

extension HarnessClient {
    /// Send feedback. Pictures are ids of images uploaded with ``upload(_:filename:mimeType:knowledgeId:)``.
    public func sendFeedback(_ feedback: NewFeedback) async throws -> FeedbackItem {
        try await send(request("v1/feedback", method: "POST", body: feedback))
    }

    /// Feedback you sent, newest first, with the admin's status and note.
    public func myFeedback(limit: Int = 50) async throws -> [FeedbackItem] {
        try await send(request("v1/feedback/mine", query: [.init(name: "limit", value: String(limit))]),
                       as: DataList<FeedbackItem>.self).data
    }

    /// Everyone's feedback (admins). `status`: `new`, `seen`, `resolved`, or nil for all.
    public func adminFeedback(status: String? = nil, limit: Int = 200) async throws -> AdminFeedbackList {
        try await send(request("v1/admin/feedback", query: [
            .init(name: "status", value: status ?? "all"),
            .init(name: "limit", value: String(limit)),
        ]))
    }

    public func adminFeedbackItem(_ id: String) async throws -> FeedbackItem {
        try await send(request("v1/admin/feedback/\(id)"))
    }

    public func adminUpdateFeedback(_ id: String, _ patch: FeedbackPatch) async throws -> FeedbackItem {
        try await send(request("v1/admin/feedback/\(id)", method: "PATCH", body: patch))
    }

    /// The bytes of a feedback picture, from its `url` (an API path). Bounded by `maxBytes`.
    public func feedbackImageData(_ image: FeedbackImage, maxBytes: Int = 25 << 20) async throws -> Data {
        let path = image.url.hasPrefix("/") ? String(image.url.dropFirst()) : image.url
        guard path.hasPrefix("v1/files/") || path.hasPrefix("v1/admin/feedback/") else {
            throw HarnessError.http(400, "Unexpected picture link.")
        }
        let (bytes, resp) = try await self.bytes(for: try request(path, accept: "*/*"))
        if (resp as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) ?? true {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            try Self.check(resp, body: body)
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBytes { throw HarnessError.http(413, "The picture is larger than \(maxBytes) bytes.") }
        }
        return data
    }
}
