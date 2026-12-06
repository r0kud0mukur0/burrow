import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

/// Each presentation owns its initial value, including nil for a new item.
/// This prevents a Boolean sheet from initializing form state with an old selection.
struct ArtifactPresentation<Value>: Identifiable {
    let id = UUID()
    let value: Value
}

struct ArtifactField<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            content()
        }
    }
}

func artifactKindName(_ kind: ArtifactKind) -> String {
    switch kind { case .whiteboard: "Whiteboard"; case .sheet: "Sheet"; case .dashboard: "Dashboard" }
}
func artifactValue(_ value: ArtifactJSON) -> String {
    switch value {
    case .null: ""
    case .string(let text): text
    case .number(let number): number.formatted(.number.precision(.fractionLength(0...12)))
    case .bool(let flag): flag ? "True" : "False"
    default: "Unsupported value"
    }
}
func artifactDate(_ text: String) -> String {
    let parser = ISO8601DateFormatter(); parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let fractional = parser.date(from: text); parser.formatOptions = [.withInternetDateTime]
    return (fractional ?? parser.date(from: text))?.formatted(date: .abbreviated, time: .shortened) ?? text
}
func artifactHex(_ text: String) -> Color {
    guard text.count == 7, text.first == "#", let value = UInt32(text.dropFirst(), radix: 16) else { return .accentColor }
    return Color(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255, blue: Double(value & 255) / 255)
}
func artifactInk(_ text: String) -> Color {
    guard let value = UInt32(text.dropFirst(), radix: 16) else { return .primary }
    let channels = [Double(value >> 16 & 255), Double(value >> 8 & 255), Double(value & 255)].map { v in
        let s = v / 255; return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
    }
    return channels[0] * 0.2126 + channels[1] * 0.7152 + channels[2] * 0.0722 > 0.179 ? .black : .white
}
func artifactValidColor(_ text: String) -> Bool {
    text.count == 7 && text.first == "#" && text.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit }
}

struct ArtifactFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .commaSeparatedText, .svg] }
    var data: Data
    init(_ data: Data) { self.data = data }
    init(json: ArtifactJSON) throws { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; data = try encoder.encode(json) }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents, bytes.count <= 512 * 1024 else { throw ArtifactEditorError("Files are limited to 512 KiB.") }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
    static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 512 * 1024 else { throw ArtifactEditorError("Files are limited to 512 KiB.") }
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        let bytes = try handle.read(upToCount: 512 * 1024 + 1) ?? Data()
        guard bytes.count <= 512 * 1024 else { throw ArtifactEditorError("Files are limited to 512 KiB.") }; return bytes
    }
}

struct ArtifactForm<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let dirty: Bool
    var canSave = true
    let save: () async throws -> Void
    @ViewBuilder let content: () -> Content
    @State private var busy = false
    @State private var discard = false
    @State private var error: String?
    var body: some View {
        Form { content(); if let error { Text(error).foregroundStyle(.red) }; if busy { ProgressView("Saving…") } }
            .disabled(busy).navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(dirty || busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { busy = true; defer { busy = false }; do { try await save(); dismiss() } catch { self.error = error.localizedDescription } } }.disabled(busy || !canSave) }
            }
            .confirmationDialog("Discard unsaved changes?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
    }
}

/// Export is self-contained SVG; document text never becomes markup or an external URL.
func artifactSVG(_ board: WhiteboardDocument) -> String {
    func escape(_ text: String) -> String { text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;") }
    let minX = (board.elements.map(\.x).min() ?? 0) - 40, minY = (board.elements.map(\.y).min() ?? 0) - 40
    let width = max(100, (board.elements.map { $0.x + $0.width }.max() ?? 100) - minX + 40)
    let height = max(100, (board.elements.map { $0.y + $0.height }.max() ?? 100) - minY + 40)
    var parts = ["<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"\(minX) \(minY) \(width) \(height)\">"]
    for c in board.connectors {
        guard let a = board.elements.first(where: { $0.id == c.from }), let b = board.elements.first(where: { $0.id == c.to }) else { continue }
        let x1 = a.x + a.width / 2, y1 = a.y + a.height / 2, x2 = b.x + b.width / 2, y2 = b.y + b.height / 2
        parts.append("<line x1=\"\(x1)\" y1=\"\(y1)\" x2=\"\(x2)\" y2=\"\(y2)\" stroke=\"\(escape(c.color))\" stroke-width=\"2\"/>")
        parts.append("<text x=\"\((x1+x2)/2)\" y=\"\((y1+y2)/2)\" font-size=\"16\">\(escape(c.label))</text>")
    }
    for e in board.elements {
        if e.type == .ellipse { parts.append("<ellipse cx=\"\(e.x+e.width/2)\" cy=\"\(e.y+e.height/2)\" rx=\"\(e.width/2)\" ry=\"\(e.height/2)\" fill=\"\(escape(e.color))\"/>") }
        else { parts.append("<rect x=\"\(e.x)\" y=\"\(e.y)\" width=\"\(e.width)\" height=\"\(e.height)\" fill=\"\(escape(e.color))\"/>") }
        parts.append("<text x=\"\(e.x+12)\" y=\"\(e.y+24)\" font-size=\"16\">\(escape(e.text))</text>")
    }
    return (parts + ["</svg>"]).joined(separator: "\n")
}
