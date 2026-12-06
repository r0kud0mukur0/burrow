import Foundation
import Testing
@testable import HarnessKit

struct MeetingTests {
    @Test func patchDistinguishesOmittedURLAndClearAndKeepsExplicitRevision() throws {
        let encoder = JSONEncoder()
        let omitted = try #require(JSONSerialization.jsonObject(with: encoder.encode(MeetingPatch(notes: "draft", expectedNotesRevision: 7))) as? [String: Any])
        #expect(omitted["meet_url"] == nil); #expect(omitted["notes"] as? String == "draft"); #expect(omitted["expected_notes_revision"] as? Int == 7)
        let cleared = try #require(JSONSerialization.jsonObject(with: encoder.encode(MeetingPatch(meetURL: .null))) as? [String: Any])
        #expect(cleared["meet_url"] is NSNull); #expect(cleared["notes"] == nil)
    }
    @Test func proposalBindsExactSourcesAndNeverSendsShareRights() throws {
        let b = MeetingProposalRequest(id: "request", transcriptRevision: 3, notesRevision: 4, targetId: "target", targetRevision: 5)
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(b)) as? [String: Any])
        #expect(Set(obj.keys) == ["id", "expected_transcript_revision", "expected_notes_revision", "target_id", "expected_target_revision"])
        #expect(obj["expected_target_revision"] as? Int == 5)
    }
    @Test func applyConflictKeepsExactHashAndDoesNotRetry() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "POST"); #expect(req.url?.path == "/v1/meetings/meeting/proposals/proposal/apply")
            let body = try #require(req.httpBody)
            let b = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
            #expect(b == ["content_hash": "reviewed-hash"])
            return (409, Data("{\"error\":{\"message\":\"source changed\"}}".utf8))
        }
        defer { fixture.close() }
        await #expect(throws: HarnessError.http(409, "source changed")) { _ = try await fixture.client.applyMeetingProposal("meeting", id: "proposal", contentHash: "reviewed-hash") }
    }
    @Test func cancelUsesDiscardEndpointAndNoModelRequest() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "DELETE"); #expect(req.url?.path == "/v1/meetings/m/proposals/p"); #expect(req.httpBody == nil)
            return (204, Data())
        }
        defer { fixture.close() }
        try await fixture.client.discardMeetingProposal("m", id: "p")
    }
    @Test func generationUsesBoundedTimeoutAndClientKnownID() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.timeoutInterval == 95)
            let body = try #require(req.httpBody)
            let b = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(b["id"] as? String == "cancel-id"); #expect(b["kind"] as? String == "sheet")
            return (502, Data("{\"error\":{\"message\":\"mock stopped\"}}".utf8))
        }
        defer { fixture.close() }
        await #expect(throws: HarnessError.http(502, "mock stopped")) {
            _ = try await fixture.client.generateMeetingProposal("m", .init(id: "cancel-id", transcriptRevision: 1, notesRevision: 2, kind: "sheet", title: "Private"))
        }
    }

    @Test func metadataRefreshAndStopKeepDirtyNotesAndConflictBase() throws {
        var meeting = try JSONDecoder().decode(Meeting.self, from: Data(Self.meetingJSON.utf8))
        var draft = MeetingNotesDraft(notes: meeting.notes, actionItems: meeting.actionItems, revision: meeting.notesRevision)
        draft.notes = "Unsaved local notes"
        meeting.title = "Renamed"; meeting.status = "stopped"; meeting.notes = "Other editor"; meeting.notesRevision = 8
        draft.receive(meeting)
        #expect(draft.notes == "Unsaved local notes"); #expect(draft.revision == 7)
        #expect(draft.patch.expectedNotesRevision == 7); #expect(draft.dirty)
        draft.reset(meeting)
        #expect(draft.notes == "Other editor"); #expect(draft.revision == 8); #expect(!draft.dirty)
    }

    @Test func transcriptRevisionDoesNotReorderOldCaptionOrAcceptOldResponse() throws {
        func row(_ id: String, _ revision: Int, _ seq: Int, _ seconds: String, _ text: String) throws -> MeetingSegment {
            try JSONDecoder().decode(MeetingSegment.self, from: JSONEncoder().encode([
                "meeting_id": LifeJSON.string("m"), "client_id": .string(id), "revision": .number(Double(revision)),
                "transcript_seq": .number(Double(seq)), "text": .string(text), "speaker": .string("Ada"),
                "captured_at": .string("2026-01-01T00:00:\(seconds)Z"), "received_at": .string("2026-01-01T00:01:00Z")
            ]))
        }
        let first = try row("a", 1, 1, "01", "Hello")
        var transcript = MeetingTranscript()
        transcript.merge([first, try row("b", 1, 2, "02", "Next")])
        transcript.merge([try row("a", 2, 3, "01", "Hello again")]); transcript.merge([first])
        #expect(transcript.cursor == 3); #expect(transcript.segments.map(\.clientId) == ["a", "b"])
        #expect(transcript.segments.first?.text == "Hello again")
    }

    private static let meetingJSON = #"{"id":"m","title":"Meeting","status":"live","created_at":"2026-01-01T00:00:00Z","updated_at":"2026-01-01T00:00:00Z","notes":"Saved","action_items":"Actions","transcript_revision":1,"notes_revision":7}"#
}
