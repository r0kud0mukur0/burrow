import SwiftUI
import HarnessKit

struct HarnessMessageText: View {
    let content: String
    @State private var blocks: [MessageMarkdownBlock] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks) { block in
                HStack(alignment: .top, spacing: 8) {
                    if block.quoted { Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3) }
                    if let marker = block.marker { Text(marker).monospacedDigit().accessibilityHidden(true) }
                    blockView(block)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, CGFloat(max(0, block.depth - 1)) * 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: content) {
            let source = content
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            let parsing = Task.detached(priority: .userInitiated) { MessageMarkdownBlock.parse(source) }
            let result = await withTaskCancellationHandler { await parsing.value } onCancel: { parsing.cancel() }
            guard !Task.isCancelled else { return }
            blocks = result
        }
    }

    @ViewBuilder private func blockView(_ block: MessageMarkdownBlock) -> some View {
        switch block.style {
        case .text: Text(block.text)
        case .heading(let level):
            Text(block.text)
                .font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case .divider: Divider()
        case .code(let language):
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(language ?? "Code").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { UIPasteboard.general.string = String(block.text.characters) } label: {
                        Label("Copy code", systemImage: "doc.on.doc").font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: 44)
                }.padding(.horizontal, 12)
                ScrollView(.horizontal) {
                    Text(String(block.text.characters)).font(.system(.callout, design: .monospaced))
                        .fixedSize(horizontal: true, vertical: true)
                        .textSelection(.enabled).padding(12)
                }
            }
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
        case .table:
            ScrollView(.horizontal) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(block.rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(block.rows[row].indices, id: \.self) { column in
                                Text(block.rows[row][column])
                                    .fontWeight(row == 0 ? .semibold : .regular)
                                    .frame(minWidth: 80, maxWidth: 280, alignment: .leading)
                                    .padding(10)
                                    .background(row == 0 ? Color.secondary.opacity(0.12) : Color.clear)
                                    .overlay(alignment: .bottom) { Divider() }
                            }
                        }
                    }
                }
            }
        }
    }
}
