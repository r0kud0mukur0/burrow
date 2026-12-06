import Foundation
import Testing
@testable import HarnessKit

struct LearningTests {
    @Test func decodesLearnedEvent() throws {
        let data = """
        {"id":"c1","kind":"memory","action":"add","status":"pending","origin":"agent",
         "summary":"About you: dog is Rex","proposal":{"op":"memory_add"},"memory_id":null,"skill_name":null,
         "ledger_id":null,"conversation_id":"conv","run_id":"r","tainted":true,"taint_reasons":["fetch_url"],
         "created_at":"2026-11-27T16:11:01Z","decided_at":null}
        """
        let ev = try StreamEvent(event: "learning.learned", data: data)
        guard case .learned(let card) = ev else { Issue.record("not a learned event"); return }
        #expect(card.isPending)
        #expect(card.taintReasons == ["fetch_url"])
        #expect(card.conversationId == "conv")
        #expect(card.statusLabel == "Needs approval")
    }

    @Test func decodesSkillList() throws {
        let data = Data("""
        {"id":"s","name":"plex-log-rotation","category":"ops","description":"Rotate logs","triggers":["plex"],
         "body":"...","version":2,"state":"active","pinned":false,"locked":false,"origin":"agent","license":null,
         "metadata":{},"tainted":false,"source_conversation_id":null,"use_count":0,"last_used_at":null,
         "created_at":"2026-11-27T16:00:00Z","updated_at":"2026-11-27T16:00:00Z"}
        """.utf8)
        let s = try JSONDecoder().decode(Skill.self, from: data)
        #expect(s.name == "plex-log-rotation" && s.version == 2)
    }
}
