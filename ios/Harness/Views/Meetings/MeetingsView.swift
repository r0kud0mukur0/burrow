import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

struct MeetingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Meeting] = []
    @State private var selected: Meeting?
    @State private var creating = false
    @State private var created: Meeting?
    @State private var error: String?
    @State private var loading = false
    private var accountKey: String { app.serverURL + "|" + (app.user?.id ?? "") }
    var body: some View {
        List {
            Button("New meeting", systemImage: "plus") { creating = true }
            Section {
                Text("Capture visible Google Meet captions with the browser companion on your computer. This app manages your saved meetings; it does not join or record audio.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { meeting in
                Button { selected = meeting } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(meeting.title).font(.headline).foregroundStyle(.primary)
                        Text("\(meeting.captureActive ? "Capture enabled" : "Capture stopped") · \(lifeTime(meeting.updatedAt))").font(.callout).foregroundStyle(.secondary)
                    }.frame(minHeight: 44, alignment: .leading).padding(.vertical, 4)
                }.accessibilityHint("Open meeting notes, transcript and artifact proposals")
            }
            if loading { ProgressView("Loading meetings…") }
            if rows.isEmpty && !loading { Text("Create a meeting to pair the companion and collect captions.").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red); Button("Retry") { Task { await load() } } }
        }
        .navigationTitle("Meetings").refreshable { await load() }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .task(id: accountKey) { rows = []; selected = nil; created = nil; creating = false; await load() }
        .sheet(item: $selected, onDismiss: { Task { await load() } }) { MeetingDetailView(meetingID: $0.id).id(accountKey + "|" + $0.id) }
        .sheet(isPresented: $creating, onDismiss: { selected = created; created = nil; Task { await load() } }) {
            NavigationStack { NewMeetingView { created = $0 } }.id(accountKey)
        }
    }
    private func load() async {
        guard let client = app.client else { return }; let key = accountKey
        loading = true; defer { loading = false }
        do { let values = try await client.meetings(); guard !Task.isCancelled, key == accountKey else { return }; rows = values; error = nil }
        catch { if !Task.isCancelled && key == accountKey { self.error = error.localizedDescription } }
    }
}

private struct NewMeetingView: View {
    @Environment(AppModel.self) private var app
    let created: (Meeting) -> Void
    @State private var title = ""
    @State private var url = ""
    var body: some View {
        LifeEditor(title: "New meeting", dirty: !title.isEmpty || !url.isEmpty, save: {
            created(try await lifeClient(app).createMeeting(title: title, meetURL: url.isEmpty ? nil : url))
        }) {
            MeetingTextField(title: "Meeting title", text: $title)
            MeetingTextField(title: "Google Meet URL (optional)", text: $url, url: true)
            Text("This meeting and its captions are private to your account.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct MeetingDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let meetingID: String
    @State private var model: MeetingModel?
    @State private var metadata: ArtifactPresentation<Meeting>?
    @State private var discard = false
    @State private var reload = false
    @State private var deleting = false
    @State private var start = false
    @State private var proposals = false
    @State private var notesModel = ""
    @State private var exportFile: MeetingExportFile?
    @State private var exportFormat = MeetingExportFormat.markdown
    @State private var exporting = false
    @State private var exportBusy = false
    @State private var notesTask: Task<Void, Never>?
    @State private var exportTask: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            Group {
                if let model { content(model) }
                else { ProgressView("Loading meeting…") }
            }
            .navigationTitle(model?.meeting?.title ?? "Meeting").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { if model?.draft.dirty == true { discard = true } else { dismiss() } }.disabled(model?.saving == true) }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Meeting actions", systemImage: "ellipsis.circle") {
                        Button("Edit title and URL") { if let value = model?.meeting { metadata = .init(value: value) } }
                        Button("Refresh saved meeting") { Task { await model?.refresh() } }
                        Button("Delete meeting", role: .destructive) { deleting = true }
                    }.disabled(model?.meeting == nil)
                }
            }
        }
        .interactiveDismissDisabled(model?.draft.dirty == true || model?.saving == true)
        .task {
            guard let client = app.client else { return }
            let value = MeetingModel(client: client, id: meetingID); model = value; await value.refresh()
        }
        .task(id: phase) {
            guard phase == .active else { model?.pairing = nil; return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await model?.refresh()
            }
        }
        .onDisappear { notesTask?.cancel(); exportTask?.cancel(); model?.close(); exportFile = nil }
        .confirmationDialog("Discard unsaved notes?", isPresented: $discard, titleVisibility: .visible) { Button("Discard and close", role: .destructive) { dismiss() } }
        .confirmationDialog("Replace this draft with saved notes?", isPresented: $reload, titleVisibility: .visible) {
            Button("Reload and discard draft", role: .destructive) { if let meeting = model?.meeting { model?.draft.reset(meeting) } }
        }
        .confirmationDialog("Enable browser caption capture?", isPresented: $start, titleVisibility: .visible) {
            Button("Start and show pairing") { Task { await model?.capture(start: true) } }
        } message: { Text("A new grant replaces earlier pairing and expires within eight hours. Turn on captions in Google Meet and start the companion explicitly.") }
        .confirmationDialog("Permanently delete this meeting?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete meeting", role: .destructive) { Task {
                do { if let model { try await model.client.deleteMeeting(meetingID); dismiss() } }
                catch { model?.error = error.localizedDescription }
            } }
        } message: { Text("This removes captions, notes and proposal records and revokes capture. Artifacts already applied remain independent.") }
        .sheet(item: $metadata) { value in if let model { NavigationStack { MeetingMetadataView(model: model, initial: value.value) } } }
        .sheet(isPresented: Binding(get: { model?.pairing != nil }, set: { if !$0 { model?.pairing = nil } })) {
            if let grant = model?.pairing, let client = model?.client { NavigationStack { MeetingPairingView(grant: grant, server: client.credentials.baseURL) } }
        }
        .sheet(isPresented: $proposals) { if let model { MeetingProposalsView(client: model.client, meetingID: meetingID) } }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: exportFormat == .json ? .json : .plainText, defaultFilename: "meeting.\(exportFormat.fileExtension)") { result in
            if case .failure(let error) = result { model?.error = error.localizedDescription }; exportFile = nil
        }
    }
    @ViewBuilder private func content(_ model: MeetingModel) -> some View {
        @Bindable var model = model
        Form {
            if let meeting = model.meeting {
                Section("Capture") {
                    Text(meeting.captureActive ? "Capture enabled" : "Capture stopped").font(.headline)
                    if let at = meeting.lastCaptureAt { Text("Last caption: \(lifeTime(at))").font(.callout).foregroundStyle(.secondary) }
                    if meeting.captureActive { Text("Expires: \(lifeTime(meeting.captureExpiresAt))").font(.callout).foregroundStyle(.secondary) }
                    Text("Use the browser companion on your computer with visible Google Meet captions. No audio is recorded here.").font(.callout).foregroundStyle(.secondary)
                    if let url = meeting.meetURL { Text(url).textSelection(.enabled).font(.callout) }
                    Button(meeting.captureActive ? "Replace pairing grant" : "Start capture and pair") { start = true }.disabled(model.captureBusy)
                    Button("Stop capture", role: .destructive) { Task { await model.capture() } }.disabled(model.captureBusy || !meeting.captureActive)
                    Button("Revoke pairing grant", role: .destructive) { Task { await model.capture(revoke: true) } }.disabled(model.captureBusy)
                }
                Section("Notes") {
                    Text("\(model.draft.dirty ? "Unsaved draft" : "Saved") · Revision \(model.draft.revision)").font(.callout).foregroundStyle(.secondary)
                    if model.draft.dirty && model.draft.revision != meeting.notesRevision {
                        Text("Saved notes changed to revision \(meeting.notesRevision). Your draft is retained; Save will report a conflict.").font(.callout).foregroundStyle(.orange)
                    }
                    MeetingTextField(title: "Notes", text: $model.draft.notes).disabled(model.saving || model.generating)
                    MeetingTextField(title: "Action items", text: $model.draft.actionItems).disabled(model.saving || model.generating)
                    Button(model.saving ? "Saving notes…" : "Save notes") { Task { await model.save() } }.disabled(!model.draft.dirty || model.saving || model.generating)
                    Button("Reload saved notes") { reload = true }.disabled(model.saving || model.generating)
                    if let name = meeting.notesModel { Text("Generated by \(name) · Transcript revision \(meeting.notesSourceRevision ?? 0) · \(lifeTime(meeting.notesGeneratedAt))").font(.callout).foregroundStyle(.secondary) }
                    MeetingPicker(title: "Notes model", selection: $notesModel, options: [(label: "Server default", value: "")] + app.models.map { (label: $0.choiceName, value: $0.id) })
                    Button(model.generating ? "Generating notes…" : "Generate notes") {
                        notesTask = Task { await model.generate(model: notesModel.isEmpty ? nil : notesModel) }
                    }.disabled(model.draft.dirty || model.saving || model.generating)
                    Text("Generation uses saved captions and replaces saved notes only if their revisions still match. Save or reload your draft first.").font(.callout).foregroundStyle(.secondary)
                }
                if let candidate = model.candidate {
                    Section("Generated candidate — source changed") {
                        Text("\(app.label(for: candidate.model)) · Transcript revision \(candidate.sourceRevision) · \(lifeTime(candidate.generatedAt))").font(.callout)
                        Text(candidate.notes).textSelection(.enabled)
                        Text(candidate.actionItems).textSelection(.enabled)
                        Button("Use candidate as unsaved draft") { model.useCandidate() }
                        Button("Dismiss candidate") { model.candidate = nil }
                    }
                }
                Section("Artifacts") {
                    Button("Artifact proposals", systemImage: "square.stack.3d.up") { proposals = true }
                    Text("Generate from saved notes and captions, review exact changes, then explicitly apply. Your unsaved notes stay here.").font(.callout).foregroundStyle(.secondary)
                }
                Section("Transcript · Revision \(meeting.transcriptRevision)") {
                    ForEach(model.transcript.segments) { row in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(row.speaker ?? "Unknown speaker") · \(lifeTime(row.capturedAt))").font(.callout).foregroundStyle(.secondary)
                            Text(row.text).textSelection(.enabled)
                        }.padding(.vertical, 4)
                    }
                    if model.transcript.segments.isEmpty { Text("No captions received yet.").foregroundStyle(.secondary) }
                    if model.hasMore { Button("Load more captions") { Task { await model.refresh() } }.disabled(model.loading) }
                    Button("Refresh captions") { Task { await model.refresh() } }.disabled(model.loading)
                }
                Section("Export saved meeting") {
                    MeetingPicker(title: "Format", selection: $exportFormat, options: MeetingExportFormat.allCases.map { (label: $0.rawValue.capitalized, value: $0) })
                    Button(exportBusy ? "Preparing export…" : "Export to Files") { exportTask = Task { await export(model) } }.disabled(exportBusy)
                    Text("Exports contain saved notes and captions; unsaved drafts are excluded.").font(.callout).foregroundStyle(.secondary)
                }
            }
            if let error = model.error { Section { Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently) } }
            if model.loading && model.meeting == nil { ProgressView("Loading meeting…") }
        }
        .scrollDismissesKeyboard(.interactively)
        .dismissKeyboardToolbar()
    }
    private func export(_ model: MeetingModel) async {
        exportBusy = true; defer { exportBusy = false }
        do { let data = try await model.client.exportMeeting(meetingID, format: exportFormat); guard !Task.isCancelled else { return }; exportFile = MeetingExportFile(data: data); exporting = true }
        catch { model.error = error.localizedDescription }
    }
}

private struct MeetingMetadataView: View {
    let model: MeetingModel
    let initial: Meeting
    @State private var title: String
    @State private var url: String
    init(model: MeetingModel, initial: Meeting) {
        self.model = model; self.initial = initial
        _title = State(initialValue: initial.title); _url = State(initialValue: initial.meetURL ?? "")
    }
    var body: some View {
        LifeEditor(title: "Meeting details", dirty: title != initial.title || url != (initial.meetURL ?? ""), save: { try await model.metadata(title: title, url: url) }) {
            MeetingTextField(title: "Meeting title", text: $title)
            MeetingTextField(title: "Google Meet URL (empty clears it)", text: $url, url: true)
        }
    }
}

struct MeetingTextField: View {
    let title: String
    @Binding var text: String
    var url = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            TextField(title, text: $text, axis: .vertical).lineLimit(1...16).frame(minHeight: 44, alignment: .topLeading)
                .textInputAutocapitalization(url ? .never : .sentences).autocorrectionDisabled(url).accessibilityLabel(title)
        }
    }
}

/// A labelled picker that keeps the selected value readable at accessibility sizes.
struct MeetingPicker<Value: Hashable>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    @Binding var selection: Value
    let options: [(label: String, value: Value)]
    @State private var choosing = false
    private var selectedLabel: String { options.first { $0.value == selection }?.label ?? "" }
    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            // A Menu label inside a Form row is middle-truncated at accessibility
            // sizes, so present the same options from a wrapping labelled button.
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button {
                    choosing = true
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(selectedLabel).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                        Spacer(minLength: 12)
                        Image(systemName: "chevron.up.chevron.down").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .frame(minHeight: 44)
                .accessibilityLabel(title)
                .accessibilityValue(selectedLabel)
                .confirmationDialog(title, isPresented: $choosing, titleVisibility: .visible) {
                    ForEach(options.indices, id: \.self) { index in
                        Button(options[index].label) { selection = options[index].value }
                    }
                }
            }
        } else {
            Picker(title, selection: $selection) {
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].label).tag(options[index].value)
                }
            }
        }
    }
}

private struct MeetingPairingView: View {
    @Environment(\.dismiss) private var dismiss
    let grant: MeetingCaptureGrant
    let server: URL
    @State private var copied = false
    var body: some View {
        Form {
            Section("Pair the computer browser") {
                Text("On your computer, open the Meet companion, paste this pairing JSON, then start capture on the Google Meet tab with captions visible.")
                Text("This secret permits caption uploads for this meeting until \(lifeTime(grant.expiresAt)). Stop or Revoke pairing invalidates it.").font(.callout).foregroundStyle(.secondary)
                if let value = try? grant.pairingJSON(server: server) {
                    Text(value).font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                    Button(copied ? "Pairing copied" : "Copy pairing JSON") {
                        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: value]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                        copied = true
                    }
                }
            }
        }.navigationTitle("Pair companion").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
    }
}

private struct MeetingExportFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .plainText] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents, bytes.count <= 32 * 1024 * 1024 else { throw HarnessError.invalidResponse }; data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
