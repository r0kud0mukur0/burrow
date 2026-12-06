import Foundation
import Testing
@testable import HarnessKit

struct WhatsAppTests {
    @Test func decodesLinkedStatus() throws {
        let data = Data("""
        {"available":true,"status":"connected","live":true,"linked_number":"+96550000001",
         "linked_at":"2026-12-04T10:00:00Z","last_connected_at":"2026-12-04T10:00:05Z","last_error":null,
         "pairing":null,
         "owners":[{"id":"o1","number":"+96550000002","verified":true,"verified_at":"2026-12-04T10:01:00Z","code_expires_at":null,"created_at":"2026-12-04T10:00:30Z"},
                   {"id":"o2","number":"+96550000003","verified":false,"verified_at":null,"code_expires_at":"2026-12-04T10:15:00Z","created_at":"2026-12-04T10:00:40Z"}],
         "settings":{"notify":true,"kinds":{"job_result":true,"job_failed":true,"notice":false,"ship_update":true,"import_ready":true,"skill_suggestion":true},"replies":true},
         "current_chat":{"id":"c1","title":"WhatsApp"}}
        """.utf8)
        let s = try JSONDecoder().decode(WhatsAppStatus.self, from: data)
        #expect(s.isLinked)
        #expect(s.hasVerifiedOwner)
        #expect(s.owners.count == 2)
        #expect(s.settings.kinds["notice"] == false)
        #expect(s.currentChat?.title == "WhatsApp")
    }

    @Test func decodesPairingByCode() throws {
        let data = Data("""
        {"available":true,"status":"pairing","live":false,"linked_number":null,"linked_at":null,"last_connected_at":null,"last_error":null,
         "pairing":{"qr":null,"qr_expires_at":null,"code":"ABCD-EFGH","phone":"+96550000001","error":null,"started_at":"2026-12-04T10:00:00Z"},
         "owners":[],"settings":{"notify":true,"kinds":{},"replies":true},"current_chat":null}
        """.utf8)
        let s = try JSONDecoder().decode(WhatsAppStatus.self, from: data)
        #expect(!s.isLinked)
        #expect(s.pairing?.code == "ABCD-EFGH")
        #expect(WhatsAppSettings.kindOrder.count == 6)
    }
}
