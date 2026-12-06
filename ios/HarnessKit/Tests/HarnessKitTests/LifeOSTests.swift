import Foundation
import Testing
@testable import HarnessKit

struct LifeOSTests {
    @Test func validityIsInclusiveExclusiveAndHandlesFractionalUTC() throws {
        let start = "2026-11-27T10:00:00.000Z", end = "2026-11-27T11:00:00Z"
        let a = try #require(LifeDates.parse(start)), b = try #require(LifeDates.parse(end))
        #expect(LifeDates.isCurrent(from: start, until: end, at: a))
        #expect(!LifeDates.isCurrent(from: start, until: end, at: b))
        #expect(!LifeDates.isCurrent(from: start, until: nil, at: a.addingTimeInterval(-1)))
        #expect(LifeDates.isCurrent(from: nil, until: nil, at: a))
        #expect(LifeDates.parse(LifeDates.encode(a)) == a)
    }
    @Test func memoryPatchKeepsOmittedSeparateFromCleared() throws {
        let body = MemoryPatch(content: "corrected", validFrom: .null, validUntil: .set("2027-01-01T00:00:00Z"))
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        #expect(obj["valid_from"] is NSNull)
        #expect(obj["valid_until"] as? String == "2027-01-01T00:00:00Z")
        #expect(obj["status"] == nil)
        let empty = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(MemoryPatch())) as? [String: Any])
        #expect(empty.isEmpty)
    }
    @Test func captureRouteNeverSendsAQuarantineBypass() throws {
        let route = CaptureRoute.memory(store: "memory", text: "Intended note")
        let obj = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(route)) as? [String: Any])
        #expect(Set(obj.keys) == ["kind", "store", "memory_text"])
        #expect(obj["memory_text"] as? String == "Intended note")
        let item = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(CaptureRoute.item("item-id"))) as? [String: Any])
        #expect(item["item_id"] as? String == "item-id")
        #expect(item["kind"] as? String == "item")
    }
    @Test func validityOnlyPatchDoesNotVouchForExistingText() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "PATCH")
            #expect(request.url?.path == "/v1/memory/id")
            let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
            #expect(body?["valid_until"] is NSNull)
            #expect(body?["content"] == nil)
            #expect(body?["store"] == nil)
            #expect(body?["valid_from"] == nil)
            return (409, Data("{\"error\":{\"message\":\"fixture response\"}}".utf8))
        }
        defer { fixture.close() }
        await #expect(throws: HarnessError.http(409, "fixture response")) {
            _ = try await fixture.client.patchMemory("id", .init(validUntil: .null))
        }
    }
    @Test func captureDecodesSourceAndQuarantine() throws {
        let data = Data("""
        {"id":"c","source":"paste","content":"public","source_url":null,
        "captured_at":"2026-11-27T10:00:00Z","source_timestamp":null,"valid_from":null,"valid_until":null,
        "dedupe_hash":"hash","state":"quarantined","summary":null,"suggested_destination":{"item_id":"i"},
        "quarantine_flags":["prompt_injection"],"error":null,"retry_count":0,"routed_item_id":null,
        "routed_card_id":null,"updated_at":"2026-11-27T10:00:00Z"}
        """.utf8)
        let c = try JSONDecoder().decode(CaptureEntry.self, from: data)
        #expect(c.quarantineFlags == ["prompt_injection"])
        #expect(c.routedItemId == nil)
        #expect(c.suggestedDestination?.text.contains("item_id") == true)
    }
    @Test func memoryAndFeedbackFailuresKeepExactHTTPStatus() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
            return (409, Data("{\"error\":{\"message\":\"already routed\"}}".utf8))
        }
        defer { fixture.close() }
        await #expect(throws: HarnessError.http(409, "already routed")) {
            _ = try await fixture.client.routeCapture("id", to: .item("item"))
        }
    }
    @Test func permanentForgetUsesExplicitQueryAndNoBody() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path == "/v1/memory/id")
            #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "permanent", value: "true")])
            return (204, Data())
        }
        defer { fixture.close() }
        try await fixture.client.forgetMemory("id")
    }
}
