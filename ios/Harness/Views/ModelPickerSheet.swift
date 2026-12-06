import HarnessKit
import SwiftUI

/// Every model the provider lists, grouped and searchable. Shows the offered
/// list straight away and swaps in the full list (`/v1/models?all=1`) once it loads.
struct ModelPickerSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let current: String
    let onPick: (String) -> Void
    @State private var query = ""
    @State private var all: [ModelInfo]?
    @State private var loading = false
    @State private var loadError: String?

    private var list: [ModelInfo] { all.map { ModelCatalog.merge(all: $0, offered: app.models) } ?? app.models }
    private var groups: [ModelGroup] { ModelCatalog.groups(list, query: query, current: current) }

    var body: some View {
        List {
            if let note = app.modelsNote {
                Section { Label(note, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary) }
            }
            ForEach(groups) { group in
                Section(group.name) {
                    ForEach(group.rows) { row in
                        Button { onPick(row.id); dismiss() } label: { ModelPickerRow(row: row) }
                            .accessibilityAddTraits(row.selected ? .isSelected : [])
                    }
                }
            }
            if loading {
                Section { HarnessProgressView(title: "Loading models…").foregroundStyle(.secondary) }
            } else if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button("Try Again") { Task { await load() } }.frame(minHeight: 44)
                }
            }
        }
        .overlay {
            if groups.isEmpty && !loading {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ContentUnavailableView("No Models", systemImage: "cpu", description: Text("The server did not list any models."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search models")
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .navigationTitle("Models")
        .navigationBarTitleDisplayMode(.inline)
        .tint(HarnessPalette.accent)
        .task { await load() }
    }

    private func load() async {
        guard all == nil, !loading else { return }
        loading = true
        loadError = nil
        defer { loading = false }
        do { all = try await app.loadAllModels() } catch { loadError = "Couldn't load more models. \(error.localizedDescription)" }
    }
}

private struct ModelPickerRow: View {
    let row: ModelRow

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).foregroundStyle(.primary)
                if !row.detail.isEmpty {
                    Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if row.selected {
                Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(HarnessPalette.accent)
                    .accessibilityHidden(true)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
