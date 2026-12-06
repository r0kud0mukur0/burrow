import Foundation
import Testing
@testable import HarnessKit

@Suite struct ActiveChatRunsTests {
    @Test func accountRunSnapshotUsesExistingEndpoint() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.url?.path == "/v1/runs")
            return (200, Data(#"{"data":[{"run_id":"shared-run","conversation_id":"shared-chat","title":"Shared chat"}]}"#.utf8))
        }
        defer { fixture.close() }
        let runs = try await fixture.client.activeRuns()
        #expect(runs.count == 1)
        #expect(runs.first?.runId == "shared-run")
        #expect(runs.first?.conversationId == "shared-chat")
    }

    @Test func delayedSnapshotCannotUndoLiveCompletionOrNewRun() {
        var state = ActiveChatRuns()
        let revision = state.revision
        state.apply(.runStarted(runId: "r1", conversationId: "chat"))
        state.apply(.runEnded(runId: "r1", conversationId: "chat", status: "done"))
        let staleApplied = state.replace([(runId: "r1", conversationId: "chat")], ifRevisionMatches: revision)
        #expect(!staleApplied)
        #expect(!state.isRunning("chat"))
        let current = state.revision
        let currentApplied = state.replace([(runId: "r2", conversationId: "shared-chat")], ifRevisionMatches: current)
        #expect(currentApplied)
        #expect(state.isRunning("shared-chat"))
        let cleared = state.replace([], ifRevisionMatches: state.revision)
        #expect(cleared)
        #expect(!state.isRunning("shared-chat"))
    }

    @Test func snapshotRestoresAndReplacesActiveChats() {
        var state = ActiveChatRuns()
        state.apply(.runStarted(runId: "stale", conversationId: "old-chat"))
        state.apply(AccountEvent(event: "hello", data: #"{"active_runs":[{"run_id":"r1","conversation_id":"chat"},{"run_id":"","conversation_id":"invalid"}]}"#))
        #expect(state.isRunning("chat"))
        #expect(!state.isRunning("old-chat"))
        #expect(!state.isRunning("invalid"))
        state.apply(.hello(activeRuns: [], approvals: [], onlineSessions: []))
        #expect(!state.isRunning("chat"))
    }

    @Test func lateCompletionDoesNotClearAnotherRun() {
        var state = ActiveChatRuns()
        state.apply(.runStarted(runId: "first", conversationId: "chat"))
        state.apply(.runStarted(runId: "second", conversationId: "chat"))
        state.apply(.runStarted(runId: "second", conversationId: "chat"))
        state.apply(.runEnded(runId: "first", conversationId: "chat", status: "done"))
        state.apply(.runEnded(runId: "first", conversationId: "chat", status: "done"))
        #expect(state.isRunning("chat"))
        state.apply(.runEnded(runId: "second", conversationId: "chat", status: "failed"))
        #expect(!state.isRunning("chat"))
    }

    @Test func cancellationDeletionAndAccountResetClearStatus() {
        var state = ActiveChatRuns()
        state.apply(.runStarted(runId: "r", conversationId: "chat"))
        state.apply(.runEnded(runId: "r", conversationId: "chat", status: "cancelled"))
        #expect(!state.isRunning("chat"))
        state.apply(.runStarted(runId: "r2", conversationId: "chat"))
        state.apply(.conversationUpdated(id: "chat", deleted: true))
        #expect(!state.isRunning("chat"))
        state.apply(.runStarted(runId: "r3", conversationId: "chat"))
        state = ActiveChatRuns()
        #expect(!state.isRunning("chat"))
    }
}
