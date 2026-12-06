import Foundation
import HarnessKit
import Observation

/// A tool call shown under a reply while (and after) it runs.
struct ToolActivity: Identifiable, Hashable {
    let id: String
    let name: String
    let summary: String
    var done = false
    var ok = true
    var parentCallId: String?
    var status = "running"
    /// Output of a tool that ran on a remote computer (live while it runs).
    var output = ""

    var label: String {
        let activity = switch name {
        case "web_search": done ? "Searched “\(summary)”" : "Searching “\(summary)”…"
        case "fetch_url": done ? "Read \(URL(string: summary)?.host() ?? summary)" : "Reading \(URL(string: summary)?.host() ?? summary)…"
        case "run_shell": "$ \(summary)"
        case "read_file": "Read \(summary)"
        case "write_file": "Write \(summary)"
        case "edit_file": "Edit \(summary)"
        case "list_files": "List \(summary.isEmpty ? "." : summary)"
        case "search_files": "Search “\(summary)”"
        case "memory": done ? "Updated memory" : "Updating memory…"
        case "ask_user": done ? "Asked a question" : "Waiting for your answer"
        case "session_search": done ? "Recalled earlier chats" : "Searching earlier chats…"
        case "skills_list": done ? "Looked through skills" : "Looking through skills…"
        case "code_mode": done ? "Ran a tool program" : "Running a tool program…"
        case "skill_view": done ? "Read skill \(summary)" : "Reading skill \(summary)…"
        case "skill_manage": done ? "Updated skill \(summary)" : "Updating skill \(summary)…"
        case "delegate_task": done ? "Delegated to subagents" : "Delegating to subagents…"
        case "schedule": done ? "Updated scheduled jobs" : "Updating scheduled jobs…"
        case "kb_search": done ? "Searched documents for “\(summary)”" : "Searching documents for “\(summary)”…"
        case "read_document": done ? "Read a document" : "Reading a document…"
        case "retrieval": done ? "Read \(summary)" : "Reading \(summary)…"
        default: done ? "Used \(name)" : "Using \(name)…"
        }
        return (parentCallId == nil ? "" : "CodeMode · ") + (done && !ok ? "\(status == "cancelled" ? "Cancelled" : "Failed"): \(name)" : activity)
    }
}

/// A child run started by `delegate_task`, shown nested under the reply that spawned it.
struct SubagentActivity: Identifiable, Hashable {
    let id: String  // run id
    let conversationId: String
    var goal: String
    var status = "running"
    var preview = ""
    var running: Bool { status == "running" }
}

@MainActor @Observable
final class ChatViewModel {
    let conversationId: String
    var messages: [Message] = []
    var model = ""
    var ownerId: String?
    var archived = false
    var mode = "build"
    var modeBusy = false
    var title = "New chat"
    var draft = ""
    var isStreaming = false
    var queued = false
    var retrying = false
    var queuedMessages: [QueuedChatMessage] = []
    var queueSending = false
    private var readQueueIds: Set<String> = []
    private var queueRetry: (signature: String, key: String)?
    private var followupClient: HarnessClient?
    var canQueue: Bool { isStreaming && runId != nil && !queueSending && !modeBusy && !isLoading && !reconnectNeeded && !isUploading && !hasFailedAttachments }

    var error: String? {
        didSet { if error != nil, error != oldValue { HarnessHaptics.result(.error) } }
    }
    /// "This long chat was summarised…" after an automatic compaction.
    var notice: String?
    var isLoading = true
    var reconnectNeeded = false
    var recoveryEdit: Message?
    var recoveryEditText = ""
    /// Thinking time per assistant message id, for the "Thought for N s" label.
    var thinkingSeconds: [String: Double] = [:]
    var tools: [String: [ToolActivity]] = [:]
    /// What the learning loop saved or proposed from this chat.
    var learned: [LearnedCard] = []
    /// Subagents per assistant message id.
    var subagents: [String: [SubagentActivity]] = [:]
    /// Files and knowledge bases for the next message.
    var pending: [PendingAttachment] = []

    /// The run being shown, and the last event seen, so a dropped stream can resume.
    private var runId: String?
    private var assistantId: String?
    private var lastSeq = 0
    private var runEnded = true
    private var streamTask: Task<Void, Never>?
    private var streamGeneration = UUID()
    private var submittedDraft: String?
    private var submittedAttachmentIDs: Set<UUID> = []
    private struct RetryRequest: Equatable {
        let target: String
        let content: String
        let model: String
        let attachments: [Attachment]
    }
    private var retryRequest: RetryRequest?
    private var retryKey = UUID().uuidString
    private var replacingMessageID: String?
    private var loadGeneration = 0

    var awaitingAcceptance: Bool { isStreaming && runId == nil }
    var activeReply: Message? { assistantIndex.map { messages[$0] } }
    var activityLabel: String {
        if awaitingAcceptance { return "Sending request…" }
        if retrying { return "Reconnecting to the same model…" }
        if queued { return "Waiting for the model…" }
        if let id = assistantId, let tool = tools[id]?.last(where: { !$0.done }) {
            return tool.name == "run_shell" ? "Running a command…" : "Using tools…"
        }
        return "Working…"
    }
    var hasUnconfirmedRequest: Bool { retryRequest != nil && !isStreaming }
    var canSend: Bool { !modeBusy && !isStreaming && !isLoading && !reconnectNeeded && !isUploading && !hasFailedAttachments }

    init(conversationId: String) { self.conversationId = conversationId }

    func setMode(_ value: String, client: HarnessClient) async {
        guard !isStreaming, !isLoading, !modeBusy else { return }
        modeBusy = true
        defer { modeBusy = false }
        do { mode = try await client.setConversationMode(conversationId, mode: value).mode; error = nil }
        catch { self.error = error.localizedDescription }
    }

    func load(client: HarnessClient, report: @escaping (Error) -> Void) async {
        followupClient = client
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            async let detail = client.conversation(conversationId)
            async let currentMode = client.conversationMode(conversationId)
            let (d, savedMode) = try await (detail, currentMode)
            guard !Task.isCancelled, generation == loadGeneration else { return }
            ownerId = d.conversation.ownerId
            archived = d.conversation.archived
            mode = savedMode.mode
            messages = d.messages
            queuedMessages = (d.queuedMessages ?? []).filter { !readQueueIds.contains($0.id) }
            title = d.conversation.displayTitle
            // Preserve the submitted model while acceptance is uncertain so an explicit
            // unchanged retry keeps its original request identity.
            if retryRequest == nil { model = d.conversation.model }
            // Content is not a request identity: another client may send identical text.
            // Keep the draft until this POST (or an explicit retry with its same key) confirms it.
            reconnectNeeded = false
            error = nil
            if let rid = d.activeRunId, streamTask == nil {
                runId = rid
                assistantId = messages.last(where: { $0.role == "assistant" })?.id
                lastSeq = 0
                runEnded = false
                follow(client.events(runId: rid, after: 0), onTitle: { _ in })
            } else if streamTask == nil {
                runEnded = true; isStreaming = false; queued = false
            }
            if let cards = try? await client.learnedCards(conversationId: conversationId),
               !Task.isCancelled, generation == loadGeneration { learned = cards.data }
            guard !Task.isCancelled, generation == loadGeneration else { return }
            await loadSubagents(client: client)
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            reconnectNeeded = true
            report(error); self.error = error.localizedDescription
        }
    }

    /// Finished replies that delegated: fetch their child runs once.
    private func loadSubagents(client: HarnessClient) async {
        for m in messages where m.role == "assistant" && m.toolNames.contains("delegate_task") && subagents[m.id] == nil {
            guard let children = try? await client.subagents(ofMessage: m.id), !children.isEmpty else { continue }
            subagents[m.id] = children.map {
                SubagentActivity(id: $0.id, conversationId: $0.conversationId, goal: $0.title ?? "Subagent",
                                 status: $0.status, preview: String($0.content.prefix(400)))
            }
        }
    }

    // MARK: - Actions

    func send(client: HarnessClient, onTitle: @escaping (String) -> Void) {
        followupClient = client
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if isStreaming { if canQueue && !text.isEmpty { Task { await queueMessage(text, client: client) } }; return }
        guard !text.isEmpty, canSend else { return }
        let atts = pending.compactMap(\.attachment)
        submittedDraft = draft
        submittedAttachmentIDs = Set(pending.map(\.id))
        let key = requestKey(target: "send", content: text, attachments: atts)
        begin()
        follow(client.send(message: text, to: conversationId, model: model, attachments: atts, idempotencyKey: key), acceptsRequest: true, onTitle: onTitle)
    }

    private func addQueued(_ item: QueuedChatMessage) {
        guard item.status == "pending", !readQueueIds.contains(item.id), !queuedMessages.contains(where: { $0.id == item.id }) else { return }
        queuedMessages.append(item)
    }
    private func queueMessage(_ text: String, client: HarnessClient) async {
        guard !queueSending else { return }; queueSending = true; defer { queueSending = false }
        let attachments = pending.compactMap(\.attachment), ids = Set(pending.map(\.id))
        let signature = text + "\n" + attachments.map { "\($0.type):\($0.id)" }.joined(separator: ",")
        if queueRetry?.signature != signature { queueRetry = (signature, UUID().uuidString) }
        do {
            let result = try await client.queue(message: text, to: conversationId, attachments: attachments, idempotencyKey: queueRetry!.key)
            HarnessHaptics.accepted()
            queueRetry = nil
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
            pending.removeAll { ids.contains($0.id) }
            if let item = result.queuedMessage { addQueued(item) }
            followupClient = client
            if streamTask == nil { await load(client: client, report: { _ in }) }
        } catch { self.error = error.localizedDescription }
    }
    func removeQueued(_ id: String, client: HarnessClient) async {
        do { try await client.removeQueuedMessage(id, conversation: conversationId); queuedMessages.removeAll { $0.id == id } }
        catch { self.error = error.localizedDescription }
    }
    func resumeQueued(client: HarnessClient) async {
        do { _ = try await client.resumeQueuedMessages(conversation: conversationId); followupClient = client; await load(client: client, report: { _ in }) }
        catch { self.error = error.localizedDescription }
    }

    func regenerate(_ m: Message, client: HarnessClient) {
        guard canSend, messages.contains(where: { $0.id == m.id }) else { return }
        replacingMessageID = m.id
        let key = requestKey(target: "regenerate:\(m.id)", content: "")
        begin()
        follow(client.regenerate(m.id, model: model, idempotencyKey: key), acceptsRequest: true, onTitle: { _ in })
    }

    @discardableResult func edit(_ m: Message, to text: String, client: HarnessClient) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !text.isEmpty else { return false }
        let exactRetry = retryRequest == RetryRequest(target: "edit:\(m.id)", content: text, model: model, attachments: [])
        guard exactRetry || messages.contains(where: { $0.id == m.id }) else {
            error = "The original message is no longer on this branch. Open its earlier version before changing this edit."
            return false
        }
        replacingMessageID = m.id
        recoveryEdit = m; recoveryEditText = text
        let key = requestKey(target: "edit:\(m.id)", content: text)
        begin()
        follow(client.edit(m.id, content: text, model: model, idempotencyKey: key), acceptsRequest: true, onTitle: { _ in })
        return true
    }

    /// Show the previous (-1) or next (+1) sibling of `m` and the newest branch below it.
    func switchSibling(of m: Message, by offset: Int, client: HarnessClient) async {
        guard !isStreaming, let i = m.siblingIds.firstIndex(of: m.id) else { return }
        let j = i + offset
        guard m.siblingIds.indices.contains(j) else { return }
        do { messages = try await client.selectBranch(conversationId, messageId: m.siblingIds[j]) } catch {
            self.error = error.localizedDescription
        }
    }

    /// A run started on another device (CLI, web): follow it if nothing is shown yet.
    func attach(client: HarnessClient) async {
        guard streamTask == nil else { return }
        await load(client: client, report: { _ in })
    }

    func stop(client: HarnessClient) {
        guard let runId else {
            disconnect()
            isStreaming = false
            queued = false
            reconnectNeeded = true
            error = "Connection stopped. Reconnect to check whether your message reached the server."
            return
        }
        Task {
            do { try await client.cancelRun(runId) }
            catch { self.error = "Could not stop this run: \(error.localizedDescription)" }
        }
    }

    /// Back in the foreground: if the stream died while backgrounded, pick it up again.
    func resumeIfNeeded(client: HarnessClient) {
        guard streamTask == nil else { return }
        if let runId, !runEnded {
            reconnectNeeded = false
            error = nil
            follow(client.events(runId: runId, after: lastSeq), onTitle: { _ in })
        } else {
            Task { await load(client: client, report: { _ in }) }
        }
    }

    /// Leaving the screen stops this observer, not the shared server run.
    func disconnect() {
        streamGeneration = UUID()
        streamTask?.cancel()
        streamTask = nil
    }

    func suspendForBackground() { disconnect() }

    private func acceptSubmittedDraft() {
        if let submittedDraft, draft == submittedDraft { draft = "" }
        pending.removeAll { submittedAttachmentIDs.contains($0.id) }
        submittedDraft = nil; submittedAttachmentIDs = []
    }

    private func requestKey(target: String, content: String, attachments: [Attachment] = []) -> String {
        let request = RetryRequest(target: target, content: content, model: model, attachments: attachments)
        if retryRequest != request { retryKey = UUID().uuidString; retryRequest = request }
        return retryKey
    }

    // MARK: - Learned cards

    /// Cards grouped under the assistant reply they came after.
    var cardsByMessage: [String: [LearnedCard]] {
        let replies = messages.filter { $0.role == "assistant" }
        guard let last = replies.last else { return [:] }
        var out: [String: [LearnedCard]] = [:]
        for card in learned.sorted(by: { $0.createdAt < $1.createdAt }) {
            let anchor = replies.last(where: { !$0.createdAt.isEmpty && $0.createdAt <= card.createdAt }) ?? last
            out[anchor.id, default: []].append(card)
        }
        return out
    }

    func upsert(_ card: LearnedCard) {
        guard card.conversationId == nil || card.conversationId == conversationId else { return }
        if let i = learned.firstIndex(where: { $0.id == card.id }) { learned[i] = card } else { learned.append(card) }
    }

    func decide(_ card: LearnedCard, _ what: String, client: HarnessClient) async {
        do { upsert(try await client.decide(card: card.id, what)) } catch { self.error = error.localizedDescription }
    }

    // MARK: - Stream handling

    private func begin() {
        error = nil
        isStreaming = true
        runId = nil
        assistantId = nil
        lastSeq = 0
        runEnded = false
    }

    private func follow(_ stream: AsyncThrowingStream<(Int, StreamEvent), Error>, acceptsRequest: Bool = false, onTitle: @escaping (String) -> Void) {
        let generation = UUID()
        streamGeneration = generation
        isStreaming = true
        streamTask = Task {
            do {
                for try await (seq, ev) in stream {
                    guard generation == streamGeneration, !Task.isCancelled else { return }
                    if seq > 0 { lastSeq = max(lastSeq, seq) }
                    apply(ev, acceptsRequest: acceptsRequest, onTitle: onTitle)
                }
            } catch is CancellationError {
            } catch {
                guard generation == streamGeneration, !Task.isCancelled else { return }
                // The request may have reached the server. Reconnect reads its current state.
                self.error = error.localizedDescription
            }
            guard generation == streamGeneration, !Task.isCancelled else { return }
            streamTask = nil
            isStreaming = false
            queued = false
            if runEnded, let client = followupClient { followupClient = nil; await load(client: client, report: { _ in }) }
            else if !runEnded {
                reconnectNeeded = true
                replacingMessageID = nil
                if error == nil { error = "Connection interrupted. Reconnect to check the chat. Your draft is kept below." }
            }
        }
    }

    private var assistantIndex: Int? { assistantId.flatMap { id in messages.lastIndex { $0.id == id } } }

    private func apply(_ ev: StreamEvent, acceptsRequest: Bool, onTitle: (String) -> Void) {
        switch ev {
        case .created(let rid, let aid, let user):
            runId = rid
            assistantId = aid
            if acceptsRequest, let replacingMessageID, let i = messages.firstIndex(where: { $0.id == replacingMessageID }) {
                messages.removeSubrange(i...)
            }
            replacingMessageID = nil
            if acceptsRequest {
                if retryRequest != nil { HarnessHaptics.accepted() }
                if retryRequest?.target == "send" { acceptSubmittedDraft() }
                retryRequest = nil
                recoveryEdit = nil; recoveryEditText = ""
            }
            if let user {
                if let i = messages.firstIndex(where: { $0.id == "pending-user" }) { messages[i] = user } else if !messages.contains(where: { $0.id == user.id }) { messages.append(user) }
            }
            if !messages.contains(where: { $0.id == aid }) {
                let parent = user?.id ?? messages.last(where: { $0.role == "user" })?.id
                messages.append(Message(id: aid, conversationId: conversationId, parentId: parent,
                                        role: "assistant", content: "", model: model, status: "streaming"))
            } else if let i = assistantIndex, lastSeq <= 1 {
                // Following from the start: rebuild the text from the events.
                messages[i].content = ""
                messages[i].thinking = nil
            }
        case .messageQueued(let item): addQueued(item)
        case .messagesSteered(let incoming, let ids):
            readQueueIds.formUnion(ids); queuedMessages.removeAll { readQueueIds.contains($0.id) }
            for message in incoming where !messages.contains(where: { $0.id == message.id }) {
                messages.insert(message, at: assistantIndex ?? messages.count)
            }
            notice = "Burrow has read your queued messages."
        case .queued: queued = true
        case .modelChanged(let activeModel):
            retrying = false
            if let i = assistantIndex { messages[i].model = activeModel }
        case .retrying: retrying = true
        case .retryResumed: retrying = false
        case .started: queued = false
        case .thinking(let t):
            retrying = false
            if let i = assistantIndex { messages[i].thinking = (messages[i].thinking ?? "") + t }
        case .delta(let t):
            retrying = false
            if let i = assistantIndex { messages[i].content += t }
        case .toolStarted(let id, let name, let summary, let parent):
            if let aid = assistantId, tools[aid]?.contains(where: { $0.id == id }) != true { tools[aid, default: []].append(ToolActivity(id: id, name: name, summary: summary, parentCallId: parent)) }
        case .toolCompleted(let id, _, let ok, _, let status):
            if let aid = assistantId, let k = tools[aid]?.firstIndex(where: { $0.id == id }) {
                tools[aid]?[k].done = true
                tools[aid]?[k].ok = ok
                tools[aid]?[k].status = status
            }
        case .subagentStarted(_, let rid, let cid, let goal):
            if let aid = assistantId, subagents[aid]?.contains(where: { $0.id == rid }) != true {
                subagents[aid, default: []].append(SubagentActivity(id: rid, conversationId: cid, goal: goal))
            }
        case .subagentCompleted(let rid, let status, let preview):
            if let aid = assistantId, let k = subagents[aid]?.firstIndex(where: { $0.id == rid }) {
                subagents[aid]?[k].status = status
                subagents[aid]?[k].preview = preview
            }
        case .preempted(let content, let thinking):
            // A background run lent the engine to a chat; it redoes this step.
            if let i = assistantIndex {
                messages[i].content = content
                messages[i].thinking = thinking.isEmpty ? nil : thinking
            }
        case .completed(let secs, let sources):
            if let i = assistantIndex {
                messages[i].status = "done"
                if !sources.isEmpty { messages[i].sources = sources }
                if let secs { thinkingSeconds[messages[i].id] = secs }
            }
        case .titleUpdated(let title): self.title = title; onTitle(title)
        case .retrievalStarted(let files):
            if let aid = assistantId {
                let what = files.count == 1 ? files[0] : "\(files.count) documents"
                tools[aid, default: []].append(ToolActivity(id: "retrieval", name: "retrieval", summary: what))
            }
        case .retrievalCompleted(let sources):
            if let aid = assistantId, let k = tools[aid]?.firstIndex(where: { $0.id == "retrieval" }) { tools[aid]?[k].done = true }
            if let i = assistantIndex, !sources.isEmpty { messages[i].sources = sources }
        case .failed(let msg):
            error = msg
            if let i = assistantIndex { messages[i].status = "failed" }
        case .cancelled:
            if let i = assistantIndex { messages[i].status = "cancelled" }
        case .snapshot(let m):
            if let i = messages.lastIndex(where: { $0.id == m.id }) { messages[i] = m } else { messages.append(m) }
        case .ended:
            retrying = false
            runEnded = true
            isStreaming = false
            queued = false
        case .toolOutput(let id, let text):
            if let aid = assistantId, let k = tools[aid]?.firstIndex(where: { $0.id == id }) {
                tools[aid]?[k].output = String(((tools[aid]?[k].output ?? "") + text).suffix(20_000))
            }
        case .toolResult(let id, let output):
            if let aid = assistantId, let k = tools[aid]?.firstIndex(where: { $0.id == id }) {
                tools[aid]?[k].output = output
            }
        case .learned(let card): upsert(card)
        case .compacted(let n):
            notice = "This long chat was summarised so it can keep going" + (n > 0 ? "; \(n) detail\(n == 1 ? "" : "s") saved to memory for later." : ".")
        case .approvalRequested, .approvalResolved, .usage, .unknown: break
        }
    }
}

// MARK: - Attachments

struct PendingAttachment: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var isKnowledge = false
    var isImage = false
    var stored = false
    var fileKind = "document"
    /// Server id once uploaded (or the knowledge base id).
    var serverId: String?
    var status = "uploading"
    var error: String?

    var attachment: Attachment? {
        guard let serverId, status != "failed" else { return nil }
        return isKnowledge ? .knowledge(serverId, name: name) : .file(serverId, name: name)
    }
}

extension ChatViewModel {
    var isUploading: Bool { pending.contains { $0.status == "uploading" } }
    var hasFailedAttachments: Bool { pending.contains { $0.status == "failed" } }

    func attach(data: Data, filename: String, mimeType: String, client: HarnessClient) {
        let initial = PendingAttachment(name: filename, isImage: mimeType.hasPrefix("image/"))
        pending.append(initial)
        let localId = initial.id
        Task {
            var item = initial
            do {
                let f = try await client.upload(data, filename: filename, mimeType: mimeType)
                item.serverId = f.id
                item.status = f.status
                item.error = f.error
                item.isImage = f.isImage
                item.fileKind = f.kind
            } catch {
                item.status = "failed"
                item.error = error.localizedDescription
            }
            if let i = pending.firstIndex(where: { $0.id == localId }) {
                pending[i] = item
            } else if let sid = item.serverId {
                // Removed while uploading.
                try? await client.deleteFile(sid)
            }
            await pollProcessing(client: client)
        }
    }

    func attach(knowledge kb: KnowledgeBase) {
        guard !pending.contains(where: { $0.isKnowledge && $0.serverId == kb.id }) else { return }
        pending.append(PendingAttachment(name: kb.name, isKnowledge: true, serverId: kb.id, status: "ready"))
    }

    func attach(storedFile file: FileInfo) {
        guard !pending.contains(where: { !$0.isKnowledge && $0.serverId == file.id }) else { return }
        pending.append(PendingAttachment(name: file.name, isImage: file.isImage, stored: true, fileKind: file.kind, serverId: file.id, status: file.status))
    }

    func removePending(_ p: PendingAttachment, client: HarnessClient?) {
        pending.removeAll { $0.id == p.id }
        // An uncertain POST may already reference this file in a persisted message.
        if !p.isKnowledge && !p.stored && !submittedAttachmentIDs.contains(p.id), let sid = p.serverId, let client { Task { try? await client.deleteFile(sid) } }
    }

    private func pollProcessing(client: HarnessClient) async {
        while pending.contains(where: { $0.status == "processing" }) {
            try? await Task.sleep(for: .seconds(1.5))
            for p in pending where p.status == "processing" {
                guard let sid = p.serverId, let f = try? await client.file(sid),
                      let i = pending.firstIndex(where: { $0.id == p.id }) else { continue }
                pending[i].status = f.status
                pending[i].error = f.error
            }
        }
    }
}
