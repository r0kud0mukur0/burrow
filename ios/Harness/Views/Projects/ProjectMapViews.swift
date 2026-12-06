import HarnessKit
import SwiftUI

struct ProjectNodeView: View {
    @Environment(\.dismiss) private var dismiss
    let model: ProjectModel
    let nodeId: String
    @State private var editing: ProjectNode?
    @State private var editingEdge: ProjectEdge?
    @State private var newEdge = false
    @State private var confirmDelete = false
    @State private var deleteRevision = 0
    @State private var busy = false
    @State private var error: String?
    private var node: ProjectNode? { model.map?.nodes.first { $0.id == nodeId } }
    private var edges: [ProjectEdge] { model.map?.edges.filter { $0.fromId == nodeId || $0.toId == nodeId } ?? [] }

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(.red); Button("Reload map for review") { Task { await reload() } }.disabled(busy) }
            }
            if let node, !model.revoked {
                Section {
                    LabeledContent("Type", value: node.kind.capitalized)
                    if !node.description.isEmpty { Text(node.description).textSelection(.enabled) }
                    if let path = node.path { Text(path).font(.callout.monospaced()).textSelection(.enabled) }
                    Text(projectFreshness(node.freshness)).foregroundStyle(.secondary)
                    Button("Edit item", systemImage: "pencil") { editing = node }.disabled(!model.editable)
                    NavigationLink { ProjectImpactView(model: model, nodeId: nodeId) } label: { Label("What could this change affect?", systemImage: "arrow.triangle.branch") }
                }
                ProjectEvidenceSection(basis: node.basis, evidence: node.evidence)
                Section {
                    ForEach(edges) { edge in
                        Button { editingEdge = edge } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(label(edge.fromId)) → \(label(edge.toId))")
                                Text(projectRelation(edge.kind)).font(.subheadline)
                                if !edge.note.isEmpty { Text(edge.note).font(.footnote) }
                                Text("\(projectBasis(edge.basis)) · \(projectFreshness(edge.freshness))").font(.caption).foregroundStyle(.secondary)
                            }
                        }.foregroundStyle(.primary)
                    }
                    if edges.isEmpty { Text("No relationships recorded yet.").foregroundStyle(.secondary) }
                    Button("Add relationship", systemImage: "link.badge.plus") { newEdge = true }.disabled(!model.editable)
                } header: { Text("Linked features and files") }
                if node.kind != "core" {
                    Section {
                        Button("Delete map item", role: .destructive) {
                            deleteRevision = model.project?.revision ?? 0
                            confirmDelete = true
                        }.disabled(!model.editable || busy)
                    } footer: { Text("Deletes this map entry and its relationships. It does not delete the actual file.") }
                }
            } else { ContentUnavailableView("Map item unavailable", systemImage: "questionmark.folder", description: Text("The item was removed or you no longer have access.")) }
        }
        .navigationTitle(node?.label ?? "Map item")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { node in NavigationStack { ProjectNodeEditor(model: model, node: node) } }
        .sheet(item: $editingEdge) { edge in NavigationStack { ProjectEdgeEditor(model: model, edge: edge) } }
        .sheet(isPresented: $newEdge) { NavigationStack { ProjectEdgeEditor(model: model, edge: nil, fromId: nodeId) } }
        .confirmationDialog("Delete this map item and its relationships?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete map item", role: .destructive) { Task { await remove() } }
        }
        .onChange(of: model.revoked) { _, revoked in
            if revoked { editing = nil; editingEdge = nil; newEdge = false; error = nil }
        }
    }
    private func label(_ id: String) -> String { model.map?.nodes.first { $0.id == id }?.label ?? "Removed entry" }
    private func reload() async {
        guard !busy else { return }
        busy = true; defer { busy = false }
        do { _ = try await model.reloadMap(); error = nil }
        catch { self.error = error.localizedDescription }
    }
    private func remove() async {
        guard !busy, model.editable else { return }
        busy = true; defer { busy = false }
        do { try await model.save(.init(expectedRevision: deleteRevision, deleteNodeIds: [nodeId])); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct ProjectEvidenceSection: View {
    let basis: String
    let evidence: ProjectEvidence
    var body: some View {
        Section {
            LabeledContent("Basis", value: projectBasis(basis))
            DisclosureGroup("Evidence details") {
                LabeledContent("Recorded by", value: evidence.source == "human" ? "A person" : evidence.source == "model" ? "The assistant" : "A workspace tool")
                Text(evidence.observedAt).font(.caption).foregroundStyle(.secondary)
                if let tool = evidence.tool { LabeledContent("Tool", value: tool) }
                if let hash = evidence.contentHash { Text("Observed content fingerprint").font(.caption); Text(hash).font(.caption.monospaced()).textSelection(.enabled) }
                Text("Evidence describes known work. It does not prove that the entire repository was checked.").font(.footnote)
            }
        } header: { Text("How this is known") }
    }
}

struct ProjectImpactView: View {
    let model: ProjectModel
    let nodeId: String
    @State private var result: ProjectImpact?
    @State private var loading = false
    @State private var error: String?
    var body: some View {
        List {
            Section {
                Text("Possible effects from recorded relationships").font(.headline)
                Text("This is an incomplete map, not a full code analysis. Missing relationships and unreviewed assumptions can hide other effects.").font(.footnote).foregroundStyle(.secondary)
            }
            if let error { Section { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } }.disabled(loading) } }
            if loading { HarnessProgressView(title: "Checking recorded links…") }
            if let result, !model.revoked {
                Section {
                    Text(projectFreshness(result.freshness))
                    Text("Checked at project revision \(result.revision)").font(.caption).foregroundStyle(.secondary)
                    if result.truncated { Text("The result reached its size limit. Additional affected entries may exist.").foregroundStyle(.secondary) }
                    if model.project?.revision != result.revision { Text("The map changed after this result. Refresh to check it again.").foregroundStyle(.secondary) }
                }
                Section("Entries to review") {
                    ForEach(result.nodeIds, id: \.self) { id in
                        if let node = model.map?.nodes.first(where: { $0.id == id }) {
                            NavigationLink { ProjectNodeView(model: model, nodeId: id) } label: { ProjectNodeRow(node: node) }
                        } else { Text("An entry changed or was removed. Refresh the map.").foregroundStyle(.secondary) }
                    }
                }
                Section("Relationships considered") {
                    ForEach(result.edges) { edge in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(label(edge.fromId)) → \(label(edge.toId))")
                            Text("\(projectRelation(edge.kind)) · \(projectBasis(edge.basis))").font(.caption).foregroundStyle(.secondary)
                            if !edge.note.isEmpty { Text(edge.note).font(.footnote) }
                        }
                    }
                }
            }
            if model.revoked { ContentUnavailableView("Project unavailable", systemImage: "lock") }
        }
        .navigationTitle("Possible impact")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }.disabled(loading) }
        .task { await load() }
        .onChange(of: model.revoked) { _, revoked in if revoked { result = nil; error = nil } }
    }
    private func label(_ id: String) -> String { model.map?.nodes.first { $0.id == id }?.label ?? "Changed entry" }
    private func load() async {
        guard !loading else { return }
        loading = true; defer { loading = false }
        do {
            let value = try await model.impact(nodeId)
            _ = try await model.reloadMap()
            guard !Task.isCancelled, !model.revoked else { return }
            result = value; error = nil
        } catch { if !Task.isCancelled { result = nil; self.error = error.localizedDescription } }
    }
}
