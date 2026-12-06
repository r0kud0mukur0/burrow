import Foundation
import Testing
@testable import HarnessKit

struct ImportsTests {
    static let job = """
    {"id":"imp1","url":"https://github.com/acme/skills","status":"ready","stage_note":"Done","needs":null,"error":null,
     "decoded":{"title":"acme/skills","via":["api.github.com"],"notes":[]},
     "candidates":[
      {"id":"c1","kind":"skill","name":"pdf-tools","evidence":"github.com/acme/skills","state":"found","card_id":null,
       "source":{"repo":"acme/skills","sha":"abc"},"scan":{"verdict":"clean","flags":[],"notes":[],"files":["SKILL.md"],"files_scanned":1},
       "recommendation":{"target":"project","project_id":"p1","project_name":"Taxes","reason":"Both are about pdf.","score":0.4,"alternatives":[]}},
      {"id":"c2","kind":"mcp","name":"weather","evidence":"npx weather-mcp","state":"found",
       "source":{"url":"javascript:alert(1)"},"scan":{"verdict":"warn","flags":["runs a script on install"]},
       "recommendation":{"target":"mcp","reason":"Adds an MCP server."}},
      {"id":"c3","kind":"skill","name":"evil","state":"found","scan":{"verdict":"block","flags":["prompt_injection"]},"recommendation":{"target":"library"}},
      {"id":"c4","kind":"repo","name":"gone","state":"dismissed","scan":{}}
     ]}
    """

    @Test func decodesJobAndDecidesOneTap() throws {
        let job = try JSONDecoder().decode(ImportJob.self, from: Data(Self.job.utf8))
        #expect(job.isFinal && job.title == "acme/skills")
        #expect(job.visibleCandidates.map(\.id) == ["c1", "c2", "c3"])
        let (clean, warn, block) = (job.candidates[0], job.candidates[1], job.candidates[2])
        #expect(clean.canOneTap && clean.recommendation?.targetLabel == "project Taxes")
        #expect(clean.sourceURL?.absoluteString == "https://github.com/acme/skills")
        #expect(!warn.canOneTap && warn.canStage && warn.sourceURL == nil)
        #expect(!block.canOneTap && !block.canStage)
        #expect(ImportTarget(clean.recommendation) == ImportTarget(target: "project", projectId: "p1"))
        #expect(ImportTarget(ImportRecommendation(target: "none")) == nil)
    }

    @Test func writtenSkillShowsItsTextAndAllProjects() throws {
        let raw = """
        {"id":"c9","kind":"skill","name":"colour-60-30-10","evidence":"60% main colour","state":"found",
         "source":{"registry":"generated","generated":true,"preview":"---\\nname: colour-60-30-10\\n---\\n1. 60% main"},
         "scan":{"verdict":"clean"},"recommendation":{"target":"library","reason":"Useful everywhere."}}
        """
        let c = try JSONDecoder().decode(ImportCandidate.self, from: Data(raw.utf8))
        #expect(c.isGenerated && c.preview?.contains("60% main") == true)
        #expect(c.recommendation?.targetLabel == "all projects" && c.canOneTap)
        #expect(c.sourceURL == nil)
    }

    @Test func mediaTypesAndLimits() {
        #expect(ImportMedia.mimeType(forExtension: "JPG") == "image/jpeg")
        #expect(ImportMedia.mimeType(forExtension: "mov") == "video/quicktime")
        #expect(ImportMedia.mimeType(forExtension: "exe") == nil)
        #expect(!ImportMedia.fits(bytes: 16 * 1024 * 1024, mimeType: "image/png"))
        #expect(ImportMedia.fits(bytes: 16 * 1024 * 1024, mimeType: "video/mp4"))
    }

    @Test func startUploadAndAcceptHitTheRightRoutes() async throws {
        let fixture = HTTPFixture { req in
            switch (req.httpMethod ?? "", req.url?.path ?? "") {
            case ("POST", "/v1/imports/media"):
                #expect(req.value(forHTTPHeaderField: "Content-Type") == "image/png")
                #expect(req.httpBody == Data([1, 2, 3]))
                return (201, Data(#"{"media_id":"m1"}"#.utf8))
            case ("POST", "/v1/imports"):
                let body = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]
                #expect(body?["url"] as? String == "https://github.com/acme/skills")
                #expect(body?["text"] == nil || body?["text"] is NSNull)
                #expect(body?["media_ids"] as? [String] == ["m1"])
                return (202, Data(Self.job.utf8))
            case ("POST", "/v1/imports/imp1/candidates/c1/accept"):
                let body = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any]
                #expect(body?["target"] as? String == "project" && body?["project_id"] as? String == "p1")
                return (200, Data(#"{"candidate":{"id":"c1","kind":"skill","name":"pdf-tools","state":"approved","scan":{"verdict":"clean"}},"card":null}"#.utf8))
            default:
                Issue.record("unexpected \(req.httpMethod ?? "") \(req.url?.path ?? "")")
                return (404, Data())
            }
        }
        defer { fixture.close() }
        let media = try await fixture.client.uploadImportMedia(Data([1, 2, 3]), mimeType: "image/png")
        let job = try await fixture.client.startImport(url: "https://github.com/acme/skills", text: "  ", mediaIds: [media])
        let target = try #require(ImportTarget(job.candidates[0].recommendation))
        let r = try await fixture.client.acceptImportCandidate(job.id, "c1", to: target)
        #expect(r.candidate.state == "approved")
    }
}

struct ShareLinkTests {
    @Test func deepLinksAcceptOnlyImportUUIDs() {
        let id = "0190AAAA-BBBB-7CCC-8DDD-EEEEFFFF0000"
        #expect(ImportDeepLink.importId(from: URL(string: "burrow://import/\(id)")!) == id.lowercased())
        #expect(ImportDeepLink.importId(from: URL(string: "burrow://import/../etc")!) == nil)
        #expect(ImportDeepLink.importId(from: URL(string: "burrow://chat/\(id)")!) == nil)
        #expect(ImportDeepLink.importId(from: URL(string: "https://import/\(id)")!) == nil)
    }

    @Test func sharedCredentialsRoundTripAndRefuseHTTP() throws {
        let c = HarnessCredentials(baseURL: URL(string: "https://burrow.example")!, sessionToken: "hs_x", serviceTokenId: "id", serviceTokenSecret: "s")
        let data = try #require(ShareCredentials.encode(c))
        #expect(ShareCredentials.decode(data) == c)
        #expect(ShareCredentials.encode(HarnessCredentials(baseURL: URL(string: "https://b.example")!)) == nil)
        let http = HarnessCredentials(baseURL: URL(string: "http://b.example")!, sessionToken: "hs_x")
        #expect(ShareCredentials.decode(try #require(ShareCredentials.encode(http))) == nil)
    }
}
