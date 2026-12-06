import XCTest
@testable import HarnessKit

final class AIConsentTests: XCTestCase {
    func testConsentDoesNotCrossAccountsServersOrServices() {
        let baseline = AIConsent.scope(server: "https://one.example", user: "a", services: ["OpenAI", "Local"])
        XCTAssertEqual(baseline, AIConsent.scope(server: "https://one.example", user: "a", services: ["Local", "OpenAI", "Local"]))
        XCTAssertNotEqual(baseline, AIConsent.scope(server: "https://two.example", user: "a", services: ["OpenAI", "Local"]))
        XCTAssertNotEqual(baseline, AIConsent.scope(server: "https://one.example", user: "b", services: ["OpenAI", "Local"]))
        XCTAssertNotEqual(baseline, AIConsent.scope(server: "https://one.example", user: "a", services: ["OpenAI", "Local", "Anthropic"]))
    }
}
