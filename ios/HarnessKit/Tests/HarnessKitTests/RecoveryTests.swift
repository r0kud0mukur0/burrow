import Testing
@testable import HarnessKit

@Suite struct RecoveryTests {
    @Test func recoveryEventsPreserveRollbackAndStatus() throws {
        #expect(try StreamEvent(event: "run.model_changed", data: #"{"model":"api:fixture/backup"}"#) == .modelChanged("api:fixture/backup"))
        #expect(try StreamEvent(event: "run.retrying", data: #"{"model":"api:fixture/gemini","attempt":1}"#) == .retrying)
        #expect(try StreamEvent(event: "run.retry_resumed", data: "{}") == .retryResumed)
        #expect(try StreamEvent(event: "run.preempted", data: #"{"content":"Saved progress","thinking":""}"#) == .preempted(content: "Saved progress", thinking: ""))
    }
}
