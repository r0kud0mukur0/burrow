import Foundation

public struct Meeting: Codable, Hashable, Identifiable, Sendable {
    public var id, title, status, createdAt, updatedAt, notes, actionItems: String
    public var meetURL, startedAt, stoppedAt, lastCaptureAt, captureExpiresAt, notesModel, notesGeneratedAt: String?
    public var transcriptRevision, notesRevision: Int64
    public var notesSourceRevision: Int64?
    enum CodingKeys: String, CodingKey {
        case id, title, status, notes
        case createdAt = "created_at", updatedAt = "updated_at", actionItems = "action_items", meetURL = "meet_url"
        case startedAt = "started_at", stoppedAt = "stopped_at", lastCaptureAt = "last_capture_at", captureExpiresAt = "capture_expires_at"
        case notesModel = "notes_model", notesGeneratedAt = "notes_generated_at", transcriptRevision = "transcript_revision"
        case notesRevision = "notes_revision", notesSourceRevision = "notes_source_revision"
    }
    public var captureActive: Bool { status == "live" && (LifeDates.parse(captureExpiresAt).map { $0 > Date() } ?? false) }
}
public struct MeetingSegment: Codable, Hashable, Identifiable, Sendable {
    public var meetingId, clientId, text, capturedAt, receivedAt: String
    public var speaker: String?
    public var revision, transcriptSeq: Int64
    public var id: String { clientId }
    enum CodingKeys: String, CodingKey {
        case text, speaker, revision
        case meetingId = "meeting_id", clientId = "client_id", capturedAt = "captured_at", receivedAt = "received_at", transcriptSeq = "transcript_seq"
    }
}
public struct MeetingDetail: Decodable, Sendable {
    public var meeting: Meeting
    public var segments: [MeetingSegment]
    public var nextCursor: Int64?
    enum CodingKeys: String, CodingKey { case meeting, segments; case nextCursor = "next_cursor" }
}
public struct MeetingSegmentPage: Decodable, Sendable {
    public var data: [MeetingSegment]
    public var nextCursor: Int64?
    public var transcriptRevision: Int64
    public var lastCaptureAt: String?
    enum CodingKeys: String, CodingKey { case data; case nextCursor = "next_cursor", transcriptRevision = "transcript_revision", lastCaptureAt = "last_capture_at" }
}
public struct MeetingPatch: Encodable, Sendable {
    public var title, notes, actionItems: String?
    public var meetURL: PatchField<String>
    public var expectedNotesRevision: Int64?
    public init(title: String? = nil, meetURL: PatchField<String> = .omitted, notes: String? = nil, actionItems: String? = nil, expectedNotesRevision: Int64? = nil) {
        self.title = title; self.meetURL = meetURL; self.notes = notes; self.actionItems = actionItems; self.expectedNotesRevision = expectedNotesRevision
    }
    enum CodingKeys: String, CodingKey { case title, notes; case meetURL = "meet_url", actionItems = "action_items", expectedNotesRevision = "expected_notes_revision" }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(title, forKey: .title); try c.encodePatch(meetURL, forKey: .meetURL)
        try c.encodeIfPresent(notes, forKey: .notes); try c.encodeIfPresent(actionItems, forKey: .actionItems)
        try c.encodeIfPresent(expectedNotesRevision, forKey: .expectedNotesRevision)
    }
}
/// The grant exists only in the explicitly opened pairing UI; never persist or log it.
public struct MeetingCaptureGrant: Decodable, Sendable {
    public var meeting: Meeting
    public var meetingId, captureToken, expiresAt: String
    enum CodingKeys: String, CodingKey { case meeting; case meetingId = "meeting_id", captureToken = "capture_token", expiresAt = "expires_at" }
    public func pairingJSON(server: URL) throws -> String {
        struct Pairing: Encodable { let server, meeting_id, capture_token, expires_at: String }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try e.encode(Pairing(server: server.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")), meeting_id: meetingId, capture_token: captureToken, expires_at: expiresAt)), as: UTF8.self)
    }
}
public struct MeetingGeneratedNotes: Decodable, Sendable {
    public var status, notes, actionItems, model, generatedAt: String
    public var meeting: Meeting
    public var sourceRevision: Int64
    enum CodingKeys: String, CodingKey { case status, notes, model, meeting; case actionItems = "action_items", generatedAt = "generated_at", sourceRevision = "source_revision" }
}
public enum MeetingExportFormat: String, CaseIterable, Sendable { case markdown, text, json
    public var fileExtension: String { switch self { case .markdown: "md"; case .text: "txt"; case .json: "json" } }
}
public struct MeetingArtifactProposal: Codable, Hashable, Identifiable, Sendable {
    public var id, ownerId, meetingId, sourceTitle, kind, title, state, createdAt, expiresAt: String
    public var targetId, contentHash, model, error, generatedAt, appliedAt, resultArtifactId: String?
    public var transcriptRevision, notesRevision: Int64
    public var targetRevision, resultRevision: Int64?
    public var operations, previewDocument: LifeJSON?
    public var staleSource, staleTarget: Bool?
    public var canApply: Bool?
    enum CodingKeys: String, CodingKey {
        case id, kind, title, state, model, error, operations
        case ownerId = "owner_id", meetingId = "meeting_id", sourceTitle = "source_title", createdAt = "created_at", expiresAt = "expires_at"
        case targetId = "target_id", contentHash = "content_hash", generatedAt = "generated_at", appliedAt = "applied_at", resultArtifactId = "result_artifact_id"
        case transcriptRevision = "transcript_revision", notesRevision = "notes_revision", targetRevision = "target_revision", resultRevision = "result_revision"
        case previewDocument = "preview_document", staleSource = "stale_source", staleTarget = "stale_target", canApply = "can_apply"
    }
}
public struct MeetingProposalRequest: Encodable, Sendable {
    public var id: String
    public var expectedTranscriptRevision, expectedNotesRevision: Int64
    public var targetId, kind, title, model: String?
    public var expectedTargetRevision: Int64?
    public init(id: String = UUID().uuidString, transcriptRevision: Int64, notesRevision: Int64, targetId: String? = nil, targetRevision: Int64? = nil, kind: String? = nil, title: String? = nil, model: String? = nil) {
        self.id = id; expectedTranscriptRevision = transcriptRevision; expectedNotesRevision = notesRevision
        self.targetId = targetId; expectedTargetRevision = targetRevision; self.kind = kind; self.title = title; self.model = model
    }
    enum CodingKeys: String, CodingKey {
        case id, kind, title, model
        case expectedTranscriptRevision = "expected_transcript_revision", expectedNotesRevision = "expected_notes_revision", targetId = "target_id", expectedTargetRevision = "expected_target_revision"
    }
}
public struct MeetingProposalApplied: Decodable, Sendable {
    public var proposal: MeetingArtifactProposal
    public var artifactId: String
    public var revision: Int64
    public var alreadyApplied: Bool
    enum CodingKeys: String, CodingKey { case proposal, revision; case artifactId = "artifact_id", alreadyApplied = "already_applied" }
}
extension HarnessClient {
    private struct MeetingEnvelope: Decodable { var meeting: Meeting }
    private struct MeetingList<T: Decodable>: Decodable { var data: [T] }
    private struct ProposalEnvelope: Decodable { var proposal: MeetingArtifactProposal }
    public func meetings(limit: Int = 100) async throws -> [Meeting] {
        try await send(request("v1/meetings", query: [.init(name: "limit", value: String(limit))]), as: MeetingList<Meeting>.self).data
    }
    public func createMeeting(title: String, meetURL: String? = nil) async throws -> Meeting {
        struct Body: Encodable { let title: String; let meet_url: String? }
        return try await send(request("v1/meetings", method: "POST", body: Body(title: title, meet_url: meetURL)), as: MeetingEnvelope.self).meeting
    }
    public func meeting(_ id: String, after: Int64 = 0, limit: Int = 200) async throws -> MeetingDetail {
        try await send(request("v1/meetings/\(id)", query: [.init(name: "after", value: String(after)), .init(name: "limit", value: String(limit))]))
    }
    public func patchMeeting(_ id: String, _ patch: MeetingPatch) async throws -> Meeting { try await send(request("v1/meetings/\(id)", method: "PATCH", body: patch), as: MeetingEnvelope.self).meeting }
    public func deleteMeeting(_ id: String) async throws { try await sendEmpty(request("v1/meetings/\(id)", method: "DELETE")) }
    public func startMeetingCapture(_ id: String) async throws -> MeetingCaptureGrant { try await send(request("v1/meetings/\(id)/start", method: "POST")) }
    public func stopMeetingCapture(_ id: String) async throws -> Meeting { try await send(request("v1/meetings/\(id)/stop", method: "POST"), as: MeetingEnvelope.self).meeting }
    public func revokeMeetingCapture(_ id: String) async throws -> Meeting { try await send(request("v1/meetings/\(id)/revoke", method: "POST"), as: MeetingEnvelope.self).meeting }
    public func meetingSegments(_ id: String, after: Int64 = 0, limit: Int = 200) async throws -> MeetingSegmentPage {
        try await send(request("v1/meetings/\(id)/segments", query: [.init(name: "after", value: String(after)), .init(name: "limit", value: String(limit))]))
    }
    public func generateMeetingNotes(_ id: String, expectedRevision: Int64, model: String? = nil) async throws -> MeetingGeneratedNotes {
        struct Body: Encodable { let expected_notes_revision: Int64; let model: String? }
        var req = try request("v1/meetings/\(id)/generate-notes", method: "POST", body: Body(expected_notes_revision: expectedRevision, model: model))
        req.timeoutInterval = 95
        return try await send(req)
    }
    public func exportMeeting(_ id: String, format: MeetingExportFormat) async throws -> Data {
        let req = try request("v1/meetings/\(id)/export", query: [.init(name: "format", value: format.rawValue)])
        let (data, response) = try await self.data(for: req); try Self.check(response, body: data)
        // Covers the server's bounded transcript including JSON escape expansion.
        guard data.count <= 32 * 1024 * 1024 else { throw HarnessError.invalidResponse }
        return data
    }
    public func meetingProposals(_ id: String) async throws -> [MeetingArtifactProposal] { try await send(request("v1/meetings/\(id)/proposals"), as: MeetingList<MeetingArtifactProposal>.self).data }
    public func meetingProposal(_ meeting: String, id: String) async throws -> MeetingArtifactProposal { try await send(request("v1/meetings/\(meeting)/proposals/\(id)"), as: ProposalEnvelope.self).proposal }
    public func generateMeetingProposal(_ meeting: String, _ body: MeetingProposalRequest) async throws -> MeetingArtifactProposal {
        var req = try request("v1/meetings/\(meeting)/proposals", method: "POST", body: body); req.timeoutInterval = 95
        return try await send(req, as: ProposalEnvelope.self).proposal
    }
    public func applyMeetingProposal(_ meeting: String, id: String, contentHash: String) async throws -> MeetingProposalApplied {
        struct Body: Encodable { let content_hash: String }
        return try await send(request("v1/meetings/\(meeting)/proposals/\(id)/apply", method: "POST", body: Body(content_hash: contentHash)))
    }
    public func discardMeetingProposal(_ meeting: String, id: String) async throws { try await sendEmpty(request("v1/meetings/\(meeting)/proposals/\(id)", method: "DELETE")) }
}
