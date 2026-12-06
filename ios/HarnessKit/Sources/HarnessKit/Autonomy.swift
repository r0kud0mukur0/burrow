import Foundation

// MARK: - Inbox

public struct InboxItem: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// `job_result`, `job_failed`, `notice`, `ship_update`, `import_ready` or `skill_suggestion`.
    public var kind: String
    public var title: String
    public var body: String
    public var conversationId: String?
    public var runId: String?
    public var scheduleId: String?
    /// Set on `import_ready`: tapping opens that import.
    public var importId: String?
    public var readAt: String?
    public var createdAt: String

    public var isUnread: Bool { readAt == nil }
    public var isFailure: Bool { kind == "job_failed" }

    enum CodingKeys: String, CodingKey {
        case id, kind, title, body
        case conversationId = "conversation_id"
        case runId = "run_id"
        case scheduleId = "schedule_id"
        case importId = "import_id"
        case readAt = "read_at"
        case createdAt = "created_at"
    }
}

public struct InboxPage: Codable, Sendable {
    public var data: [InboxItem]
    public var unreadCount: Int
    public var nextBefore: String?
    enum CodingKeys: String, CodingKey {
        case data
        case unreadCount = "unread_count"
        case nextBefore = "next_before"
    }
}

// MARK: - Schedules

public struct Schedule: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// `cron`, `interval`, `once` or `rrule`.
    public var kind: String
    public var expr: String
    public var tz: String
    public var prompt: String
    public var model: String?
    public var enabled: Bool
    public var notify: Bool
    public var maxSteps: Int?
    public var maxTokens: Int?
    public var maxSeconds: Int?
    public var nextRunAt: String?
    public var lastRunAt: String?
    public var lastStatus: String?
    public var runningRunId: String?
    public var failureStreak: Int
    public var createdVia: String
    public var upcoming: [String]

    enum CodingKeys: String, CodingKey {
        case id, name, kind, expr, tz, prompt, model, enabled, notify, upcoming
        case maxSteps = "max_steps"
        case maxTokens = "max_tokens"
        case maxSeconds = "max_seconds"
        case nextRunAt = "next_run_at"
        case lastRunAt = "last_run_at"
        case lastStatus = "last_status"
        case runningRunId = "running_run_id"
        case failureStreak = "failure_streak"
        case createdVia = "created_via"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        kind = try c.decode(String.self, forKey: .kind)
        expr = try c.decode(String.self, forKey: .expr)
        tz = try c.decodeIfPresent(String.self, forKey: .tz) ?? "UTC"
        prompt = try c.decode(String.self, forKey: .prompt)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        notify = try c.decodeIfPresent(Bool.self, forKey: .notify) ?? true
        maxSteps = try c.decodeIfPresent(Int.self, forKey: .maxSteps)
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens)
        maxSeconds = try c.decodeIfPresent(Int.self, forKey: .maxSeconds)
        nextRunAt = try c.decodeIfPresent(String.self, forKey: .nextRunAt)
        lastRunAt = try c.decodeIfPresent(String.self, forKey: .lastRunAt)
        lastStatus = try c.decodeIfPresent(String.self, forKey: .lastStatus)
        runningRunId = try c.decodeIfPresent(String.self, forKey: .runningRunId)
        failureStreak = try c.decodeIfPresent(Int.self, forKey: .failureStreak) ?? 0
        createdVia = try c.decodeIfPresent(String.self, forKey: .createdVia) ?? "user"
        upcoming = try c.decodeIfPresent([String].self, forKey: .upcoming) ?? []
    }

    /// "cron 0 7 * * * (Asia/Kuwait)"-style summary for lists.
    public var whenSummary: String {
        let what: String = switch kind {
        case "interval": "Every \(expr)"
        case "once": "Once at \(expr)"
        case "rrule": expr
        default: Self.describeCron(expr) ?? "Custom schedule (\(expr))"
        }
        return "\(what) · \(tz)"
    }

    /// Plain words for the common five-field cron shapes; nil when it is not one of them.
    public static func describeCron(_ expr: String) -> String? {
        let f = expr.split(separator: " ").map(String.init)
        guard f.count == 5, f[2] == "*", f[3] == "*", let m = Int(f[0]), (0..<60).contains(m) else { return nil }
        if f[1] == "*" && f[4] == "*" { return m == 0 ? "Every hour" : "Every hour at :\(String(format: "%02d", m))" }
        guard let h = Int(f[1]), (0..<24).contains(h) else { return nil }
        var parts = DateComponents(); parts.hour = h; parts.minute = m
        let time = Calendar(identifier: .gregorian).date(from: parts).map { $0.formatted(date: .omitted, time: .shortened) } ?? "\(h):\(String(format: "%02d", m))"
        let days = ["0": "Sunday", "7": "Sunday", "1": "Monday", "2": "Tuesday", "3": "Wednesday", "4": "Thursday", "5": "Friday", "6": "Saturday",
                    "sun": "Sunday", "mon": "Monday", "tue": "Tuesday", "wed": "Wednesday", "thu": "Thursday", "fri": "Friday", "sat": "Saturday"]
        switch f[4].lowercased() {
        case "*": return "Every day at \(time)"
        case "1-5", "mon-fri": return "Weekdays at \(time)"
        case "0,6", "6,0", "sat,sun", "sun,sat": return "Weekends at \(time)"
        case let d: return days[d].map { "Every \($0) at \(time)" }
        }
    }
}

/// Fields for creating or editing a job. Nil budget fields mean "server default".
public struct ScheduleDraft: Encodable, Equatable, Sendable {
    public var name: String
    public var kind: String
    public var expr: String
    public var tz: String
    public var prompt: String
    public var notify: Bool
    public var enabled: Bool
    public var maxSteps: Int?
    public var maxTokens: Int?
    public var maxSeconds: Int?

    public init(name: String = "", kind: String = "cron", expr: String = "0 7 * * *",
                tz: String = TimeZone.current.identifier, prompt: String = "", notify: Bool = true,
                enabled: Bool = true, maxSteps: Int? = nil, maxTokens: Int? = nil, maxSeconds: Int? = nil) {
        self.name = name
        self.kind = kind
        self.expr = expr
        self.tz = tz
        self.prompt = prompt
        self.notify = notify
        self.enabled = enabled
        self.maxSteps = maxSteps
        self.maxTokens = maxTokens
        self.maxSeconds = maxSeconds
    }

    public init(_ s: Schedule) {
        self.init(name: s.name, kind: s.kind, expr: s.expr, tz: s.tz, prompt: s.prompt, notify: s.notify,
                  enabled: s.enabled, maxSteps: s.maxSteps, maxTokens: s.maxTokens, maxSeconds: s.maxSeconds)
    }

    enum CodingKeys: String, CodingKey {
        case name, kind, expr, tz, prompt, notify, enabled
        case maxSteps = "max_steps"
        case maxTokens = "max_tokens"
        case maxSeconds = "max_seconds"
    }

    /// Always sends the budget keys (null resets to the default on PATCH).
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(kind, forKey: .kind)
        try c.encode(expr, forKey: .expr)
        try c.encode(tz, forKey: .tz)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(notify, forKey: .notify)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(maxSteps, forKey: .maxSteps)
        try c.encode(maxTokens, forKey: .maxTokens)
        try c.encode(maxSeconds, forKey: .maxSeconds)
    }
}

public struct ScheduleRun: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var trigger: String
    public var status: String
    public var error: String?
    public var tokens: Int
    public var steps: Int
    public var seconds: Double
    public var startedAt: String
    public var conversationId: String?
    enum CodingKeys: String, CodingKey {
        case id, trigger, status, error, tokens, steps, seconds
        case startedAt = "started_at"
        case conversationId = "conversation_id"
    }
}

public struct ScheduleLaunch: Codable, Sendable {
    public var status: String
    public var reason: String?
    public var runId: String?
    public var conversationId: String?
    enum CodingKeys: String, CodingKey {
        case status, reason
        case runId = "run_id"
        case conversationId = "conversation_id"
    }
}

public struct SchedulePreview: Codable, Sendable {
    public var nextLocal: [String]
    enum CodingKeys: String, CodingKey { case nextLocal = "next_local" }
}

// MARK: - Autonomy status and ESTOP

public struct AutonomyLimits: Codable, Hashable, Sendable {
    public var paused: Bool
    public var globalPaused: Bool
    public var dailyTokens: Int
    public var dailyRuns: Int
    public var maxSchedules: Int
    public var usedTokensToday: Int
    public var runsToday: Int
    enum CodingKeys: String, CodingKey {
        case paused
        case globalPaused = "global_paused"
        case dailyTokens = "daily_tokens"
        case dailyRuns = "daily_runs"
        case maxSchedules = "max_schedules"
        case usedTokensToday = "used_tokens_today"
        case runsToday = "runs_today"
    }
}

public struct AutonomyStatus: Codable, Hashable, Sendable {
    public var autonomy: AutonomyLimits
    public var activeRuns: Int
    public var pushConfigured: Bool
    enum CodingKeys: String, CodingKey {
        case autonomy
        case activeRuns = "active_runs"
        case pushConfigured = "push_configured"
    }
}

/// A subagent run spawned by `delegate_task`.
public struct ChildRun: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var conversationId: String
    public var status: String
    public var error: String?
    public var title: String?
    public var content: String
    enum CodingKeys: String, CodingKey {
        case id, status, error, title, content
        case conversationId = "conversation_id"
    }
}

public struct PushTestResult: Codable, Sendable {
    public var sent: Int
    public var failed: [String]
    public var pushConfigured: Bool
    enum CodingKeys: String, CodingKey {
        case sent, failed
        case pushConfigured = "push_configured"
    }
}

// MARK: - Client

extension HarnessClient {
    // Inbox

    public func inbox(unreadOnly: Bool = false, before: String? = nil, limit: Int = 50) async throws -> InboxPage {
        var q = [URLQueryItem(name: "limit", value: String(limit))]
        if unreadOnly { q.append(.init(name: "unread", value: "true")) }
        if let before { q.append(.init(name: "before", value: before)) }
        return try await send(request("v1/inbox", query: q))
    }

    /// Returns the new unread count.
    @discardableResult
    public func markInbox(_ id: String, read: Bool) async throws -> Int {
        struct B: Encodable { let read: Bool }
        struct R: Decodable { let unread_count: Int }
        return try await send(request("v1/inbox/\(id)", method: "PATCH", body: B(read: read)), as: R.self).unread_count
    }

    public func markAllInboxRead() async throws {
        struct R: Decodable { let unread_count: Int }
        _ = try await send(request("v1/inbox/read-all", method: "POST"), as: R.self)
    }

    public func deleteInboxItem(_ id: String) async throws {
        try await sendEmpty(request("v1/inbox/\(id)", method: "DELETE"))
    }

    // Schedules

    public func schedules() async throws -> [Schedule] {
        struct R: Decodable { let data: [Schedule] }
        return try await send(request("v1/schedules"), as: R.self).data
    }

    public func createSchedule(_ d: ScheduleDraft) async throws -> Schedule {
        try await send(request("v1/schedules", method: "POST", body: d))
    }

    public func updateSchedule(_ id: String, _ d: ScheduleDraft) async throws -> Schedule {
        try await send(request("v1/schedules/\(id)", method: "PATCH", body: d))
    }

    public func setSchedule(_ id: String, enabled: Bool) async throws -> Schedule {
        struct B: Encodable { let enabled: Bool }
        return try await send(request("v1/schedules/\(id)", method: "PATCH", body: B(enabled: enabled)))
    }

    public func deleteSchedule(_ id: String) async throws {
        try await sendEmpty(request("v1/schedules/\(id)", method: "DELETE"))
    }

    /// Run a job now. A skipped launch (paused, over budget, still running) throws with the reason.
    public func runSchedule(_ id: String) async throws -> ScheduleLaunch {
        try await send(request("v1/schedules/\(id)/run", method: "POST"))
    }

    public func scheduleRuns(_ id: String, limit: Int = 20) async throws -> [ScheduleRun] {
        struct R: Decodable { let data: [ScheduleRun] }
        return try await send(request("v1/schedules/\(id)/runs", query: [.init(name: "limit", value: String(limit))]), as: R.self).data
    }

    public func previewSchedule(kind: String, expr: String, tz: String) async throws -> SchedulePreview {
        struct B: Encodable { let kind, expr, tz: String }
        return try await send(request("v1/schedules/preview", method: "POST", body: B(kind: kind, expr: expr, tz: tz)))
    }

    // Autonomy and ESTOP

    public func autonomy() async throws -> AutonomyStatus { try await send(request("v1/autonomy")) }

    /// `pause`, `resume` or `kill` (cancel everything running and stop the sandbox).
    public func estop(_ action: String) async throws -> AutonomyStatus {
        struct B: Encodable { let action: String }
        return try await send(request("v1/autonomy/estop", method: "POST", body: B(action: action)))
    }

    /// Admin: server-wide pause / resume / kill.
    public func adminEstop(_ action: String) async throws {
        struct B: Encodable { let action: String }
        struct R: Decodable { let global_paused: Bool }
        _ = try await send(request("v1/admin/estop", method: "POST", body: B(action: action)), as: R.self)
    }

    // Subagents

    public func subagents(ofMessage id: String) async throws -> [ChildRun] {
        struct R: Decodable { let data: [ChildRun] }
        return try await send(request("v1/messages/\(id)/subagents"), as: R.self).data
    }

    // Push devices

    /// Register this phone's APNs token. `environment` is `sandbox` (debug builds) or `production`.
    public func registerDevice(token: String, environment: String, bundleId: String, label: String) async throws {
        struct B: Encodable { let token, environment, bundle_id, label, platform: String }
        struct R: Decodable { let id: String }
        _ = try await send(request("v1/devices", method: "POST",
                                   body: B(token: token, environment: environment, bundle_id: bundleId, label: label, platform: "ios")),
                           as: R.self)
    }

    public func unregisterDevice(token: String) async throws {
        try await sendEmpty(request("v1/devices/\(token)", method: "DELETE"))
    }

    public func testPush() async throws -> PushTestResult {
        try await send(request("v1/devices/test", method: "POST"))
    }
}
