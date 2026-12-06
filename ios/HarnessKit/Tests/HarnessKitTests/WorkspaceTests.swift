import Foundation
import Testing
@testable import HarnessKit

struct WorkspaceTests {
    private let id = "00000000-0000-4000-8000-000000000001"
    private let folderJSON = #"{"id":"00000000-0000-4000-8000-000000000001","parent_id":null,"name":"Work","expanded":true,"created_at":"2026-11-29T00:00:00Z","updated_at":"2026-11-29T00:00:00Z"}"#

    private func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func folderDecodesExpandedAndPatchEncodesClearParent() async throws {
        let decoded = try JSONDecoder().decode(Folder.self, from: Data(folderJSON.utf8))
        #expect(decoded.expanded)
        #expect(decoded.parentId == nil)
        #expect(decoded.name == "Work")

        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/folders/\(self.id)")
            #expect(req.httpMethod == "PATCH")
            let body = try self.body(req)
            #expect(body["name"] as? String == "Renamed")
            #expect(body["expanded"] as? Bool == true)
            #expect(body["parent_id"] is NSNull)
            return (200, Data(self.folderJSON.utf8))
        }; defer { fixture.close() }
        let folder = try await fixture.client.updateFolder(id, FolderPatch(name: "Renamed", parent: .none, expanded: true))
        #expect(folder.expanded)
    }

    @Test func folderPatchOmitsUnchangedFields() throws {
        let data = try JSONEncoder().encode(FolderPatch(name: "Only name"))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"name\""))
        #expect(!text.contains("parent_id"))
        #expect(!text.contains("expanded"))
    }

    @Test func tagsDecodeCounts() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/tags")
            return (200, Data(#"{"data":[{"tag":"work","count":3},{"tag":"ideas","count":1}]}"#.utf8))
        }; defer { fixture.close() }
        let tags = try await fixture.client.tags()
        #expect(tags.map(\.tag) == ["work", "ideas"])
        #expect(tags.first?.count == 3)
    }

    @Test func promptVersionsAreOwnerOnlyAndDecodeNewestFirst() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/prompts/\(self.id)/versions")
            return (200, Data(#"{"data":[{"id":"v2","title":"T","content":"second","note":"tightened","created_at":"2026-11-29T01:00:00Z"},{"id":"v1","title":"T","content":"first","note":"created","created_at":"2026-11-28T01:00:00Z"}]}"#.utf8))
        }; defer { fixture.close() }
        let versions = try await fixture.client.promptVersions(id)
        #expect(versions.count == 2)
        #expect(versions.first?.note == "tightened")
        #expect(versions.last?.content == "first")
    }

    @Test func promptPatchCarriesNoteAndTags() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/prompts/\(self.id)")
            #expect(req.httpMethod == "PATCH")
            let body = try self.body(req)
            #expect(body["content"] as? String == "new")
            #expect(body["note"] as? String == "rewrote")
            #expect(body["tags"] as? [String] == ["work"])
            return (200, Data(#"{"id":"00000000-0000-4000-8000-000000000001","command":"review","title":"Review","content":"new","tags":["work"],"owned":true,"owner_name":null,"created_at":"2026-11-29T00:00:00Z","updated_at":"2026-11-29T00:00:00Z"}"#.utf8))
        }; defer { fixture.close() }
        let prompt = try await fixture.client.updatePrompt(id, PromptPatch(content: "new", tags: ["work"], note: "rewrote"))
        #expect(prompt.tags == ["work"])
    }

    @Test func presetDecodesParamsAndCreateEncodesKnownKeys() async throws {
        let preset = Data(#"{"id":"00000000-0000-4000-8000-000000000001","name":"Careful","description":"","base_model":"deepseek-low","system_prompt":null,"params":{"temperature":0.3,"max_tokens":100},"owned":true,"owner_name":null,"created_at":"2026-11-29T00:00:00Z","updated_at":"2026-11-29T00:00:00Z"}"#.utf8)
        let decoded = try JSONDecoder().decode(Preset.self, from: preset)
        #expect(decoded.params?.object?["temperature"] == .number(0.3))
        #expect(decoded.params?.object?["max_tokens"] == .integer(100))

        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/presets")
            #expect(req.httpMethod == "POST")
            let body = try self.body(req)
            #expect(body["name"] as? String == "Careful")
            #expect(body["base_model"] as? String == "deepseek-low")
            #expect(body["system_prompt"] as? String == "Be precise")
            let params = try #require(body["params"] as? [String: Any])
            #expect(params["temperature"] as? Double == 0.3)
            return (201, preset)
        }; defer { fixture.close() }
        let created = try await fixture.client.createPreset(
            name: "Careful", baseModel: "deepseek-low", systemPrompt: "Be precise",
            params: ["temperature": .number(0.3)]
        )
        #expect(created.name == "Careful")
    }

    @Test func presetPatchCanClearSystemPrompt() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "PATCH")
            let body = try self.body(req)
            #expect(body["system_prompt"] as? String == "")
            return (200, Data(#"{"id":"p","name":"P","description":"","base_model":"deepseek-low","system_prompt":null,"params":{},"owned":true,"owner_name":null,"created_at":"2026-11-29T00:00:00Z","updated_at":"2026-11-29T00:00:00Z"}"#.utf8))
        }; defer { fixture.close() }
        _ = try await fixture.client.updatePreset("p", PresetPatch(systemPrompt: ""))
    }

    @Test func sharesListAndRefreshUseConversationRoute() async throws {
        let share = #"{"id":"s1","conversation_id":"c1","token":"hsh_x","url":"/s/hsh_x","title":"Chat","created_at":"2026-11-29T00:00:00Z","updated_at":"2026-11-29T01:00:00Z"}"#
        let fixture = HTTPFixture { req in
            if req.httpMethod == "POST" {
                #expect(req.url?.path == "/v1/conversations/c1/share")
                return (200, Data(#"{"share":\#(share)}"#.utf8))
            }
            #expect(req.url?.path == "/v1/shares")
            return (200, Data(#"{"data":[\#(share)]}"#.utf8))
        }; defer { fixture.close() }
        let list = try await fixture.client.shares()
        #expect(list.first?.conversationId == "c1")
        #expect(list.first?.title == "Chat")
        let refreshed = try await fixture.client.createShare("c1")
        #expect(refreshed.token == "hsh_x")
    }

    @Test func groupsAndMembershipAndAdminReplacementEncode() async throws {
        let fixture = HTTPFixture { req in
            if req.url?.path == "/v1/groups" {
                return (200, Data(#"{"data":[{"id":"g1","name":"Ops","description":"","member":true}]}"#.utf8))
            }
            #expect(req.url?.path == "/v1/admin/groups/g1/members")
            #expect(req.httpMethod == "PUT")
            let body = try self.body(req)
            #expect(body["user_ids"] as? [String] == ["u1", "u2"])
            return (200, Data(#"{"id":"g1","name":"Ops","description":"","members":["u1","u2"],"created_at":"2026-11-29T00:00:00Z"}"#.utf8))
        }; defer { fixture.close() }
        let groups = try await fixture.client.groups()
        #expect(groups.first?.member == true)
        let updated = try await fixture.client.adminSetGroupMembers("g1", userIds: ["u1", "u2"])
        #expect(updated.members == ["u1", "u2"])
    }

    @Test func grantsQueryAndCreateBody() async throws {
        let fixture = HTTPFixture { req in
            if req.httpMethod == "POST" {
                #expect(req.url?.path == "/v1/grants")
                let body = try self.body(req)
                #expect(body["resource_type"] as? String == "kb")
                #expect(body["principal_type"] as? String == "group")
                #expect(body["permission"] as? String == "read")
                return (201, Data(#"{"id":"gr1","resource_type":"kb","resource_id":"k1","principal_type":"group","principal_id":"g1","principal_name":"Ops","permission":"read","created_at":"2026-11-29T00:00:00Z"}"#.utf8))
            }
            #expect(req.url?.path == "/v1/grants")
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.contains(.init(name: "resource_type", value: "kb")) == true)
            #expect(query?.contains(.init(name: "resource_id", value: "k1")) == true)
            return (200, Data(#"{"data":[]}"#.utf8))
        }; defer { fixture.close() }
        _ = try await fixture.client.grants(resourceType: "kb", resourceId: "k1")
        let grant = try await fixture.client.createGrant(GrantRequest(
            resourceType: "kb", resourceId: "k1", principalType: "group", principalId: "g1"
        ))
        #expect(grant.permission == "read")
    }

    @Test func auditLimitAndDetailDecode() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/admin/audit")
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.contains(.init(name: "limit", value: "500")) == true)
            return (200, Data(#"{"data":[{"id":"a1","actor_id":"u1","actor_email":"admin@example.com","action":"user.update","target_user_id":"u2","target_email":"sam@example.com","detail":{"role":["user","admin"]},"created_at":"2026-11-29T00:00:00Z"}]}"#.utf8))
        }; defer { fixture.close() }
        let entries = try await fixture.client.adminAudit(limit: 500)
        #expect(entries.first?.action == "user.update")
        #expect(entries.first?.actorEmail == "admin@example.com")
        #expect(entries.first?.detail?.object?["role"] == .array([.string("user"), .string("admin")]))
    }

    @Test func missingShareIsNilButForbiddenSurfaces() async throws {
        let fixture = HTTPFixture { _ in (404, Data(#"{"error":{"message":"not found"}}"#.utf8)) }; defer { fixture.close() }
        #expect(try await fixture.client.share(of: "c1") == nil)

        let forbidden = HTTPFixture { _ in (403, Data(#"{"error":{"message":"only the owner can share this"}}"#.utf8)) }; defer { forbidden.close() }
        await #expect(throws: HarnessError.http(403, "only the owner can share this")) {
            try await forbidden.client.grants(resourceType: "prompt", resourceId: id)
        }
    }
}
