import HarnessKit
import SwiftUI

/// The name to show for a role model entry: "Local model (default)" for `local`,
/// the account name for bare `claude`/`codex`, else the model list's name.
@MainActor func roleModelName(_ id: String, _ app: AppModel) -> String {
    if id == "current" { return "Current chat model" }
    if id == AssistantRole.localModel { return "Local model (default)" }
    if let info = app.modelInfo(for: id) { return info.choiceName }
    return advisorName(id, app)
}

/// Settings › Roles: named helpers the assistant can ask, e.g. `@advisor`.
struct RolesView: View {
    @Environment(AppModel.self) private var app
    @State private var roles: [AssistantRole]?
    @State private var warnings: [String] = []
    @State private var error: String?
    @State private var adding = false
    @State private var pendingDelete: AssistantRole?

    var body: some View {
        List {
            if !warnings.isEmpty { WarningsSection(warnings: warnings) { warnings = [] } }
            if let roles {
                Section {
                    if roles.isEmpty { Text("No roles yet.").foregroundStyle(.secondary) }
                    ForEach(roles) { role in
                        NavigationLink {
                            RoleEditor(role: role) { saved, w in
                                replace(saved)
                                warnings = w
                            }
                        } label: {
                            RoleRow(role: role)
                        }
                        .swipeActions {
                            Button("Delete", role: .destructive) { pendingDelete = role }
                        }
                    }
                    Button { adding = true } label: { Label("Add Role", systemImage: "plus") }
                        .frame(minHeight: 44)
                } header: {
                    Text("Your roles")
                } footer: {
                    Text("Use a role by name. In your custom instructions: “Before any money advice, ask the advisor role and include its view.” Or in a message: “@advisor what do you think of this plan?” The answer says which model replied. The advisor role is also the Review button's list.")
                }
            } else if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }.frame(minHeight: 44)
                }
            } else {
                HarnessProgressView(title: "Loading roles…")
            }
            if roles != nil, let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Roles")
        .sheet(isPresented: $adding) {
            NavigationStack {
                RoleEditor(role: nil) { saved, w in
                    roles = (roles ?? []) + [saved]
                    warnings = w
                }
            }
        }
        .confirmationDialog("Delete @\(pendingDelete?.name ?? "")?", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
        ), titleVisibility: .visible, presenting: pendingDelete) { role in
            Button("Delete Role", role: .destructive) { Task { await delete(role) } }
        } message: { _ in
            Text("The assistant can no longer ask this role. Instructions that mention it will need updating.")
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            let list = try await client.roles()
            roles = list.roles.sorted { $0.position < $1.position }
            warnings = list.warnings
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func replace(_ role: AssistantRole) {
        guard let i = roles?.firstIndex(where: { $0.id == role.id }) else { return }
        roles?[i] = role
    }

    private func delete(_ role: AssistantRole) async {
        guard let client = app.client else { return }
        do {
            let result = try await client.deleteRole(id: role.id)
            roles?.removeAll { $0.id == role.id }
            warnings = result.warnings
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct RoleRow: View {
    @Environment(AppModel.self) private var app
    let role: AssistantRole

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("@\(role.name)").font(.body.weight(.semibold))
                if role.mode == AssistantRole.work {
                    Text("Works on project")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }
            if !role.description.isEmpty {
                Text(role.description).font(.subheadline).foregroundStyle(.secondary)
            }
            if !role.models.isEmpty {
                Text(role.models.map { roleModelName($0, app) }.joined(separator: " → "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Editor

/// Add (role == nil) or edit a role. Calls `onSaved` with the saved role and any warnings.
struct RoleEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let role: AssistantRole?
    let onSaved: (AssistantRole, [String]) -> Void
    @State private var name: String
    @State private var description: String
    @State private var instructions: String
    @State private var models: [String]
    @State private var mode: String
    @State private var picking = false
    @State private var saving = false
    @State private var error: String?
    @State private var editMode: EditMode = .inactive

    init(role: AssistantRole?, onSaved: @escaping (AssistantRole, [String]) -> Void) {
        self.role = role
        self.onSaved = onSaved
        _name = State(initialValue: role?.name ?? "")
        _description = State(initialValue: role?.description ?? "")
        _instructions = State(initialValue: role?.instructions ?? "")
        _models = State(initialValue: role?.models ?? [])
        _mode = State(initialValue: role?.mode ?? AssistantRole.consult)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var nameValid: Bool { AssistantRole.isValidName(trimmedName) }
    private var ready: Bool {
        nameValid && !models.isEmpty && models.count <= AssistantRole.maxModels
            && description.count <= AssistantRole.maxDescription && instructions.count <= AssistantRole.maxInstructions
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 2) {
                    Text("@").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("Name")
                }
            } header: {
                Text("Name")
            } footer: {
                if !trimmedName.isEmpty && !nameValid {
                    Text("Use lowercase letters, numbers, - or _, starting with a letter (up to 32).").foregroundStyle(.red)
                } else {
                    Text("Ask it by writing @\(trimmedName.isEmpty ? "name" : trimmedName) in a message.")
                }
            }
            Section {
                TextField("For example: Second opinion on plans", text: $description, axis: .vertical)
                    .lineLimit(1...3)
            } header: {
                Text("What it's for")
            } footer: {
                Text("\(description.count) of \(AssistantRole.maxDescription) characters")
                    .foregroundStyle(description.count > AssistantRole.maxDescription ? Color.red : Color.secondary)
            }
            Section {
                TextEditor(text: $instructions)
                    .frame(minHeight: 120)
                    .accessibilityLabel("Instructions")
            } header: {
                Text("Instructions")
            } footer: {
                Text("Optional. How this role should think and answer. \(instructions.count) of \(AssistantRole.maxInstructions) characters.")
                    .foregroundStyle(instructions.count > AssistantRole.maxInstructions ? Color.red : Color.secondary)
            }
            Section {
                ForEach(Array(models.enumerated()), id: \.element) { i, m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(roleModelName(m, app))
                        Text(i == 0 ? "Answers first" : "Backup \(i)").font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .onMove { models.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { models.remove(atOffsets: $0) }
                if models.count < AssistantRole.maxModels {
                    Button { picking = true } label: { Label("Add Model", systemImage: "plus") }
                        .frame(minHeight: 44)
                }
            } header: {
                HStack {
                    Text("Models")
                    Spacer()
                    if models.count > 1 {
                        Button(editMode.isEditing ? "Done" : "Reorder") {
                            withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        }
                        .font(.subheadline)
                        .textCase(nil)
                    }
                }
            } footer: {
                Text("The first model answers. If it fails, the next one is tried. Choose 1 to 4. Swipe to remove one.")
            }
            Section {
                Picker("Mode", selection: $mode) {
                    Text("Give advice").tag(AssistantRole.consult)
                    Text("Work on the project").tag(AssistantRole.work)
                }
            } footer: {
                Text(mode == AssistantRole.work
                     ? "The role can change files in the current project. Uses the selected model and its backups, including cloud API models."
                     : "The role reads and answers; it never changes anything.")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .environment(\.editMode, $editMode)
        .navigationTitle(role == nil ? "New Role" : "@\(role?.name ?? "")")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if role == nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else { Button("Save") { Task { await save() } }.disabled(!ready) }
            }
        }
        .sheet(isPresented: $picking) {
            NavigationStack {
                RoleModelPicker(exclude: Set(models)) { models.append($0) }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func save() async {
        guard let client = app.client else { return }
        saving = true
        defer { saving = false }
        let desc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        let instr = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let result: AssistantRoleResult
            if let role {
                result = try await client.updateRole(id: role.id, AssistantRolePatch(
                    name: trimmedName, description: desc, instructions: instr, models: models, mode: mode))
            } else {
                result = try await client.createRole(name: trimmedName, description: desc, instructions: instr,
                                                     models: models, mode: mode)
            }
            error = nil
            onSaved(result.role, result.warnings)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// "Local model (default)" plus every model in the app's list, every effort variant
/// as its own row, grouped like the chat picker.
private struct RoleModelPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let exclude: Set<String>
    let onPick: (String) -> Void
    @State private var query = ""

    private struct ModelSection: Identifiable {
        let name: String
        let models: [ModelInfo]
        var id: String { name }
    }

    private var terms: [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }

    private func matches(_ text: String) -> Bool {
        let l = text.lowercased()
        return terms.allSatisfy { l.contains($0) }
    }

    private var groups: [ModelSection] {
        var order: [String] = []
        var byGroup: [String: [ModelInfo]] = [:]
        var seen = Set<String>()
        for m in app.models where !m.id.isEmpty && !exclude.contains(m.id) && seen.insert(m.id).inserted {
            let g = m.group.flatMap { $0.isEmpty ? nil : $0 } ?? ModelCatalog.otherGroup
            guard terms.isEmpty || matches([m.choiceName, m.id, g].joined(separator: " ")) else { continue }
            if byGroup[g] == nil { order.append(g) }
            byGroup[g, default: []].append(m)
        }
        return order.map { ModelSection(name: $0, models: byGroup[$0] ?? []) }
    }

    private var showCurrent: Bool {
        !exclude.contains("current") && (terms.isEmpty || matches("current chat model"))
    }

    private var showLocal: Bool {
        !exclude.contains(AssistantRole.localModel) && (terms.isEmpty || matches("local model default"))
    }

    var body: some View {
        List {
            if showCurrent {
                Section {
                    pickRow(id: "current", name: "Current chat model", detail: "Uses the model selected in the chat that calls this role")
                }
            }
            if showLocal {
                Section {
                    pickRow(id: AssistantRole.localModel, name: "Local model (default)", detail: "Whatever model this server's engine uses by default")
                }
            }
            ForEach(groups) { group in
                Section(group.name) {
                    ForEach(group.models) { m in
                        pickRow(id: m.id, name: m.choiceName, detail: m.choiceName == m.id ? "" : m.id)
                    }
                }
            }
        }
        .overlay {
            if !showCurrent && !showLocal && groups.isEmpty {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("No More Models", systemImage: "cpu", description: Text("Every available model is already chosen."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Add Model")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .task { if app.models.isEmpty { await app.refreshModels() } }
    }

    private func pickRow(id: String, name: String, detail: String) -> some View {
        Button {
            onPick(id)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
    }
}
