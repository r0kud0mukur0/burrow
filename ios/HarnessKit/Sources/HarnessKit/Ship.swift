import Foundation

// MARK: - Ship (prepare, publish and watch a pull request)

/// The bounded PR monitor state: enabled, expiry, next poll and last error.
public struct ShipMonitor: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var expiresAt: String?
    public var nextCheckAt: String?
    public var lastError: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case expiresAt = "expires_at"
        case nextCheckAt = "next_check_at"
        case lastError = "last_error"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        expiresAt = try c.decodeIfPresent(String.self, forKey: .expiresAt)
        nextCheckAt = try c.decodeIfPresent(String.self, forKey: .nextCheckAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
    }
}

/// The workspace (connected agent session) a request ships from.
public struct ShipSession: Codable, Hashable, Sendable {
    public var host: String
    public var cwd: String
    public var online: Bool

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? ""
        cwd = try c.decodeIfPresent(String.self, forKey: .cwd) ?? ""
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
    }
    enum CodingKeys: String, CodingKey { case host, cwd, online }
}

public struct ShipRequest: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var sessionId: String
    /// `preparing`, `ready`, `failed`, `publishing`, `uncertain`, `published` or `cancelled`.
    public var status: String
    public var error: String?
    public var title: String
    public var body: String
    public var baseBranch: String
    public var headBranch: String
    /// The reviewed commit; publishing is bound to it.
    public var headRevision: String
    public var repo: String
    public var ghAvailable: Bool
    public var summary: String
    public var diffStat: String
    public var diff: String
    public var checks: String
    public var prUrl: String?
    public var prNumber: Int?
    public var publishedAt: String?
    public var monitor: ShipMonitor?
    public var session: ShipSession?
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, status, error, title, body, repo, summary, diff, checks, monitor, session
        case sessionId = "session_id"
        case baseBranch = "base_branch"
        case headBranch = "head_branch"
        case headRevision = "head_revision"
        case ghAvailable = "gh_available"
        case diffStat = "diff_stat"
        case prUrl = "pr_url"
        case prNumber = "pr_number"
        case publishedAt = "published_at"
        case createdAt = "created_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        status = try c.decode(String.self, forKey: .status)
        error = try c.decodeIfPresent(String.self, forKey: .error)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        baseBranch = try c.decodeIfPresent(String.self, forKey: .baseBranch) ?? ""
        headBranch = try c.decodeIfPresent(String.self, forKey: .headBranch) ?? ""
        headRevision = try c.decodeIfPresent(String.self, forKey: .headRevision) ?? ""
        repo = try c.decodeIfPresent(String.self, forKey: .repo) ?? ""
        ghAvailable = try c.decodeIfPresent(Bool.self, forKey: .ghAvailable) ?? false
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        diffStat = try c.decodeIfPresent(String.self, forKey: .diffStat) ?? ""
        diff = try c.decodeIfPresent(String.self, forKey: .diff) ?? ""
        checks = try c.decodeIfPresent(String.self, forKey: .checks) ?? ""
        prUrl = try c.decodeIfPresent(String.self, forKey: .prUrl)
        prNumber = try c.decodeIfPresent(Int.self, forKey: .prNumber)
        publishedAt = try c.decodeIfPresent(String.self, forKey: .publishedAt)
        monitor = try c.decodeIfPresent(ShipMonitor.self, forKey: .monitor)
        session = try c.decodeIfPresent(ShipSession.self, forKey: .session)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    }

    public var isEditable: Bool { ["ready", "failed", "uncertain"].contains(status) }
    public var isBusy: Bool { ["preparing", "publishing"].contains(status) }
}

extension HarnessClient {
    public func shipRequests() async throws -> [ShipRequest] {
        struct R: Decodable { let data: [ShipRequest] }
        return try await send(request("v1/ship"), as: R.self).data
    }

    public func shipRequest(_ id: String) async throws -> ShipRequest {
        try await send(request("v1/ship/\(id)"))
    }

    public func createShipRequest(sessionId: String, baseBranch: String? = nil, checks: String? = nil) async throws -> ShipRequest {
        struct B: Encodable {
            let session_id: String
            let base_branch: String?
            let checks: String?
        }
        return try await send(request("v1/ship", method: "POST", body: B(
            session_id: sessionId,
            base_branch: baseBranch?.isEmpty == false ? baseBranch : nil,
            checks: checks?.isEmpty == false ? checks : nil,
        )))
    }

    public func updateShipRequest(_ id: String, title: String? = nil, body: String? = nil, baseBranch: String? = nil) async throws -> ShipRequest {
        struct B: Encodable {
            let title: String?
            let body: String?
            let base_branch: String?
        }
        return try await send(request("v1/ship/\(id)", method: "PATCH", body: B(title: title, body: body, base_branch: baseBranch)))
    }

    /// The explicit publish action, bound to the exact saved text and commit reviewed by the user.
    public func publishShipRequest(_ reviewed: ShipRequest) async throws -> ShipRequest {
        struct B: Encodable { let expected_head, expected_title, expected_body, expected_base_branch: String }
        return try await send(request("v1/ship/\(reviewed.id)/publish", method: "POST", body: B(
            expected_head: reviewed.headRevision, expected_title: reviewed.title,
            expected_body: reviewed.body, expected_base_branch: reviewed.baseBranch)))
    }

    public func reprepareShipRequest(_ id: String) async throws -> ShipRequest {
        try await send(request("v1/ship/\(id)/prepare", method: "POST"))
    }

    public func shipMonitor(_ id: String, start: Bool) async throws -> ShipRequest {
        struct B: Encodable { let action: String }
        return try await send(request("v1/ship/\(id)/monitor", method: "POST", body: B(action: start ? "start" : "stop")))
    }

    public func deleteShipRequest(_ id: String) async throws {
        try await sendEmpty(request("v1/ship/\(id)", method: "DELETE"))
    }
}
