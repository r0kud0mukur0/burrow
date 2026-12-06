import Foundation
import Testing
@testable import HarnessKit

@Suite struct ToolApprovalSettingsTests {
    @Test func policyAndPreferenceUseSeparateEndpointsAndPreserveEnforcement() async throws {
        let fixture = HTTPFixture { request in
            let admin = request.url!.path.contains("/admin/")
            #expect(request.url!.path == (admin ? "/v1/admin/settings/tool-approvals" : "/v1/me/tool-approvals"))
            if request.httpMethod == "PUT" {
                let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as! [String: Any]
                if admin {
                    #expect(body["enforcement"] as? String == "manual")
                    #expect(body["safe_commands"] as? [String] == ["pwd"])
                    #expect(body["mode"] == nil)
                } else { #expect(body["mode"] as? String == "auto"); #expect(body["enforcement"] == nil) }
            }
            return (200, Data(#"{"mode":"auto","effective_mode":"manual","enforcement":"manual","safe_commands":["pwd"],"presets":[{"label":"Current directory","command":"pwd"}]}"#.utf8))
        }
        defer { fixture.close() }
        let settings = try await fixture.client.toolApprovalSettings()
        #expect(settings.mode == "auto"); #expect(settings.effectiveMode == "manual")
        #expect(settings.presets.first?.id == "pwd")
        _ = try await fixture.client.toolApprovalSettings(admin: true)
        _ = try await fixture.client.updateToolApprovalMode("auto")
        let saved = try await fixture.client.updateToolApprovalPolicy(enforcement: "manual", commands: ["pwd"])
        #expect(saved.enforcement == "manual"); #expect(saved.safeCommands == ["pwd"])
    }
}
