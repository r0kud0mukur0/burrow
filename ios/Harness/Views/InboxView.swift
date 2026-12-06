import HarnessKit
import SwiftUI

/// Results of scheduled jobs and other notices. Tapping one opens the conversation it ran in.
struct InboxView: View {
    var showsDone = true
    @Environment(\.isPresented) private var isPresented
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var items: [InboxItem] = []
    @State private var nextBefore: String?
    @State private var loaded = false
    @State private var showGroups = false

    var body: some View {
        List {
            ForEach(items) { item in
                Button { Task { await open(item) } } label: { row(item) }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Delete", role: .destructive) { Task { await delete(item) } }
                        Button(item.isUnread ? "Read" : "Unread") { Task { await mark(item, read: item.isUnread) } }
                            .tint(HarnessPalette.green)
                    }
            }
            if nextBefore != nil {
                Button("Load more") { Task { await load(more: true) } }
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone && isPresented { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            ToolbarItem(placement: .primaryAction) {
                Button("Read all") { Task { await readAll() } }.disabled(app.unreadCount == 0)
            }
        }
        .overlay {
            if loaded && items.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "tray",
                                       description: Text("Results of your automations show up here."))
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .sheet(isPresented: $showGroups) { NavigationStack { SkillGroupsView() } }
    }

    private func row(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if item.isUnread { Circle().fill(Color.accentColor).frame(width: 8, height: 8) }
                if item.isFailure { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                Text(item.title).font(.headline.weight(item.isUnread ? .semibold : .regular)).lineLimit(2)
                Spacer()
                Text(shortDate(item.createdAt)).font(.caption).foregroundStyle(.secondary)
            }
            Text(item.body).font(.callout).foregroundStyle(.secondary).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 4)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.isUnread ? "Unread" : "")
    }

    private func load(more: Bool = false) async {
        guard let client = app.client else { return }
        do {
            let page = try await client.inbox(before: more ? nextBefore : nil)
            items = more ? items + page.data : page.data
            nextBefore = page.nextBefore
            app.setUnread(page.unreadCount)
        } catch { app.report(error, from: client) }
        loaded = true
    }

    private func open(_ item: InboxItem) async {
        if item.isUnread { await mark(item, read: true) }
        if item.kind == "skill_suggestion" {
            // Accept or dismiss it on the Tool groups screen.
            showGroups = true
        } else if let c = item.conversationId {
            app.pendingConversation = c
            dismiss()
        } else if let i = item.importId {
            dismiss()
            await app.openImport(i)
        }
    }

    private func mark(_ item: InboxItem, read: Bool) async {
        guard let client = app.client else { return }
        do {
            let n = try await client.markInbox(item.id, read: read)
            if let i = items.firstIndex(of: item) { items[i].readAt = read ? ISO8601DateFormatter().string(from: .now) : nil }
            app.setUnread(n)
        } catch { app.report(error, from: client) }
    }

    private func readAll() async {
        guard let client = app.client else { return }
        do {
            try await client.markAllInboxRead()
            await load()
        } catch { app.report(error, from: client) }
    }

    private func delete(_ item: InboxItem) async {
        guard let client = app.client else { return }
        do {
            try await client.deleteInboxItem(item.id)
            items.removeAll { $0.id == item.id }
            await app.refreshUnread()
        } catch { app.report(error, from: client) }
    }
}

/// "14:05" today, "Mon 14:05" this week, else a short date. Accepts RFC 3339 with or without fractions.
func shortDate(_ iso: String?) -> String {
    guard let iso, let d = parseISO(iso) else { return "" }
    let cal = Calendar.current
    if cal.isDateInToday(d) { return d.formatted(date: .omitted, time: .shortened) }
    if let days = cal.dateComponents([.day], from: d, to: .now).day, abs(days) < 6 {
        return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
    return d.formatted(date: .abbreviated, time: .shortened)
}

func parseISO(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: s)
}
