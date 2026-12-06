import HarnessKit
import SwiftUI

struct MCPFormView: View {
    let client: HarnessClient
    let id: String
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var activity = MCPActivity()
    @State private var row: MCPElicitation?
    @State private var form: MCPForm?
    @State private var unsupported: String?
    @State private var draft: [String: MCPFieldDraft] = [:]
    @State private var errors: [String: String] = [:]
    @State private var now = Date.now
    private var pending: Bool { row?.isPending(at: now) == true }
    var body: some View {
        Form {
            MCPActivityRow(activity: activity)
            if let row {
                Section {
                    MCPOriginView(origin: row.origin)
                    Text(row.message).textSelection(.enabled)
                    LabeledContent("Status", value: row.status == "pending" && !pending ? "expired" : row.status)
                    Text("Expires \(row.expiresAt)").foregroundStyle(.secondary)
                }
                if row.mode == "form" {
                    if let form {
                        ForEach(form.fields) { field in
                            MCPFormFieldView(field: field, draft: binding(field), error: errors[field.name]).disabled(!pending || activity.busy)
                        }
                    } else if let unsupported { Text(unsupported).foregroundStyle(.secondary) }
                } else if row.mode == "url" {
                    Section {
                        if let url = row.safeURL {
                            Text(url.absoluteString).textSelection(.enabled)
                            Button("Open connector request", systemImage: "arrow.up.right.square") { openURL(url) }.disabled(!pending)
                        } else { Text("This request has an unsupported or unsafe URL.") }
                    } footer: { Text("Open only if you recognize this connector. Opening the page does not accept or complete the request.") }
                } else { Text("Unsupported request mode. You can decline or cancel.") }
                Section {
                    Button(row.mode == "url" ? "Accept request" : "Submit answers") { answer(.accept) }
                        .disabled(!pending || activity.busy || (row.mode == "form" && form == nil) || !["form", "url"].contains(row.mode))
                    Button("Decline", role: .destructive) { answer(.decline) }.disabled(!pending || activity.busy)
                    Button("Cancel request") { answer(.cancel) }.disabled(!pending || activity.busy)
                }
            }
        }.navigationTitle("Input request").navigationBarTitleDisplayMode(.inline)
            .task {
                if row == nil {
                    activity.run({ try await client.mcpElicitation(id) }) { value in
                        row = value
                        if value.mode == "form" {
                            do { let spec = try MCPForm(schema: value.schema ?? .null); form = spec; draft = spec.initialDraft }
                            catch { unsupported = error.localizedDescription }
                        }
                    }
                }
            }
            .task(id: scenePhase) {
                var ticks = 0
                while !Task.isCancelled && scenePhase == .active {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    now = .now; ticks += 1
                    if ticks % 4 == 0 && !activity.busy && row?.status == "pending" {
                        activity.run({ try await client.mcpElicitation(id) }) { row = $0 }
                    }
                }
            }.mcpLifecycle(client, activity)
    }
    private func binding(_ field: MCPFormField) -> Binding<MCPFieldDraft> {
        Binding(get: { draft[field.name] ?? MCPFieldDraft(field: field) }, set: { draft[field.name] = $0 })
    }
    private func answer(_ action: MCPElicitationAction) {
        guard pending, !activity.busy, let row else { return }
        var content: [String: MCPValue]?
        if action == .accept && row.mode == "form" {
            guard let form else { return }
            let checked = form.answer(draft); errors = checked.errors
            guard errors.isEmpty else { return }; content = checked.content
        }
        let submitted = content
        activity.run({
            let current = try await client.mcpElicitation(id)
            guard current.isPending() else { return current }
            try await client.answerMCPElicitation(id, action: action, content: submitted)
            return try await client.mcpElicitation(id)
        }) { row in self.row = row; now = .now }
    }
}

private struct MCPFormFieldView: View {
    let field: MCPFormField
    @Binding var draft: MCPFieldDraft
    let error: String?
    var body: some View {
        Section {
            if !field.required { Toggle("Include an answer", isOn: $draft.included) }
            Group {
                switch field.type {
                case "boolean": Toggle(field.title, isOn: $draft.boolean)
                case "array":
                    ForEach(field.choices) { choice in
                        Toggle(choice.title, isOn: Binding(get: { draft.selected.contains(choice.value) }, set: { selected in if selected { draft.selected.insert(choice.value) } else { draft.selected.remove(choice.value) } }))
                    }
                case "integer", "number":
                    TextField(field.type == "integer" ? "Integer" : "Number", text: $draft.text).keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(field.title)
                    if field.definition["minimum"].number != nil || field.definition["maximum"].number != nil {
                        Text("Range: \(field.definition["minimum"].number.map { String($0) } ?? "no minimum") to \(field.definition["maximum"].number.map { String($0) } ?? "no maximum")").foregroundStyle(.secondary)
                    }
                default:
                    if !field.choices.isEmpty {
                        Picker(field.title, selection: $draft.text) { Text("Choose…").tag(""); ForEach(field.choices) { Text($0.title).tag($0.value) } }
                    } else {
                        TextField(field.title, text: $draft.text, axis: .vertical).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    if let format = field.definition["format"].string { Text("Format: \(format)").foregroundStyle(.secondary) }
                }
            }.disabled(!field.required && !draft.included)
            if let error { Text(error).foregroundStyle(.red).accessibilityLabel("\(field.title): \(error)") }
        } header: { Text("\(field.title) (\(field.required ? "required" : "optional"))") }
        footer: { if !field.description.isEmpty { Text(field.description) } }
    }
}
