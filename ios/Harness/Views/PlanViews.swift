import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

struct PlanView: View {
    var projectId: String? = nil
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: PlanSnapshot?
    @State private var error: String?
    @State private var profileEditor = false
    @State private var newItem = false
    @State private var importing = false
    @State private var importBody: PlanImport?
    @State private var confirmImport = false
    @State private var exportFile: LifeJSONFile?
    @State private var exporting = false
    var body: some View {
        List {
            Text("Your personal goals across chats. Track goals and progress here; this does not switch the agent into a coding plan mode.").font(.callout).foregroundStyle(.secondary)
            if let snapshot {
                if projectId == nil { Section("Profile") {
                    Text(snapshot.profile.mission.isEmpty ? "No mission yet" : snapshot.profile.mission)
                    Text(snapshot.profile.includeInChat ? "Profile included in chat" : "Profile excluded from chat").font(.callout).foregroundStyle(.secondary)
                    Button("Edit profile") { profileEditor = true }
                }
                }
                Section {
                    Button("New item", systemImage: "plus") { newItem = true }
                    ForEach(snapshot.items) { item in
                        NavigationLink { PlanItemView(id: item.id, projectId: projectId, changed: load) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.title).font(.headline)
                                Text("\(lifeLabel(item.kind)) · \(lifeLabel(item.status))").font(.callout).foregroundStyle(.secondary)
                                if let parent = snapshot.items.first(where: { $0.id == item.parentId }) { Text("Within \(parent.title)").font(.callout) }
                                Text("Actual: \(lifeNumber(item.actualValue, unit: item.unit)) · Target: \(lifeNumber(item.targetValue, unit: item.unit))").monospacedDigit()
                                Text("\(item.criteriaPassed ?? 0) of \(item.criteriaTotal ?? 0) criteria passed").font(.callout)
                            }.padding(.vertical, 4)
                        }
                    }
                    if snapshot.items.isEmpty { Text("Add a goal, project or work item.").foregroundStyle(.secondary) }
                } header: { Text("Items") } footer: { Text("Only explicitly selected profile and items enter chat. Missing measurements stay Unknown.") }
                if projectId == nil { Section("Portable plan") {
                    Button("Export JSON") { Task { do { exportFile = try LifeJSONFile(await lifeClient(app).exportPlan()); exporting = true } catch { self.error = error.localizedDescription } } }
                    Button("Import JSON") { importing = true }
                }
                }
            } else if error == nil { ProgressView("Loading plan…") }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(projectId == nil ? "Goals" : "Project goals").refreshable { await load() }.task { await load() }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .sheet(isPresented: $profileEditor) { if let snapshot { NavigationStack { PlanProfileEditor(profile: snapshot.profile, saved: load) } } }
        .sheet(isPresented: $newItem) { NavigationStack { PlanItemEditor(items: snapshot?.items ?? [], projectId: projectId, saved: load) } }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json, defaultFilename: "harness-plan") { result in if case .failure(let e) = result { error = e.localizedDescription } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 2 * 1024 * 1024 else { throw LifeFormError(message: "Import exceeds 2 MiB.") }
                let data = try Data(contentsOf: url); guard data.count <= 2 * 1024 * 1024 else { throw LifeFormError(message: "Import exceeds 2 MiB.") }
                importBody = try JSONDecoder().decode(PlanImport.self, from: data); confirmImport = true
            } catch { self.error = error.localizedDescription }
        }
        .confirmationDialog("Import new plan items?", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("Import") { Task { do { if let importBody { _ = try await lifeClient(app).importPlan(importBody); await load() } } catch { self.error = error.localizedDescription } } }
        } message: { Text("Creates fresh items; imported opt-ins and evidence reset. Existing profile opt-in is preserved.") }
    }
    private func load() async { do { snapshot = try await lifeClient(app).plan(projectId: projectId); error = nil } catch { if !Task.isCancelled { self.error = error.localizedDescription } } }
}

struct PlanProfileEditor: View {
    @Environment(AppModel.self) private var app
    let profile: PlanProfile
    let saved: () async -> Void
    @State private var draft: PlanProfileBody
    init(profile: PlanProfile, saved: @escaping () async -> Void) { self.profile = profile; self.saved = saved; _draft = State(initialValue: PlanProfileBody(profile)) }
    var body: some View {
        LifeEditor(title: "Plan profile", dirty: !equal, save: { _ = try await lifeClient(app).putProfile(draft); await saved() }) {
            TextField("Mission", text: $draft.mission, axis: .vertical)
            TextField("Values", text: $draft.values, axis: .vertical)
            TextField("Current situation", text: $draft.currentSituation, axis: .vertical)
            TextField("Desired state", text: $draft.desiredState, axis: .vertical)
            TextField("Constraints", text: $draft.constraints, axis: .vertical)
            Toggle("Include profile in chat", isOn: $draft.includeInChat)
            Text("Chat context remains off until you explicitly select it.").font(.callout).foregroundStyle(.secondary)
        }
    }
    private var equal: Bool { draft.mission == profile.mission && draft.values == profile.values && draft.currentSituation == profile.currentSituation && draft.desiredState == profile.desiredState && draft.constraints == profile.constraints && draft.includeInChat == profile.includeInChat }
}

private struct ItemDraft: Equatable {
    var title = "", kind = "goal", current = "", desired = "", actual = "", target = "", unit = "", due = "", parent = "", status = "active"
    var include = false
    init(_ item: PlanItem? = nil) { if let item { title = item.title; kind = item.kind; current = item.currentState; desired = item.desiredState; actual = item.actualValue.map { String($0) } ?? ""; target = item.targetValue.map { String($0) } ?? ""; unit = item.unit; due = item.dueDate ?? ""; parent = item.parentId ?? ""; status = item.status; include = item.includeInChat } }
    func body() throws -> PlanItemPatch { PlanItemPatch(kind: kind, title: title, currentState: current, desiredState: desired, actualValue: PatchField(try lifeNumberInput(actual)), targetValue: PatchField(try lifeNumberInput(target)), unit: unit, dueDate: PatchField(due.isEmpty ? nil : due), status: status, parentId: PatchField(parent.isEmpty ? nil : parent), includeInChat: include) }
}
struct PlanItemEditor: View {
    @Environment(AppModel.self) private var app
    let item: PlanItem?
    let items: [PlanItem]
    let projectId: String?
    let saved: () async -> Void
    @State private var draft: ItemDraft
    init(item: PlanItem? = nil, items: [PlanItem], projectId: String? = nil, saved: @escaping () async -> Void) { self.item = item; self.items = items; self.projectId = projectId ?? item?.projectId; self.saved = saved; _draft = State(initialValue: ItemDraft(item)) }
    var body: some View {
        LifeEditor(title: item == nil ? "New item" : "Edit item", dirty: draft != ItemDraft(item), save: {
            let c = try lifeClient(app); var body = try draft.body(); body.projectId = projectId
            if let item { _ = try await c.patchPlanItem(item.id, body) } else { _ = try await c.createPlanItem(body) }
            await saved()
        }) {
            TextField("Title", text: $draft.title)
            Picker("Kind", selection: $draft.kind) { Text("Goal").tag("goal"); Text("Project").tag("project"); Text("Work item").tag("work_item") }
            TextField("Current state", text: $draft.current, axis: .vertical)
            TextField("Desired state", text: $draft.desired, axis: .vertical)
            Section { TextField("Actual (empty means Unknown)", text: $draft.actual); TextField("Target (empty means Unknown)", text: $draft.target); TextField("Unit", text: $draft.unit); TextField("Due date YYYY-MM-DD", text: $draft.due) } header: { Text("Literal measurements") } footer: { Text("Measurements are not inferred percentages. Changing output fields makes prior reviews stale.") }
            Picker("Parent", selection: $draft.parent) { Text("No parent").tag(""); ForEach(items.filter { $0.id != item?.id }) { Text($0.title).tag($0.id) } }
            Picker("Status", selection: $draft.status) { Text("Active").tag("active"); Text("In progress").tag("in_progress"); Text("Completed").tag("completed"); Text("Archived").tag("archived") }
            Toggle("Include item in chat", isOn: $draft.include)
        }
    }
}

private struct PlanItemView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: String
    let projectId: String?
    let changed: () async -> Void
    @State private var snapshot: PlanSnapshot?
    @State private var editing = false
    @State private var deleting = false
    @State private var error: String?
    private var item: PlanItem? { snapshot?.items.first { $0.id == id } }
    private var affected: [PlanItem] {
        let all = snapshot?.items ?? []; var ids: Set<String> = [id]; var count = -1
        while count != ids.count { count = ids.count; for i in all where i.parentId.map(ids.contains) == true { ids.insert(i.id) } }
        return all.filter { ids.contains($0.id) }
    }
    var body: some View {
        List {
            if let item {
                Section(item.title) { Text(item.currentState.isEmpty ? "Current state unknown" : item.currentState); Text(item.desiredState.isEmpty ? "No desired state recorded" : item.desiredState); Text("Actual: \(lifeNumber(item.actualValue, unit: item.unit))"); Text("Target: \(lifeNumber(item.targetValue, unit: item.unit))"); Text(item.includeInChat ? "Included in chat" : "Excluded from chat") }
                NavigationLink("Acceptance criteria") { CriteriaView(item: item, changed: load) }
                Button("Edit item") { editing = true }
                Button(item.status == "archived" ? "Restore" : "Archive") { Task { await updateArchive(item) } }
                Button("Delete item and descendants", role: .destructive) { deleting = true }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Item").task { await load() }.refreshable { await load() }
        .sheet(isPresented: $editing) { if let item { NavigationStack { PlanItemEditor(item: item, items: snapshot?.items ?? [], saved: load) } } }
        .confirmationDialog("Delete this cascade?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete cascade", role: .destructive) { Task { do { try await lifeClient(app).deletePlanItem(id); await changed(); dismiss() } catch { self.error = error.localizedDescription } } }
        } message: { Text("Deletes \(affected.map(\.title).joined(separator: ", ")) and \(affected.reduce(0) { $0 + ($1.criteriaTotal ?? 0) }) criteria. A retained capture source prevents deletion. Archive retains these records.") }
    }
    private func load() async { do { snapshot = try await lifeClient(app).plan(projectId: projectId); error = nil; await changed() } catch { self.error = error.localizedDescription } }
    private func updateArchive(_ item: PlanItem) async { do { _ = try await lifeClient(app).patchPlanItem(id, .init(status: item.status == "archived" ? "active" : "archived")); await load() } catch { self.error = error.localizedDescription } }
}

struct CriteriaView: View {
    @Environment(AppModel.self) private var app
    let item: PlanItem
    let changed: () async -> Void
    @State private var criteria: [PlanCriterion] = []
    @State private var editing: PlanCriterion?
    @State private var adding = false
    @State private var reviewing: PlanCriterion?
    @State private var deleting: PlanCriterion?
    @State private var resetting: PlanCriterion?
    @State private var error: String?
    var body: some View {
        List {
            Button("Add criterion") { adding = true }
            ForEach(criteria) { c in
                Section {
                    Text(c.text).font(.headline)
                    Text("\(lifeLabel(c.kind)) · \(lifeLabel(c.status))\(c.stale ? " · Stale (previous \(lifeLabel(c.previousStatus ?? "review")))" : "")").foregroundStyle(.secondary)
                    Text(c.evidence.isEmpty ? "No evidence recorded" : c.evidence)
                    Text("\(lifeLabel(c.sourceKind)) · Observed \(c.observedAt.map { lifeTime($0) } ?? "not yet")").font(.callout)
                    if let id = c.conversationId {
                        Button("Open the chat with the evidence", systemImage: "bubble.left.and.bubble.right") { app.pendingConversation = id }
                    }
                    Button("Edit") { editing = c }; Button("Review") { reviewing = c }; Button("Reset review") { resetting = c }; Button("Delete", role: .destructive) { deleting = c }
                }
            }
            if criteria.isEmpty { Text("No criteria yet. Stale reviews do not count as passes.").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Criteria").task { await load() }.refreshable { await load() }
        .sheet(isPresented: $adding) { NavigationStack { CriterionEditor(itemId: item.id, saved: load) } }
        .sheet(item: $editing) { c in NavigationStack { CriterionEditor(itemId: item.id, criterion: c, saved: load) } }
        .sheet(item: $reviewing) { c in NavigationStack { CriterionReviewEditor(criterion: c, saved: load) } }
        .confirmationDialog("Delete criterion and evidence?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) { Button("Delete", role: .destructive) { if let c = deleting { Task { await decide(c, reset: false) } } } }
        .confirmationDialog("Reset status, evidence and references?", isPresented: Binding(get: { resetting != nil }, set: { if !$0 { resetting = nil } }), titleVisibility: .visible) { Button("Reset", role: .destructive) { if let c = resetting { Task { await decide(c, reset: true) } } } }
    }
    private func load() async { do { criteria = try await lifeClient(app).itemCriteria(item.id); error = nil; await changed() } catch { self.error = error.localizedDescription } }
    private func decide(_ c: PlanCriterion, reset: Bool) async { do { if reset { _ = try await lifeClient(app).resetCriterion(c.id) } else { try await lifeClient(app).deleteCriterion(c.id) }; await load() } catch { self.error = error.localizedDescription } }
}

private struct CriterionEditor: View {
    @Environment(AppModel.self) private var app
    let itemId: String
    let criterion: PlanCriterion?
    let saved: () async -> Void
    @State private var text: String
    @State private var kind: String
    @State private var conversation: String
    init(itemId: String, criterion: PlanCriterion? = nil, saved: @escaping () async -> Void) { self.itemId = itemId; self.criterion = criterion; self.saved = saved; _text = State(initialValue: criterion?.text ?? ""); _kind = State(initialValue: criterion?.kind ?? "criterion"); _conversation = State(initialValue: criterion?.conversationId ?? "") }
    var body: some View {
        LifeEditor(title: criterion == nil ? "New criterion" : "Edit criterion", dirty: text != (criterion?.text ?? "") || kind != (criterion?.kind ?? "criterion") || conversation != (criterion?.conversationId ?? ""), save: {
            let c = try lifeClient(app)
            if let criterion { _ = try await c.patchCriterion(criterion.id, .init(conversationId: PatchField(conversation.isEmpty ? nil : conversation), kind: kind, text: text)) }
            else { _ = try await c.createCriterion(itemId, .init(conversationId: conversation.isEmpty ? nil : conversation, kind: kind, text: text)) }
            await saved()
        }) {
            TextField("Criterion text", text: $text, axis: .vertical)
            Picker("Kind", selection: $kind) { Text("Criterion").tag("criterion"); Text("Constraint").tag("constraint") }
            TextField("Conversation ID (optional)", text: $conversation).textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("Changing text, kind or link makes prior reviewed evidence stale.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct CriterionReviewEditor: View {
    @Environment(AppModel.self) private var app
    let criterion: PlanCriterion
    let saved: () async -> Void
    @State private var result = "pass"
    @State private var evidence = ""
    @State private var source = "user_attested"
    @State private var message = ""
    @State private var run = ""
    @State private var observed = Date()
    var body: some View {
        LifeEditor(title: "Review criterion", dirty: !evidence.isEmpty || !message.isEmpty || !run.isEmpty, save: {
            _ = try await lifeClient(app).reviewCriterion(criterion.id, .init(status: result, evidence: evidence, sourceKind: source, observedAt: LifeDates.encode(observed), messageId: message.isEmpty ? nil : message, runId: run.isEmpty ? nil : run)); await saved()
        }) {
            Text(criterion.text)
            Picker("Result", selection: $result) { Text("Pass").tag("pass"); Text("Fail").tag("fail") }
            TextField("Evidence", text: $evidence, axis: .vertical)
            Picker("Source", selection: $source) { Text("Your confirmation").tag("user_attested"); Text("Message").tag("message"); Text("Run").tag("run"); Text("Successful tool").tag("tool"); Text("Successful shell test").tag("test") }
            DatePicker("Observed at", selection: $observed)
            TextField("Exact message ID", text: $message).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Exact run ID", text: $run).textInputAutocapitalization(.never).autocorrectionDisabled()
            Text("References must identify your exact response. Model prose cannot establish test evidence; tool/test sources need a persisted successful result. Time is sent in UTC.").font(.callout).foregroundStyle(.secondary)
        }
    }
}
