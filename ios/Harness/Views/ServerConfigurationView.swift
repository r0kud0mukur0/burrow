import SwiftUI
import HarnessKit

struct ServerConfigurationView: View {
    @Environment(AppModel.self) private var app
    @State private var data: ServerConfiguration?
    @State private var error: String?
    @State private var editing: ServerConfigurationRow?
    @State private var value = ""
    @State private var apiKey = ""
    @State private var busy = false

    var body: some View {
        List {
            if let error { Section { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } } }
            if let data {
                Section { Text(data.pendingRestart ? "Saved changes are waiting. \(data.apply)" : "Changes apply after restarting Burrow. Running chats keep their current configuration.").font(.callout) }
                ForEach(groups(data), id: \.self) { group in
                    Section {
                        ForEach(data.fields.filter { $0.definition.group == group }) { row in
                            if row.definition.editable {
                                Button { editing = row; value = row.value; apiKey = "" } label: { rowLabel(row) }.tint(.primary)
                            } else { rowLabel(row) }
                        }
                    } header: { Text(group) } footer: { if group == "Deployment-managed" { Text(data.deploymentNote) } }
                }
            } else if error == nil { ProgressView("Loading configuration") }
        }
        .navigationTitle("Server configuration")
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $editing) { row in
            NavigationStack {
                Form {
                    Section(row.definition.label) {
                        if row.definition.kind == "boolean" {
                            Picker("Value", selection: $value) { Text("Enabled").tag("1"); Text("Disabled").tag("0") }
                        } else if row.definition.kind == "choice" {
                            Picker("Value", selection: $value) { ForEach(row.definition.choices, id: \.self) { Text($0).tag($0) } }
                        } else if row.definition.kind == "secret" {
                            SecureField("Replacement key (empty to remove)", text: $value)
                        } else {
                            TextField(row.definition.label, text: $value).textInputAutocapitalization(.never).autocorrectionDisabled()
                        }
                        if row.id == "ENGINE_BASE_URL" {
                            SecureField("API key for this address", text: $apiKey)
                            Text("Enter the key again. Empty means no key; the previous key will not be sent to the new address.").font(.caption)
                        }
                        if row.id == "HARNESS_PUBLIC_URL" { Text("Configure DNS, TLS and sign-in callbacks separately before applying this address.").font(.caption) }
                    }
                    Section {
                        Text(data?.apply ?? "Restart required").font(.callout)
                        if let error { Text(error).foregroundStyle(.red) }
                        Button("Save for restart") { Task { await save(row, reset: false) } }.disabled(busy)
                        Button("Use deployment default") { Task { await save(row, reset: true) } }.disabled(busy || !row.hasOverride)
                    }
                }
                .navigationTitle(row.definition.label).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editing = nil }.disabled(busy) } }
            }
        }
    }
    private func groups(_ data: ServerConfiguration) -> [String] { data.fields.reduce(into: []) { if !$0.contains($1.definition.group) { $0.append($1.definition.group) } } }
    private func rowLabel(_ row: ServerConfigurationRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.definition.label)
            Text(row.definition.kind == "secret" ? (row.configured ? "Configured · hidden" : "Not configured") : (row.value.isEmpty ? "Automatic / not set" : row.value)).font(.caption).foregroundStyle(.secondary)
            Text(row.pending ? "Saved · restart required" : "Source: \(row.source)").font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
    }
    private func load() async {
        guard let client = app.client else { return }
        do {
            let result = try await client.serverConfiguration()
            guard app.client?.credentials == client.credentials else { return }
            data = result; error = nil
        } catch { self.error = error.localizedDescription; app.report(error, from: client) }
    }
    private func save(_ row: ServerConfigurationRow, reset: Bool) async {
        guard let client = app.client, let data else { return }
        busy = true; error = nil
        defer { busy = false }
        var changes: [String: String?] = [row.id: reset ? nil : value]
        if row.id == "ENGINE_BASE_URL" { changes["ENGINE_API_KEY"] = apiKey }
        do {
            let result = try await client.updateServerConfiguration(revision: data.revision, changes: changes)
            guard app.client?.credentials == client.credentials else { return }
            self.data = result; editing = nil
        } catch { self.error = error.localizedDescription; app.report(error, from: client) }
    }
}
