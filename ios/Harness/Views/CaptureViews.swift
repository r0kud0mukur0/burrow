import HarnessKit
import SwiftUI

struct CapturesView: View {
    /// False inside a chat panel, which brings its own Close button.
    var showsDone = true
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [CaptureEntry] = []
    @State private var state = ""
    @State private var adding = false
    @State private var error: String?
    @State private var notice: String?
    var body: some View {
        List {
            Section {
                Text("Your personal quick notes across chats. Save ideas and references, then link them to goals or propose them as memory. URLs are not fetched.").font(.callout).foregroundStyle(.secondary)
                Button("New note", systemImage: "plus") { adding = true }
                Picker("State", selection: $state) { Text("All states").tag(""); ForEach(["new", "processing", "ready", "failed", "quarantined", "routed"], id: \.self) { Text(lifeLabel($0)).tag($0) } }
            }
            ForEach(rows) { entry in
                NavigationLink { CaptureDetailView(id: entry.id) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.summary ?? (entry.content.isEmpty ? entry.sourceURL ?? "Capture" : entry.content)).lineLimit(3)
                        Text("\(lifeLabel(entry.state)) · \(lifeSource(entry.source)) · \(lifeTime(entry.capturedAt))").font(.callout).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            if rows.isEmpty { Text("No captures in this state.").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            if let notice { Text(notice).accessibilityAddTraits(.updatesFrequently) }
        }.navigationTitle("Quick notes").task(id: state) { await load() }.refreshable { await load() }
        .toolbar { if showsDone { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } }
        .sheet(isPresented: $adding) { NavigationStack { CaptureEditor { duplicate in notice = duplicate ? "Already captured; the existing record was returned." : "Capture saved for processing."; await load() } } }
    }
    private func load() async { do { let data = try await lifeClient(app).captures(state: state); if !Task.isCancelled { rows = data; error = nil } } catch { if !Task.isCancelled { self.error = error.localizedDescription } } }
}

private struct CaptureEditor: View {
    @Environment(AppModel.self) private var app
    let saved: (Bool) async -> Void
    @State private var content = ""
    @State private var url = ""
    @State private var source = "paste"
    @State private var timestamp: Date?
    @State private var from: Date?
    @State private var until: Date?
    var body: some View {
        LifeEditor(title: "New capture", dirty: !content.isEmpty || !url.isEmpty || source != "paste" || timestamp != nil || from != nil || until != nil, save: {
            let result = try await lifeClient(app).addCapture(.init(source: source, content: content, sourceURL: url.isEmpty ? nil : url, sourceTimestamp: timestamp.map(LifeDates.encode), validFrom: from.map(LifeDates.encode), validUntil: until.map(LifeDates.encode)))
            await saved(result.deduplicated)
        }) {
            TextField("Text", text: $content, axis: .vertical).lineLimit(4...12)
            TextField("URL reference (not fetched)", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            TextField("Source label", text: $source)
            OptionalInstantField(title: "Source timestamp", value: $timestamp)
            Section { OptionalInstantField(title: "Valid from (inclusive)", value: $from); OptionalInstantField(title: "Valid until (exclusive)", value: $until) } footer: { Text("Leave a date empty for no limit.") }
            Text("Private spans such as <private>…</private> are stripped before storage. Identical public content and URL for the same source returns the existing capture. Scanner hits are quarantined; there is no release action.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct CaptureDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let id: String
    @State private var capture: CaptureEntry?
    @State private var route = false
    @State private var deleting = false
    @State private var error: String?
    var body: some View {
        List {
            if let c = capture {
                Section(lifeLabel(c.state)) {
                    Text(c.summary ?? "No summary yet").font(.headline)
                    Text(c.content).textSelection(.enabled)
                    if let url = c.sourceURL { Text("URL reference (not fetched): \(url)").textSelection(.enabled) }
                    Text("Source: \(lifeSource(c.source)) · Captured \(lifeTime(c.capturedAt))")
                    Text("Source timestamp: \(c.sourceTimestamp.map { lifeTime($0) } ?? "Unknown")")
                    Text(lifeValidity(c.validFrom, c.validUntil).map { "Applies \($0)" } ?? "Always applies")
                    Text("Retries: \(c.retryCount)").monospacedDigit()
                    if let suggestion = c.suggestedDestination { DisclosureGroup("Suggested destination") { Text(suggestion.text).textSelection(.enabled) } }
                    if let error = c.error { Text(error).foregroundStyle(.red) }
                    if !c.quarantineFlags.isEmpty { Text("Quarantined: \(c.quarantineFlags.map(lifeLabel).joined(separator: ", ")). Enrichment and routing are unavailable.").foregroundStyle(.orange) }
                    if c.routedItemId != nil { Text("Linked to a goal item.") }
                    if c.routedCardId != nil { Text("Sent to Memory as a suggestion. Review it in Memory.") }
                }
                if c.state == "ready" { Button("Route capture") { route = true } }
                if c.state == "failed" { Button("Retry processing") { Task { do { capture = try await lifeClient(app).retryCapture(id) } catch { self.error = error.localizedDescription } } } }
                if c.state != "routed" { Button("Delete capture", role: .destructive) { deleting = true } }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Capture details").refreshable { await load() }
        .task(id: phase) {
            guard phase == .active else { return }
            await load()
            while !Task.isCancelled, capture.map({ ["new", "processing"].contains($0.state) }) == true {
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
                await load()
            }
        }
        .sheet(isPresented: $route) { NavigationStack { CaptureRouteEditor(id: id, saved: load) } }
        .confirmationDialog("Delete this un-routed capture?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { do { try await lifeClient(app).deleteCapture(id); dismiss() } catch { self.error = error.localizedDescription } } }
        } message: { Text("Other source records remain. Routed captures are retained as evidence.") }
    }
    private func load() async { do { let value = try await lifeClient(app).capture(id); if !Task.isCancelled { capture = value; error = nil } } catch { if !Task.isCancelled { self.error = error.localizedDescription } } }
}

private struct CaptureRouteEditor: View {
    @Environment(AppModel.self) private var app
    let id: String
    let saved: () async -> Void
    @State private var items: [PlanItem] = []
    @State private var kind = "item"
    @State private var item = ""
    @State private var store = "memory"
    @State private var text = ""
    @State private var error: String?
    var body: some View {
        LifeEditor(title: "Route capture", dirty: !item.isEmpty || !text.isEmpty || kind != "item", save: {
            if kind == "item", item.isEmpty { throw LifeFormError(message: "Choose a destination item.") }
            _ = try await lifeClient(app).routeCapture(id, to: kind == "item" ? .item(item) : .memory(store: store, text: text.isEmpty ? nil : text))
            await saved()
        }) {
            Picker("Destination", selection: $kind) { Text("Existing item").tag("item"); Text("Memory proposal").tag("memory") }
            if kind == "item" {
                Picker("Item", selection: $item) { Text("Choose item").tag(""); ForEach(items) { Text($0.title).tag($0.id) } }
                Text("Keeps a source link without editing the goal.").font(.callout)
            } else {
                Picker("Store", selection: $store) { Text("Note").tag("memory"); Text("About me").tag("user") }
                TextField("Intended memory (optional)", text: $text, axis: .vertical)
                Text("Saves this as a suggestion. Review it in Memory before Burrow uses it.").font(.callout)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.task { do { items = try await lifeClient(app).plan().items } catch { self.error = error.localizedDescription } }
    }
}

struct FeedbackView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let messageId: String
    @State private var saved: ResponseFeedback?
    @State private var rating = ""
    @State private var correction = ""
    @State private var loaded = false
    @State private var busy = false
    @State private var discard = false
    @State private var propose = false
    @State private var modelDraft = false
    @State private var error: String?
    private var dirty: Bool { loaded && (correction != (saved?.correction ?? "") || rating != (saved?.rating.map { String($0) } ?? "")) }
    var body: some View {
        Form {
            if !loaded { ProgressView("Loading feedback…") }
            Picker("Rating", selection: $rating) { Text("No rating").tag(""); Text("Helpful").tag("1"); Text("Neutral").tag("0"); Text("Not helpful").tag("-1") }
            TextField("Correction", text: $correction, axis: .vertical).lineLimit(3...10)
            Text("Saving feedback doesn't change Burrow's instructions or memory. Anything marked private is removed first.").font(.callout).foregroundStyle(.secondary)
            if let saved {
                Section("Saved feedback") {
                    if saved.privacyStripped { Text("Private spans were removed.") }
                    Button("Propose intended memory") { modelDraft = false; propose = true }.disabled(dirty)
                    Button("Ask model to draft proposal") { modelDraft = true; propose = true }.disabled(dirty)
                    if dirty { Text("Save your correction before proposing a change.").font(.callout) }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.disabled(busy || !loaded).navigationTitle("Feedback").navigationBarTitleDisplayMode(.inline).interactiveDismissDisabled(dirty || busy)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(dirty ? "Cancel" : "Done") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await saveFeedback() } }.disabled(!loaded || busy || !dirty) }
        }
        .confirmationDialog("Discard unsaved feedback?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
        .sheet(isPresented: $propose) { if let saved { NavigationStack { FeedbackProposalView(feedback: saved, modelDraft: modelDraft) } } }
        .task { do { saved = try await lifeClient(app).feedback(messageId: messageId).first; rating = saved?.rating.map { String($0) } ?? ""; correction = saved?.correction ?? ""; loaded = true } catch { self.error = error.localizedDescription; loaded = true } }
    }

    private func saveFeedback() async {
        busy = true
        do { let result = try await lifeClient(app).saveFeedback(messageId: messageId, rating: Int(rating), correction: correction); saved = result; self.correction = result.correction; rating = result.rating.map { String($0) } ?? ""; error = nil } catch { self.error = error.localizedDescription }
        busy = false
    }
}

private struct FeedbackProposalView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let feedback: ResponseFeedback
    let modelDraft: Bool
    @State private var store = "memory"
    @State private var text = ""
    @State private var card: LearnedCard?
    @State private var busy = false
    @State private var error: String?
    @State private var discard = false
    var body: some View {
        Form {
            Picker("Store", selection: $store) { Text("Note").tag("memory"); Text("About me").tag("user") }
            if !modelDraft { TextField("Intended memory", text: $text, axis: .vertical) }
            Text(modelDraft ? "This explicit action asks the review model to draft one pending proposal. It still needs your approval." : "Creates your intended memory proposal without invoking a model. Review before approving.").font(.callout)
            Button(modelDraft ? "Ask model to draft" : "Create proposal") { Task {
                busy = true
                do { card = try await lifeClient(app).proposeFeedback(feedback.id, store: store, intendedMemory: modelDraft ? nil : text); error = nil } catch { self.error = error.localizedDescription }
                busy = false
            } }.disabled(busy || card != nil || (!modelDraft && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            if let card { NavigationLink("Review pending proposal") { ProposalReviewView(card: card) } }
            if let error { Text(error).foregroundStyle(.red) }
            if busy { ProgressView("Preparing proposal…") }
        }.navigationTitle("Memory proposal").interactiveDismissDisabled(busy || (!text.isEmpty && card == nil))
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { if !text.isEmpty && card == nil { discard = true } else { dismiss() } }.disabled(busy) } }
        .confirmationDialog("Discard intended memory draft?", isPresented: $discard, titleVisibility: .visible) { Button("Discard", role: .destructive) { dismiss() } }
    }
}
