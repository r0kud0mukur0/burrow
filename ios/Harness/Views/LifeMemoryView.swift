import HarnessKit
import SwiftUI

struct LifeMemoryView: View {
    @Environment(AppModel.self) private var app
    @State private var cards: [MemoryCard] = []
    @State private var entries: [MemoryEntry] = []
    @State private var query = ""
    @State private var status = "active"
    @State private var compact = true
    @State private var adding = false
    @State private var exporting = false
    @State private var error: String?
    @State private var exportFile: LifeJSONFile?
    var body: some View {
        List {
            Section {
                TextField("Search memory", text: $query).onSubmit { Task { await load() } }
                Toggle("Only current memories", isOn: $compact)
                if !compact { Picker("Status", selection: $status) { Text("Active").tag("active"); Text("Archived").tag("archived"); Text("Removed").tag("removed") } }
                Button("Search") { Task { await load() } }
                Button("New memory") { adding = true }
                Button("Export memories") { Task { do { exportFile = try LifeJSONFile(await lifeClient(app).exportMemory()); exporting = true } catch { self.error = error.localizedDescription } } }
            } footer: { Text("Turn off to also see archived, removed, expired and upcoming memories.") }
            if compact {
                ForEach(cards) { c in NavigationLink { MemoryDetailView(id: c.id, changed: load) } label: { VStack(alignment: .leading, spacing: 6) { Text(c.snippet); Text("\(lifeStore(c.store)) · \(lifeLabel(c.origin))").font(.callout).foregroundStyle(.secondary); if let when = lifeValidity(c.validFrom, c.validUntil) { Text(when).font(.callout).foregroundStyle(.secondary) } } } }
            } else {
                ForEach(entries) { e in NavigationLink { MemoryDetailView(id: e.id, changed: load) } label: { VStack(alignment: .leading, spacing: 6) { Text(e.content); Text("\(lifeStore(e.store))\(e.projectId == nil ? "" : " · Project memory") · \(lifeLabel(e.status)) · \(lifeLabel(e.origin))").font(.callout).foregroundStyle(.secondary) } } }
            }
            if (compact && cards.isEmpty) || (!compact && entries.isEmpty) { Text("No matching memory.").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
        }.task(id: "\(compact)-\(status)") { await load() }.refreshable { await load() }
        .sheet(isPresented: $adding) { NavigationStack { MemoryEditor(saved: load) } }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json, defaultFilename: "harness-memory") { result in if case .failure(let e) = result { error = e.localizedDescription } }
    }
    private func load() async {
        do {
            let client = try lifeClient(app)
            if compact { let result = try await client.searchMemory(query: query); if !Task.isCancelled { cards = result } }
            else { let result = try await client.manageMemory(query: query, status: status); if !Task.isCancelled { entries = result } }
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct MemoryDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: String
    let changed: () async -> Void
    @State private var entry: MemoryEntry?
    @State private var editing = false
    @State private var confirmation = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        List {
            if let e = entry {
                Section("Memory") { Text(e.content).textSelection(.enabled); Text("\(lifeStore(e.store))\(e.projectId == nil ? "" : " · Project memory") · \(lifeLabel(e.status)) · \(lifeLabel(e.origin))"); Text(e.tainted ? "From outside content" : "Owner content"); Text(lifeValidity(e.validFrom, e.validUntil).map { "Applies \($0)" } ?? "Always applies") }
                Section("Source") {
                    if let id = e.sourceConversationId {
                        Button("Open the chat it came from", systemImage: "bubble.left.and.bubble.right") { app.pendingConversation = id }
                    } else if e.sourceRunId != nil { Text("From an automation run") }
                    if e.sourceCaptureId != nil { Text("From a quick capture") }
                    if e.sourceFeedbackId != nil { Text("From your feedback on a reply") }
                    Text("Created \(lifeTime(e.createdAt))")
                }
                Button("Edit text and validity") { editing = true }
                Button(e.status == "active" ? "Archive" : "Restore") { Task { await archive(e) } }
                Button("Remove (undoable)", role: .destructive) { confirmation = "remove" }
                Button("Permanently forget", role: .destructive) { confirmation = "forget" }
                Text(memoryForgetScope).font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.disabled(busy).navigationTitle("Memory details").task { await load() }.refreshable { await load() }
        .sheet(isPresented: $editing) { if let entry { NavigationStack { MemoryEditor(entry: entry, saved: load) } } }
        .confirmationDialog(confirmation == "forget" ? "Permanently forget this memory?" : "Remove this memory (undoable)?", isPresented: Binding(get: { !confirmation.isEmpty }, set: { if !$0 { confirmation = "" } }), titleVisibility: .visible) {
            Button(confirmation == "forget" ? "Permanently forget" : "Remove", role: .destructive) { let permanent = confirmation == "forget"; Task { await remove(permanent) } }
        } message: { Text(confirmation == "forget" ? memoryForgetScope : "Marks memory removed. Its learning card offers Undo. Original sources remain.") }
    }
    private func load() async { do { entry = try await lifeClient(app).memory(id); error = nil; await changed() } catch { self.error = error.localizedDescription } }
    private func archive(_ entry: MemoryEntry) async { busy = true; defer { busy = false }; do { _ = try await lifeClient(app).patchMemory(id, .init(status: entry.status == "active" ? "archived" : "active")); await load() } catch { self.error = error.localizedDescription } }
    private func remove(_ permanent: Bool) async { busy = true; defer { busy = false }; do { let c = try lifeClient(app); if permanent { try await c.forgetMemory(id) } else { try await c.deleteMemory(id) }; await changed(); dismiss() } catch { self.error = error.localizedDescription } }
}

private struct MemoryEditor: View {
    @Environment(AppModel.self) private var app
    let entry: MemoryEntry?
    let saved: () async -> Void
    @State private var content: String
    @State private var store: String
    @State private var from: Date?
    @State private var until: Date?
    @State private var projectId: String
    @State private var projects: [Project] = []
    init(entry: MemoryEntry? = nil, saved: @escaping () async -> Void) { self.entry = entry; self.saved = saved; _content = State(initialValue: entry?.content ?? ""); _store = State(initialValue: entry?.store ?? "memory"); _projectId = State(initialValue: entry?.projectId ?? ""); _from = State(initialValue: LifeDates.parse(entry?.validFrom)); _until = State(initialValue: LifeDates.parse(entry?.validUntil)) }
    private var dirty: Bool { content != (entry?.content ?? "") || store != (entry?.store ?? "memory") || projectId != (entry?.projectId ?? "") || from != LifeDates.parse(entry?.validFrom) || until != LifeDates.parse(entry?.validUntil) }
    var body: some View {
        LifeEditor(title: entry == nil ? "New memory" : "Edit memory", dirty: dirty, save: {
            // Sending content explicitly vouches for it. A validity-only change must
            // preserve the existing taint mark and untouched timestamp precision.
            let body = MemoryPatch(
                content: content == entry?.content ? nil : content,
                store: store == entry?.store ? nil : store,
                validFrom: entry != nil && from == LifeDates.parse(entry?.validFrom) ? .omitted : PatchField(from.map(LifeDates.encode)),
                validUntil: entry != nil && until == LifeDates.parse(entry?.validUntil) ? .omitted : PatchField(until.map(LifeDates.encode)),
                projectId: projectId == (entry?.projectId ?? "") ? .omitted : (projectId.isEmpty ? .null : .set(projectId))
            )
            if let entry { _ = try await lifeClient(app).patchMemory(entry.id, body) } else { _ = try await lifeClient(app).createMemory(body) }
            await saved()
        }) {
            TextField("Memory text", text: $content, axis: .vertical).lineLimit(4...12)
            Picker("Store", selection: $store) { Text("Note").tag("memory"); Text("About me").tag("user") }
            Picker("Used in", selection: $projectId) {
                Text("Everywhere").tag("")
                ForEach(projects) { Text($0.name).tag($0.id) }
                // Keep a project we couldn't list selectable so the picker never shows blank.
                if !projectId.isEmpty, !projects.contains(where: { $0.id == projectId }) { Text("Current project").tag(projectId) }
            }
            .task { projects = (try? await lifeClient(app).projects(limit: 200).data) ?? [] }
            OptionalInstantField(title: "Valid from (inclusive)", value: $from)
            OptionalInstantField(title: "Valid until (exclusive)", value: $until)
            Text("Leave dates empty for no limit. Memories outside their dates aren’t used in chats. Editing the text marks it as checked by you.").font(.callout).foregroundStyle(.secondary)
        }
    }
}
