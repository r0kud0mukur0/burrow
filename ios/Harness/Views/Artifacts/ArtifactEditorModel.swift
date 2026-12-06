import Foundation
import HarnessKit
import Observation

enum ArtifactDraft: Equatable {
    case board(WhiteboardDocument)
    case sheet(SheetDocument)
    case dashboard(DashboardDocument)

    init(_ artifact: Artifact) throws {
        guard let value = artifact.document else { throw ArtifactEditorError("The document is missing. Refresh to try again.") }
        switch artifact.kind {
        case .whiteboard: self = .board(try .init(json: value))
        case .sheet: self = .sheet(try .init(json: value))
        case .dashboard: self = .dashboard(try .init(json: value))
        }
    }
    func json() throws -> ArtifactJSON {
        switch self {
        case .board(let value): return try value.json()
        case .sheet(let value): return try value.json()
        case .dashboard(let value): return try value.json()
        }
    }
    /// Keep imported geometry and grids safe to render. Formula syntax and
    /// source permissions remain server-authoritative when the draft is saved.
    func validateForDisplay() throws {
        func check(_ condition: Bool, _ message: String) throws { if !condition { throw ArtifactEditorError(message) } }
        func validID(_ id: String) -> Bool { !id.isEmpty && id.utf8.count <= 80 && id.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 } }
        switch self {
        case .board(let board):
            try check(board.elements.count <= 500 && board.connectors.count <= 500, "A board supports at most 500 elements and 500 connectors.")
            var ids = Set<String>()
            for element in board.elements {
                try check(validID(element.id) && ids.insert(element.id).inserted, "Board IDs must be valid and unique.")
                try check(element.x.isFinite && element.y.isFinite && abs(element.x) <= 1_000_000 && abs(element.y) <= 1_000_000, "Board positions must be finite and within ±1,000,000.")
                try check(element.width.isFinite && element.height.isFinite && (1...10_000).contains(element.width) && (1...10_000).contains(element.height), "Element dimensions must be between 1 and 10,000.")
                try check(element.text.unicodeScalars.count <= 4000 && artifactValidColor(element.color), "Element text or color is invalid.")
            }
            let elementIDs = ids
            for connector in board.connectors {
                try check(validID(connector.id) && ids.insert(connector.id).inserted && elementIDs.contains(connector.from) && elementIDs.contains(connector.to), "Connectors need unique IDs and existing element endpoints.")
                try check(connector.label.unicodeScalars.count <= 1000 && artifactValidColor(connector.color), "Connector label or color is invalid.")
            }
        case .sheet(let sheet):
            try check((1...20).contains(sheet.tabs.count) && sheet.tabs.contains(where: { $0.id == sheet.activeTab }), "Sheets need 1–20 tabs and a valid active tab.")
            var ids = Set<String>(); var cells = 0
            for tab in sheet.tabs {
                try check(validID(tab.id) && ids.insert(tab.id).inserted, "Tab IDs must be valid and unique.")
                try check(!tab.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && tab.name.unicodeScalars.count <= 80, "Tab names need 1–80 characters.")
                try check((1...200).contains(tab.rows) && (1...52).contains(tab.columns), "Tab dimensions must be within 200 rows and 52 columns.")
                cells += tab.cells.count
                for (address, cell) in tab.cells {
                    let point = try SheetCoordinate(address: address)
                    try check(point.row <= tab.rows && point.column <= tab.columns, "Cell \(address) falls outside its tab.")
                    try check(cell.value.unicodeScalars.count <= 4000, "Cell text is limited to 4,000 characters.")
                    if let color = cell.format?.color { try check(artifactValidColor(color), "Cell text colors must use #RRGGBB.") }
                    if let color = cell.format?.background { try check(artifactValidColor(color), "Cell backgrounds must use #RRGGBB.") }
                }
            }
            try check(cells <= 10_000, "A sheet supports at most 10,000 populated cells.")
        case .dashboard(let dashboard):
            try check(dashboard.charts.count <= 20, "A dashboard supports at most 20 charts.")
            var ids = Set<String>()
            for chart in dashboard.charts {
                try check(validID(chart.id) && ids.insert(chart.id).inserted && UUID(uuidString: chart.sourceId) != nil && validID(chart.tabId), "Chart IDs, source or tab are invalid.")
                try check(chart.title.unicodeScalars.count <= 160 && chart.range.utf8.count <= 32, "Chart title or range is too long.")
            }
        }
    }
}

struct ArtifactEditorError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// A document and its requests belong to one account and one artifact. There is
/// no global draft cache, and no calculated value is written back into a draft.
@MainActor @Observable
final class ArtifactEditorModel {
    let client: HarnessClient
    let id: String
    let accountKey: String
    private(set) var artifact: Artifact?
    private(set) var draft: ArtifactDraft?
    private var savedDraft: ArtifactDraft?
    private(set) var baseRevision = 0
    private(set) var generation = 0
    private var computedGeneration = 0
    private var refreshing = false
    private var openForms = 0
    private(set) var loading = false
    private(set) var saving = false
    private(set) var revoked = false
    private(set) var conflictRevision: Int?
    private(set) var computed: ComputedArtifact?
    private(set) var computing = false
    var error: String?
    var computedError: String?
    var sheetTabID = ""
    var sheetRange = "A1:H12"

    init(client: HarnessClient, id: String, accountKey: String) {
        self.client = client; self.id = id; self.accountKey = accountKey
    }
    var dirty: Bool { draft != savedDraft }
    var canEdit: Bool { artifact?.canEdit == true && !revoked }
    var isOwner: Bool { artifact?.access == .owner && !revoked }
    var board: WhiteboardDocument? { if case .board(let value) = draft { value } else { nil } }
    var sheet: SheetDocument? { if case .sheet(let value) = draft { value } else { nil } }
    var dashboard: DashboardDocument? { if case .dashboard(let value) = draft { value } else { nil } }
    func beginForm() { openForms += 1 }
    func endForm() { openForms = max(0, openForms - 1) }

    private func accept(_ value: Artifact) throws {
        let document = try ArtifactDraft(value)
        artifact = value; draft = document; savedDraft = document
        baseRevision = value.revision; conflictRevision = nil; error = nil; revoked = false
        generation += 1
        if let sheet, !sheet.tabs.contains(where: { $0.id == sheetTabID }) { sheetTabID = sheet.activeTab }
    }
    private func failed(_ failure: Error) {
        guard !Task.isCancelled else { return }
        error = failure.localizedDescription
        if case HarnessError.http(let status, _) = failure, status == 403 || status == 404 || status == 401 { clearAccess() }
        if case HarnessError.signedOut = failure { clearAccess() }
        if case HarnessError.http(409, _) = failure { conflictRevision = max(baseRevision + 1, conflictRevision ?? 0) }
    }
    private func clearAccess() {
        revoked = true; artifact = nil; draft = nil; savedDraft = nil
        computedGeneration += 1; computed = nil; computedError = nil
        error = "This artifact is no longer available to this account. Its cached content has been cleared."
    }
    func load() async {
        guard !loading else { return }; loading = true; defer { loading = false }
        do {
            let value = try await client.artifact(id)
            guard !Task.isCancelled else { return }
            try accept(value); await refreshComputed()
        } catch { failed(error) }
    }
    /// Full metadata refresh also detects an edit→view role change without a new revision.
    func refresh() async {
        guard !refreshing, !loading, !saving, !revoked else { return }
        refreshing = true; defer { refreshing = false }
        let requestedBase = baseRevision
        do {
            let remote = try await client.artifact(id)
            guard !Task.isCancelled, !saving, requestedBase == baseRevision else { return }
            if remote.revision != baseRevision {
                if dirty || openForms > 0 { artifact = remote; conflictRevision = remote.revision }
                else { try accept(remote) }
            } else { artifact = remote }
            await refreshComputed()
        } catch { computed = nil; failed(error) }
    }
    func change(_ value: ArtifactDraft) throws {
        guard canEdit else { throw ArtifactEditorError("This artifact is read-only.") }
        guard try JSONEncoder().encode(value.json()).count <= 512 * 1024 else { throw ArtifactEditorError("Documents are limited to 512 KiB.") }
        try value.validateForDisplay()
        guard draft != value else { return }
        draft = value; generation += 1
        if case .dashboard = value { computedGeneration += 1; computed = nil }
    }
    func editBoard(_ update: (inout WhiteboardDocument) throws -> Void) {
        guard var value = board else { return }
        do { try update(&value); try change(.board(value)); error = nil } catch { self.error = error.localizedDescription }
    }
    func editSheet(_ update: (inout SheetDocument) throws -> Void) {
        guard var value = sheet else { return }
        do { try update(&value); try change(.sheet(value)); error = nil } catch { self.error = error.localizedDescription }
    }
    func editDashboard(_ update: (inout DashboardDocument) throws -> Void) {
        guard var value = dashboard else { return }
        do { try update(&value); try change(.dashboard(value)); error = nil } catch { self.error = error.localizedDescription }
    }
    func save() async {
        guard canEdit, dirty, !saving, conflictRevision == nil, let draft else { return }
        saving = true; let snapshotGeneration = generation; let revision = baseRevision
        defer { saving = false }
        do {
            let value = try await client.updateArtifact(id, .init(document: draft.json(), revision: revision))
            guard !Task.isCancelled else { return }
            let saved = try ArtifactDraft(value)
            artifact = value; baseRevision = value.revision; savedDraft = saved
            if generation == snapshotGeneration { self.draft = saved }
            conflictRevision = nil; error = nil
            await refreshComputed()
        } catch { failed(error) }
    }
    func restore(_ revision: Int) async {
        guard canEdit, !saving else { return }; saving = true; defer { saving = false }
        let snapshotGeneration = generation
        do {
            let result = try await client.restoreArtifact(id, revision: revision, expectedRevision: baseRevision)
            guard !Task.isCancelled else { return }
            if generation == snapshotGeneration { try accept(result) }
            else { artifact = result; savedDraft = try ArtifactDraft(result); baseRevision = result.revision }
            await refreshComputed()
        } catch { failed(error) }
    }
    func copy(title: String) async throws -> Artifact {
        guard !revoked, let draft, let kind = artifact?.kind else { throw ArtifactEditorError("The artifact is unavailable.") }
        return try await client.createArtifact(.init(kind: kind, title: title, document: draft.json()))
    }
    func rename(_ title: String) async throws {
        guard isOwner else { throw ArtifactEditorError("Only the owner can rename this artifact.") }
        let remote = try await client.renameArtifact(id, title: title)
        artifact = remote
        if remote.revision != baseRevision { conflictRevision = remote.revision }
    }
    func refreshComputed() async {
        guard let artifact, artifact.kind != .whiteboard, !revoked else { return }
        if artifact.kind == .dashboard && dirty { computed = nil; return }
        computedGeneration += 1; let requestGeneration = computedGeneration
        computing = true; computedError = nil
        defer { if requestGeneration == computedGeneration { computing = false } }
        do {
            let value = try await client.computedArtifact(id, tabId: artifact.kind == .sheet ? sheetTabID : nil, range: artifact.kind == .sheet ? sheetRange : nil)
            guard !Task.isCancelled, requestGeneration == computedGeneration else { return }
            guard value.artifactId == id, value.revision == baseRevision else { computed = nil; return }
            computed = value
        } catch {
            guard !Task.isCancelled, requestGeneration == computedGeneration else { return }
            computed = nil; computedError = error.localizedDescription
            if case HarnessError.http(let status, _) = error, status == 404 || status == 403 { failed(error) }
        }
        if requestGeneration == computedGeneration { computing = false }
    }
}
