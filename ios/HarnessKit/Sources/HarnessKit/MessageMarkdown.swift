import Foundation

/// Foundation parses Markdown once; the client supplies native block layout.
public struct MessageMarkdownBlock: Identifiable, Sendable {
    public enum Style: Equatable, Sendable {
        case text, heading(Int), code(String?), divider, table
    }
    public let id: Int
    public var text: AttributedString
    public var style: Style = .text
    public var marker: String?
    public var depth = 0
    public var quoted = false
    public var rows: [[AttributedString]] = []

    public static func parse(_ source: String) -> [Self] {
        guard let parsed = try? AttributedString(markdown: CodePresentation.present(source)) else {
            return [Self(id: 0, text: AttributedString(source))]
        }
        var blocks: [Self] = []
        var listedItems: Set<Int> = []
        for (intent, range) in parsed.runs[\.presentationIntent] {
            let components = intent?.components ?? []
            var text = AttributedString(parsed[range])
            text.presentationIntent = nil
            for (link, linkRange) in text.runs[\.link] {
                if let link, !["https", "http", "mailto", "tel"].contains(link.scheme?.lowercased() ?? "") {
                    text[linkRange].link = nil
                }
            }
            var block = Self(id: components.first?.identity ?? blocks.count, text: text)
            var tableID: Int?
            var row = 0
            var column = 0
            var listItem: (Int, Int)?
            var ordered: Bool?
            for component in components {
                switch component.kind {
                case .header(let level): block.style = .heading(level)
                case .codeBlock(let language): block.style = .code(language)
                case .thematicBreak: block.style = .divider
                case .blockQuote: block.quoted = true
                case .listItem(let ordinal):
                    if listItem == nil { listItem = (component.identity, ordinal) }
                case .orderedList:
                    if ordered == nil { ordered = true }; block.depth += 1
                case .unorderedList:
                    if ordered == nil { ordered = false }; block.depth += 1
                case .table: tableID = component.identity
                case .tableRow(let index): row = index
                case .tableCell(let index): column = index
                default: break
                }
            }
            if let (id, ordinal) = listItem, listedItems.insert(id).inserted {
                block.marker = ordered == true ? "\(ordinal)." : "•"
            }
            if let tableID {
                if blocks.last?.id != tableID {
                    blocks.append(Self(id: tableID, text: AttributedString(), style: .table))
                }
                let i = blocks.count - 1
                while blocks[i].rows.count <= row { blocks[i].rows.append([]) }
                while blocks[i].rows[row].count <= column { blocks[i].rows[row].append(AttributedString()) }
                blocks[i].rows[row][column] = text
            } else {
                blocks.append(block)
            }
        }
        return blocks
    }
}
