import Foundation
import Testing
@testable import HarnessKit

struct FilesTests {
    @Test func decodesKnowledgeAccessPathsAndKeepsLegacyBasesOptional() throws {
        let data = Data("""
        {"id":"kb","owner_id":"owner","owner_name":"Ada","name":"Docs","description":"Reference",
         "file_count":2,"shared_with_me":true,"updated_at":"2026-11-28T10:00:00Z",
         "access":{"owner":false,"direct_share":false,"direct_grant_ids":["g1"],"group_managed":true,"can_leave":true}}
        """.utf8)
        let kb = try JSONDecoder().decode(KnowledgeBase.self, from: data)
        #expect(kb.access?.directGrantIds == ["g1"])
        #expect(kb.access?.groupManaged == true)
        #expect(kb.access?.canLeave == true)
        #expect(kb.access?.hasDirect == true)

        let legacy = Data("""
        {"id":"kb","owner_id":"owner","owner_name":"Ada","name":"Docs","description":"",
         "file_count":0,"shared_with_me":false,"updated_at":"2026-11-28T10:00:00Z"}
        """.utf8)
        let old = try JSONDecoder().decode(KnowledgeBase.self, from: legacy)
        #expect(old.access == nil)
    }

    @Test func decodesKnowledgeDetailAndLeaveResult() throws {
        let detail = Data("""
        {"knowledge":{"id":"kb","owner_id":"owner","owner_name":"Ada","name":"Docs","description":"",
          "file_count":0,"shared_with_me":true,"updated_at":"2026-11-28T10:00:00Z",
          "access":{"owner":false,"direct_share":true,"direct_grant_ids":[],"group_managed":true,"can_leave":true}},
         "files":[],"shares":[]}
        """.utf8)
        let value = try JSONDecoder().decode(KnowledgeDetail.self, from: detail)
        #expect(value.knowledge.access?.directShare == true)
        #expect(value.knowledge.access?.groupManaged == true)
        #expect(value.shares.isEmpty)

        let leave = try JSONDecoder().decode(KnowledgeLeave.self, from: Data(#"{"removed":1,"group_managed":true}"#.utf8))
        #expect(leave.removed == 1 && leave.groupManaged)
    }

    @Test func leaveKnowledgeUsesTheOwnAccessRoute() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "DELETE")
            #expect(req.url?.path == "/v1/knowledge/kb/access")
            #expect(req.httpBody == nil)
            return (200, Data(#"{"removed":0,"group_managed":true}"#.utf8))
        }
        defer { fixture.close() }
        let left = try await fixture.client.leaveKnowledge("kb")
        #expect(left.removed == 0 && left.groupManaged)
    }

    @Test func grantsAndGroupsDecodeOnlyTheirOwnFields() async throws {
        let grant = """
        {"id":"g1","resource_type":"kb","resource_id":"kb","principal_type":"group","principal_id":"group1",
         "principal_name":"Operators","permission":"read","created_at":"2026-11-28T10:00:00Z"}
        """
        let group = """
        {"id":"group1","name":"Operators","description":"","member":true}
        """
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "GET")
            if req.url?.path == "/v1/grants" {
                let query = URLComponents(url: try #require(req.url), resolvingAgainstBaseURL: false)?.query
                #expect(query?.contains("resource_type=kb") == true)
                #expect(query?.contains("resource_id=kb") == true)
                return (200, Data("{\"data\":[\(grant)]}".utf8))
            }
            #expect(req.url?.path == "/v1/groups")
            return (200, Data("{\"data\":[\(group)]}".utf8))
        }
        defer { fixture.close() }
        let grants = try await fixture.client.knowledgeGrants("kb")
        #expect(grants.count == 1)
        #expect(grants[0].principalName == "Operators")
        #expect(grants[0].permission == "read")
        let groups = try await fixture.client.groups()
        #expect(groups == [GroupSummary(id: "group1", name: "Operators", description: "", member: true)])
    }

    @Test func createKnowledgeGrantSendsAReadOnlyGroupGrant() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.httpMethod == "POST")
            #expect(req.url?.path == "/v1/grants")
            let body = try #require(req.httpBody)
            let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
            #expect(obj == ["resource_type": "kb", "resource_id": "kb", "principal_type": "group", "principal_id": "group1", "permission": "read"])
            return (201, Data("""
            {"id":"g1","resource_type":"kb","resource_id":"kb","principal_type":"group","principal_id":"group1",
             "principal_name":"Operators","permission":"read","created_at":"2026-11-28T10:00:00Z"}
            """.utf8))
        }
        defer { fixture.close() }
        let grant = try await fixture.client.createKnowledgeGrant("kb", principalType: "group", principalId: "group1")
        #expect(grant.id == "g1" && grant.permission == "read")
    }

    @Test func fileTextAndSearchDecode() async throws {
        let fixture = HTTPFixture { req in
            if req.url?.path == "/v1/files/f/text" {
                #expect(req.httpMethod == "GET")
                return (200, Data(#"{"id":"f","name":"notes.md","status":"ready","pages":["first","second"]}"#.utf8))
            }
            #expect(req.httpMethod == "POST")
            #expect(req.url?.path == "/v1/knowledge/kb/search")
            let body = try #require(req.httpBody)
            let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(obj["query"] as? String == "heat")
            #expect(obj["limit"] as? Int == 8)
            return (200, Data("""
            {"data":[{"file_id":"f","file_name":"notes.md","page":2,"chunk":1,"content":"heat exchanger","score":0.5}]}
            """.utf8))
        }
        defer { fixture.close() }
        let text = try await fixture.client.fileText("f")
        #expect(text.pages == ["first", "second"])
        let hits = try await fixture.client.knowledgeSearch("kb", query: "heat")
        #expect(hits.count == 1)
        #expect(hits[0].fileName == "notes.md" && hits[0].page == 2 && hits[0].chunk == 1)
    }

    @Test func fileContentIsBoundedAndSurfacesHTTPErrors() async throws {
        let fixture = HTTPFixture { req in
            #expect(req.url?.path == "/v1/files/f/content")
            return (200, Data(repeating: 0x61, count: 6))
        }
        defer { fixture.close() }
        let data = try await fixture.client.fileContent("f", maxBytes: 6)
        #expect(data.count == 6)
        await #expect(throws: HarnessError.http(413, "The file is larger than 5 bytes.")) {
            _ = try await fixture.client.fileContent("f", maxBytes: 5)
        }

        let missing = HTTPFixture { _ in (404, Data(#"{"error":{"message":"not found"}}"#.utf8)) }
        defer { missing.close() }
        await #expect(throws: HarnessError.http(404, "not found")) {
            _ = try await missing.client.fileContent("f")
        }
    }
}
