import Testing
@testable import HarnessKit

@Suite struct SSEParserTests {
    @Test func parsesEventsSeparatedByBlankLines() throws {
        var p = SSEParser()
        let lines = [
            "event: message.delta", "id: r:2", #"data: {"text":"Hel"}"#, "",
            ": ping", "",
            "event: message.delta", #"data: {"text":"lo"}"#, "",
        ]
        let out = lines.compactMap { p.feed($0) }
        #expect(out.count == 2)
        #expect(out[0] == SSEMessage(event: "message.delta", data: #"{"text":"Hel"}"#, id: "r:2"))
        #expect(try StreamEvent(event: out[1].event, data: out[1].data) == .delta("lo"))
    }

    @Test func decodesRunEvents() throws {
        let created = try StreamEvent(event: "message.created", data: #"{"run_id":"r1","assistant_message_id":"a1","conversation_id":"c1","model":"m","regenerated_from":"x"}"#)
        #expect(created == .created(runId: "r1", assistantMessageId: "a1", userMessage: nil))
        let tool = try StreamEvent(event: "tool.started", data: #"{"id":"t1","name":"web_search","arguments":{"query":"kuwait"}}"#)
        #expect(tool == .toolStarted(id: "t1", name: "web_search", summary: "kuwait"))
        let shell = try StreamEvent(event: "tool.started", data: #"{"id":"t2","name":"run_shell","arguments":{"command":"cargo test"}}"#)
        #expect(shell == .toolStarted(id: "t2", name: "run_shell", summary: "cargo test"))
        #expect(try StreamEvent(event: "tool.output", data: #"{"id":"t2","text":"ok\n"}"#) == .toolOutput(id: "t2", text: "ok\n"))
        let ask = try StreamEvent(event: "approval.requested", data: #"{"approval_id":"a9","run_id":"r1","conversation_id":"c1","tool":"run_shell","summary":"Run `ls` on laptop","arguments":{"command":"ls"},"source":"agent:laptop","always_options":[{"scope":"command","label":"Always ls"},{"scope":"tool","label":"Always shell"}]}"#)
        guard case .approvalRequested(let a) = ask else { Issue.record("not an approval"); return }
        #expect(a.id == "a9" && a.detail == "ls" && a.alwaysOptions.map(\.scope) == ["command", "tool"])
        let ev = AccountEvent(event: "run.started", data: #"{"run_id":"r2","conversation_id":"c2"}"#)
        guard case .runStarted(let r, let c) = ev else { Issue.record("not run.started"); return }
        #expect(r == "r2" && c == "c2")
        let done = try StreamEvent(event: "message.completed", data: #"{"assistant_message_id":"a1","finish_reason":"stop","sources":[{"title":"K","url":"https://k.example"}],"thinking_seconds":null}"#)
        #expect(done == .completed(thinkingSeconds: nil, sources: [Source(title: "K", url: "https://k.example")]))
        #expect(try StreamEvent(event: "run.ended", data: #"{"status":"cancelled"}"#) == .ended(status: "cancelled"))
        let snap = try StreamEvent(event: "message.snapshot", data: #"{"message":{"id":"a1","conversation_id":"c1","parent_id":"u1","role":"assistant","content":"hi","thinking":null,"model":"m","tool_calls":null,"sources":null,"usage":null,"status":"done","created_at":"2026-11-27T10:00:00Z","sibling_ids":[]},"error":null}"#)
        guard case .snapshot(let m) = snap else { Issue.record("not a snapshot"); return }
        #expect(m.content == "hi" && m.status == "done")
    }

    @Test func joinsMultiLineData() {
        var p = SSEParser()
        _ = p.feed("data: a")
        _ = p.feed("data: b")
        #expect(p.feed("")?.data == "a\nb")
    }

    @Test func splitterKeepsEmptyLinesAndStripsCR() async throws {
        let bytes = Array("event: x\r\ndata: 1\r\n\r\n".utf8)
        var lines: [String] = []
        for try await l in SSELineSplitter(AsyncBytes(bytes)) { lines.append(l) }
        #expect(lines == ["event: x", "data: 1", ""])
    }
}

private struct AsyncBytes: AsyncSequence {
    typealias Element = UInt8
    let bytes: [UInt8]
    init(_ b: [UInt8]) { bytes = b }
    struct AsyncIterator: AsyncIteratorProtocol {
        var i = 0
        let bytes: [UInt8]
        mutating func next() async -> UInt8? {
            guard i < bytes.count else { return nil }
            defer { i += 1 }
            return bytes[i]
        }
    }
    func makeAsyncIterator() -> AsyncIterator { AsyncIterator(bytes: bytes) }
}
