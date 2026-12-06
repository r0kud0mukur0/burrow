import Foundation

public struct ToolApprovalSettings: Codable, Sendable {
    public struct Preset: Codable, Identifiable, Sendable {
        public var label: String
        public var command: String
        public var id: String { command }
    }
    public var mode: String?
    public var effectiveMode: String?
    public var enforcement: String
    public var safeCommands: [String]
    public var presets: [Preset]
    enum CodingKeys: String, CodingKey {
        case mode, enforcement, presets
        case effectiveMode = "effective_mode", safeCommands = "safe_commands"
    }
}

extension HarnessClient {
    public func toolApprovalSettings(admin: Bool = false) async throws -> ToolApprovalSettings {
        try await send(request(admin ? "v1/admin/settings/tool-approvals" : "v1/me/tool-approvals"))
    }
    public func updateToolApprovalMode(_ mode: String) async throws -> ToolApprovalSettings {
        struct Body: Encodable { let mode: String }
        return try await send(request("v1/me/tool-approvals", method: "PUT", body: Body(mode: mode)))
    }
    public func updateToolApprovalPolicy(enforcement: String, commands: [String]) async throws -> ToolApprovalSettings {
        struct Body: Encodable { let enforcement: String; let safe_commands: [String] }
        return try await send(request("v1/admin/settings/tool-approvals", method: "PUT", body: Body(enforcement: enforcement, safe_commands: commands)))
    }
}

// MARK: - Remote control models (docs/API.md: Live sync, Approvals, Remote agents)

/// A `burrow agent` session on someone's computer.
public struct AgentSession: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var conversationId: String
    public var host: String
    public var cwd: String
    public var os: String
    public var shell: String
    /// ask | edits | yolo
    public var mode: String
    public var online: Bool
    public var title: String?
    public var activeRunId: String?
    public var lastSeenAt: String
    /// Number of "always allow" answers in effect.
    public var alwaysCount: Int

    enum CodingKeys: String, CodingKey {
        case id, host, cwd, os, shell, mode, online, title
        case conversationId = "conversation_id"
        case activeRunId = "active_run_id"
        case lastSeenAt = "last_seen_at"
        case allowRules = "allow_rules"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        conversationId = try c.decode(String.self, forKey: .conversationId)
        host = try c.decode(String.self, forKey: .host)
        cwd = try c.decode(String.self, forKey: .cwd)
        os = try c.decodeIfPresent(String.self, forKey: .os) ?? ""
        shell = try c.decodeIfPresent(String.self, forKey: .shell) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "ask"
        online = try c.decodeIfPresent(Bool.self, forKey: .online) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
        activeRunId = try c.decodeIfPresent(String.self, forKey: .activeRunId)
        lastSeenAt = try c.decodeIfPresent(String.self, forKey: .lastSeenAt) ?? ""
        struct Rule: Decodable {}
        alwaysCount = (try? c.decodeIfPresent([Rule].self, forKey: .allowRules))??.count ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(conversationId, forKey: .conversationId)
        try c.encode(host, forKey: .host)
        try c.encode(cwd, forKey: .cwd)
        try c.encode(mode, forKey: .mode)
        try c.encode(online, forKey: .online)
    }

    public var displayTitle: String {
        if let t = title, !t.isEmpty { return t }
        return cwd.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? cwd
    }

    public static let modes: [(id: String, label: String)] = [
        ("ask", "Ask before edits and commands"),
        ("edits", "Edits run, commands ask"),
        ("yolo", "Run everything"),
    ]
}

public struct AgentSessionList: Codable, Sendable {
    public var data: [AgentSession]
}

/// A question a run is waiting on: allow or deny one action.
public struct Approval: Hashable, Identifiable, Sendable {
    public struct QuestionOption: Hashable, Sendable {
        public var label: String
        public var description: String
    }
    public struct AlwaysOption: Hashable, Sendable {
        public var scope: String
        public var label: String
    }

    public var id: String
    public var runId: String
    public var conversationId: String
    public var tool: String
    public var summary: String
    public var source: String
    /// What exactly would happen: the command, or the file change as a small diff.
    public var detail: String
    public var alwaysOptions: [AlwaysOption]
    public var questionOptions: [QuestionOption]
    public var isQuestion: Bool { tool == "ask_user" }

    public init?(json obj: [String: Any]) {
        guard let id = obj["approval_id"] as? String, let run = obj["run_id"] as? String else { return nil }
        self.id = id
        runId = run
        conversationId = obj["conversation_id"] as? String ?? ""
        tool = obj["tool"] as? String ?? ""
        summary = obj["summary"] as? String ?? tool
        source = obj["source"] as? String ?? ""
        let args = obj["arguments"] as? [String: Any] ?? [:]
        questionOptions = (args["options"] as? [[String: Any]] ?? []).compactMap { option in
            guard let label = option["label"] as? String else { return nil }
            return QuestionOption(label: label, description: option["description"] as? String ?? "")
        }
        let s = { (k: String) in args[k] as? String ?? "" }
        switch tool {
        case "run_shell": detail = s("command")
        case "edit_file":
            let minus = s("old_string").split(separator: "\n", omittingEmptySubsequences: false).map { "- \($0)" }
            let plus = s("new_string").split(separator: "\n", omittingEmptySubsequences: false).map { "+ \($0)" }
            detail = ([s("path")] + minus + plus).prefix(40).joined(separator: "\n")
        case "write_file":
            detail = ([s("path")] + s("content").split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
                .prefix(40).joined(separator: "\n")
        default:
            let data = (try? JSONSerialization.data(withJSONObject: args, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            detail = String(data: data, encoding: .utf8) ?? ""
        }
        alwaysOptions = (obj["always_options"] as? [[String: Any]] ?? []).compactMap { o in
            guard let scope = o["scope"] as? String else { return nil }
            return AlwaysOption(scope: scope, label: o["label"] as? String ?? scope)
        }
    }
}

/// One event of the account channel (`GET /v1/events`).
public enum AccountEvent: Sendable {
    case hello(activeRuns: [(runId: String, conversationId: String)], approvals: [Approval], onlineSessions: [String])
    case conversationUpdated(id: String, deleted: Bool)
    case runStarted(runId: String, conversationId: String)
    case runEnded(runId: String, conversationId: String, status: String)
    case approvalRequested(Approval)
    case approvalResolved(id: String, conversationId: String)
    case agentPresence(sessionId: String, online: Bool)
    case agentUpdated(sessionId: String)
    /// This client fell behind: refetch.
    case resync
    case unknown(String)

    public init(event: String, data: String) {
        let obj = (try? JSONSerialization.jsonObject(with: Data(data.utf8))) as? [String: Any] ?? [:]
        let s = { (k: String) in obj[k] as? String ?? "" }
        switch event {
        case "hello":
            let runs = (obj["active_runs"] as? [[String: Any]] ?? []).map {
                (runId: $0["run_id"] as? String ?? "", conversationId: $0["conversation_id"] as? String ?? "")
            }
            let approvals = (obj["approvals"] as? [[String: Any]] ?? []).compactMap(Approval.init(json:))
            self = .hello(activeRuns: runs, approvals: approvals, onlineSessions: obj["agents_online"] as? [String] ?? [])
        case "conversation.updated": self = .conversationUpdated(id: s("conversation_id"), deleted: obj["deleted"] as? Bool ?? false)
        case "run.started": self = .runStarted(runId: s("run_id"), conversationId: s("conversation_id"))
        case "run.ended": self = .runEnded(runId: s("run_id"), conversationId: s("conversation_id"), status: s("status"))
        case "approval.requested": self = Approval(json: obj).map(AccountEvent.approvalRequested) ?? .unknown(event)
        case "approval.resolved": self = .approvalResolved(id: s("approval_id"), conversationId: s("conversation_id"))
        case "agent.presence": self = .agentPresence(sessionId: s("session_id"), online: obj["online"] as? Bool ?? false)
        case "agent.updated": self = .agentUpdated(sessionId: s("session_id"))
        case "resync": self = .resync
        default: self = .unknown(event)
        }
    }
}

// MARK: - Remote control API

/// Tracks runs by identity so one completed run cannot hide another on the same chat.
public struct ActiveChatRuns: Sendable {
    private var conversationsByRun: [String: String] = [:]
    public private(set) var revision = 0
    public init() {}

    public func isRunning(_ conversationId: String) -> Bool {
        conversationsByRun.values.contains(conversationId)
    }

    /// Ignore a snapshot if live events arrived while it was being fetched.
    @discardableResult
    public mutating func replace(_ runs: [(runId: String, conversationId: String)], ifRevisionMatches expected: Int) -> Bool {
        guard revision == expected else { return false }
        apply(.hello(activeRuns: runs, approvals: [], onlineSessions: []))
        return true
    }

    public mutating func apply(_ event: AccountEvent) {
        switch event {
        case .hello(let runs, _, _):
            revision += 1
            conversationsByRun = [:]
            for run in runs where !run.runId.isEmpty && !run.conversationId.isEmpty {
                conversationsByRun[run.runId] = run.conversationId
            }
        case .runStarted(let runId, let conversationId):
            revision += 1
            if !runId.isEmpty && !conversationId.isEmpty { conversationsByRun[runId] = conversationId }
        case .runEnded(let runId, _, _):
            revision += 1
            conversationsByRun.removeValue(forKey: runId)
        case .conversationUpdated(let id, let deleted) where deleted:
            revision += 1
            conversationsByRun = conversationsByRun.filter { $0.value != id }
        default: break
        }
    }
}

extension HarnessClient {
    /// Includes active work in accessible shared projects, as well as this account's runs.
    public func activeRuns() async throws -> [(runId: String, conversationId: String)] {
        struct Run: Decodable {
            let runId: String
            let conversationId: String
            enum CodingKeys: String, CodingKey { case runId = "run_id", conversationId = "conversation_id" }
        }
        struct Page: Decodable { let data: [Run] }
        let (data, response) = try await self.data(for: request("v1/runs"))
        try Self.check(response, body: data)
        return try JSONDecoder().decode(Page.self, from: data).data.map { ($0.runId, $0.conversationId) }
    }

    /// The account's live events. Runs until cancelled or the connection drops.
    public func accountEvents() -> AsyncThrowingStream<AccountEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let req = try self.request("v1/events", accept: "text/event-stream")
                    let (bytes, resp) = try await self.bytes(for: req)
                    defer { bytes.task.cancel() }
                    if (resp as? HTTPURLResponse).map({ !(200..<300).contains($0.statusCode) }) ?? true {
                        var body = Data()
                        for try await b in bytes { body.append(b) }
                        try Self.check(resp, body: body)
                    }
                    var parser = SSEParser()
                    for try await line in SSELineSplitter(bytes) {
                        guard let msg = parser.feed(line) else { continue }
                        continuation.yield(AccountEvent(event: msg.event, data: msg.data))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func agentSessions() async throws -> [AgentSession] {
        let (data, resp) = try await self.data(for: request("v1/agent/sessions"))
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(AgentSessionList.self, from: data).data
    }

    public func setAgentMode(_ sessionId: String, mode: String) async throws {
        struct B: Encodable { let mode: String }
        let (data, resp) = try await self.data(for: request("v1/agent/sessions/\(sessionId)", method: "PATCH", body: B(mode: mode)))
        try Self.check(resp, body: data)
    }

    public func clearAgentRules(_ sessionId: String) async throws {
        struct B: Encodable { let clear_rules = true }
        let (data, resp) = try await self.data(for: request("v1/agent/sessions/\(sessionId)", method: "PATCH", body: B()))
        try Self.check(resp, body: data)
    }

    public func approvals() async throws -> [Approval] {
        let (data, resp) = try await self.data(for: request("v1/approvals"))
        try Self.check(resp, body: data)
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (obj["data"] as? [[String: Any]] ?? []).compactMap(Approval.init(json:))
    }

    /// Approve or deny. `always` is one of the approval's `alwaysOptions` scopes.
    /// Throws `.http(409, …)` when another device answered first.
    public func answer(_ approval: Approval, approve: Bool, always: String? = nil) async throws {
        struct B: Encodable { let decision: String; let always: String? }
        let req = try request("v1/runs/\(approval.runId)/approvals/\(approval.id)", method: "POST",
                              body: B(decision: approve ? "approve" : "deny", always: always))
        let (data, resp) = try await self.data(for: req)
        try Self.check(resp, body: data)
    }

    /// A text answer never grants permission to a tool action. Nil skips the question.
    public func answerQuestion(_ question: Approval, answer: String?) async throws {
        struct Body: Encodable { let decision: String; let answer: String? }
        let req = try request("v1/runs/\(question.runId)/approvals/\(question.id)", method: "POST",
                              body: Body(decision: answer == nil ? "skip" : "answer", answer: answer))
        let (data, response) = try await self.data(for: req)
        try Self.check(response, body: data)
    }
}
