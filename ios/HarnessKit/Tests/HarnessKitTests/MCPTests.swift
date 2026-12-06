import Foundation
import Testing
@testable import HarnessKit

struct MCPTests {
    private let id = "00000000-0000-4000-8000-000000000001"
    private func value(_ json: String) throws -> MCPValue { try JSONDecoder().decode(MCPValue.self, from: Data(json.utf8)) }
    @Test func valuesRoundTripWithoutNullBooleanConflation() throws {
        let input = try value(#"{"absent":null,"false":false,"zero":0,"text":"0","nested":[true,1.25]}"#)
        #expect(input["false"] == .bool(false)); #expect(input["zero"] == .integer(0)); #expect(input["absent"] == .null)
        #expect(try JSONDecoder().decode(MCPValue.self, from: JSONEncoder().encode(input)) == input)
    }
    @Test func falseDefaultsOptionalAbsenceAndZero() throws {
        let form = try MCPForm(schema: value(#"{"type":"object","properties":{"confirm":{"type":"boolean","default":false},"optional":{"type":"boolean"},"count":{"type":"integer","minimum":0}},"required":["confirm","count"]}"#))
        var draft = form.initialDraft
        #expect(draft["confirm"]?.included == true); #expect(draft["optional"]?.included == false)
        #expect(form.answer(draft).errors["count"] != nil)
        draft["count"]?.text = "0"
        #expect(form.answer(draft).content == ["confirm": .bool(false), "count": .integer(0)])
        draft["optional"]?.included = true
        #expect(form.answer(draft).content["optional"] == .bool(false))
        draft["count"]?.text = "1.5"; #expect(form.answer(draft).errors["count"] != nil)
    }
    @Test func choicesDatesAndUnsupportedSchema() throws {
        let form = try MCPForm(schema: value(#"{"type":"object","properties":{"choice":{"type":"string","oneOf":[{"const":"a","title":"Alpha"}]},"tags":{"type":"array","items":{"type":"string","enum":["x","y"]},"maxItems":1},"date":{"type":"string","format":"date"}},"required":["choice","tags","date"]}"#))
        var draft = form.initialDraft; draft["choice"]?.text = "Alpha"; draft["tags"]?.selected = ["x", "y"]; draft["date"]?.text = "2026-02-31"
        #expect(form.answer(draft).errors.count == 3)
        draft["choice"]?.text = "a"; draft["tags"]?.selected = ["x"]; draft["date"]?.text = "2026-02-28"
        #expect(form.answer(draft).errors.isEmpty)
        #expect(throws: HarnessError.self) { try MCPForm(schema: value(#"{"type":"object","properties":{"nested":{"type":"object"}}}"#)) }
    }
    @Test func taskCursorPreservesBothFieldsAndEncodesTimezone() async throws {
        let identifier = id
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/mcp/tasks")
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.contains(.init(name: "before", value: "2026-01-01T00:00:00+03:00")) == true)
            #expect(query?.contains(.init(name: "before_id", value: identifier)) == true)
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
            return (200, Data(#"{"data":[],"next_cursor":{"before":"2026-01-01T00:00:00Z","before_id":"00000000-0000-4000-8000-000000000001"}}"#.utf8))
        }; defer { fixture.close() }
        let page = try await fixture.client.mcpTasks(cursor: .init(before: "2026-01-01T00:00:00+03:00", beforeId: id))
        #expect(page.nextCursor?.beforeId == id)
    }
    @Test func formAcceptSendsFalseAndOmitsUnprovidedFields() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "POST")
            let body = try JSONDecoder().decode(MCPValue.self, from: #require(req.httpBody))
            #expect(body == .object(["action": .string("accept"), "content": .object(["confirm": .bool(false), "count": .integer(0)])]))
            return (204, Data())
        }; defer { fixture.close() }
        try await fixture.client.answerMCPElicitation(id, action: .accept, content: ["confirm": .bool(false), "count": .integer(0)])
    }
    @Test func duplicateResponseAndMissingOwnerRemainErrors() async throws {
        for status in [404, 409] {
            let fixture = HTTPFixture { _ in (status, Data(#"{"error":{"message":"request unavailable"}}"#.utf8)) }; defer { fixture.close() }
            await #expect(throws: HarnessError.http(status, "request unavailable")) { try await fixture.client.answerMCPElicitation(id, action: .decline) }
        }
    }
    @Test func taskResultRetainsTruncationOriginAndNull() async throws {
        let fixture = HTTPFixture { _ in (200, Data(#"{"id":"1","task_id":"provider","status":"completed","updated_at":"2030-01-01T00:00:00Z","result":null,"result_preview":"preview","result_truncated":true,"error":null,"origin":{"server_id":"s","name":"Connector","kind":"remote_mcp"},"untrusted":true,"authority":"external_untrusted_guidance"}"#.utf8)) }; defer { fixture.close() }
        let result = try await fixture.client.mcpTaskResult(id)
        #expect(result.result == nil); #expect(result.resultTruncated); #expect(result.origin.name == "Connector"); #expect(result.resultPreview == .string("preview"))
    }
    @Test func skillsEncodeResourceAndDistinguishUnsupported() async throws {
        let fixture = HTTPFixture { req in
            let query = URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems
            #expect(query?.contains(.init(name: "cursor", value: "next&other=value")) == true)
            return (200, Data(#"{"supported":false,"status":"unsupported","data":[],"next_cursor":null,"origin":{"server_id":"s","name":"C","transport":"http","scope":"global","kind":"remote_mcp"}}"#.utf8))
        }; defer { fixture.close() }
        let page = try await fixture.client.mcpSkills(server: id, cursor: "next&other=value")
        #expect(!page.supported); #expect(page.nextCursor == nil)
    }
    @Test func uploadUsesOpaqueRouteAndSafeFilename() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/mcp/files")
            let body = String(data: try #require(req.httpBody), encoding: .utf8) ?? ""
            #expect(body.contains("filename=\"safe___name.bin\"")); #expect(!body.contains("filename=\"safe\r\n"))
            return (201, Data(#"{"id":"f","name":"safe___name.bin","mime":"application/octet-stream","size_bytes":3,"kind":"file","status":"ready","created_at":"2030-01-01T00:00:00Z"}"#.utf8))
        }; defer { fixture.close() }
        let file = try await fixture.client.uploadMCPFile(Data([0, 1, 2]), filename: "safe\r\n\"name.bin")
        #expect(file.kind == "file"); #expect(file.sizeBytes == 3)
    }
}
