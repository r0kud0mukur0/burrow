import Foundation

// MARK: - Models

/// An uploaded file (`/v1/files`). Documents go `processing` → `ready` | `failed`.
public struct FileInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var mime: String
    public var sizeBytes: Int
    public var kind: String
    public var status: String
    public var error: String?
    public var pages: Int?
    public var chars: Int?
    public var createdAt: String

    public var isImage: Bool { kind == "image" }

    enum CodingKeys: String, CodingKey {
        case id, name, mime, kind, status, error, pages, chars
        case sizeBytes = "size_bytes"
        case createdAt = "created_at"
    }
}

public struct FilePage: Decodable, Sendable {
    public let data: [FileInfo]
    public let nextBefore: String?
    enum CodingKeys: String, CodingKey { case data; case nextBefore = "next_before" }
}

/// A file or knowledge base sent with a message.
public struct Attachment: Codable, Hashable, Sendable {
    public var type: String
    public var id: String
    public var name: String?

    public init(type: String, id: String, name: String? = nil) {
        self.type = type
        self.id = id
        self.name = name
    }

    public static func file(_ id: String, name: String? = nil) -> Attachment { .init(type: "file", id: id, name: name) }
    public static func knowledge(_ id: String, name: String? = nil) -> Attachment { .init(type: "knowledge", id: id, name: name) }
}

/// The caller's own access paths. Never lists other members or grantees.
public struct KnowledgeAccess: Codable, Hashable, Sendable {
    public var owner: Bool
    public var directShare: Bool
    public var directGrantIds: [String]
    public var groupManaged: Bool
    public var canLeave: Bool

    public var hasDirect: Bool { directShare || !directGrantIds.isEmpty }

    enum CodingKeys: String, CodingKey {
        case owner
        case directShare = "direct_share"
        case directGrantIds = "direct_grant_ids"
        case groupManaged = "group_managed"
        case canLeave = "can_leave"
    }
}

public struct KnowledgeBase: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var ownerId: String
    public var ownerName: String?
    public var name: String
    public var description: String
    public var fileCount: Int
    public var sharedWithMe: Bool
    public var updatedAt: String
    public var access: KnowledgeAccess?

    enum CodingKeys: String, CodingKey {
        case id, name, description, access
        case ownerId = "owner_id"
        case ownerName = "owner_name"
        case fileCount = "file_count"
        case sharedWithMe = "shared_with_me"
        case updatedAt = "updated_at"
    }
}

public struct KnowledgeShare: Codable, Hashable, Identifiable, Sendable {
    public var userId: String
    public var email: String
    public var name: String
    public var id: String { userId }

    enum CodingKeys: String, CodingKey {
        case email, name
        case userId = "user_id"
    }
}

public struct KnowledgeDetail: Codable, Sendable {
    public var knowledge: KnowledgeBase
    public var files: [FileInfo]
    public var shares: [KnowledgeShare]
    public var access: KnowledgeAccess?
}

/// Result of leaving only the caller's own direct access.
public struct KnowledgeLeave: Codable, Sendable {
    public var removed: Int
    public var groupManaged: Bool

    enum CodingKeys: String, CodingKey {
        case removed
        case groupManaged = "group_managed"
    }
}

/// Extracted document text; pages are separated by form feeds on the server.
public struct FileText: Codable, Sendable {
    public var id: String
    public var name: String
    public var status: String
    public var pages: [String]?
}

public struct KnowledgeSearchHit: Codable, Hashable, Identifiable, Sendable {
    public var fileId: String
    public var fileName: String
    public var page: Int?
    public var chunk: Int
    public var content: String
    public var score: Double

    public var id: String { "\(fileId)-\(chunk)" }

    enum CodingKeys: String, CodingKey {
        case page, chunk, content, score
        case fileId = "file_id"
        case fileName = "file_name"
    }
}

// MARK: - Client

extension HarnessClient {
    /// Upload one file (multipart). `knowledgeId` also adds it to one of your knowledge bases.
    public func upload(_ data: Data, filename: String, mimeType: String, knowledgeId: String? = nil) async throws -> FileInfo {
        let boundary = "harness-\(UUID().uuidString)"
        var body = Data()
        func line(_ s: String) { body.append(Data((s + "\r\n").utf8)) }
        if let knowledgeId {
            line("--\(boundary)")
            line("Content-Disposition: form-data; name=\"knowledge_id\"")
            line("")
            line(knowledgeId)
        }
        let safeName = filename.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"")
        line("Content-Type: \(mimeType)")
        line("")
        body.append(data)
        line("")
        line("--\(boundary)--")

        var req = try request("v1/files", method: "POST", headers: ["Content-Type": "multipart/form-data; boundary=\(boundary)"])
        req.httpBody = body
        return try await send(req)
    }

    public func files(kind: String? = nil) async throws -> [FileInfo] {
        try await filePage(kind: kind).data
    }

    public func filePage(kind: String? = nil, before: String? = nil) async throws -> FilePage {
        var q = [URLQueryItem(name: "limit", value: "200")]
        if let kind { q.append(.init(name: "kind", value: kind)) }
        if let before { q.append(.init(name: "before", value: before)) }
        return try await send(request("v1/files", query: q))
    }

    public func file(_ id: String) async throws -> FileInfo { try await send(request("v1/files/\(id)")) }

    public func deleteFile(_ id: String) async throws { try await sendEmpty(request("v1/files/\(id)", method: "DELETE")) }

    /// Original bytes (for image thumbnails and downloads), bounded while streaming.
    public func fileContent(_ id: String, maxBytes: Int = 25 << 20) async throws -> Data {
        let (bytes, resp) = try await self.bytes(for: try request("v1/files/\(id)/content", accept: "*/*"))
        if (resp as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) ?? true {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            try Self.check(resp, body: body)
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > maxBytes { throw HarnessError.http(413, "The file is larger than \(maxBytes) bytes.") }
        }
        return data
    }

    /// Extracted text for previews and search inspection.
    public func fileText(_ id: String) async throws -> FileText { try await send(request("v1/files/\(id)/text")) }

    public func knowledgeBases() async throws -> [KnowledgeBase] {
        struct R: Decodable { let data: [KnowledgeBase] }
        return try await send(request("v1/knowledge"), as: R.self).data
    }

    public func createKnowledge(name: String, description: String = "") async throws -> KnowledgeBase {
        struct B: Encodable { let name, description: String }
        return try await send(request("v1/knowledge", method: "POST", body: B(name: name, description: description)))
    }

    public func knowledge(_ id: String) async throws -> KnowledgeDetail { try await send(request("v1/knowledge/\(id)")) }

    public func updateKnowledge(_ id: String, name: String?, description: String?) async throws -> KnowledgeBase {
        struct B: Encodable { let name, description: String? }
        return try await send(request("v1/knowledge/\(id)", method: "PATCH", body: B(name: name, description: description)))
    }

    public func deleteKnowledge(_ id: String, deleteFiles: Bool = false) async throws {
        try await sendEmpty(request("v1/knowledge/\(id)", method: "DELETE",
                                    query: [.init(name: "delete_files", value: deleteFiles ? "true" : "false")]))
    }

    public func addToKnowledge(_ id: String, fileId: String) async throws {
        struct B: Encodable { let file_id: String }
        try await sendEmpty(request("v1/knowledge/\(id)/files", method: "POST", body: B(file_id: fileId)))
    }

    public func removeFromKnowledge(_ id: String, fileId: String) async throws {
        try await sendEmpty(request("v1/knowledge/\(id)/files/\(fileId)", method: "DELETE"))
    }

    public func shareKnowledge(_ id: String, email: String) async throws -> KnowledgeShare {
        struct B: Encodable { let email: String }
        return try await send(request("v1/knowledge/\(id)/shares", method: "POST", body: B(email: email)))
    }

    /// The owner removes a person; a grantee passes their own id to leave.
    public func unshareKnowledge(_ id: String, userId: String) async throws {
        try await sendEmpty(request("v1/knowledge/\(id)/shares/\(userId)", method: "DELETE"))
    }

    /// A recipient removes only their own direct access; group grants stay.
    public func leaveKnowledge(_ id: String) async throws -> KnowledgeLeave {
        try await send(request("v1/knowledge/\(id)/access", method: "DELETE"))
    }

    public func knowledgeGrants(_ id: String) async throws -> [Grant] {
        try await grants(resourceType: "kb", resourceId: id)
    }

    /// Knowledge base grants are read-only; `principalType` is `group` or `user`.
    public func createKnowledgeGrant(_ id: String, principalType: String, principalId: String) async throws -> Grant {
        try await createGrant(GrantRequest(resourceType: "kb", resourceId: id,
                                           principalType: principalType, principalId: principalId))
    }

    public func knowledgeSearch(_ id: String, query: String, limit: Int = 8) async throws -> [KnowledgeSearchHit] {
        struct B: Encodable { let query: String; let limit: Int }
        return try await send(request("v1/knowledge/\(id)/search", method: "POST", body: B(query: query, limit: limit)),
                              as: DataList<KnowledgeSearchHit>.self).data
    }
}
