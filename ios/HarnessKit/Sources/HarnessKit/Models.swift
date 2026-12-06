import Foundation

// MARK: - Accounts

public struct ServerInfo: Codable, Sendable {
    public var name: String
    public var version: String
    /// True when the request came through Cloudflare Access with a valid token.
    public var access: Bool?
    /// True when the request passed the server's Tailscale gate.
    public var tailscale: Bool?
}

public struct User: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var email: String
    public var name: String
    public var role: String
    public var disabled: Bool
    public var googleLinked: Bool?
    public var mustChangePassword: Bool?
    public var isAdmin: Bool { role == "admin" }
    enum CodingKeys: String, CodingKey {
        case id, email, name, role, disabled
        case googleLinked = "google_linked"
        case mustChangePassword = "must_change_password"
    }
}

/// Answer to login and register.
public struct SessionGrant: Codable, Sendable {
    public var token: String
    public var sessionId: String
    public var user: User
    enum CodingKeys: String, CodingKey {
        case token, user
        case sessionId = "session_id"
    }
}

public struct Me: Codable, Sendable {
    public var user: User
    public var sessionId: String
    /// False for Google-only accounts, which confirm deletion with their email.
    public var hasPassword: Bool?
    enum CodingKeys: String, CodingKey {
        case user
        case sessionId = "session_id"
        case hasPassword = "has_password"
    }
}

public struct DeviceSession: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var createdAt: String
    public var lastSeenAt: String
    enum CodingKeys: String, CodingKey {
        case id, label
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
    }
}

public struct Invite: Codable, Sendable {
    public var code: String
}

// MARK: - Models

/// One entry of `/v1/models`. Only `id` is guaranteed: older servers send
/// nothing else, so every friendly field stays optional.
public struct ModelInfo: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Friendly name, e.g. "Llama 3.3 70B Instruct (free)". One name covers an effort family.
    public var name: String?
    /// Vendor slug, e.g. "meta-llama".
    public var provider: String?
    /// Picker heading, e.g. "Meta".
    public var group: String?
    /// The ids of this model's effort variants, lowest effort first, when it has at least two.
    public var efforts: [String]?
    /// This variant's effort label, e.g. "Deep", when `efforts` is set.
    public var effort: String?
    public var ownedBy: String?
    public var contextLength: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, provider, group, efforts, effort
        case ownedBy = "owned_by"
        case contextLength = "context_length"
    }

    public init(id: String, name: String? = nil, provider: String? = nil, group: String? = nil,
                efforts: [String]? = nil, effort: String? = nil, ownedBy: String? = nil, contextLength: Int? = nil) {
        self.id = id
        self.name = name
        self.provider = provider
        self.group = group
        self.efforts = efforts
        self.effort = effort
        self.ownedBy = ownedBy
        self.contextLength = contextLength
    }

    /// The server's name, else a known name for older servers, else the raw id.
    public var displayName: String {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        return ModelInfo.knownNames[id] ?? id
    }

    /// The effort family this model belongs to, when it has two or more variants.
    public var effortFamily: [String]? {
        guard let efforts, efforts.count > 1 else { return nil }
        return efforts
    }

    /// Short label for this model in an effort menu.
    public var effortName: String {
        if let effort = effort?.trimmingCharacters(in: .whitespacesAndNewlines), !effort.isEmpty { return effort }
        return ModelInfo.knownEfforts[id] ?? displayName
    }

    /// `displayName`, plus the effort for a variant of an effort family ("DeepSeek · Max"),
    /// so lists that pick one exact model never show two identical rows.
    public var choiceName: String {
        effortFamily == nil ? displayName : "\(displayName) · \(effortName)"
    }

    /// Names for servers that predate `name`.
    static let knownNames = [
        "deepseek-instant": "DeepSeek Instant",
        "deepseek-low": "DeepSeek Fast",
        "deepseek-deep": "DeepSeek Deep",
        "deepseek-max": "DeepSeek Max",
    ]
    static let knownEfforts = [
        "deepseek-instant": "Instant",
        "deepseek-low": "Fast",
        "deepseek-deep": "Deep",
        "deepseek-max": "Max",
    ]
}

public struct ModelList: Codable, Sendable {
    public var data: [ModelInfo]
    /// The model the server uses for new chats.
    public var `default`: String?
    /// Which list the server returned: "offered", "auto" or "all". Absent on older servers.
    public var source: String?
    /// Set when the local model can't be reached; Claude and Codex are still listed.
    public var engineError: String?

    enum CodingKeys: String, CodingKey {
        case data, `default`, source
        case engineError = "engine_error"
    }
}

/// One picker row: a single model, or a whole effort family.
public struct ModelRow: Hashable, Identifiable, Sendable {
    /// The id picking this row selects: the current variant of a family, else its first listed one.
    public var id: String
    public var name: String
    /// The family's effort labels, or the raw id when it differs from the name.
    public var detail: String
    /// The family's variant ids, or nil for a single model.
    public var efforts: [String]?
    public var selected: Bool
}

/// A titled run of picker rows.
public struct ModelGroup: Hashable, Identifiable, Sendable {
    public var name: String
    public var rows: [ModelRow]
    public var id: String { name }
}

/// Picker logic shared by the composer and the full model list.
public enum ModelCatalog {
    /// The heading for models without a group.
    public static let otherGroup = "Other"

    /// Rows grouped by `group` in first-seen order, one row per effort family,
    /// filtered so that every search term appears in the name, id, group,
    /// provider or family ids.
    public static func groups(_ models: [ModelInfo], query: String = "", current: String = "") -> [ModelGroup] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let byId = Dictionary(models.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var order: [String] = []
        var rows: [String: ModelInfo] = [:]
        for model in models where !model.id.isEmpty {
            let family = model.effortFamily
            let key = family.map { "efforts:" + $0.joined(separator: ",") } ?? "id:" + model.id
            if rows[key] != nil {
                // A family shows its current variant when the current model is one of them.
                if family != nil && model.id == current { rows[key] = model }
                continue
            }
            order.append(key)
            rows[key] = model
        }
        var groupOrder: [String] = []
        var grouped: [String: [ModelRow]] = [:]
        for key in order {
            guard let model = rows[key] else { continue }
            let family = model.effortFamily
            let name = model.displayName
            let detail = family.map { $0.map { byId[$0]?.effortName ?? ModelInfo(id: $0).effortName }.joined(separator: " · ") }
                ?? (name != model.id ? model.id : "")
            if !terms.isEmpty {
                let haystack = ([name, model.id, model.group, model.provider].compactMap { $0 } + (family ?? []))
                    .joined(separator: " ").lowercased()
                guard terms.allSatisfy({ haystack.contains($0) }) else { continue }
            }
            let group = model.group.flatMap { $0.isEmpty ? nil : $0 } ?? otherGroup
            if grouped[group] == nil { groupOrder.append(group) }
            let selected = family?.contains(current) ?? (model.id == current)
            grouped[group, default: []].append(ModelRow(id: model.id, name: name, detail: detail, efforts: family, selected: selected))
        }
        return groupOrder.map { ModelGroup(name: $0, rows: grouped[$0] ?? []) }
    }

    /// The full list with offered models it does not mention appended, as the web picker does.
    public static func merge(all: [ModelInfo], offered: [ModelInfo]) -> [ModelInfo] {
        let ids = Set(all.map(\.id))
        return all + offered.filter { !ids.contains($0.id) }
    }

    /// The first entry for `id` across `lists`.
    public static func info(for id: String, in lists: [ModelInfo]...) -> ModelInfo? {
        for list in lists { if let found = list.first(where: { $0.id == id }) { return found } }
        return nil
    }

    /// The effort variants to offer for `id`, lowest effort first, or empty when it has none.
    public static func effortChoices(for id: String, in models: [ModelInfo]) -> [ModelInfo] {
        guard let family = models.first(where: { $0.id == id })?.effortFamily else { return [] }
        return family.map { variant in models.first(where: { $0.id == variant }) ?? ModelInfo(id: variant) }
    }
}

// MARK: - Chat

public struct Conversation: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var ownerId: String? = nil
    public var title: String?
    public var model: String
    public var systemPrompt: String?
    public var pinned: Bool
    public var archived: Bool
    public var activeLeaf: String?
    public var createdAt: String
    public var updatedAt: String
    public var folderId: String?
    public var presetId: String?
    public var projectId: String?
    public var tags: [String]?

    enum CodingKeys: String, CodingKey {
        case id, title, model, pinned, archived, tags
        case ownerId = "owner_id"
        case folderId = "folder_id"
        case presetId = "preset_id"
        case projectId = "project_id"
        case systemPrompt = "system_prompt"
        case activeLeaf = "active_leaf"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public var displayTitle: String { title ?? "New chat" }
}

/// `GET /v1/conversations/{id}`: the conversation and its visible branch.
public struct ConversationDetail: Codable, Sendable {
    public var conversation: Conversation
    public var messages: [Message]
    public var activeRunId: String?
    public var queuedMessages: [QueuedChatMessage]? = nil
    enum CodingKeys: String, CodingKey {
        case conversation, messages
        case activeRunId = "active_run_id"
        case queuedMessages = "queued_messages"
    }
}

/// `PATCH /v1/conversations/{id}`; `messages` only when the branch changed.
public struct ConversationUpdate: Codable, Sendable {
    public var conversation: Conversation
    public var messages: [Message]?
}

public struct ConversationPage: Codable, Sendable {
    public var data: [Conversation]
    public var nextBefore: String?
    enum CodingKeys: String, CodingKey {
        case data
        case nextBefore = "next_before"
    }
}

/// A citation: a web page (`url`) or a passage of an uploaded document (`kind == "file"`).
public struct Source: Codable, Hashable, Sendable {
    public var title: String?
    public var url: String?
    public var kind: String?
    /// The number the model cites, e.g. 2 for [2].
    public var n: Int?
    public var fileId: String?
    public var page: Int?
    public var snippet: String?

    public init(title: String? = nil, url: String? = nil, kind: String? = nil, n: Int? = nil,
                fileId: String? = nil, page: Int? = nil, snippet: String? = nil) {
        self.title = title; self.url = url; self.kind = kind; self.n = n
        self.fileId = fileId; self.page = page; self.snippet = snippet
    }

    public var isFile: Bool { kind == "file" }
    /// Stable identity for lists.
    public var key: String { url ?? "file:\(fileId ?? ""):\(page ?? 0):\(n ?? 0):\(snippet?.prefix(24) ?? "")" }

    enum CodingKeys: String, CodingKey {
        case title, url, kind, n, page, snippet
        case fileId = "file_id"
    }
}

public struct Message: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var conversationId: String
    public var parentId: String?
    public var role: String
    public var content: String
    public var thinking: String?
    public var model: String?
    public var sources: [Source]?
    /// Files and knowledge bases sent with a user message.
    public var attachments: [Attachment]?
    public var status: String
    public var createdAt: String
    /// All replies to the same parent, oldest first (for the ‹ 2/3 › switcher).
    public var siblingIds: [String]
    /// Names of the tools this reply called (from the stored `tool_calls`).
    public var toolNames: [String] = []
    public var toolCalls: [StoredToolCall] = []

    enum CodingKeys: String, CodingKey {
        case id, role, content, thinking, model, sources, status, attachments
        case conversationId = "conversation_id"
        case parentId = "parent_id"
        case createdAt = "created_at"
        case siblingIds = "sibling_ids"
        case toolCalls = "tool_calls"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        conversationId = try c.decode(String.self, forKey: .conversationId)
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        role = try c.decode(String.self, forKey: .role)
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        sources = try? c.decodeIfPresent([Source].self, forKey: .sources)
        attachments = try? c.decodeIfPresent([Attachment].self, forKey: .attachments)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "done"
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        siblingIds = try c.decodeIfPresent([String].self, forKey: .siblingIds) ?? []
        toolCalls = (try? c.decodeIfPresent([StoredToolCall].self, forKey: .toolCalls)) ?? []
        toolNames = toolCalls.compactMap(\.name)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(conversationId, forKey: .conversationId)
        try c.encodeIfPresent(parentId, forKey: .parentId)
        try c.encode(role, forKey: .role)
        try c.encode(content, forKey: .content)
        try c.encodeIfPresent(thinking, forKey: .thinking)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(sources, forKey: .sources)
        try c.encode(status, forKey: .status)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(siblingIds, forKey: .siblingIds)
        if !toolCalls.isEmpty { try c.encode(toolCalls, forKey: .toolCalls) }
    }

    public init(id: String, conversationId: String, parentId: String? = nil, role: String,
                content: String, thinking: String? = nil, model: String? = nil,
                status: String, createdAt: String = ISO8601DateFormatter().string(from: .now),
                attachments: [Attachment]? = nil) {
        self.id = id
        self.conversationId = conversationId
        self.parentId = parentId
        self.role = role
        self.content = content
        self.thinking = thinking
        self.model = model
        self.sources = nil
        self.attachments = attachments
        self.status = status
        self.createdAt = createdAt
        self.siblingIds = [id]
    }
}

/// Canonical activity survives reconnects, including inner calls whose result the program omitted.
public struct StoredToolCall: Codable, Hashable, Sendable {
    public let id: String?
    public let name: String?
    public let parentCallId: String?
    public let ok: Bool?
    public let status: String?
    public let preview: String?
    enum CodingKeys: String, CodingKey {
        case id, name, ok, status, preview
        case parentCallId = "parent_call_id"
    }
}

/// `202 Accepted` answer when sending with `stream: false`.
public struct RunAccepted: Codable, Sendable {
    public var runId: String
    public var assistantMessageId: String
    enum CodingKeys: String, CodingKey {
        case runId = "run_id"
        case assistantMessageId = "assistant_message_id"
    }
}

// MARK: - Run events

/// One event of a run stream (`POST …/messages`, `…/regenerate`, `…/edit`, `GET /v1/runs/{id}/events`).
public enum StreamEvent: Sendable, Equatable {
    case messageQueued(QueuedChatMessage)
    case messagesSteered(messages: [Message], queueIds: [String])
    /// First event. `userMessage` is nil for a regenerate.
    case created(runId: String, assistantMessageId: String, userMessage: Message?)
    case queued
    case modelChanged(String)
    case retrying
    case retryResumed
    case started
    case thinking(String)
    case delta(String)
    case toolStarted(id: String, name: String, summary: String, parentCallId: String? = nil)
    case toolCompleted(id: String, name: String, ok: Bool, sources: [Source], status: String = "completed")
    /// Live output of a tool running on a remote computer (CLI agent).
    case toolOutput(id: String, text: String)
    /// The whole result of a remote tool (sent right after `toolCompleted`'s event data).
    case toolResult(id: String, output: String)
    /// The run waits for someone to allow an action (see `Approval`).
    case approvalRequested(Approval)
    /// approved | denied | cancelled | expired, and the device that answered.
    case approvalResolved(id: String, decision: String, by: String?)
    /// The learning loop saved or proposed something during this reply.
    case learned(LearnedCard)
    case usage(promptTokens: Int, completionTokens: Int)
    case completed(thinkingSeconds: Double?, sources: [Source])
    /// Attached documents are being read (before the model starts).
    case retrievalStarted(files: [String])
    /// Passages given to the model, numbered as it will cite them.
    case retrievalCompleted(sources: [Source])
    case titleUpdated(String)
    case failed(String)
    case cancelled
    /// Sent instead of the live stream when the run finished long ago.
    case snapshot(Message)
    /// `delegate_task` started a child run (shown nested under the tool call).
    case subagentStarted(toolCallId: String, runId: String, conversationId: String, goal: String)
    case subagentCompleted(runId: String, status: String, preview: String)
    /// A background run gave the engine to a chat; the text so far is replaced by `content`.
    case preempted(content: String, thinking: String)
    /// Always last.
    case ended(status: String)
    /// A long chat was summarised so it can keep going; `memoriesSaved` details went to memory.
    case compacted(memoriesSaved: Int)
    case unknown(String)

    public var isEnd: Bool { if case .ended = self { true } else { false } }

    private static func sources(_ v: Any?) -> [Source] {
        (v as? [[String: Any]] ?? []).compactMap { d in
            guard let data = try? JSONSerialization.data(withJSONObject: d),
                  let s = try? JSONDecoder().decode(Source.self, from: data),
                  s.url != nil || s.isFile else { return nil }
            return s
        }
    }

    public init(event: String, data: String) throws {
        let d = Data(data.utf8)
        let obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        switch event {
        case "message.queued":
            struct P: Decodable { let queued_message: QueuedChatMessage }
            self = .messageQueued(try JSONDecoder().decode(P.self, from: d).queued_message)
        case "messages.steered":
            struct P: Decodable { let messages: [Message]; let queue_ids: [String] }
            let p = try JSONDecoder().decode(P.self, from: d)
            self = .messagesSteered(messages: p.messages, queueIds: p.queue_ids)
        case "message.created":
            struct P: Decodable {
                let run_id: String
                let assistant_message_id: String
                let user_message: Message?
            }
            let p = try JSONDecoder().decode(P.self, from: d)
            self = .created(runId: p.run_id, assistantMessageId: p.assistant_message_id, userMessage: p.user_message)
        case "run.queued": self = .queued
        case "run.model_changed": self = .modelChanged(obj["model"] as? String ?? "")
        case "run.retrying": self = .retrying
        case "run.retry_resumed": self = .retryResumed
        case "run.started": self = .started
        case "thinking.delta": self = .thinking(obj["text"] as? String ?? "")
        case "message.delta": self = .delta(obj["text"] as? String ?? "")
        case "tool.started":
            let args = obj["arguments"] as? [String: Any] ?? [:]
            let summary = (args["query"] ?? args["url"] ?? args["command"] ?? args["path"] ?? args["pattern"] ?? args["name"]) as? String ?? ""
            self = .toolStarted(id: obj["id"] as? String ?? "", name: obj["name"] as? String ?? "", summary: summary, parentCallId: obj["parent_call_id"] as? String)
        case "tool.completed", "tool.failed", "tool.cancelled":
            self = .toolCompleted(id: obj["id"] as? String ?? "", name: obj["name"] as? String ?? "",
                                  ok: event == "tool.completed" && (obj["ok"] as? Bool ?? false), sources: Self.sources(obj["sources"]), status: obj["status"] as? String ?? String(event.dropFirst(5)))
        case "tool.output": self = .toolOutput(id: obj["id"] as? String ?? "", text: obj["text"] as? String ?? "")
        case "approval.requested": self = Approval(json: obj).map(StreamEvent.approvalRequested) ?? .unknown(event)
        case "approval.resolved":
            self = .approvalResolved(id: obj["approval_id"] as? String ?? "", decision: obj["decision"] as? String ?? "",
                                     by: obj["by"] as? String)
        case "context.compacted":
            // Only whole-conversation summaries are worth telling the user about.
            self = (obj["reason"] as? String) == "conversation" ? .compacted(memoriesSaved: obj["memories_saved"] as? Int ?? 0) : .unknown(event)
        case "learning.learned": self = .learned(try JSONDecoder().decode(LearnedCard.self, from: d))
        case "usage":
            self = .usage(promptTokens: obj["prompt_tokens"] as? Int ?? 0,
                          completionTokens: obj["completion_tokens"] as? Int ?? 0)
        case "message.completed":
            self = .completed(thinkingSeconds: obj["thinking_seconds"] as? Double, sources: Self.sources(obj["sources"]))
        case "title.updated": self = .titleUpdated(obj["title"] as? String ?? "")
        case "retrieval.started": self = .retrievalStarted(files: obj["files"] as? [String] ?? [])
        case "retrieval.completed": self = .retrievalCompleted(sources: Self.sources(obj["sources"]))
        case "run.failed": self = .failed(obj["message"] as? String ?? "Generation failed")
        case "run.cancelled": self = .cancelled
        case "message.snapshot":
            struct P: Decodable { let message: Message }
            self = .snapshot(try JSONDecoder().decode(P.self, from: d).message)
        case "run.ended": self = .ended(status: obj["status"] as? String ?? "done")
        case "subagent.started":
            self = .subagentStarted(toolCallId: obj["tool_call_id"] as? String ?? "", runId: obj["run_id"] as? String ?? "",
                                    conversationId: obj["conversation_id"] as? String ?? "", goal: obj["goal"] as? String ?? "")
        case "subagent.completed":
            self = .subagentCompleted(runId: obj["run_id"] as? String ?? "", status: obj["status"] as? String ?? "done",
                                      preview: obj["preview"] as? String ?? (obj["error"] as? String ?? ""))
        case "run.preempted": self = .preempted(content: obj["content"] as? String ?? "", thinking: obj["thinking"] as? String ?? "")
        default: self = .unknown(event)
        }
    }
}
