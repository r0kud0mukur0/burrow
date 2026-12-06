import Foundation
import Testing
@testable import HarnessKit

struct PlanTests {
    private func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Codable shapes

    @Test func decodesPlanSnapshot() throws {
        let data = Data("""
        {"profile":{"values":"honesty","mission":"Ship","current_situation":"Mid build",
          "desired_state":"Done","constraints":"Time","include_in_chat":true,
          "updated_at":"2026-11-27T16:00:00Z"},
         "items":[{"id":"i1","kind":"goal","title":"Ship","current_state":"c","desired_state":"d",
          "actual_value":3.5,"target_value":10,"unit":"steps","due_date":"2026-12-01",
          "status":"in_progress","parent_id":null,"include_in_chat":true,"revision":2,
          "created_at":"2026-11-20T00:00:00Z","updated_at":"2026-11-27T00:00:00Z",
          "criteria_total":4,"criteria_passed":1}]}
        """.utf8)
        let snap = try JSONDecoder().decode(PlanSnapshot.self, from: data)
        #expect(snap.profile.values == "honesty")
        #expect(snap.profile.includeInChat)
        #expect(snap.profile.updatedAt == "2026-11-27T16:00:00Z")
        let item = try #require(snap.items.first)
        #expect(item.actualValue == 3.5)
        #expect(item.targetValue == 10)
        #expect(item.dueDate == "2026-12-01")
        #expect(item.parentId == nil)
        #expect(item.criteriaTotal == 4)
        #expect(item.criteriaPassed == 1)
        #expect(item.statusLabel == "In progress")
    }

    @Test func decodesItemWithoutCriteriaTotals() throws {
        let data = Data("""
        {"id":"i1","kind":"work_item","title":"T","current_state":"","desired_state":"",
         "actual_value":null,"target_value":null,"unit":"","due_date":null,"status":"active",
         "parent_id":"p","include_in_chat":false,"revision":0,
         "created_at":"2026-11-20T00:00:00Z","updated_at":"2026-11-20T00:00:00Z"}
        """.utf8)
        let item = try JSONDecoder().decode(PlanItem.self, from: data)
        #expect(item.actualValue == nil)
        #expect(item.targetValue == nil)
        #expect(item.criteriaTotal == nil)
        #expect(item.criteriaPassed == nil)
        #expect(item.parentId == "p")
    }

    @Test func decodesCriterion() throws {
        let data = Data("""
        {"id":"c1","item_id":"i1","conversation_id":"conv","kind":"constraint","text":"Be kind",
         "status":"pass","previous_status":null,"stale":false,"evidence":"shown",
         "source_kind":"message","observed_at":"2026-11-27T16:00:00Z",
         "evidence_message_id":"m1","evidence_run_id":null,"revision":1,
         "reviewed_item_revision":2,"created_at":"2026-11-20T00:00:00Z",
         "updated_at":"2026-11-27T00:00:00Z"}
        """.utf8)
        let criterion = try JSONDecoder().decode(PlanCriterion.self, from: data)
        #expect(criterion.itemId == "i1")
        #expect(criterion.conversationId == "conv")
        #expect(criterion.kind == "constraint")
        #expect(criterion.isPassed)
        #expect(criterion.sourceKind == "message")
        #expect(criterion.evidenceMessageId == "m1")
        #expect(criterion.evidenceRunId == nil)
        #expect(criterion.reviewedItemRevision == 2)
    }

    @Test func decodesExportEnvelope() throws {
        let data = Data("""
        {"version":1,"profile":{"values":"v","mission":"m","current_situation":"","desired_state":"",
          "constraints":"","include_in_chat":false,"updated_at":null},
         "items":[{"id":"i1","kind":"goal","title":"T","current_state":"","desired_state":"",
          "actual_value":1,"target_value":2,"unit":"u","due_date":"2026-12-01","status":"active",
          "parent_id":"p","include_in_chat":true,
          "criteria":[{"kind":"criterion","text":"first"}]}]}
        """.utf8)
        let export = try JSONDecoder().decode(PlanExport.self, from: data)
        #expect(export.version == 1)
        let item = try #require(export.items.first)
        #expect(item.id == "i1")
        #expect(item.input.actualValue == 1)
        #expect(item.input.includeInChat)
        #expect(item.input.parentId == "p")
        #expect(item.criteria.count == 1)
        #expect(item.criteria.first?.text == "first")
    }

    @Test func encodesExportWithoutEvidence() throws {
        let item = PlanExportItem(
            id: "i1",
            input: PlanItemInput(kind: "goal", title: "T", actualValue: 1, targetValue: 2,
                                 unit: "u", dueDate: "2026-12-01", includeInChat: true),
            criteria: [PlanExportCriterion(kind: "criterion", text: "first")]
        )
        let export = PlanExport(profile: PlanProfile(), items: [item])
        let obj = try object(JSONEncoder().encode(export))
        #expect(obj["version"] as? Int == 1)
        let items = try #require(obj["items"] as? [[String: Any]])
        let first = try #require(items.first)
        #expect(first["id"] as? String == "i1")
        #expect(first["kind"] as? String == "goal")
        #expect(first["actual_value"] as? Double == 1)
        #expect(first["due_date"] as? String == "2026-12-01")
        #expect(first["include_in_chat"] as? Bool == true)
        let criteria = try #require(first["criteria"] as? [[String: Any]])
        let criterion = try #require(criteria.first)
        #expect(criterion["kind"] as? String == "criterion")
        #expect(criterion["text"] as? String == "first")
        #expect(criterion["evidence"] == nil)
        #expect(criterion["status"] == nil)
    }

    @Test func decodesImportBody() throws {
        let data = Data("""
        {"profile":{"values":"v","mission":"m","current_situation":"","desired_state":"",
          "constraints":"","include_in_chat":true},
         "items":[{"id":"old","kind":"goal","title":"T","current_state":"","desired_state":"",
          "actual_value":null,"target_value":null,"unit":"","due_date":null,"status":"active",
          "parent_id":"oldp","include_in_chat":false,
          "criteria":[{"kind":"constraint","text":"only"}]}]}
        """.utf8)
        let importBody = try JSONDecoder().decode(PlanImport.self, from: data)
        #expect(importBody.profile?.includeInChat == true)
        let item = try #require(importBody.items.first)
        #expect(item.id == "old")
        #expect(item.input.parentId == "oldp")
        #expect(item.criteria.first?.kind == "constraint")
    }

    @Test func encodesImportBody() throws {
        let body = PlanImport(
            profile: PlanProfileBody(mission: "m", includeInChat: true),
            items: [PlanExportItem(id: "old", input: PlanItemInput(title: "T"),
                                   criteria: [PlanExportCriterion(text: "only")])]
        )
        let obj = try object(JSONEncoder().encode(body))
        let profile = try #require(obj["profile"] as? [String: Any])
        #expect(profile["include_in_chat"] as? Bool == true)
        #expect(profile["mission"] as? String == "m")
        let items = try #require(obj["items"] as? [[String: Any]])
        let first = try #require(items.first)
        #expect(first["id"] as? String == "old")
        #expect(first["include_in_chat"] as? Bool == false)
        let criteria = try #require(first["criteria"] as? [[String: Any]])
        #expect(criteria.first?["text"] as? String == "only")
    }

    // MARK: Patch encoding

    @Test func itemPatchDistinguishesOmittedNullAndSet() throws {
        let patch = PlanItemPatch(
            title: "New",
            actualValue: .set(4.5),
            targetValue: .null,
            dueDate: .null,
            parentId: .set("p1"),
            includeInChat: false
        )
        let obj = try object(JSONEncoder().encode(patch))
        #expect(obj["title"] as? String == "New")
        #expect(obj["actual_value"] as? Double == 4.5)
        #expect(obj["target_value"] is NSNull)
        #expect(obj["due_date"] is NSNull)
        #expect(obj["parent_id"] as? String == "p1")
        #expect(obj["include_in_chat"] as? Bool == false)
        #expect(obj["unit"] == nil)
        #expect(obj["status"] == nil)
        #expect(obj["current_state"] == nil)
        #expect(obj["desired_state"] == nil)
        #expect(obj["kind"] == nil)
    }

    @Test func itemPatchOmitsAllUnsetFields() throws {
        let obj = try object(JSONEncoder().encode(PlanItemPatch()))
        #expect(obj.isEmpty)
    }

    @Test func itemPatchKeepsExplicitZeroAndEmpty() throws {
        let patch = PlanItemPatch(
            kind: "goal",
            title: "",
            currentState: "",
            desiredState: "",
            actualValue: .set(0),
            targetValue: .set(0),
            unit: "",
            dueDate: .set(""),
            status: "active",
            parentId: .set(""),
            includeInChat: false
        )
        let obj = try object(JSONEncoder().encode(patch))
        #expect(obj["kind"] as? String == "goal")
        #expect(obj["title"] as? String == "")
        #expect(obj["current_state"] as? String == "")
        #expect(obj["desired_state"] as? String == "")
        #expect(obj["actual_value"] as? Double == 0)
        #expect(obj["target_value"] as? Double == 0)
        #expect(obj["unit"] as? String == "")
        #expect(obj["due_date"] as? String == "")
        #expect(obj["status"] as? String == "active")
        #expect(obj["parent_id"] as? String == "")
        #expect(obj["include_in_chat"] as? Bool == false)
    }

    @Test func criterionPatchDistinguishesOmittedNullAndSet() throws {
        let obj = try object(JSONEncoder().encode(PlanCriterionPatch(conversationId: .null, text: "x")))
        #expect(obj["conversation_id"] is NSNull)
        #expect(obj["text"] as? String == "x")
        #expect(obj["kind"] == nil)

        let setObj = try object(JSONEncoder().encode(PlanCriterionPatch(conversationId: .set("conv"))))
        #expect(setObj["conversation_id"] as? String == "conv")

        let omitted = try object(JSONEncoder().encode(PlanCriterionPatch()))
        #expect(omitted.isEmpty)
    }

    @Test func patchFieldDecodesStates() throws {
        let data = Data("""
        {"a":null,"b":"x"}
        """.utf8)
        struct Box: Codable { let a: PatchField<String>; let b: PatchField<String> }
        let box = try JSONDecoder().decode(Box.self, from: data)
        #expect(box.a.isNull)
        #expect(box.b.value == "x")
    }

    // MARK: Profile and review bodies

    @Test func profileBodySendsEveryField() throws {
        let body = PlanProfileBody(mission: "m", values: "v", currentSituation: "c",
                                   desiredState: "d", constraints: "k", includeInChat: false)
        let obj = try object(JSONEncoder().encode(body))
        #expect(obj["mission"] as? String == "m")
        #expect(obj["values"] as? String == "v")
        #expect(obj["current_situation"] as? String == "c")
        #expect(obj["desired_state"] as? String == "d")
        #expect(obj["constraints"] as? String == "k")
        #expect(obj["include_in_chat"] as? Bool == false)
    }

    @Test func reviewBodyUsesSnakeCase() throws {
        let review = PlanCriterionReview(status: "pass", evidence: "e", sourceKind: "message",
                                         observedAt: "2026-11-27T16:00:00Z", messageId: "m1")
        let obj = try object(JSONEncoder().encode(review))
        #expect(obj["status"] as? String == "pass")
        #expect(obj["evidence"] as? String == "e")
        #expect(obj["source_kind"] as? String == "message")
        #expect(obj["observed_at"] as? String == "2026-11-27T16:00:00Z")
        #expect(obj["message_id"] as? String == "m1")
        #expect(obj["run_id"] == nil)
    }

    // MARK: HTTP

    @Test func authenticatedPatchRequestPreservesNull() throws {
        let client = HarnessClient(credentials: .init(baseURL: URL(string: "https://fixture.invalid")!, sessionToken: "fixture-only"))
        let request = try client.request("v1/plan/items/item", method: "PATCH", body: PlanItemPatch(actualValue: .null))
        #expect(request.url?.path == "/v1/plan/items/item")
        #expect(request.httpMethod == "PATCH")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
        let body = try object(#require(request.httpBody))
        #expect(body["actual_value"] is NSNull)
        #expect(body["target_value"] == nil)
    }

    @Test func isolatedClientsDecodeAndMapErrorsConcurrently() async throws {
        let good = HTTPFixture { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.path == "/v1/plan")
            return (200, Data("""
            {"profile":{"mission":"mine","values":"","current_situation":"","desired_state":"",
              "constraints":"","include_in_chat":false,"updated_at":null},"items":[]}
            """.utf8))
        }
        let bad = HTTPFixture { _ in (409, Data("{\"error\":{\"message\":\"changed\"}}".utf8)) }
        defer { good.close(); bad.close() }
        async let snapshot = good.client.plan()
        await #expect(throws: HarnessError.http(409, "changed")) { _ = try await bad.client.plan() }
        let loaded = try await snapshot
        #expect(loaded.profile.mission == "mine")
    }

    @Test func clientMapsAuthenticationAndNoContent() async throws {
        for (status, code, expected) in [(401, "unauthorized", HarnessError.signedOut), (403, "tailscale_required", .tailscaleRequired)] {
            let fixture = HTTPFixture { _ in (status, Data("{\"error\":{\"code\":\"\(code)\",\"message\":\"gone\"}}".utf8)) }
            defer { fixture.close() }
            await #expect(throws: expected) { _ = try await fixture.client.plan() }
        }
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path == "/v1/plan/items/item")
            return (204, Data())
        }
        defer { fixture.close() }
        try await fixture.client.deletePlanItem("item")
    }
}
