import HarnessKit
import Observation
import SwiftUI

@MainActor @Observable
private final class MeetingProposalModel {
    let client: HarnessClient
    let meetingID: String
    var meeting: Meeting?
    var targets: [Artifact] = []
    var rows: [MeetingArtifactProposal] = []
    var preview: MeetingArtifactProposal?
    var error: String?
    var busy = false
    var loading = false
    var generationID: String?
    private var generation: Task<Void, Never>?
    private var active = true
    init(client: HarnessClient, meetingID: String) { self.client = client; self.meetingID = meetingID }
    func load() async {
        guard active, !loading else { return }; loading = true; defer { loading = false }
        do {
            let detail = try await client.meeting(meetingID, limit: 1)
            let artifacts = try await client.artifacts()
            let values = try await client.meetingProposals(meetingID)
            guard active, !Task.isCancelled else { return }
            meeting = detail.meeting; targets = artifacts.filter(\.canEdit); rows = values
        } catch { if active && !Task.isCancelled { failure(error) } }
    }
    func inspect(_ id: String) async {
        guard active, !busy else { return }; busy = true; error = nil; defer { busy = false }
        do { let value = try await client.meetingProposal(meetingID, id: id); guard active else { return }; preview = value }
        catch { if active { failure(error); preview = nil } }
    }
    func generate(targetID: String, kind: String, title: String, model: String?) {
        guard active, !busy, generationID == nil, let meeting else { return }
        let target = targets.first { $0.id == targetID }
        if !targetID.isEmpty && target == nil { error = "Refresh and select an accessible artifact."; return }
        let request = MeetingProposalRequest(transcriptRevision: meeting.transcriptRevision, notesRevision: meeting.notesRevision,
            targetId: target?.id, targetRevision: target.map { Int64($0.revision) }, kind: target == nil ? kind : nil,
            title: target == nil ? title : nil, model: model)
        generationID = request.id; error = nil
        generation = Task {
            do {
                let value = try await client.generateMeetingProposal(meetingID, request)
                guard active, generationID == request.id, !Task.isCancelled else { return }
                generationID = nil; preview = value; await load()
            } catch {
                guard active, generationID == request.id, !Task.isCancelled else { return }
                generationID = nil; failure(error); await load()
            }
        }
    }
    func cancel() async {
        guard let id = generationID else { return }
        generationID = nil; generation?.cancel(); generation = nil; busy = true; defer { busy = false }
        do { try await client.discardMeetingProposal(meetingID, id: id); if active { await load() } }
        catch { if active { self.error = "Cancellation could not be confirmed. Refresh proposal history to check its state. \(error.localizedDescription)" } }
    }
    func close() {
        active = false; generation?.cancel(); generation = nil
        if let id = generationID {
            let client = client, meeting = meetingID
            Task { try? await client.discardMeetingProposal(meeting, id: id) }
        }
        generationID = nil; preview = nil; rows = []; targets = []
    }
    private func failure(_ error: Error) {
        if meetingAccessLost(error) { meeting = nil; preview = nil; rows = []; targets = [] }
        self.error = error.localizedDescription
    }
    func apply() async -> String? {
        guard active, !busy, let value = preview, value.canApply == true, let hash = value.contentHash else { return nil }
        busy = true; error = nil; defer { busy = false }
        do {
            let result = try await client.applyMeetingProposal(meetingID, id: value.id, contentHash: hash)
            guard active else { return nil }; preview = result.proposal; await load(); return result.artifactId
        } catch {
            guard active else { return nil }
            if meetingAccessLost(error) { failure(error); return nil }
            self.error = "Your preview is retained. \(error.localizedDescription)"
            // A conflict never retries the mutation. Disable Apply until a fresh review.
            preview?.canApply = false; return nil
        }
    }
    func discard() async {
        guard active, !busy, let value = preview else { return }; busy = true; error = nil; defer { busy = false }
        do { try await client.discardMeetingProposal(meetingID, id: value.id); guard active else { return }; preview = nil; await load() }
        catch { if active { failure(error) } }
    }
}

struct MeetingProposalsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let client: HarnessClient
    let meetingID: String
    @State private var model: MeetingProposalModel?
    @State private var targetID = ""
    @State private var kind = "whiteboard"
    @State private var title = "Meeting board"
    @State private var modelID = ""
    @State private var confirmApply = false
    @State private var confirmDiscard = false
    @State private var artifact: ArtifactPresentation<String>?
    var body: some View {
        NavigationStack {
            Group { if let model { content(model) } else { ProgressView("Loading proposals…") } }
                .navigationTitle("Artifact proposals").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(model?.busy == true) } }
        }
        .interactiveDismissDisabled(model?.busy == true)
        .task { let value = MeetingProposalModel(client: client, meetingID: meetingID); model = value; await value.load() }
        .onDisappear { model?.close() }
        .confirmationDialog("Apply these exact artifact changes?", isPresented: $confirmApply, titleVisibility: .visible) {
            Button("Apply reviewed proposal") { Task { if let id = await model?.apply() { artifact = .init(value: id) } } }
        } message: { Text("If the item changed since this was proposed, nothing is changed. New items stay private.") }
        .confirmationDialog("Discard this proposal?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard proposal", role: .destructive) { Task { await model?.discard() } }
        }
        .sheet(item: $artifact) { ArtifactEditorView(artifactID: $0.value) }
    }
    @ViewBuilder private func content(_ model: MeetingProposalModel) -> some View {
        Form {
            if let meeting = model.meeting {
                Section("Saved source") {
                    Text(meeting.title).font(.headline)
                    Text("Transcript revision \(meeting.transcriptRevision) · Notes revision \(meeting.notesRevision)").font(.callout).foregroundStyle(.secondary)
                    Text("Unsaved meeting drafts are excluded. Captions are untrusted source material; generation proposes changes and does not edit artifacts or sharing.").font(.callout).foregroundStyle(.secondary)
                    Button("Refresh source and targets") { Task { await model.load() } }.disabled(model.loading || model.busy || model.generationID != nil)
                }
                Section("Generate proposal") {
                    MeetingPicker(title: "Target artifact", selection: $targetID, options: [(label: "New private artifact", value: "")] + model.targets.map { (label: "\($0.title) · \(artifactKindName($0.kind)) · Revision \($0.revision)", value: $0.id) })
                    if targetID.isEmpty {
                        MeetingPicker(title: "Artifact kind", selection: $kind, options: [(label: "Whiteboard", value: "whiteboard"), (label: "Sheet", value: "sheet"), (label: "Dashboard", value: "dashboard")])
                        MeetingTextField(title: "New artifact title", text: $title)
                    }
                    MeetingPicker(title: "Generation model", selection: $modelID, options: [(label: "Server default", value: "")] + app.models.map { (label: $0.choiceName, value: $0.id) })
                    if model.generationID != nil {
                        ProgressView("Generating proposal…")
                        Button("Cancel generation", role: .destructive) { Task { await model.cancel() } }.disabled(model.busy)
                    } else {
                        Button("Generate artifact proposal") { model.generate(targetID: targetID, kind: kind, title: title, model: modelID.isEmpty ? nil : modelID) }
                            .disabled(model.busy || model.loading || (targetID.isEmpty && title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    }
                }
            }
            if let preview = model.preview { previewSections(preview, model: model) }
            Section("Proposal history") {
                ForEach(model.rows) { row in
                    Button { Task { await model.inspect(row.id) } } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(row.title).font(.headline).foregroundStyle(.primary)
                            Text("\(row.state.capitalized) · \(lifeTime(row.generatedAt ?? row.createdAt))").font(.callout).foregroundStyle(.secondary)
                        }.frame(minHeight: 44, alignment: .leading)
                    }.disabled(model.busy || model.generationID != nil)
                }
                if model.rows.isEmpty { Text("No proposals yet.").foregroundStyle(.secondary) }
                Button("Refresh proposal history") { Task { await model.load() } }.disabled(model.loading || model.busy)
            }
            if let error = model.error { Section { Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) } }
            if model.loading { ProgressView("Refreshing proposals…") }
        }
        .dismissKeyboardToolbar()
    }
    @ViewBuilder private func previewSections(_ value: MeetingArtifactProposal, model: MeetingProposalModel) -> some View {
        Section("Review · \(value.title)") {
            Text(value.state.capitalized).font(.headline)
            Text("Source: \(value.sourceTitle) · Transcript \(value.transcriptRevision) · Notes \(value.notesRevision)").font(.callout)
            Text(value.targetRevision.map { "Target revision \($0)" } ?? "Creates a private \(value.kind)").font(.callout)
            Text("\(value.model.map { app.label(for: $0) } ?? "No model recorded") · \(lifeTime(value.generatedAt ?? value.createdAt))").font(.callout).foregroundStyle(.secondary)
            if value.staleSource == true || value.staleTarget == true {
                Text("The source or target changed. This preview cannot be applied; refresh and generate a new proposal.").foregroundStyle(.orange)
            }
            if let error = value.error { Text(error).foregroundStyle(.red) }
            if let hash = value.contentHash { DisclosureGroup("Technical details") { Text(hash).font(.body.monospaced()).textSelection(.enabled) } }
            if let operations = value.operations {
                Text("Exact proposed operations").font(.headline)
                Text(operations.text).font(.body.monospaced()).textSelection(.enabled)
            }
            if let document = value.previewDocument { DisclosureGroup("Complete resulting document") { Text(document.text).font(.body.monospaced()).textSelection(.enabled) } }
            if value.state == "pending" {
                Button("Apply proposal") { confirmApply = true }.disabled(value.canApply != true || model.busy)
                Button("Discard proposal", role: .destructive) { confirmDiscard = true }.disabled(model.busy)
                Button("Refresh this review") { Task { await model.inspect(value.id) } }.disabled(model.busy)
            } else if value.state == "generating" {
                Button("Cancel this proposal", role: .destructive) { confirmDiscard = true }.disabled(model.busy)
            }
            if let id = value.resultArtifactId {
                Text("Applied at artifact revision \(value.resultRevision ?? 0).").font(.callout)
                Button("Open artifact editor", systemImage: "square.and.pencil") { artifact = .init(value: id) }
            }
        }
    }
}
