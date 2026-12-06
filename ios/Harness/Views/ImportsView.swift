import HarnessKit
import PhotosUI
import SwiftUI

/// Library → Imports: posts shared to Burrow and what was found in them.
struct ImportsListView: View {
    @Environment(AppModel.self) private var app
    @State private var rows: [ImportSummary] = []
    @State private var loaded = false
    @State private var errorText: String?
    @State private var starting = false
    @State private var opened: ImportRoute?

    var body: some View {
        List {
            Section {
                if rows.isEmpty {
                    if loaded { Text("Nothing imported yet. Share a post or reel to Burrow, or add a link here.").foregroundStyle(.secondary) }
                    else { ProgressView() }
                }
                ForEach(rows) { r in
                    NavigationLink { ImportDetailView(importId: r.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.displayTitle).lineLimit(2)
                            Text(subtitle(r)).font(.caption).foregroundStyle(r.waiting > 0 ? .orange : .secondary)
                        }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { rows[$0].id }
                    Task { for id in ids { try? await app.client?.deleteImport(id) }; await load() }
                }
            } footer: {
                Text("Burrow reads the post, finds what it mentions, checks it, and asks before adding anything.")
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
        }
        .navigationTitle("Imports")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { starting = true } label: { Label("Add from a post", systemImage: "plus") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $starting) {
            NavigationStack {
                ImportStartView { job in
                    starting = false
                    opened = ImportRoute(id: job.id)
                    Task { await load() }
                }
            }
        }
        .navigationDestination(item: $opened) { r in ImportDetailView(importId: r.id) }
    }

    private func subtitle(_ r: ImportSummary) -> String {
        var s = r.status == "ready" ? "\(r.candidates) found" : (r.stageNote.isEmpty ? r.status : r.stageNote)
        if r.waiting > 0 { s += " · \(r.waiting) waiting for approval" }
        return s
    }

    private func load() async {
        guard let client = app.client else { return }
        do { rows = try await client.imports(); errorText = nil } catch { errorText = error.localizedDescription }
        loaded = true
    }
}

struct ImportRoute: Identifiable, Hashable { let id: String }

/// Start an import from a link, pasted text or screenshots.
struct ImportStartView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var initialURL = ""
    let onStarted: (ImportJob) -> Void
    @State private var link = ""
    @State private var text = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var projects: [Project] = []
    @State private var projectId = ""
    @State private var busy = false
    @State private var errorText: String?

    var body: some View {
        Form {
            Section {
                TextField("Link to a post or repo", text: $link)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Or paste the post’s text", text: $text, axis: .vertical).lineLimit(3...8)
                PhotosPicker(selection: $photos, maxSelectionCount: 4, matching: .any(of: [.images, .videos])) {
                    Label(photos.isEmpty ? "Add screenshots or a video" : "\(photos.count) selected", systemImage: "photo.on.rectangle")
                }
            } footer: {
                Text("Works with GitHub, Reddit, X, Instagram, YouTube and TikTok links.")
            }
            Section("For project") {
                Picker("Project", selection: $projectId) {
                    Text("Let Burrow pick").tag("")
                    ForEach(projects) { p in Text(p.name).tag(p.id) }
                }
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
        }
        .navigationTitle("Add from a post")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(busy ? "Starting…" : "Find") { Task { await start() } }
                    .disabled(busy || (link.trimmingCharacters(in: .whitespaces).isEmpty && text.trimmingCharacters(in: .whitespaces).isEmpty && photos.isEmpty))
            }
        }
        .task {
            if link.isEmpty { link = initialURL }
            projects = (try? await app.client?.projects(limit: 200).data) ?? []
        }
    }

    private func start() async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            let media = try await ImportUploads.upload(photos, client: client)
            let job = try await client.startImport(url: link, text: text, mediaIds: media, projectId: projectId.isEmpty ? nil : projectId)
            onStarted(job)
        } catch { errorText = error.localizedDescription }
    }
}

enum ImportUploads {
    /// Upload picked photos and videos; refuses types and sizes the server would.
    static func upload(_ items: [PhotosPickerItem], client: HarnessClient) async throws -> [String] {
        var ids: [String] = []
        for item in items {
            guard let data = try await item.loadTransferable(type: Data.self) else { continue }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            guard let mime = ImportMedia.mimeType(forExtension: ext) else { throw HarnessError.http(400, "That file type can’t be imported.") }
            guard ImportMedia.fits(bytes: data.count, mimeType: mime) else { throw HarnessError.http(413, "That file is too large to import.") }
            ids.append(try await client.uploadImportMedia(data, mimeType: mime))
        }
        return ids
    }
}

/// One import: live progress, then each candidate with what to do about it.
struct ImportDetailView: View {
    @Environment(AppModel.self) private var app
    let importId: String
    @State private var job: ImportJob?
    @State private var cards: [String: LearnedCard] = [:]
    @State private var projects: [Project] = []
    @State private var errorText: String?
    @State private var busy: String?
    @State private var pasted = ""
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        List {
            if let job {
                Section {
                    Text(job.title).font(.headline).lineLimit(3)
                    if let u = job.url, let url = URL(string: u), url.scheme == "https" { Link(u, destination: url).font(.caption).lineLimit(1) }
                    if let d = job.decoded {
                        if !d.via.isEmpty { Text("Read from \(d.via.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
                        ForEach(d.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                content(job)
            } else if errorText == nil {
                ProgressView()
            }
            if let errorText { Section { Text(errorText).foregroundStyle(.red) } }
        }
        .navigationTitle("Import")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: importId) { await poll() }
        .task { projects = (try? await app.client?.projects(limit: 200).data) ?? [] }
    }

    @ViewBuilder private func content(_ job: ImportJob) -> some View {
        switch job.status {
        case "failed":
            Section {
                Text(job.error ?? "The import failed.").foregroundStyle(.red)
                Button { Task { await retry() } } label: {
                    Label(busy == "retry" ? "Starting…" : "Try again", systemImage: "arrow.clockwise")
                }
                .disabled(busy != nil)
            }
        case "needs_input":
            Section {
                TextField("Paste the post’s text", text: $pasted, axis: .vertical).lineLimit(3...10)
                PhotosPicker(selection: $photos, maxSelectionCount: 4, matching: .images) {
                    Label(photos.isEmpty ? "Add a screenshot" : "\(photos.count) selected", systemImage: "photo")
                }
                Button("Continue") { Task { await answer() } }.disabled(busy != nil || (pasted.isEmpty && photos.isEmpty))
            } header: {
                Text("Burrow couldn’t read this post")
            } footer: {
                Text(job.stageNote)
            }
        case "ready":
            if job.visibleCandidates.isEmpty {
                Section {
                    Text(job.dismissedCandidates.isEmpty ? "Nothing to add was mentioned in this post." : "You dismissed everything this post had.")
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(job.visibleCandidates) { c in Section { candidate(c, in: job) } }
            if !job.dismissedCandidates.isEmpty {
                Section("Dismissed") {
                    ForEach(job.dismissedCandidates) { c in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(c.name)
                                Text(c.kindLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Bring back") { Task { await act(c, in: job, "restore", nil) } }
                                .buttonStyle(.bordered)
                                .disabled(busy != nil)
                        }
                    }
                }
            }
        default:
            Section { Label(job.stageNote.isEmpty ? "Working…" : job.stageNote, systemImage: "hourglass").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func candidate(_ c: ImportCandidate, in job: ImportJob) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(c.name).font(.headline)
                Text(c.kindLabel).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if !c.scan.label.isEmpty {
                    Text(c.scan.label).font(.caption.weight(.semibold))
                        .foregroundStyle(c.scan.verdict == "clean" ? .green : c.scan.verdict == "warn" ? .orange : .red)
                }
            }
            if !c.stateLabel.isEmpty { Text(c.stateLabel).font(.caption).foregroundStyle(.secondary) }
            if let url = c.sourceURL { Link(url.absoluteString, destination: url).font(.caption).lineLimit(1) }
            if c.isGenerated { Label("Written from this post", systemImage: "wand.and.sparkles").font(.caption).foregroundStyle(.secondary) }
            if !c.evidence.isEmpty { Text("“\(c.evidence)”").font(.caption).italic().foregroundStyle(.secondary).lineLimit(3) }
            if let preview = c.preview {
                DisclosureGroup("Read the skill") {
                    Text(preview).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.callout)
            }
            ForEach(c.scan.flags.prefix(8), id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            if c.state == "found" || c.state == "staged" {
                ForEach(c.scan.notes.prefix(4), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            }
            if c.state == "found", let rec = c.recommendation, !rec.targetLabel.isEmpty {
                Text("Best fit: \(rec.targetLabel). \(rec.reason)").font(.callout)
            }
        }
        if c.canStage {
            if c.canOneTap, let target = ImportTarget(c.recommendation) {
                Button { Task { await act(c, in: job, "accept", target) } } label: {
                    Label("Add to \(c.recommendation?.targetLabel ?? "")", systemImage: "plus.circle.fill")
                }
                .disabled(busy != nil)
            } else if let target = ImportTarget(c.recommendation) {
                Button { Task { await act(c, in: job, "stage", target) } } label: { Label("Review before adding", systemImage: "checkmark.shield") }
                    .disabled(busy != nil)
            }
            let others = targets(for: c)
            if others.count > 1 || (ImportTarget(c.recommendation) == nil && !others.isEmpty) {
                Menu {
                    ForEach(others, id: \.1) { label, target in
                        Button(label) { Task { await act(c, in: job, "stage", target) } }
                    }
                } label: { Label("Somewhere else…", systemImage: "arrow.triangle.branch") }
                .disabled(busy != nil)
            }
            if c.kind == "skill" {
                Button { Task { await act(c, in: job, c.scan.verdict == "clean" ? "accept" : "stage", ImportTarget(target: "later")) } } label: {
                    Label("Save for later", systemImage: "archivebox")
                }
                .disabled(busy != nil)
                .accessibilityHint("Keeps it in your Library, archived. No chat uses it until you restore it.")
            }
        }
        if c.kind == "skill" && c.state == "approved" {
            Button { Task { await act(c, in: job, "later", nil) } } label: { Label("Save for later instead", systemImage: "archivebox") }
                .disabled(busy != nil)
                .accessibilityHint("Archives it in your Library so no chat uses it until you turn it back on.")
        }
        if c.kind == "skill" && c.state == "saved" {
            Button { Task { await act(c, in: job, "use", nil) } } label: { Label("Use in every chat", systemImage: "checkmark.circle") }
                .disabled(busy != nil)
        }
        if c.state == "found" {
            Button("Dismiss", role: .destructive) { Task { await act(c, in: job, "dismiss", nil) } }.disabled(busy != nil)
        }
        if c.state == "staged", let id = c.cardId, let card = cards[id] {
            LearnedCardView(card: card) { what in Task { await decide(card, what) } }
        }
    }

    private func targets(for c: ImportCandidate) -> [(String, ImportTarget)] {
        switch c.kind {
        case "skill": [("All projects", ImportTarget(target: "library"))] + projects.map { ("Only project: \($0.name)", ImportTarget(target: "project", projectId: $0.id)) }
        case "mcp": [("MCP servers", ImportTarget(target: "mcp"))]
        case "connector": [("Connectors", ImportTarget(target: "connector"))]
        default: []
        }
    }

    private func poll() async {
        guard let client = app.client else { return }
        while !Task.isCancelled {
            do {
                let j = try await client.importJob(importId)
                job = j
                errorText = nil
                await loadCards(j)
                if j.isFinal { return }
            } catch { errorText = error.localizedDescription; return }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func loadCards(_ j: ImportJob) async {
        let wanted = Set(j.candidates.filter { $0.state == "staged" }.compactMap(\.cardId))
        guard !wanted.isEmpty, wanted.contains(where: { cards[$0] == nil }), let client = app.client else { return }
        if let list = try? await client.learnedCards(status: "pending", limit: 200) {
            for c in list.data where wanted.contains(c.id) { cards[c.id] = c }
        }
    }

    private func act(_ c: ImportCandidate, in job: ImportJob, _ what: String, _ target: ImportTarget?) async {
        guard let client = app.client else { return }
        busy = c.id
        defer { busy = nil }
        do {
            switch what {
            case "accept":
                if let target { let r = try await client.acceptImportCandidate(job.id, c.id, to: target); if let card = r.card { cards[card.id] = card } }
            case "stage":
                if let target { let r = try await client.stageImportCandidate(job.id, c.id, to: target); if let card = r.card { cards[card.id] = card } }
            case "restore", "later", "use":
                try await client.importCandidateAction(job.id, c.id, what)
            default:
                try await client.dismissImportCandidate(job.id, c.id)
            }
            self.job = try await client.importJob(job.id)
        } catch { errorText = error.localizedDescription }
    }

    private func decide(_ card: LearnedCard, _ what: String) async {
        guard let client = app.client else { return }
        do {
            cards[card.id] = try await client.decide(card: card.id, what)
            job = try await client.importJob(importId)
        } catch { errorText = error.localizedDescription }
    }

    private func retry() async {
        guard let client = app.client else { return }
        busy = "retry"
        do {
            job = try await client.retryImport(importId)
            busy = nil
            await poll()
        } catch { busy = nil; errorText = error.localizedDescription }
    }

    private func answer() async {
        guard let client = app.client else { return }
        busy = "input"
        defer { busy = nil }
        do {
            let media = try await ImportUploads.upload(photos, client: client)
            job = try await client.continueImport(importId, text: pasted.isEmpty ? nil : pasted, mediaIds: media)
            pasted = ""; photos = []
            await poll()
        } catch { errorText = error.localizedDescription }
    }
}
