import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

struct LifeFormError: LocalizedError { let message: String; var errorDescription: String? { message } }
let memoryForgetScope = "Permanently forget this memory and its learning copies. Original chats, feedback, capture sources, independent skill history and backups remain."

extension View {
    /// A keyboard-adjacent Done control so long forms can be dismissed without scrolling.
    func dismissKeyboardToolbar() -> some View {
        toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Hide keyboard") {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }.frame(minHeight: 44)
            }
        }
    }
}

struct LifeEditor<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let dirty: Bool
    let save: () async throws -> Void
    @ViewBuilder let content: () -> Content
    @State private var busy = false
    @State private var error: String?
    @State private var discard = false
    var body: some View {
        Form {
            content()
            if let error { Section { Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) } }
            if busy { ProgressView("Saving…") }
        }
        .disabled(busy)
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(dirty || busy)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task {
                    busy = true; error = nil
                    do { try await save(); dismiss() } catch { self.error = error.localizedDescription }
                    busy = false
                } }.disabled(busy)
            }
        }
        .confirmationDialog("Discard unsaved changes?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .dismissKeyboardToolbar()
    }
}

struct OptionalInstantField: View {
    let title: String
    @Binding var value: Date?
    var body: some View {
        Toggle(title, isOn: Binding(get: { value != nil }, set: { value = $0 ? Date() : nil }))
        if value != nil {
            DatePicker(title, selection: Binding(get: { value ?? Date() }, set: { value = $0 }))
        }
    }
}

struct LifeJSONFile: FileDocument {
    static let readableContentTypes = [UTType.json]
    var data: Data
    init<T: Encodable>(_ value: T) throws { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; data = try e.encode(value) }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, data.count <= 2 * 1024 * 1024 else { throw LifeFormError(message: "JSON files are limited to 2 MiB.") }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

func lifeTime(_ value: String?) -> String { LifeDates.parse(value).map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Unbounded" }
/// "From …", "Until …" or "… – …"; nil when the memory has no time limits, so nothing is shown.
func lifeValidity(_ from: String?, _ until: String?) -> String? {
    let start = LifeDates.parse(from).map { $0.formatted(date: .abbreviated, time: .shortened) }
    let end = LifeDates.parse(until).map { $0.formatted(date: .abbreviated, time: .shortened) }
    switch (start, end) {
    case let (s?, e?): return "\(s) – \(e)"
    case let (s?, nil): return "From \(s)"
    case let (nil, e?): return "Until \(e)"
    default: return nil
    }
}
func lifeLabel(_ value: String) -> String {
    let labels = ["user_attested": "Your confirmation", "pass": "Passed", "fail": "Failed", "pending": "Pending review",
                  "in_progress": "In progress", "work_item": "Work item", "message": "Message evidence", "run": "Run evidence",
                  "tool": "Successful tool result", "test": "Successful shell test", "none": "No evidence", "": "No evidence",
                  "user": "You", "agent": "Assistant", "review": "Background review", "import": "Imported"]
    return labels[value] ?? value.replacingOccurrences(of: "_", with: " ").capitalized
}
func lifeStore(_ value: String) -> String { value == "user" ? "About me" : "Note" }
func lifeSource(_ value: String) -> String { value == "paste" ? "Pasted text" : value }
func lifeNumber(_ value: Double?, unit: String = "") -> String { value.map { "\($0.formatted())\(unit.isEmpty ? "" : " " + unit)" } ?? "Unknown" }
func lifeNumberInput(_ value: String) throws -> Double? {
    if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
    guard let n = Double(value), n.isFinite else { throw LifeFormError(message: "Measurements must be finite numbers, or empty for Unknown.") }
    return n
}
@MainActor func lifeClient(_ app: AppModel) throws -> HarnessClient { guard let c = app.client else { throw HarnessError.signedOut }; return c }

struct ProposalReviewView: View {
    @Environment(AppModel.self) private var app
    @State var card: LearnedCard
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                LearnedCardView(card: card) { decision in Task {
                    busy = true
                    do { card = try await lifeClient(app).decide(card: card.id, decision) } catch { self.error = error.localizedDescription }
                    busy = false
                } }
                if let error { Text(error).foregroundStyle(.red) }
            }.padding().frame(maxWidth: 760)
        }.disabled(busy).navigationTitle("Review proposal")
    }
}
