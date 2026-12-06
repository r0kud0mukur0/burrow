import Foundation
import Synchronization
import Testing
@testable import HarnessKit

@Suite struct ClientRecoveryTests {
    @Test func connectionAddressesHaveExplicitCredentialOrigins() throws {
        let base = try #require(HarnessServerAddress.url("  example.test/  "))
        #expect(base.absoluteString == "https://example.test")
        #expect(HarnessServerAddress.sameOrigin(base, try #require(HarnessServerAddress.url("https://EXAMPLE.test:443/path"))))
        for address in ["http://example.test", "https://example.test:8443", "https://other.test"] {
            #expect(!HarnessServerAddress.sameOrigin(base, try #require(HarnessServerAddress.url(address))))
        }
        for address in ["", "ftp://example.test", "https://user:secret@example.test", "https://example.test?q=secret", "https://example.test/#secret"] {
            #expect(HarnessServerAddress.url(address) == nil)
        }
    }

    @Test func loginFailureExplainsCredentialsWhileExpiredSessionRequiresSignIn() async throws {
        let fixture = HTTPFixture { _ in (401, Data(#"{"error":{"message":"unauthorized"}}"#.utf8)) }
        defer { fixture.close() }
        do {
            _ = try await fixture.client.login(email: "fixture@example.test", password: "fixture-password", deviceName: "Test")
            Issue.record("Login should fail")
        } catch let error as HarnessError {
            guard case .http(401, let message) = error else { Issue.record("Wrong login error: \(error)"); return }
            #expect(message.contains("Email or password"))
        }
        await #expect(throws: HarnessError.signedOut) { _ = try await fixture.client.me() }
    }

    @Test func conversationPagingKeepsSearchAndFilters() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/conversations")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            #expect(values["before"] == "cursor+older")
            #expect(values["q"] == "research & notes")
            #expect(values["folder_id"] == "folder-1")
            #expect(values["tag"] == "work")
            return (200, Data(#"{"data":[],"next_before":"next-page"}"#.utf8))
        }
        defer { fixture.close() }
        let page = try await fixture.client.conversations(search: "research & notes", folderId: "folder-1", tag: "work", before: "cursor+older")
        #expect(page.nextBefore == "next-page")
    }

    @Test func filePagingExposesTheNextCursor() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/files")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
            #expect(values == ["kind": "document", "before": "older+files", "limit": "200"])
            return (200, Data(#"{"data":[],"next_before":"next-files"}"#.utf8))
        }
        defer { fixture.close() }
        let page = try await fixture.client.filePage(kind: "document", before: "older+files")
        #expect(page.nextBefore == "next-files")
    }

    @Test func publishSendsTheExactReviewedSnapshotAndDoesNotRetryConflict() async throws {
        let reviewed = try JSONDecoder().decode(ShipRequest.self, from: Data(#"{"id":"ship-1","session_id":"session-1","status":"ready","head_revision":"commit-123","title":" Reviewed title ","body":"Line one\nLine two\n","base_branch":"release"}"#.utf8))
        let calls = Mutex(0)
        let fixture = HTTPFixture { request in
            calls.withLock { $0 += 1 }
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1/ship/ship-1/publish")
            let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
            #expect(body == ["expected_head": "commit-123", "expected_title": " Reviewed title ", "expected_body": "Line one\nLine two\n", "expected_base_branch": "release"])
            return (409, Data(#"{"error":{"message":"Refresh and review the changed request."}}"#.utf8))
        }
        defer { fixture.close() }
        await #expect(throws: HarnessError.http(409, "Refresh and review the changed request.")) {
            _ = try await fixture.client.publishShipRequest(reviewed)
        }
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func observingAnotherClientsRunUsesOnlyGetAndTheResumeSequence() async throws {
        let calls = Mutex(0)
        let fixture = HTTPFixture { request in
            calls.withLock { $0 += 1 }
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/runs/shared-run/events")
            #expect(request.value(forHTTPHeaderField: "Last-Event-ID") == "17")
            return (200, Data("id: 18\nevent: run.ended\ndata: {\"status\":\"done\"}\n\n".utf8))
        }
        defer { fixture.close() }
        var ended = false
        for try await (sequence, event) in fixture.client.events(runId: "shared-run", after: 17) {
            #expect(sequence == 18)
            if case .ended = event { ended = true }
        }
        #expect(ended)
        #expect(calls.withLock { $0 } == 1)
    }

    @Test(arguments: ["send", "edit", "regenerate"])
    func mutationStreamsKeepCallerRequestIdentityWithoutAutomaticRetry(operation: String) async throws {
        let calls = Mutex(0)
        let fixture = HTTPFixture { request in
            calls.withLock { $0 += 1 }
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Idempotency-Key") == "stable-fixture-request")
            let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
            #expect(body?["model"] as? String == "fixture-model")
            switch operation {
            case "send":
                #expect(request.url?.path == "/v1/conversations/chat-1/messages")
                #expect(body?["content"] as? String == "same words")
                let attachments = body?["attachments"] as? [[String: String]]
                #expect(attachments == [["type": "file", "id": "file-2"]])
            case "edit":
                #expect(request.url?.path == "/v1/messages/message-1/edit")
                #expect(body?["content"] as? String == "same words")
            default: #expect(request.url?.path == "/v1/messages/message-1/regenerate")
            }
            return (503, Data(#"{"error":{"message":"Try reconnecting."}}"#.utf8))
        }
        defer { fixture.close() }
        let stream: AsyncThrowingStream<(Int, StreamEvent), Error>
        switch operation {
        case "send": stream = fixture.client.send(message: "same words", to: "chat-1", model: "fixture-model", attachments: [.file("file-2")], idempotencyKey: "stable-fixture-request")
        case "edit": stream = fixture.client.edit("message-1", content: "same words", model: "fixture-model", idempotencyKey: "stable-fixture-request")
        default: stream = fixture.client.regenerate("message-1", model: "fixture-model", idempotencyKey: "stable-fixture-request")
        }
        await #expect(throws: HarnessError.http(503, "Try reconnecting.")) {
            for try await _ in stream { Issue.record("A refused request must not emit a success event") }
        }
        #expect(calls.withLock { $0 } == 1)
    }
}
