import SwiftUI
import HarnessKit

/// Skills grouped by tool (Stripe, Twilio ...): on everywhere, or only in
/// chosen projects. Suggestions appear when a project chat used a tool that
/// is off there.
struct SkillGroupsView: View {
    @Environment(AppModel.self) private var app
    @State private var groups: [SkillGroup] = []
    @State private var ungrouped = 0
    @State private var suggestions: [SkillGroupSuggestion] = []
    @State private var projects: [Project] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var errorText: String?
    @State private var choosing: SkillGroup?

    var body: some View {
        List {
            if let errorText { Text(errorText).foregroundStyle(.red) }
            Section {
                Button { Task { await autoGroup() } } label: { Label("Group skills by tool", systemImage: "square.stack.3d.up") }
                    .disabled(busy)
            } footer: {
                Text("Turn a group off to keep its skills out of chats, then on for the projects that use that tool. When a project chat mentions a tool that is off there, Burrow suggests turning it on.")
            }
            if !suggestions.isEmpty {
                Section("Suggested") {
                    ForEach(suggestions) { s in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(s.groupName) for \(s.projectName)").font(.headline)
                            Text(s.reason).font(.callout).foregroundStyle(.secondary)
                            HStack {
                                Button("Turn on \(s.skills) skills") { Task { await decide(s, accept: true) } }.buttonStyle(.borderedProminent)
                                Button("Dismiss") { Task { await decide(s, accept: false) } }.buttonStyle(.bordered)
                            }
                            .disabled(busy)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            Section {
                if loaded && groups.isEmpty { Text("No groups yet. Tap Group skills by tool to sort your skills.").foregroundStyle(.secondary) }
                ForEach(groups) { g in
                    DisclosureGroup {
                        Text(g.skillNames.isEmpty ? "No skills" : g.skillNames.joined(separator: ", ")).font(.callout)
                        Text("Suggested when a chat mentions: \(g.keywords.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
                        if g.everywhere {
                            Button("Turn off") { Task { await set(g, everywhere: false, projects: []) } }
                        } else {
                            Button("Turn on everywhere") { Task { await set(g, everywhere: true, projects: []) } }
                        }
                        Button("Choose projects") { choosing = g }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(g.name)
                            Text("\(g.skills) skills · \(whereOn(g))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(busy)
                }
            } header: { Text("Groups") } footer: {
                if ungrouped > 0 { Text("\(ungrouped) skills aren’t tied to one tool and stay on everywhere.") }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Tool groups")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .sheet(item: $choosing) { g in
            NavigationStack { ProjectChooser(group: g, projects: projects) { ids in Task { await set(g, everywhere: false, projects: ids) } } }
        }
    }

    private func whereOn(_ g: SkillGroup) -> String {
        if g.everywhere { return "On everywhere" }
        if g.projectIds.isEmpty { return "Off everywhere" }
        let names = g.projectIds.map { id in projects.first { $0.id == id }?.name ?? "a project" }
        return "On in \(names.joined(separator: ", "))"
    }

    private func load() async {
        guard let client = app.client else { return }
        do {
            async let list = client.skillGroups()
            async let pending = client.skillGroupSuggestions()
            async let page = client.projects(limit: 200)
            let l = try await list
            groups = l.data; ungrouped = l.ungrouped
            suggestions = try await pending
            projects = (try? await page.data) ?? []
            errorText = nil
        } catch { errorText = error.localizedDescription }
        loaded = true
    }

    private func run(_ work: (HarnessClient) async throws -> Void) async {
        guard let client = app.client else { return }
        busy = true; defer { busy = false }
        do { try await work(client); await load() } catch { errorText = error.localizedDescription }
    }

    private func autoGroup() async { await run { _ = try await $0.autoGroupSkills() } }
    private func set(_ g: SkillGroup, everywhere: Bool, projects ids: [String]) async {
        await run { _ = try await $0.setSkillGroup(g.key, everywhere: everywhere, projectIds: ids, name: g.name) }
    }
    private func decide(_ s: SkillGroupSuggestion, accept: Bool) async { await run { _ = try await $0.decideSkillGroupSuggestion(s.id, accept: accept) } }
}

private struct ProjectChooser: View {
    @Environment(\.dismiss) private var dismiss
    let group: SkillGroup
    let projects: [Project]
    let save: ([String]) -> Void
    @State private var picked: Set<String>

    init(group: SkillGroup, projects: [Project], save: @escaping ([String]) -> Void) {
        self.group = group; self.projects = projects; self.save = save
        _picked = State(initialValue: group.everywhere ? [] : Set(group.projectIds))
    }

    var body: some View {
        List {
            Section {
                ForEach(projects) { p in
                    Button { if picked.contains(p.id) { picked.remove(p.id) } else { picked.insert(p.id) } } label: {
                        HStack { Text(p.name).foregroundStyle(.primary); Spacer(); if picked.contains(p.id) { Image(systemName: "checkmark").foregroundStyle(.tint) } }
                    }
                }
            } footer: { Text("\(group.name) skills are used only in the projects you tick, and stay out of every other chat.") }
        }
        .navigationTitle(group.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save(projects.map(\.id).filter(picked.contains)); dismiss() } }
        }
    }
}
