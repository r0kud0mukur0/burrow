import Foundation
import Testing
@testable import HarnessKit

struct ChatQueueTests {
    @Test func queuedAndReadEventsKeepTheirIdentities() throws {
        let event = try StreamEvent(event: "message.queued", data: #"{"queued_message":{"id":"q1","content":"Also map the features","attachments":[],"status":"pending"}}"#)
        guard case .messageQueued(let item) = event else { Issue.record("Missing queued message"); return }
        #expect(item.id == "q1")
        let read = try StreamEvent(event: "messages.steered", data: #"{"queue_ids":["q1"],"messages":[{"id":"u2","conversation_id":"c1","role":"user","content":"Also map the features","status":"done","sibling_ids":[]}]}"#)
        guard case .messagesSteered(let messages, let ids) = read else { Issue.record("Missing read acknowledgement"); return }
        #expect(ids == ["q1"])
        #expect(messages.first?.id == "u2")
    }
}
