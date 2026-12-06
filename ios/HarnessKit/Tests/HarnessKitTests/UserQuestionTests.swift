import Foundation
import Testing
@testable import HarnessKit

@Suite struct UserQuestionTests {
    private func question() -> Approval {
        Approval(json: ["approval_id":"question", "run_id":"run", "conversation_id":"chat", "tool":"ask_user", "summary":"Which environment?",
                        "arguments":["options":[["label":"Testing", "description":"Try it first"], ["label":"Production"]]]])!
    }

    @Test func optionsDecodeAndRemainSeparateFromApprovalPolicies() {
        let question = question()
        #expect(question.isQuestion)
        #expect(question.questionOptions.map(\.label) == ["Testing", "Production"])
        #expect(question.questionOptions[1].description == "")
        #expect(question.alwaysOptions.isEmpty)
        #expect(!Approval(json: ["approval_id":"approval", "run_id":"run", "tool":"run_shell"])!.isQuestion)
    }

    @Test func answerAndSkipUseTheOriginalRunWithoutApprovingIt() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.url?.path == "/v1/runs/run/approvals/question")
            #expect(request.httpMethod == "POST")
            let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as! [String: Any]
            #expect(body["always"] == nil)
            if body["decision"] as? String == "answer" { #expect(body["answer"] as? String == "Testing\n\nKeep the data.") }
            else { #expect(body["decision"] as? String == "skip"); #expect(body["answer"] == nil) }
            return (204, Data())
        }
        defer { fixture.close() }
        try await fixture.client.answerQuestion(question(), answer: "Testing\n\nKeep the data.")
        try await fixture.client.answerQuestion(question(), answer: nil)
    }
}
