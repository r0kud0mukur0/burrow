import Foundation
import Testing
@testable import HarnessKit

struct ServerConfigurationTests {
    private let config = #"{"revision":"r1","pending_restart":true,"apply":"Restart required","deployment_note":"Host changes required","fields":[{"definition":{"key":"ENGINE_API_KEY","label":"Key","group":"Local AI","kind":"secret","choices":[],"editable":true},"effective":"","value":"","configured":true,"source":"admin","override":true,"pending":true}]}"#
    @Test func savesResetAsNullAndDecodesPendingSecretWithoutExposingIt() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/admin/settings/server")
            #expect(req.httpMethod == "PUT")
            let payload = try #require(req.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            #expect(body["revision"] as? String == "r0")
            let changes = try #require(body["changes"] as? [String: Any])
            #expect(changes["ENGINE_API_KEY"] is NSNull)
            return (200, Data(config.utf8))
        }; defer { fixture.close() }
        let result = try await fixture.client.updateServerConfiguration(revision: "r0", changes: ["ENGINE_API_KEY": nil])
        #expect(result.pendingRestart)
        #expect(result.fields[0].hasOverride && result.fields[0].configured)
        #expect(result.fields[0].value.isEmpty)
    }
    @Test func archivedListPreservesProjectSearchAndCursor() async throws {
        let fixture = HTTPFixture { req in
            let query = URLComponents(url: try #require(req.url), resolvingAgainstBaseURL: false)!.queryItems!
            #expect(query.contains(.init(name: "archived", value: "true")))
            #expect(query.contains(.init(name: "project_id", value: "p1")))
            #expect(query.contains(.init(name: "before", value: "cursor")))
            #expect(query.contains(.init(name: "q", value: "test")))
            return (200, Data(#"{"data":[],"next_before":null}"#.utf8))
        }; defer { fixture.close() }
        _ = try await fixture.client.conversations(search: "test", folderId: nil, tag: nil, before: "cursor", projectId: "p1", archived: true)
    }
}
