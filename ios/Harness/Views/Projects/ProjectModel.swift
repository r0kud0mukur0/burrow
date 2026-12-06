import Foundation
import HarnessKit
import Observation

@MainActor @Observable
final class ProjectModel {
    let id: String
    private(set) var project: Project?
    private(set) var map: ProjectMap?
    private(set) var chats: [Conversation] = []
    private(set) var nextBefore: String?
    private(set) var loading = false
    private(set) var revoked = false
    /// Set once the project has been permanently deleted; the detail screen closes itself.
    private(set) var deleted: ProjectDeleteResult?
    var error: String?
    private var client: HarnessClient?
    private var generation = UUID()
    private var loadRequest = 0
    private var mapRequest = 0
    private var chatRequest = 0
    var editable: Bool { project?.archived == false && project?.access?.role != "member" && !revoked }

    init(id: String) { self.id = id }

    func connect(_ client: HarnessClient?) {
        guard self.client?.credentials != client?.credentials else { return }
        self.client = client
        generation = UUID()
        project = nil; map = nil; chats = []; nextBefore = nil; error = nil; revoked = false
        loading = false
    }

    func load(archivedChats: Bool = false) async {
        let current = generation
        loadRequest += 1
        let request = loadRequest
        loading = true
        defer { if current == generation, request == loadRequest { loading = false } }
        do {
            guard let client else { throw CancellationError() }
            let detail = try await client.project(id)
            try check(current)
            guard request == loadRequest else { return }
            project = detail; revoked = false
            if detail.access?.role == "member" { map = nil }
            else { _ = try await reloadMap() }
            try await loadChats(archived: archivedChats)
            if current == generation, request == loadRequest { error = nil }
        } catch {
            guard request == loadRequest else { return }
            recordAccessLoss(error, current)
            if current == generation, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    @discardableResult
    func reloadMap() async throws -> ProjectMap {
        guard let client else { throw CancellationError() }
        let current = generation
        mapRequest += 1
        let request = mapRequest
        do {
            let result = try await client.projectMap(id)
            try check(current)
            if request == mapRequest { accept(result) }
            return map ?? result
        } catch { recordAccessLoss(error, current); throw error }
    }

    func loadChats(more: Bool = false, archived: Bool = false) async throws {
        guard let client, !more || nextBefore != nil else { return }
        let current = generation
        chatRequest += 1
        let request = chatRequest
        do {
            let page = try await client.projectConversations(id, before: more ? nextBefore : nil, archived: archived)
            try check(current)
            guard request == chatRequest else { return }
            if more {
                let ids = Set(chats.map(\.id))
                chats += page.data.filter { !ids.contains($0.id) }
            } else { chats = page.data }
            nextBefore = page.nextBefore
        } catch { recordAccessLoss(error, current); throw error }
    }

    func createChat(model: String) async throws -> Conversation {
        guard let client else { throw CancellationError() }
        guard project?.access?.canCreateChat != false, project?.archived != true else {
            throw HarnessError.http(403, "You cannot create a chat in this project.")
        }
        let current = generation
        do {
            let conversation = try await client.createProjectConversation(id, model: model.isEmpty ? nil : model)
            try check(current)
            return conversation
        } catch { recordAccessLoss(error, current); throw error }
    }

    func update(expectedRevision: Int, name: String? = nil, archived: Bool? = nil, instructions: String? = nil, documentSet: DocumentSet? = nil) async throws {
        guard let client else { throw CancellationError() }
        let current = generation
        do {
            let result = try await client.updateProject(id, expectedRevision: expectedRevision, name: name, archived: archived, instructions: instructions, documentSet: documentSet)
            try check(current)
            if result.revision >= (project?.revision ?? 0) {
                project = result
                if var map { map.project = result; self.map = map }
            }
        } catch { recordAccessLoss(error, current); throw error }
    }

    func deletePreview() async throws -> ProjectDeletePreview {
        guard let client else { throw CancellationError() }
        let current = generation
        let result = try await client.deleteProjectPreview(id)
        try check(current)
        return result
    }

    func delete(deleteChats: Bool) async throws {
        guard let client else { throw CancellationError() }
        let current = generation
        let result = try await client.deleteProject(id, deleteChats: deleteChats)
        guard current == generation else { throw CancellationError() }
        deleted = result
    }

    func save(_ patch: ProjectMapPatch) async throws {
        guard let client else { throw CancellationError() }
        let current = generation
        do {
            let result = try await client.updateProjectMap(id, patch)
            try check(current)
            accept(result)
        } catch { recordAccessLoss(error, current); throw error }
    }

    func impact(_ nodeId: String) async throws -> ProjectImpact {
        guard let client else { throw CancellationError() }
        let current = generation
        do {
            let result = try await client.projectImpact(id, nodeId: nodeId)
            try check(current)
            return result
        } catch { recordAccessLoss(error, current); throw error }
    }

    private func accept(_ result: ProjectMap) {
        guard result.project.revision >= (project?.revision ?? 0) else { return }
        map = result; project = result.project; revoked = false
    }

    private func check(_ current: UUID) throws {
        guard current == generation, !Task.isCancelled else { throw CancellationError() }
    }

    private func recordAccessLoss(_ failure: Error, _ current: UUID) {
        guard current == generation else { return }
        if case HarnessError.signedOut = failure { clearAccess() }
        if case HarnessError.http(let code, _) = failure, code == 403 || code == 404 { clearAccess() }
    }

    private func clearAccess() {
        revoked = true; project = nil; map = nil; chats = []; nextBefore = nil
    }
}

func projectConflict(_ error: Error) -> Bool {
    if case HarnessError.http(409, _) = error { return true }
    return false
}

func projectFreshness(_ value: String) -> String {
    switch value {
    case "unobserved": "Not checked yet"
    case "partial": "Some files checked"
    case "unknown": "Needs review after commands"
    case "stale": "May be out of date"
    case "observed": "Observed in the workspace"
    case "declared": "Described, not verified"
    default: value.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

func projectBasis(_ value: String) -> String {
    switch value {
    case "declared": "Description"
    case "inferred": "Working assumption"
    case "observed": "Observed evidence"
    default: value.capitalized
    }
}

func projectRelation(_ value: String) -> String {
    switch value {
    case "contains": "Contains"
    case "implements": "Implements"
    case "depends_on": "Depends on"
    case "tests": "Tests"
    default: value.capitalized
    }
}
