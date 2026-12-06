import Foundation
import Synchronization
import Testing
@testable import HarnessKit

@Suite struct ProjectTests {
    static let project = #"{"id":"project-1","name":"Planner","kind":"sandbox","workspace_root":"/workspace/projects/project-1","agent_session_id":null,"archived":false,"revision":7,"map_freshness":"partial","created_at":"2026-11-30T00:00:00Z","updated_at":"2026-11-30T00:00:00Z","execution":{"state":"unavailable","reason":"Sandbox is disabled"}}"#
    static let evidence = #"{"source":"tool","message_id":null,"run_id":null,"observed_at":"2026-11-30T00:00:00Z","tool":"read_file","content_hash":"fingerprint"}"#
    static var map: String {
        "{\"project\":\(project),\"nodes\":[{\"id\":\"node-1\",\"project_id\":\"project-1\",\"kind\":\"file\",\"label\":\"Client\",\"description\":\"Request handling\",\"path\":\"src/client.swift\",\"basis\":\"observed\",\"evidence\":\(evidence),\"freshness\":\"observed\",\"updated_at\":\"2026-11-30\"}],\"edges\":[],\"complete\":false}"
    }

    @Test func unavailableProjectsAndPartialEvidenceRemainExplicit() throws {
        let map = try JSONDecoder().decode(ProjectMap.self, from: Data(Self.map.utf8))
        #expect(!map.complete)
        #expect(map.project.execution.state == "unavailable")
        #expect(map.project.execution.reason == "Sandbox is disabled")
        #expect(map.project.mapFreshness == "partial")
        let node = try #require(map.nodes.first)
        #expect(node.evidence.source == "tool")
        #expect(node.evidence.contentHash == "fingerprint")
        let edited = ProjectNodeDraft(node)
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(edited)) as? [String: Any]
        #expect(body?["basis"] as? String == "declared")
        #expect(body?["evidence"] == nil)
        #expect(body?["freshness"] == nil)
    }

    @Test func projectPagesCarryCapabilitiesAndBoundedCursors() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/projects")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }) == ["before": "older+id", "limit": "200", "archived": "true"])
            return (200, Data("{\"data\":[\(Self.project)],\"next_before\":\"next-id\",\"capabilities\":{\"sandbox\":{\"available\":false,\"reason\":\"Disabled\"},\"agent\":{\"available\":true}}}".utf8))
        }
        defer { fixture.close() }
        let page = try await fixture.client.projects(before: "older+id", archived: true, limit: 500)
        #expect(page.nextBefore == "next-id")
        #expect(!page.capabilities.sandbox.available)
        #expect(page.capabilities.agent.available)
    }

    @Test func creatingProjectOnlySendsMetadataAndOwnedSourceBinding() async throws {
        let calls = Mutex(0)
        let fixture = HTTPFixture { request in
            calls.withLock { $0 += 1 }
            #expect(request.httpMethod == "POST")
            #expect(request.url?.path == "/v1/projects")
            let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
            #expect(body == ["name": "Existing repo", "kind": "agent", "agent_session_id": "owned-session"])
            return (201, Data(Self.project.utf8))
        }
        defer { fixture.close() }
        _ = try await fixture.client.createProject(name: "Existing repo", kind: "agent", agentSessionId: "owned-session")
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func projectMetadataPatchIncludesRevisionAndExplicitFalse() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "PATCH")
            #expect(request.url?.path == "/v1/projects/project-1")
            let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
            #expect(body?["expected_revision"] as? Int == 7)
            #expect(body?["archived"] as? Bool == false)
            #expect(body?["name"] == nil)
            #expect(body?["workspace_root"] == nil)
            return (200, Data(Self.project.utf8))
        }
        defer { fixture.close() }
        _ = try await fixture.client.updateProject("project-1", expectedRevision: 7, archived: false)
    }

    @Test func mapConflictRetainsExactDraftRequestAndDoesNotRetry() async throws {
        let calls = Mutex(0)
        let fixture = HTTPFixture { request in
            calls.withLock { $0 += 1 }
            #expect(request.httpMethod == "PATCH")
            #expect(request.url?.path == "/v1/projects/project-1/map")
            let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
            #expect(body?["expected_revision"] as? Int == 7)
            let nodes = body?["upsert_nodes"] as? [[String: Any]]
            #expect(nodes?.first?["id"] as? String == "new-node")
            #expect(nodes?.first?["description"] as? String == "Draft\nkept intact")
            #expect(nodes?.first?["evidence"] == nil)
            let edges = body?["upsert_edges"] as? [[String: String]]
            #expect(edges?.first?["from_id"] == "new-node")
            #expect(edges?.first?["to_id"] == "core-node")
            #expect(body?["delete_node_ids"] as? [String] == ["old-node"])
            return (409, Data(#"{"error":{"message":"Map changed. Reload and review."}}"#.utf8))
        }
        defer { fixture.close() }
        let draft = ProjectNodeDraft(id: "new-node", kind: "file", label: "New client", description: "Draft\nkept intact", path: "src/new.swift")
        let patch = ProjectMapPatch(expectedRevision: 7, upsertNodes: [draft], deleteNodeIds: ["old-node"], upsertEdges: [.init(id: "edge-1", fromId: "new-node", toId: "core-node", kind: "implements")])
        await #expect(throws: HarnessError.http(409, "Map changed. Reload and review.")) { _ = try await fixture.client.updateProjectMap("project-1", patch) }
        #expect(patch.upsertNodes == [draft])
        #expect(calls.withLock { $0 } == 1)
    }

    @Test func projectChatsKeepBindingAndPagination() async throws {
        let fixture = HTTPFixture { request in
            if request.httpMethod == "POST" {
                #expect(request.url?.path == "/v1/conversations")
                let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
                #expect(body == ["project_id": "project-1", "model": "fixture-model"])
                return (201, Data(#"{"id":"chat-1","title":"Project chat","model":"fixture-model","pinned":false,"archived":false,"created_at":"2026-11-30","updated_at":"2026-11-30","project_id":"project-1"}"#.utf8))
            }
            #expect(request.url?.path == "/v1/projects/project-1/conversations")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") }) == ["before": "2026-11-29T12:00:00+03:00", "limit": "50", "archived": "false"])
            return (200, Data(#"{"data":[],"next_before":"older-chat"}"#.utf8))
        }
        defer { fixture.close() }
        let chat = try await fixture.client.createProjectConversation("project-1", model: "fixture-model")
        #expect(chat.projectId == "project-1")
        let page = try await fixture.client.projectConversations("project-1", before: "2026-11-29T12:00:00+03:00")
        #expect(page.nextBefore == "older-chat")
    }

    @Test func impactPreservesTruncationAndIncompleteEvidence() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/projects/project-1/impact")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(.init(name: "limit", value: "200")))
            #expect(query.contains(.init(name: "node_id", value: "node-1")))
            return (200, Data(#"{"project_id":"project-1","revision":9,"node_ids":["node-1"],"edges":[],"truncated":true,"incomplete":true,"freshness":"unknown"}"#.utf8))
        }
        defer { fixture.close() }
        let impact = try await fixture.client.projectImpact("project-1", nodeId: "node-1", limit: 500)
        #expect(impact.truncated && impact.incomplete)
        #expect(impact.revision == 9 && impact.freshness == "unknown")
    }

    @Test func deletePreviewDecodesAndDescribesWhatIsLostAndKept() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/projects/project-1/delete-preview")
            return (200, Data(#"{"project_id":"project-1","name":"Planner","archived":true,"chats":3,"artifacts":4,"goals":2,"knowledge":1,"members":2,"active_runs":1}"#.utf8))
        }
        defer { fixture.close() }
        let preview = try await fixture.client.deleteProjectPreview("project-1")
        #expect(preview.projectId == "project-1" && preview.name == "Planner" && preview.archived && preview.activeRuns == 1)
        #expect(preview.summary(deleteChats: false) == [
            "Deletes 2 goals and 1 knowledge item, along with the project\u{2019}s instructions and map.",
            "3 chats will move to Chats.",
            "4 artifacts will stay in your Library.",
            "2 people will lose access.",
        ])
        let deleting = preview.summary(deleteChats: true)
        #expect(deleting.first == "Deletes 3 chats, 2 goals and 1 knowledge item, along with the project\u{2019}s instructions and map.")
        #expect(!deleting.contains { $0.contains("move to Chats") })
        var empty = preview
        empty.chats = 0; empty.artifacts = 0; empty.goals = 0; empty.knowledge = 0; empty.members = 1
        #expect(empty.summary(deleteChats: false) == ["Deletes the project\u{2019}s instructions and map.", "1 person will lose access."])
    }

    @Test func deletingProjectSendsTheChatChoice() async throws {
        let seen = Mutex<[String]>([])
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path == "/v1/projects/project-1")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let chats = query.first { $0.name == "chats" }?.value ?? ""
            seen.withLock { $0.append(chats) }
            return (200, Data((chats == "move" ? #"{"deleted":true,"chats_moved":3,"chats_deleted":0}"# : #"{"deleted":true,"chats_moved":0,"chats_deleted":3}"#).utf8))
        }
        defer { fixture.close() }
        let moved = try await fixture.client.deleteProject("project-1", deleteChats: false)
        #expect(moved.deleted && moved.chatsMoved == 3 && moved.chatsDeleted == 0)
        let removed = try await fixture.client.deleteProject("project-1", deleteChats: true)
        #expect(removed.chatsDeleted == 3 && removed.chatsMoved == 0)
        #expect(seen.withLock { $0 } == ["move", "delete"])
    }

    @Test func deleteFailuresAreExplainedInPlainWords() {
        #expect(ProjectDeletePreview.failureMessage(HarnessError.http(409, "A chat in this project has a reply in progress. Stop it")).contains("still replying"))
        #expect(ProjectDeletePreview.failureMessage(HarnessError.http(409, "Archive the project before deleting it")).contains("Archive it again"))
        #expect(ProjectDeletePreview.failureMessage(HarnessError.http(404, "not found")).contains("only its owner"))
        #expect(ProjectDeletePreview.failureMessage(HarnessError.http(500, "Boom")) == "Boom")
    }

    @Test func integrationScopeWithNoProjectsIsNeverAll() throws {
        let none = try JSONDecoder().decode(IntegrationScope.self, from: Data(#"{"all_projects":false,"project_ids":[]}"#.utf8))
        #expect(!none.allProjects && none.coversNoProjects)
        #expect(none.summary == "No projects (its project was deleted)")
        let missing = try JSONDecoder().decode(IntegrationScope.self, from: Data(#"{}"#.utf8))
        #expect(!missing.allProjects && missing.coversNoProjects)
        let all = try JSONDecoder().decode(IntegrationScope.self, from: Data(#"{"all_projects":true,"project_ids":[]}"#.utf8))
        #expect(all.allProjects && !all.coversNoProjects && all.summary == "All projects and personal chats")
        let some = try JSONDecoder().decode(IntegrationScope.self, from: Data(#"{"all_projects":false,"project_ids":["a","b"]}"#.utf8))
        #expect(!some.coversNoProjects && some.summary == "2 projects")
    }

    @Test func temporaryServerFailureHasReadableCopyWithoutChangingItsStatus() {
        let error = HarnessError.http(503, "")
        #expect(error.errorDescription == "The server is temporarily unavailable. Try again shortly.")
        #expect(error == .http(503, ""))
        #expect(HarnessError.http(503, "Specific failure").errorDescription == "Specific failure")
        #expect(HarnessError.http(502, "").errorDescription == "The server is temporarily unavailable. Try again shortly.")
        #expect(HarnessError.http(500, "").errorDescription == "Something went wrong on the server (error 500). Try again.")
    }
}
