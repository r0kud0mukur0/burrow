import Foundation
import Testing
@testable import HarnessKit

@Suite struct MessageMarkdownTests {
    @Test func recordedRequestsAndJSONUseCodeBlocks() throws {
        let calls = #"[{"function":{"name":"run_shell","arguments":"{\"command\":\"echo hello\\necho done\"}"},"type":"function"}]"#
        let blocks = MessageMarkdownBlock.parse("Checking.\n[Previously requested tools: \(calls)]\nFinished.")
        let code = try #require(blocks.first { $0.style == .code("json") })
        let value = try JSONSerialization.jsonObject(with: Data(String(code.text.characters).utf8)) as? NSArray
        let original = try JSONSerialization.jsonObject(with: Data(calls.utf8)) as? NSArray
        #expect(value == original)
        #expect(blocks.contains { String($0.text.characters).contains("display only") })
        #expect(blocks.contains { String($0.text.characters) == "Finished." })
        #expect(MessageMarkdownBlock.parse("{\"value\":1}").first?.style == .code("json"))
    }

    @Test func incompleteRecordsCannotEscapeCodeAndExistingMarkdownIsUnchanged() {
        let source = "[Previously requested tools: {\"command\":\"```"
        #expect(CodePresentation.present(source).contains("````text\n"))
        for text in ["Use {key: value} in the file.", "[docs](https://example.com)", "```text\n[Previously requested tools: []]\n```", "~~~json\n{\"value\":1}\n~~~"] {
            #expect(CodePresentation.present(text) == text)
        }
    }

    @Test func headingsListsQuotesAndTablesHaveNativeBlocks() {
        let blocks = MessageMarkdownBlock.parse("## Heading\n\nText **bold**\n\n1. one\n   - nested\n\n> Quote\n\n| A | B |\n|---|---|\n| x | y |\n\n---\n")
        #expect(blocks[0].style == .heading(2))
        #expect(String(blocks[0].text.characters) == "Heading")
        #expect(blocks[1].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(blocks[2].marker == "1.")
        #expect(blocks[3].marker == "•" && blocks[3].depth == 2)
        #expect(blocks[4].quoted)
        #expect(blocks[5].style == .table)
        #expect(blocks[5].rows.map { $0.map { String($0.characters) } } == [["A", "B"], ["x", "y"]])
        #expect(blocks[6].style == .divider)
    }

    @Test func codeIsLiteralAndUnfinishedStreamingFenceStillRenders() {
        for suffix in ["", "\n```"] {
            let blocks = MessageMarkdownBlock.parse("```swift\n  let x = \"**literal**\"\n    call()" + suffix)
            #expect(blocks.count == 1)
            #expect(blocks[0].style == .code("swift"))
            #expect(String(blocks[0].text.characters).hasPrefix("  let x = \"**literal**\"\n    call()"))
        }
    }

    @Test func unsafeLinksAreNotInteractiveAndInlineCodeSurvives() {
        let block = MessageMarkdownBlock.parse("[safe](https://example.com) [unsafe](javascript:alert) and `a_b()`")[0]
        let links = block.text.runs.compactMap(\.link)
        #expect(links.allSatisfy { $0.scheme == "https" })
        #expect(block.text.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }
}
