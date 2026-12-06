import HarnessKit
import SwiftUI

/// Settings › Cloud APIs: the user's own keys for OpenRouter, OpenAI and other
/// services. Models they keep show up in the model list under the connection's name.
struct CloudAPIsView: View {
    @Environment(AppModel.self) private var app
    @State private var list: CloudAPIConnectionList?
    @State private var error: String?
    @State private var warnings: [String] = []
    @State private var adding = false

    private var canAdd: Bool { list.map { $0.enabled && $0.keysSupported } ?? false }

    var body: some View {
        Form {
            if !warnings.isEmpty { WarningsSection(warnings: warnings) { warnings = [] } }
            if let list {
                if !list.enabled {
                    Section {
                        Label("An administrator turned cloud APIs off on this server. Saved connections stay, but their models can't be used.", systemImage: "cloud.slash")
                            .foregroundStyle(.secondary)
                    }
                } else if !list.keysSupported {
                    Section {
                        Label("This server can't store API keys yet because it has no secrets key set. Ask your administrator.", systemImage: "key.slash")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    if list.connections.isEmpty {
                        Text("No cloud APIs yet.").foregroundStyle(.secondary)
                    }
                    ForEach(list.connections) { c in
                        NavigationLink {
                            CloudAPIConnectionView(connection: c, presets: list.presets, enabled: list.enabled,
                                                   onChange: { replace($0) }, onDelete: { removed(c.id, $0) })
                        } label: {
                            CloudAPIConnectionRow(connection: c, serviceName: cloudServiceName(c.preset, list.presets))
                        }
                    }
                    if canAdd {
                        Button { adding = true } label: { Label("Add Cloud API", systemImage: "plus") }
                            .frame(minHeight: 44)
                    }
                } header: {
                    Text("Connections")
                } footer: {
                    Text("Use your own key for a service like OpenRouter or OpenAI. Models you keep appear in the model list under the connection's name, with a choice of effort. Your key is stored encrypted on your server and never shown again.")
                }
            } else if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }.frame(minHeight: 44)
                }
            } else {
                HarnessProgressView(title: "Loading cloud APIs…")
            }
            if list != nil, let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Cloud APIs")
        .sheet(isPresented: $adding, onDismiss: { Task { await load(); await app.refreshModels() } }) {
            AddCloudAPISheet(presets: list?.presets ?? [])
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            list = try await client.cloudAPIConnections()
            error = nil
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func replace(_ c: CloudAPIConnection) {
        guard let i = list?.connections.firstIndex(where: { $0.id == c.id }) else { return }
        list?.connections[i] = c
    }

    private func removed(_ id: String, _ deletion: CloudAPIDeletion) {
        list?.connections.removeAll { $0.id == id }
        warnings = deletion.warnings
    }
}

func cloudServiceName(_ preset: String, _ presets: [CloudAPIPreset]) -> String {
    presets.first { $0.id == preset }?.name ?? (preset == "custom" ? "Other" : preset)
}

private struct CloudAPIConnectionRow: View {
    let connection: CloudAPIConnection
    let serviceName: String

    private var summary: String {
        let n = connection.models.count
        let models = n == 0 ? "No models chosen" : n == 1 ? "1 model" : "\(n) models"
        return "\(serviceName) · \(models)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(connection.name)
            Text(summary).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Warnings the server sent back after a change, shown until dismissed.
struct WarningsSection: View {
    let warnings: [String]
    let onDismiss: () -> Void

    var body: some View {
        Section {
            ForEach(warnings, id: \.self) { w in
                Label { Text(w) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            }
            Button("Dismiss", action: onDismiss).frame(minHeight: 44)
        } header: {
            Text("Needs your attention")
        }
    }
}

// MARK: - Add

private struct AddCloudAPISheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let presets: [CloudAPIPreset]
    @State private var preset = ""
    @State private var name = ""
    @State private var address = ""
    @State private var key = ""
    @State private var saving = false
    @State private var error: String?
    @State private var created: CloudAPIConnection?

    private var chosen: CloudAPIPreset? { presets.first { $0.id == preset } }
    private var ready: Bool {
        guard chosen != nil, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !(chosen?.needsAddress ?? false) || !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Service", selection: $preset) {
                        ForEach(presets) { Text($0.name).tag($0.id) }
                    }
                    TextField("Name", text: $name, prompt: Text(chosen?.name ?? "Name"))
                        .autocorrectionDisabled()
                    if chosen?.needsAddress == true {
                        TextField("Address", text: $address, prompt: Text("https://example.com/v1"))
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    if chosen?.needsAddress == true {
                        Text("The service's OpenAI-compatible address, ending before /chat/completions.")
                    }
                }
                Section {
                    SecureField("API key", text: $key)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Stored encrypted on your server. Only its last four characters are shown afterwards.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add Cloud API")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Next") { Task { await save() } }.disabled(!ready) }
                }
            }
            .navigationDestination(item: $created) { c in
                CloudAPIModelChooser(connection: c) { _ in dismiss() }
                    .navigationBarBackButtonHidden()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Later") { dismiss() } }
                    }
            }
            .interactiveDismissDisabled(saving)
            .onAppear { if preset.isEmpty { preset = presets.first?.id ?? "" } }
        }
    }

    private func save() async {
        guard let client = app.client, let chosen else { return }
        saving = true
        defer { saving = false }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            created = try await client.createCloudAPIConnection(
                preset: chosen.id,
                name: trimmedName.isEmpty ? nil : trimmedName,
                baseURL: chosen.needsAddress ? trimmedAddress : nil,
                apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
            key = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Detail

private struct CloudAPIConnectionView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let presets: [CloudAPIPreset]
    let enabled: Bool
    let onChange: (CloudAPIConnection) -> Void
    let onDelete: (CloudAPIDeletion) -> Void
    @State private var connection: CloudAPIConnection
    @State private var name: String
    @State private var replacingKey = false
    @State private var confirmDelete = false
    @State private var busy = false
    @State private var error: String?

    init(connection: CloudAPIConnection, presets: [CloudAPIPreset], enabled: Bool,
         onChange: @escaping (CloudAPIConnection) -> Void, onDelete: @escaping (CloudAPIDeletion) -> Void) {
        self.presets = presets
        self.enabled = enabled
        self.onChange = onChange
        self.onDelete = onDelete
        _connection = State(initialValue: connection)
        _name = State(initialValue: connection.name)
    }

    private var renamed: Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !n.isEmpty && n != connection.name
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $name)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit { if renamed { Task { await patch(name: name.trimmingCharacters(in: .whitespacesAndNewlines)) } } }
                if renamed {
                    Button("Save Name") { Task { await patch(name: name.trimmingCharacters(in: .whitespacesAndNewlines)) } }
                        .disabled(busy)
                        .frame(minHeight: 44)
                }
                LabeledContent("Service", value: cloudServiceName(connection.preset, presets))
                if !connection.baseURL.isEmpty {
                    LabeledContent("Address") {
                        Text(connection.baseURL).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    }
                }
                LabeledContent("Key", value: connection.keyHint.isEmpty ? "Saved" : connection.keyHint)
                Button("Replace Key…") { replacingKey = true }.frame(minHeight: 44)
            } footer: {
                Text("Model ids start with api:\(connection.slug)/.")
            }
            Section {
                if connection.models.isEmpty {
                    Text("No models chosen yet.").foregroundStyle(.secondary)
                }
                ForEach(connection.models, id: \.self) { m in
                    Text(m).lineLimit(2).truncationMode(.middle)
                }
                .onDelete { offsets in
                    var models = connection.models
                    models.remove(atOffsets: offsets)
                    Task { await patch(models: models) }
                }
                NavigationLink {
                    CloudAPIModelChooser(connection: connection) { updated in
                        connection = updated
                        onChange(updated)
                    }
                } label: {
                    Label("Choose Models", systemImage: "checklist")
                }
            } header: {
                Text("Models")
            } footer: {
                Text(enabled
                     ? "These appear in the model list with Default, Low, Medium and High effort. Swipe to remove one."
                     : "Cloud APIs are turned off on this server, so these models can't be used right now.")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section {
                Button("Delete Connection", role: .destructive) { confirmDelete = true }
                    .disabled(busy)
                    .frame(minHeight: 44)
            }
        }
        .navigationTitle(connection.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $replacingKey) {
            ReplaceKeySheet(connection: connection) { updated in
                connection = updated
                onChange(updated)
            }
        }
        .confirmationDialog("Delete \(connection.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Connection", role: .destructive) { Task { await delete() } }
        } message: {
            Text("Its key and models are removed. Roles that use its models will need another model.")
        }
    }

    private func patch(name: String? = nil, models: [String]? = nil) async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            let updated = try await client.updateCloudAPIConnection(id: connection.id, name: name, models: models)
            connection = updated
            self.name = updated.name
            onChange(updated)
            error = nil
            if models != nil { await app.refreshModels() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await client.deleteCloudAPIConnection(id: connection.id)
            onDelete(result)
            await app.refreshModels()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct ReplaceKeySheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let connection: CloudAPIConnection
    let onSaved: (CloudAPIConnection) -> Void
    @State private var key = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("New API key", text: $key)
                        .textContentType(.password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Replaces the saved key for \(connection.name). The old key is discarded.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Replace Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(saving)
        }
    }

    private func save() async {
        guard let client = app.client else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await client.updateCloudAPIConnection(id: connection.id, apiKey: key.trimmingCharacters(in: .whitespacesAndNewlines))
            onSaved(updated)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Choose models

/// Every model the service lists (can be thousands), searchable, chosen ones first.
struct CloudAPIModelChooser: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let connection: CloudAPIConnection
    let onSaved: (CloudAPIConnection) -> Void
    @State private var all: [String] = []
    @State private var chosen: [String] = []
    @State private var query = ""
    @State private var loading = false
    @State private var saving = false
    @State private var loaded = false
    @State private var error: String?

    private var terms: [String] { query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init) }
    private func matches(_ m: String) -> Bool {
        let t = terms
        if t.isEmpty { return true }
        let l = m.lowercased()
        return t.allSatisfy { l.contains($0) }
    }
    private var chosenSet: Set<String> { Set(chosen) }
    private var shownChosen: [String] { chosen.filter(matches) }
    private var shownOthers: [String] {
        let picked = chosenSet
        return all.filter { !picked.contains($0) && matches($0) }
    }
    private var full: Bool { chosen.count >= cloudAPIMaxModels }

    var body: some View {
        List {
            if loading {
                Section { HarnessProgressView(title: "Asking \(connection.name) for its models…").foregroundStyle(.secondary) }
            }
            if let error {
                Section {
                    Text(error).foregroundStyle(.red)
                    if !loaded { Button("Try Again") { Task { await load() } }.frame(minHeight: 44) }
                }
            }
            if !shownChosen.isEmpty {
                Section {
                    ForEach(shownChosen, id: \.self) { m in row(m, selected: true) }
                } header: {
                    Text("Chosen (\(chosen.count) of \(cloudAPIMaxModels))")
                }
            }
            if !shownOthers.isEmpty {
                Section {
                    ForEach(shownOthers, id: \.self) { m in row(m, selected: false) }
                } header: {
                    Text(query.isEmpty ? "All models (\(all.count))" : "Matching models")
                } footer: {
                    if full { Text("You can keep up to \(cloudAPIMaxModels) models per connection.") }
                }
            }
        }
        .overlay {
            if loaded && shownChosen.isEmpty && shownOthers.isEmpty {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("No Models", systemImage: "cpu", description: Text("\(connection.name) didn't list any models."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Choose Models")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() } else { Button("Save") { Task { await save() } }.disabled(!loaded) }
            }
        }
        .task { await load() }
    }

    private func row(_ m: String, selected: Bool) -> some View {
        Button {
            if selected { chosen.removeAll { $0 == m } } else if !full { chosen.append(m) }
        } label: {
            HStack(spacing: 12) {
                Text(m).foregroundStyle(.primary).lineLimit(2).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? HarnessPalette.accent : Color.secondary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .disabled(!selected && full)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func load() async {
        guard !loading, !loaded, let client = app.client else { return }
        loading = true
        defer { loading = false }
        do {
            let found = try await client.discoverCloudAPIModels(id: connection.id)
            all = found.models
            chosen = found.kept.isEmpty ? connection.models : found.kept
            loaded = true
            error = nil
        } catch {
            if !Task.isCancelled { self.error = "Couldn't list models. \(error.localizedDescription)" }
        }
    }

    private func save() async {
        guard let client = app.client else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await client.updateCloudAPIConnection(id: connection.id, models: chosen)
            await app.refreshModels()
            onSaved(updated)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Admin

/// Admin switch: whether people on this server may use cloud APIs.
struct AdminCloudAPIsToggle: View {
    @Environment(AppModel.self) private var app
    @State private var enabled: Bool?
    @State private var error: String?

    var body: some View {
        Group {
            if let enabled {
                Toggle(isOn: Binding(get: { enabled }, set: { v in Task { await set(v) } })) {
                    SettingsRow("Allow cloud APIs", "cloud")
                }
            } else {
                LabeledContent {
                    if error == nil { ProgressView() }
                } label: {
                    SettingsRow("Allow cloud APIs", "cloud")
                }
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        }
        .task { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        do { enabled = try await client.cloudAPIAdminSettings().enabled; error = nil } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func set(_ v: Bool) async {
        guard let client = app.client else { return }
        let old = enabled
        enabled = v
        do {
            enabled = try await client.updateCloudAPIAdminSettings(enabled: v).enabled
            error = nil
            await app.refreshModels()
        } catch {
            enabled = old
            self.error = error.localizedDescription
        }
    }
}
