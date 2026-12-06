import HarnessKit
import SwiftUI

/// A "Learned" card: what Burrow saved or proposed, with undo or approve/reject.
struct LearnedCardView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let card: LearnedCard
    let onDecide: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Label(card.kind == "skill" ? "Learned a skill" : "Learned", systemImage: card.kind == "skill" ? "wand.and.stars" : "brain")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(card.statusLabel)
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(card.isPending ? Color.orange.opacity(0.18) : HarnessPalette.accentFill, in: Capsule())
                    .foregroundStyle(.primary)
            }
            Text(card.summary).font(.callout)
            if let proposal = card.proposal {
                DisclosureGroup("Proposal details") { Text(proposal.text).font(.body.monospaced()).textSelection(.enabled) }
            }
            if card.isPending, !card.taintReasons.isEmpty {
                Text("Held for review: \(reviewReasons(card.taintReasons))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            layout {
                if card.isPending {
                    // Same size, different style: the pair reads as one choice (HIG Buttons › Style).
                    Button { onDecide("approve") } label: { Text("Approve").frame(maxWidth: .infinity) }
                        .buttonStyle(HarnessActionButtonStyle(prominent: true))
                    Button { onDecide("reject") } label: { Text("Reject").frame(maxWidth: .infinity) }
                        .buttonStyle(HarnessActionButtonStyle())
                } else if card.status == "applied" {
                    Button("Undo") { onDecide("undo") }.buttonStyle(HarnessActionButtonStyle())
                }
            }

        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.25)))
    }
}

/// Memory: an overview of what Burrow knows and can do, with one place for each part.
struct LearningView: View {
    @Environment(AppModel.self) private var app
    @State private var memoryCount: Int?
    @State private var skills: [Skill] = []
    @State private var pending: [LearnedCard] = []
    @State private var loaded = false

    var body: some View {
        List {
            Section {
                AdaptiveTileRow {
                    StatTile(icon: "brain.head.profile", value: memoryCount.map(String.init) ?? "–", caption: "memories")
                    StatTile(icon: "wand.and.stars", value: loaded ? String(skills.filter { $0.state == "active" }.count) : "–", caption: "skills")
                    StatTile(icon: "checkmark.seal", value: loaded ? String(pending.count) : "–", caption: "to review", tint: pending.isEmpty ? .accentColor : .orange)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            } footer: {
                Text("Memories are facts about you. Skills are step-by-step procedures Burrow follows. Both are used in every chat.")
            }
            Section("Memories") {
                NavigationLink { LifeMemoryView() } label: {
                    row("brain.head.profile", "What Burrow remembers", "Facts about you, your work and preferences", count: memoryCount)
                }
                NavigationLink { LearnedListView() } label: {
                    row("sparkles", "Recently learned", "What was saved from your chats, with undo")
                }
            }
            Section("Skills") {
                NavigationLink { SkillListView() } label: {
                    row("wand.and.stars", "My skills", "Procedures you have added or Burrow learned", count: loaded ? skills.filter { $0.state == "active" }.count : nil)
                }
                NavigationLink { SkillGroupsView() } label: {
                    row("square.stack.3d.up", "Tool groups", "Skills for one tool, on only where you use it")
                }
                NavigationLink { SkillCatalogView() } label: {
                    row("books.vertical", "Skill library", "Ready-made skills to add and customize")
                }
            }
            Section {
                NavigationLink { LearningOptionsView() } label: {
                    row("slider.horizontal.3", "Learning options", "What Burrow may save on its own")
                }
            }
            if !pending.isEmpty {
                Section("Needs your review") {
                    ForEach(pending) { c in LearnedCardView(card: c) { what in Task { await decide(c, what) } } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Memory")
        .refreshable { await load() }
        .task { await load() }
    }

    private func row(_ icon: String, _ title: String, _ subtitle: String, count: Int? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            if let count { Text(count.formatted()).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        guard let client = app.client else { return }
        async let m = client.memories()
        async let s = client.skills(includeArchived: false)
        async let c = client.learnedCards(status: "pending", limit: 20)
        if let v = try? await m { memoryCount = v.filter { $0.status == "active" }.count }
        if let v = try? await s { skills = v }
        if let v = try? await c { pending = v.data.filter(\.isPending) }
        loaded = true
    }

    private func decide(_ card: LearnedCard, _ what: String) async {
        guard let client = app.client else { return }
        do {
            _ = try await client.decide(card: card.id, what)
            await load()
        } catch { app.report(error, from: client) }
    }
}

/// Ready-made skills from this server's library: add one as-is or add and edit it.
private struct SkillCatalogView: View {
    @Environment(AppModel.self) private var app
    @State private var items: [CatalogSkill] = []
    @State private var search = ""
    @State private var loaded = false
    @State private var busy: String?
    @State private var opened: String?
    @State private var errorText: String?

    private var filtered: [CatalogSkill] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? items : items.filter { $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q) }
    }

    var body: some View {
        List {
            if let errorText { Text(errorText).foregroundStyle(.red) }
            if loaded && items.isEmpty {
                ContentUnavailableView("No library on this server", systemImage: "books.vertical",
                                       description: Text("An admin can add ready-made skills to the server's skill library."))
            }
            if search.isEmpty {
                let featured = items.filter(\.featured).sorted { $0.name < $1.name }
                if !featured.isEmpty { Section("Popular") { ForEach(featured) { entry($0) } } }
                ForEach(Dictionary(grouping: items, by: \.source).sorted { $0.key < $1.key }, id: \.key) { source, list in
                    Section(sourceName(source)) {
                        ForEach(Dictionary(grouping: list, by: { $0.collection ?? "other" }).sorted { $0.key < $1.key }, id: \.key) { name, skills in
                            NavigationLink {
                                List { ForEach(skills.sorted { $0.name < $1.name }) { s in entry(items.first { $0.id == s.id } ?? s) } }
                                    .navigationTitle(collectionName(name))
                            } label: {
                                HStack {
                                    Text(collectionName(name))
                                    Spacer()
                                    Text("\(skills.filter(\.installed).count)/\(skills.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                            }
                        }
                    }
                }
            } else {
                let hits = filtered.prefix(150)
                if hits.isEmpty { Text("No skills match.").foregroundStyle(.secondary) }
                Section(filtered.count > 150 ? "First 150 of \(filtered.count)" : "\(filtered.count) found") { ForEach(Array(hits)) { entry($0) } }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "Search skills")
        .navigationTitle("Skill library")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $opened) { name in SkillDetailView(name: name) }
        .refreshable { await load() }
        .task { await load() }
        .overlay { if !loaded { HarnessProgressView(title: "Loading library…") } }
    }

    private func entry(_ s: CatalogSkill) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(s.name).font(.body.weight(.medium))
                Text(s.description).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                if let c = s.collection, !search.isEmpty { Text(collectionName(c)).font(.caption2).foregroundStyle(.tertiary) }
            }
            Spacer(minLength: 6)
            if s.installed {
                Button { opened = slug(s.name) } label: { Label("Added", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless).foregroundStyle(.tint)
                    .accessibilityLabel("Added. Open \(s.name)")
            } else if busy == s.id {
                ProgressView()
            } else {
                Menu {
                    Button("Add", systemImage: "plus") { Task { await install(s, open: false) } }
                    Button("Add and customize", systemImage: "pencil") { Task { await install(s, open: true) } }
                } label: {
                    Image(systemName: "plus.circle.fill").font(.title3)
                } primaryAction: { Task { await install(s, open: false) } }
                .accessibilityLabel("Add \(s.name)")
            }
        }
        .padding(.vertical, 2)
    }

    private func sourceName(_ s: String) -> String {
        ["claude": "From Claude Code", "codex": "From Codex", "anthropic": "From the Claude app"][s] ?? s.capitalized
    }

    private func collectionName(_ c: String) -> String {
        ["personal": "My own skills", "ecc": "Everything Claude Code", "anthropic": "Claude app skills"][c]
            ?? c.replacingOccurrences(of: "-", with: " ").capitalized
    }

    private func slug(_ name: String) -> String {
        String(name.lowercased().map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" ? $0 : "-" })
    }

    private func load() async {
        guard let client = app.client else { return }
        do { items = try await client.skillCatalog(); errorText = nil } catch { errorText = error.localizedDescription }
        loaded = true
    }

    private func install(_ s: CatalogSkill, open: Bool) async {
        guard let client = app.client else { return }
        busy = s.id
        defer { busy = nil }
        do {
            let d = try await client.installCatalogSkill(s.id)
            if let i = items.firstIndex(of: s) { items[i].installed = true }
            if open { opened = d.skill.name }
        } catch { errorText = error.localizedDescription }
    }
}

private struct LearnedListView: View {
    @Environment(AppModel.self) private var app
    @State private var cards: [LearnedCard] = []
    @State private var loaded = false

    var body: some View {
        List {
            let pending = cards.filter(\.isPending)
            if !pending.isEmpty {
                Section("Needs your review") {
                    ForEach(pending) { c in LearnedCardView(card: c) { what in Task { await decide(c, what) } } }
                }
            }
            Section {
                ForEach(cards.filter { !$0.isPending }) { c in
                    LearnedCardView(card: c) { what in Task { await decide(c, what) } }
                }
                if loaded && cards.isEmpty { Text("Nothing learned yet.").foregroundStyle(.secondary) }
            } header: {
                Text("Recent")
            } footer: {
                Text("Anything learned from web pages or other outside content waits for your approval.")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
        .task { await load() }
        .task {
            // Live: background review results and decisions from other devices.
            guard let client = app.client else { return }
            do {
                for try await card in client.learningEvents() { upsert(card) }
            } catch {
                // Stream dropped (backgrounded or offline); pull-to-refresh still works.
            }
        }
    }

    private func upsert(_ card: LearnedCard) {
        if let i = cards.firstIndex(where: { $0.id == card.id }) { cards[i] = card } else { cards.insert(card, at: 0) }
    }

    private func load() async {
        guard let client = app.client else { return }
        do { cards = try await client.learnedCards(limit: 100).data; loaded = true } catch { app.report(error, from: client) }
    }

    private func decide(_ c: LearnedCard, _ what: String) async {
        guard let client = app.client else { return }
        do { upsert(try await client.decide(card: c.id, what)) } catch { app.report(error, from: client) }
    }
}

private struct SkillListView: View {
    @Environment(AppModel.self) private var app
    @State private var skills: [Skill] = []
    @State private var ledger: [SkillLedgerEntry] = []
    @State private var search = ""
    @State private var showArchived = false

    private var visible: [Skill] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        return skills.filter { (showArchived || $0.state != "archived") && (q.isEmpty || $0.name.contains(q) || $0.description.lowercased().contains(q)) }
    }

    var body: some View {
        List {
            Section {
                NavigationLink { SkillCatalogView() } label: { Label("Add from the skill library", systemImage: "books.vertical") }
            }
            if skills.isEmpty { Text("No skills yet.").foregroundStyle(.secondary) }
            ForEach(groups, id: \.0) { title, list in
                Section(title) {
                    ForEach(list) { s in
                        NavigationLink { SkillDetailView(name: s.name) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(s.name).font(.body.monospaced())
                                    if s.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary) }
                                    if s.locked { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary) }
                                }
                                if !s.description.isEmpty { Text(s.description).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                            }
                        }
                    }
                }
            }
            Section {
                Toggle("Show archived", isOn: $showArchived)
            } footer: {
                Text("Every change is versioned and can be rolled back.")
            }
            if search.isEmpty && !ledger.isEmpty {
                Section("Recent changes") {
                    ForEach(ledger.prefix(10)) { e in LedgerRow(entry: e) { await load() } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "Search skills")
        .navigationTitle("My skills")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private var groups: [(String, [Skill])] {
        let order = [("Yours", ["user"]), ("Imported", ["import"]), ("Learned by Burrow", ["agent", "review", "curator"])]
        return order.compactMap { title, origins in
            let list = visible.filter { origins.contains($0.origin) }.sorted { $0.name < $1.name }
            return list.isEmpty ? nil : (title, list)
        }
    }

    private func flags(_ s: Skill) -> String {
        var parts = [s.category, "v\(s.version)", s.origin == "user" ? "yours" : "learned (\(s.origin))"]
        if s.state != "active" { parts.append(s.state) }
        if s.pinned { parts.append("pinned") }
        if s.locked { parts.append("locked") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            async let a = client.skills(includeArchived: true)
            async let b = client.skillLedger()
            skills = try await a
            ledger = try await b
        } catch { app.report(error, from: client) }
    }
}

/// One change in a skill's history, with a rollback button.
private struct LedgerRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entry: SkillLedgerEntry
    let onChange: () async -> Void
    @State private var confirm = false

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.skillName) · \(entry.action) · v\(entry.version)").font(.callout)
                Text("by \(entry.actor) · \(entry.createdAt.prefix(10))").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Roll back") { confirm = true }.buttonStyle(HarnessActionButtonStyle())
        }
        .confirmationDialog("Roll back this change?", isPresented: $confirm, titleVisibility: .visible) {
            Button(entry.beforeHash == nil ? "Roll back (deletes the skill)" : "Roll back", role: .destructive) {
                Task {
                    guard let client = app.client else { return }
                    do { try await client.rollback(ledgerEntry: entry.id); await onChange() } catch { app.report(error, from: client) }
                }
            }
        } message: {
            Text(entry.beforeHash == nil ? "This change created the skill." : "The skill goes back to how it was before this change.")
        }
    }
}

private struct SkillDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let name: String
    @State private var detail: SkillDetail?
    @State private var history: [SkillLedgerEntry] = []
    @State private var editing = false
    @State private var text = ""
    @State private var confirmDelete = false

    var body: some View {
        List {
            if let d = detail {
                Section {
                    NavigationLink("Projects") { IntegrationScopeView(kind: "skill", resourceId: d.skill.id) }
                    Toggle("Pinned", isOn: Binding(get: { d.skill.pinned }, set: { v in Task { await change(.init(pinned: v)) } }))
                    Toggle("Locked", isOn: Binding(get: { d.skill.locked }, set: { v in Task { await change(.init(locked: v)) } }))
                    Button(d.skill.state == "archived" ? "Restore" : "Archive") {
                        Task { await change(.init(state: d.skill.state == "archived" ? "active" : "archived")) }
                    }
                } footer: {
                    Text("Pinned skills are never archived by the curator. Locked skills can only be changed by you.")
                }
                Section("Instructions") {
                    if editing {
                        TextEditor(text: $text).font(.caption.monospaced()).frame(minHeight: 300)
                        Button("Save") { Task { await change(.init(skillMd: text)); editing = false } }
                    } else {
                        Text(d.skillMd).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                if !d.files.isEmpty {
                    Section("Files") { ForEach(d.files, id: \.self) { Text($0).font(.caption.monospaced()) } }
                }
                Section("History") {
                    ForEach(history) { e in LedgerRow(entry: e) { await load() } }
                }
                Section {
                    Button("Delete skill", role: .destructive) { confirmDelete = true }
                }
            } else {
                HarnessProgressView(title: "Loading skill…")
            }
        }
        .navigationTitle(name)
        .toolbar {
            if detail != nil {
                Button(editing ? "Cancel" : "Edit") {
                    text = detail?.skillMd ?? ""
                    editing.toggle()
                }
            }
        }
        .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task {
                    guard let client = app.client else { return }
                    do { try await client.deleteSkill(name); dismiss() } catch { app.report(error, from: client) }
                }
            }
        } message: {
            Text("The deletion is recorded in the history and can be rolled back.")
        }
        .task { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            async let d = client.skill(name)
            async let h = client.skillLedger(name)
            detail = try await d
            history = try await h
        } catch HarnessError.http(404, _) {
            dismiss()
        } catch { app.report(error, from: client) }
    }

    private func change(_ c: HarnessClient.SkillChange) async {
        guard let client = app.client else { return }
        do {
            detail = try await client.updateSkill(name, c)
            history = (try? await client.skillLedger(name)) ?? history
        } catch { app.report(error, from: client) }
    }
}

private struct LearningOptionsView: View {
    @Environment(AppModel.self) private var app
    @State private var settings: LearningSettings?

    var body: some View {
        Form {
            if let s = settings {
                Section {
                    Toggle("Use memory and skills", isOn: bind(\.memoryEnabled) { try await $0.updateLearningSettings(memoryEnabled: $1) })
                } footer: {
                    Text("Relevant memories and skills are added to each chat, and Burrow can save new ones.")
                }
                Section {
                    Toggle("Learn in the background", isOn: bind(\.reviewEnabled) { try await $0.updateLearningSettings(reviewEnabled: $1) })
                } footer: {
                    Text("After some turns Burrow looks back over the chat for things worth keeping. It only runs when the model is idle.")
                }
                Section {
                    Toggle("Save without asking", isOn: bind(\.autoApply) { try await $0.updateLearningSettings(autoApply: $1) })
                } footer: {
                    Text("When off, everything Burrow learns waits for your approval. Learning from outside content always waits.")
                }
                if let t = s.lastCuratedAt {
                    Section { LabeledContent("Last tidy-up", value: LifeDates.parse(t).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? String(t.prefix(10))) }
                }
            } else {
                HarnessProgressView(title: "Loading options…")
            }
        }
        .task {
            guard let client = app.client else { return }
            do { settings = try await client.learningSettings() } catch { app.report(error, from: client) }
        }
    }

    private func bind(_ key: WritableKeyPath<LearningSettings, Bool>,
                      save: @escaping (HarnessClient, Bool) async throws -> LearningSettings) -> Binding<Bool> {
        Binding(
            get: { settings?[keyPath: key] ?? false },
            set: { v in
                settings?[keyPath: key] = v
                Task {
                    guard let client = app.client else { return }
                    do { settings = try await save(client, v) } catch { app.report(error, from: client) }
                }
            }
        )
    }
}


struct IntegrationScopeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let kind: String
    let resourceId: String
    @State private var all = true
    @State private var noProjects = false
    @State private var selected: Set<String> = []
    @State private var projects: [Project] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        Form {
            if !loaded { ProgressView("Loading project access…") }
            if loaded {
                if noProjects {
                    Section {
                        Label("No projects (its project was deleted)", systemImage: "exclamationmark.triangle")
                    } footer: { Text("This integration is off everywhere until you choose projects or turn on All projects.") }
                }
                Section {
                    Toggle("All projects and personal chats", isOn: $all)
                    if !all {
                        ForEach(projects) { p in
                            Toggle(p.name, isOn: Binding(get: { selected.contains(p.id) }, set: { value in
                                if value { selected.insert(p.id) } else { selected.remove(p.id) }
                            }))
                        }
                        if projects.isEmpty { Text("No projects yet.").foregroundStyle(.secondary) }
                    }
                } footer: { Text("Choose where your account can use this integration. Sharing a project does not share your credentials. Selected projects excludes personal chats.") }
                Button("Save") { Task { await save() } }.disabled(busy || (!all && selected.isEmpty))
                if !all && selected.isEmpty { Text("Choose at least one project, or turn on All projects.").font(.footnote).foregroundStyle(.secondary) }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Projects").disabled(busy).task { await load() }
    }
    private func load() async {
        guard let client = app.client else { return }
        do {
            let scope = try await client.integrationScope(kind: kind, id: resourceId)
            var rows: [Project] = []; var before: String?
            repeat {
                let page = try await client.projects(before: before, limit: 200)
                rows += page.data; before = page.nextBefore
            } while before != nil
            guard !Task.isCancelled, app.client?.credentials == client.credentials else { return }
            all = scope.allProjects; noProjects = scope.coversNoProjects; selected = Set(scope.projectIds); projects = rows; loaded = true; error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func save() async {
        guard let client = app.client else { return }; busy = true
        defer { busy = false }
        do {
            _ = try await client.updateIntegrationScope(kind: kind, id: resourceId, scope: .init(allProjects: all, projectIds: all ? [] : selected.sorted()))
            guard app.client?.credentials == client.credentials else { return }; dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
