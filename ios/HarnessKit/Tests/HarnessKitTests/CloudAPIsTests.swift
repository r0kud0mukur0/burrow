import Foundation
import Testing
@testable import HarnessKit

@Suite struct CloudAPIsTests {
    @Test func decodesConnectionList() throws {
        let json = #"""
        {"enabled":true,"keys_supported":false,
         "presets":[{"id":"openrouter","name":"OpenRouter","base_url":"https://openrouter.ai/api/v1"},
                    {"id":"custom","name":"Other (OpenAI-compatible)","base_url":""}],
         "connections":[{"id":"6f1c0a8e-0000-0000-0000-000000000001","slug":"openrouter","name":"OpenRouter",
           "preset":"openrouter","base_url":"https://openrouter.ai/api/v1","key_hint":"…abcd",
           "models":["anthropic/claude-x:free"],"updated_at":"2026-12-04T10:00:00Z"}]}
        """#
        let list = try JSONDecoder().decode(CloudAPIConnectionList.self, from: Data(json.utf8))
        #expect(list.enabled)
        #expect(!list.keysSupported)
        #expect(list.presets.map(\.id) == ["openrouter", "custom"])
        #expect(!list.presets[0].needsAddress)
        #expect(list.presets[1].needsAddress)
        let c = try #require(list.connections.first)
        #expect(c.keyHint == "…abcd")
        #expect(c.baseURL == "https://openrouter.ai/api/v1")
        #expect(c.modelId("anthropic/claude-x:free") == "api:openrouter/anthropic/claude-x:free")
    }

    @Test func decodesDeletionAndDiscovery() throws {
        let del = try JSONDecoder().decode(CloudAPIDeletion.self, from: Data(
            #"{"deleted":true,"roles_using":["advisor"],"warnings":["The advisor role used this connection."]}"#.utf8))
        #expect(del.rolesUsing == ["advisor"])
        #expect(del.warnings.count == 1)
        let found = try JSONDecoder().decode(CloudAPIModelDiscovery.self, from: Data(#"{"models":["a","b"],"kept":["b"]}"#.utf8))
        #expect(found.models == ["a", "b"])
        #expect(found.kept == ["b"])
    }

    @Test func decodesRoles() throws {
        let json = #"""
        {"roles":[{"id":"r1","name":"advisor","description":"Second opinion","instructions":"",
          "models":["claude@high","api:openrouter/x@low","local"],"mode":"consult","position":0,
          "updated_at":"2026-12-04T10:00:00Z"}],
         "warnings":["Your custom instructions still mention the planner role, which no longer exists."]}
        """#
        let list = try JSONDecoder().decode(AssistantRoleList.self, from: Data(json.utf8))
        #expect(list.roles.count == 1)
        #expect(list.roles[0].models == ["claude@high", "api:openrouter/x@low", "local"])
        #expect(list.roles[0].mode == AssistantRole.consult)
        #expect(list.warnings.count == 1)
        let saved = try JSONDecoder().decode(AssistantRoleResult.self, from: Data(
            #"{"role":{"id":"r2","name":"coder","description":"","instructions":"","models":["codex"],"mode":"work","position":3,"updated_at":"x"},"warnings":[]}"#.utf8))
        #expect(saved.role.mode == AssistantRole.work)
        #expect(saved.role.position == 3)
        #expect(saved.warnings.isEmpty)
    }

    @Test func validatesRoleNames() {
        #expect(AssistantRole.isValidName("advisor"))
        #expect(AssistantRole.isValidName("qa_2-b"))
        #expect(!AssistantRole.isValidName(""))
        #expect(!AssistantRole.isValidName("Advisor"))
        #expect(!AssistantRole.isValidName("2nd"))
        #expect(!AssistantRole.isValidName("has space"))
        #expect(!AssistantRole.isValidName(String(repeating: "a", count: 33)))
    }

    @Test func sendsPatchWithOnlyChangedFields() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "PATCH")
            #expect(request.url?.path == "/v1/api-connections/c1")
            let body = try #require(request.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["models"] as? [String] == ["m"])
            #expect(json["api_key"] == nil)
            #expect(json["name"] == nil)
            return (200, Data(#"{"id":"c1","slug":"s","name":"S","preset":"openai","base_url":"u","key_hint":"…1234","models":["m"],"updated_at":"x"}"#.utf8))
        }
        defer { fixture.close() }
        let c = try await fixture.client.updateCloudAPIConnection(id: "c1", models: ["m"])
        #expect(c.models == ["m"])
    }

    @Test func adminSwitchRoundTrips() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "PUT")
            #expect(request.url?.path == "/v1/admin/settings/cloud-apis")
            return (200, request.httpBody ?? Data())
        }
        defer { fixture.close() }
        let s = try await fixture.client.updateCloudAPIAdminSettings(enabled: false)
        #expect(s.enabled == false)
    }
}
