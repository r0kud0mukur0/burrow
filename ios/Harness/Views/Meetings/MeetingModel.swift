import Foundation
import HarnessKit
import Observation

@MainActor @Observable
final class MeetingModel {
    let client: HarnessClient
    let id: String
    private(set) var meeting: Meeting?
    var draft = MeetingNotesDraft()
    private(set) var transcript = MeetingTranscript()
    private(set) var hasMore = false
    private(set) var loading = false
    private(set) var saving = false
    private(set) var generating = false
    private(set) var captureBusy = false
    private(set) var revoked = false
    private var active = true
    var error: String?
    var candidate: MeetingGeneratedNotes?
    var pairing: MeetingCaptureGrant?

    init(client: HarnessClient, id: String) { self.client = client; self.id = id }
    func close() { active = false; pairing = nil; candidate = nil }
    private func fail(_ error: Error) {
        guard active, !Task.isCancelled else { return }
        if meetingAccessLost(error) { revoked = true; meeting = nil; draft = .init(); transcript = .init(); pairing = nil; candidate = nil }
        self.error = error.localizedDescription
    }
    func receive(_ value: Meeting) {
        guard active else { return }
        if let current = meeting {
            guard value.notesRevision >= current.notesRevision, value.transcriptRevision >= current.transcriptRevision else { return }
            if let previous = LifeDates.parse(current.updatedAt), let incoming = LifeDates.parse(value.updatedAt), incoming < previous { return }
        }
        meeting = value; draft.receive(value)
    }
    func refresh() async {
        guard active, !loading else { return }; loading = true; defer { loading = false }
        do {
            let value = try await client.meeting(id, after: transcript.cursor)
            guard active, !Task.isCancelled else { return }
            receive(value.meeting); transcript.merge(value.segments); hasMore = value.nextCursor != nil
            if !value.meeting.captureActive { pairing = nil }
        } catch { fail(error) }
    }
    func save() async {
        guard active, !saving, !generating else { return }; saving = true; error = nil; defer { saving = false }
        do { let value = try await client.patchMeeting(id, draft.patch); guard active else { return }; meeting = value; draft.reset(value) }
        catch { fail(error) }
    }
    func metadata(title: String, url: String) async throws {
        let value = try await client.patchMeeting(id, .init(title: title, meetURL: url.isEmpty ? .null : .set(url)))
        receive(value)
    }
    func capture(start: Bool = false, revoke: Bool = false) async {
        guard active, !captureBusy else { return }; captureBusy = true; error = nil; defer { captureBusy = false }
        do {
            if start {
                let value = try await client.startMeetingCapture(id); guard active else { return }
                receive(value.meeting); pairing = value
            } else {
                let value = try await (revoke ? client.revokeMeetingCapture(id) : client.stopMeetingCapture(id))
                guard active else { return }; pairing = nil; receive(value)
            }
        } catch { fail(error) }
    }
    func generate(model: String?) async {
        guard active, !generating, !saving, !draft.dirty else { return }
        generating = true; error = nil; defer { generating = false }
        do {
            let value = try await client.generateMeetingNotes(id, expectedRevision: draft.revision, model: model)
            guard active, !Task.isCancelled else { return }
            receive(value.meeting); candidate = value.status == "stale" ? value : nil
        } catch { fail(error) }
    }
    func useCandidate() {
        guard let candidate, let meeting else { return }
        draft.reset(meeting); draft.notes = candidate.notes; draft.actionItems = candidate.actionItems; self.candidate = nil
    }
}

func meetingAccessLost(_ error: Error) -> Bool {
    switch error {
    case HarnessError.signedOut, HarnessError.accessDenied, HarnessError.passwordChangeRequired,
         HarnessError.http(403, _), HarnessError.http(404, _): true
    default: false
    }
}
