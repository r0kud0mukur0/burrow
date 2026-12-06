import Foundation

/// Refreshing capture state or metadata must not replace a notes draft or its base revision.
public struct MeetingNotesDraft: Sendable {
    public var notes: String
    public var actionItems: String
    public private(set) var revision: Int64
    private var savedNotes: String
    private var savedActions: String
    public init(notes: String = "", actionItems: String = "", revision: Int64 = 0) {
        self.notes = notes; self.actionItems = actionItems; self.revision = revision
        savedNotes = notes; savedActions = actionItems
    }
    public var dirty: Bool { notes != savedNotes || actionItems != savedActions }
    public mutating func receive(_ meeting: Meeting) {
        if !dirty { reset(meeting) }
    }
    public mutating func reset(_ meeting: Meeting) {
        self = Self(notes: meeting.notes, actionItems: meeting.actionItems, revision: meeting.notesRevision)
    }
    public var patch: MeetingPatch { MeetingPatch(notes: notes, actionItems: actionItems, expectedNotesRevision: revision) }
}

/// Revision cursors track changed rows; display order stays at the original capture time.
public struct MeetingTranscript: Sendable {
    public private(set) var cursor: Int64 = 0
    private var byID: [String: MeetingSegment] = [:]
    public init() {}
    public var segments: [MeetingSegment] {
        byID.values.sorted { a, b in a.capturedAt == b.capturedAt ? a.clientId < b.clientId : a.capturedAt < b.capturedAt }
    }
    public mutating func merge(_ rows: [MeetingSegment]) {
        for row in rows {
            cursor = max(cursor, row.transcriptSeq)
            if let previous = byID[row.id], previous.revision >= row.revision { continue }
            byID[row.id] = row
        }
    }
}
