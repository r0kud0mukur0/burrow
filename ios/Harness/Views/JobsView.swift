import HarnessKit
import SwiftUI

/// Scheduled jobs, today's autonomy budget, and the emergency stop.
struct JobsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.isPresented) private var isPresented
    @State private var status: AutonomyStatus?
    @State private var jobs: [Schedule] = []
    @State private var editing: EditTarget?
    @State private var confirmKill = false
    @State private var busy = false
    @State private var errorText: String?
    @State private var loaded = false
    @State private var loadVersion = 0
    @State private var deleting: Schedule?

    enum EditTarget: Identifiable {
        case new
        case edit(Schedule)
        var id: String { if case .edit(let s) = self { s.id } else { "new" } }
    }

    var body: some View {
        List {
            if let errorText {
                Text(errorText).foregroundStyle(.red)
                Button("Retry") { Task { await load() } }
            }
            statusSection
            Section("Your automations") {
                ForEach(jobs) { job in
                    NavigationLink { JobDetailView(job: job, onChange: { Task { await load() } }) } label: { jobRow(job) }
                        .swipeActions {
                            Button("Delete", role: .destructive) { deleting = job }
                            Button("Edit") { editing = .edit(job) }.tint(HarnessPalette.green)
                        }
                }
                if jobs.isEmpty && loaded && errorText == nil {
                    Text("No automations yet. Add one, or ask Burrow in chat to remind you or check something on a schedule.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Automations")
        .toolbar {
            if isPresented {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let s = status?.autonomy {
                    Menu {
                        Button(s.paused ? "Resume my automations" : "Pause my automations", systemImage: s.paused ? "play" : "pause") {
                            Task { await estop(s.paused ? "resume" : "pause") }
                        }
                        Button("Stop everything", systemImage: "stop.circle", role: .destructive) { confirmKill = true }
                    } label: {
                        Image(systemName: s.paused ? "play.circle" : "pause.circle")
                    }
                    .disabled(busy)
                    .accessibilityLabel("Pause or stop")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button { editing = .new } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New automation")
            }
        }
        .sheet(item: $editing) { target in
            NavigationStack {
                JobEditor(existing: { if case .edit(let s) = target { s } else { nil } }(),
                          onSaved: { Task { await load() } })
            }
        }
        .confirmationDialog("Stop everything?", isPresented: $confirmKill, titleVisibility: .visible) {
            Button("Stop everything", role: .destructive) { Task { await estop("kill") } }
        } message: {
            Text("Cancels every running reply and job, pauses jobs, and stops your sandbox.")
        }
        .refreshable { await load() }
        .onAppear { Task { await load() } }
        .confirmationDialog("Delete automation?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let deleting { Button("Delete automation", role: .destructive) { Task { await delete(deleting) } } }
        }
    }

    @ViewBuilder private var statusSection: some View {
        Section {
            if let s = status?.autonomy {
                AdaptiveTileRow {
                    StatTile(icon: s.paused || s.globalPaused ? "pause.circle" : "bolt.circle",
                             value: s.paused || s.globalPaused ? "Paused" : "Running",
                             caption: "automations",
                             tint: s.paused || s.globalPaused ? .orange : .accentColor)
                    StatTile(icon: "number.circle", value: "\(s.runsToday)/\(s.dailyRuns)", caption: "runs today")
                    StatTile(icon: "gauge.with.dots.needle.33percent", value: compact(s.usedTokensToday), caption: "of \(compact(s.dailyTokens)) daily limit")
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                if s.globalPaused {
                    Label("Paused for everyone by an admin", systemImage: "pause.octagon").font(.callout).foregroundStyle(.orange)
                }
            } else if errorText == nil {
                HarnessProgressView(title: "Loading automations…")
            }
        } footer: {
            if status?.pushConfigured == false {
                Text("Push isn't set up on this server yet; results still appear under the bell in Chats.")
            }
        }
    }

    private func compact(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1_000 ? "\(n / 1_000)k" : "\(n)"
    }

    private func jobRow(_ job: Schedule) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(job.name).font(.headline)
                if job.runningRunId != nil { ProgressView().controlSize(.mini) }
                if job.createdVia == "chat" { Image(systemName: "bubble.left").font(.caption).foregroundStyle(.secondary) }
            }
            Text(job.whenSummary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 8) {
                Text(job.enabled ? "Next: \(shortDate(job.nextRunAt))" : "Paused")
                if let last = job.lastStatus {
                    Text("Last: \(last)\(job.failureStreak > 0 ? " ×\(job.failureStreak)" : "")")
                        .foregroundStyle(last == "failed" ? .red : .secondary)
                }
            }
            .font(.caption)
        }
    }

    private func load() async {
        guard let client = app.client else { return }
        loadVersion += 1
        let version = loadVersion
        do {
            async let s = client.autonomy()
            async let j = client.schedules()
            let result = try await (s, j)
            try Task.checkCancellation()
            guard version == loadVersion, app.client?.credentials == client.credentials else { return }
            (status, jobs) = result
            loaded = true; errorText = nil
        } catch is CancellationError {
            // Navigation can replace this page while its requests are in flight.
        } catch {
            guard !Task.isCancelled, version == loadVersion, app.client?.credentials == client.credentials else { return }
            errorText = error.localizedDescription; app.report(error, from: client)
        }
    }

    private func estop(_ action: String) async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            status = try await client.estop(action)
            jobs = try await client.schedules()
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }

    private func delete(_ job: Schedule) async {
        guard let client = app.client else { return }
        do {
            try await client.deleteSchedule(job.id)
            jobs.removeAll { $0.id == job.id }
        } catch { errorText = error.localizedDescription; app.report(error, from: client) }
    }
}

/// One job: toggle, run now, recent runs.
struct JobDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var job: Schedule
    let onChange: () -> Void
    @State private var runs: [ScheduleRun] = []
    @State private var message: String?
    @State private var editing = false
    @State private var busy = false

    var body: some View {
        List {
            Section {
                Toggle("Enabled", isOn: Binding(get: { job.enabled }, set: { v in Task { await setEnabled(v) } }))
                LabeledContent("When", value: job.whenSummary)
                if !job.upcoming.isEmpty {
                    LabeledContent("Next", value: job.upcoming.prefix(3).map { shortDate($0) }.joined(separator: " · "))
                }
                Text(job.prompt).font(.callout)
            }
            Section {
                Button("Run now", systemImage: "play.fill") { Task { await runNow() } }
                    .disabled(busy || job.runningRunId != nil)
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Recent runs") {
                ForEach(runs) { r in
                    Button {
                        if let c = r.conversationId { app.pendingConversation = c }
                    } label: {
                        HStack {
                            Image(systemName: icon(r.status)).foregroundStyle(r.status == "failed" ? .red : .secondary)
                            VStack(alignment: .leading) {
                                Text("\(shortDate(r.startedAt)) · \(r.status)")
                                Text("\(r.tokens.formatted()) tokens · \(Int(r.seconds.rounded())) s · \(r.trigger)")
                                    .font(.caption).foregroundStyle(.secondary)
                                if let e = r.error { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(r.conversationId == nil)
                }
                if runs.isEmpty { Text("No runs yet.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(job.name)
        .toolbar { Button("Edit") { editing = true } }
        .sheet(isPresented: $editing) {
            NavigationStack {
                JobEditor(existing: job, onSaved: { Task { await reload() } })
            }
        }
        .refreshable { await reload() }
        .task { await reload() }
    }

    private func icon(_ s: String) -> String {
        switch s {
        case "done": "checkmark.circle"
        case "failed": "xmark.circle"
        case "running": "hourglass"
        case "skipped": "forward.circle"
        default: "circle"
        }
    }

    private func reload() async {
        guard let client = app.client else { return }
        do {
            let all = try await client.schedules()
            if let j = all.first(where: { $0.id == job.id }) { job = j }
            runs = try await client.scheduleRuns(job.id)
        } catch { message = error.localizedDescription }
    }

    private func setEnabled(_ v: Bool) async {
        guard let client = app.client else { return }
        do {
            job = try await client.setSchedule(job.id, enabled: v)
            onChange()
        } catch { message = error.localizedDescription; app.report(error, from: client) }
    }

    private func runNow() async {
        guard let client = app.client, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let l = try await client.runSchedule(job.id)
            message = l.status == "started" ? "Started. The result will land in your Inbox." : (l.reason ?? l.status)
            try? await Task.sleep(for: .seconds(1))
            await reload()
            onChange()
        } catch { message = error.localizedDescription }
    }
}

/// "Wed 2026-12-02 21:19 +03" (server preview) -> "Wed 9:19 PM", like the job detail; raw text if unparsable.
func scheduleRunText(_ raw: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    for format in ["EEE yyyy-MM-dd HH:mm xxx", "EEE yyyy-MM-dd HH:mm x", "yyyy-MM-dd HH:mm x"] {
        f.dateFormat = format
        if let d = f.date(from: raw) {
            if d.timeIntervalSinceNow < 6 * 86_400 {
                return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
            }
            return d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
    }
    return raw
}

/// Create or edit a job, with a live preview of the next run times.
struct JobEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let existing: Schedule?
    let onSaved: () -> Void
    @State private var d: ScheduleDraft
    @State private var preview = ""
    @State private var error: String?
    @State private var saving = false
    @State private var discard = false
    @State private var previewError: String?
    @State private var once = Date().addingTimeInterval(3600)
    private let original: ScheduleDraft
    private var dirty: Bool { d != original }

    init(existing: Schedule?, onSaved: @escaping () -> Void) {
        self.existing = existing
        self.onSaved = onSaved
        let initial = existing.map(ScheduleDraft.init) ?? ScheduleDraft(kind: "interval", expr: "24h")
        original = initial
        _d = State(initialValue: initial)
        _once = State(initialValue: existing.flatMap { LifeDates.parse($0.expr) } ?? Date().addingTimeInterval(3600))
    }

    private static let kinds = [("interval", "Repeat regularly"), ("once", "One time"), ("cron", "Custom schedule"), ("rrule", "Calendar rule")]

    private var placeholder: String {
        switch d.kind {
        case "interval": "6h"
        case "once": "2026-12-01T09:00"
        case "rrule": "FREQ=WEEKLY;BYDAY=MO;BYHOUR=8;BYMINUTE=0"
        default: "0 7 * * *"
        }
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $d.name)
                Picker("Repeat", selection: $d.kind) {
                    ForEach(Self.kinds, id: \.0) { Text($0.1).tag($0.0) }
                }
                if d.kind == "interval" {
                    Picker("Repeat every", selection: $d.expr) {
                        Text("Hour").tag("1h"); Text("6 hours").tag("6h"); Text("12 hours").tag("12h")
                        Text("Day").tag("24h"); Text("Week").tag("7d")
                        if !["1h", "6h", "12h", "24h", "7d"].contains(d.expr) { Text("Custom: \(d.expr)").tag(d.expr) }
                    }
                } else if d.kind == "once", LifeDates.parse(d.expr) != nil {
                    DatePicker("When", selection: $once).onChange(of: once) { _, value in d.expr = LifeDates.encode(value) }
                    Text("Shown in this iPhone’s time zone.").font(.footnote).foregroundStyle(.secondary)
                } else if d.kind == "once" {
                    LabeledContent("Scheduled time", value: "\(d.expr) (\(d.tz))")
                }
                DisclosureGroup(d.kind == "cron" || d.kind == "rrule" ? "Custom schedule" : "More schedule options") {
                    TextField("Schedule expression", text: $d.expr, prompt: Text(placeholder))
                        .accessibilityLabel("Schedule expression")
                        .textInputAutocapitalization(.never).autocorrectionDisabled().fontDesign(.monospaced)
                    TextField("Time zone", text: $d.tz).accessibilityLabel("Time zone")
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            } footer: {
                if !preview.isEmpty { Text("Next runs: \(preview)") }
                if let previewError { Text(previewError).foregroundStyle(.red) }
            }
            Section("What should Burrow do each time?") {
                TextField("e.g. Check the weather in Kuwait City and tell me if I need a jacket.", text: $d.prompt,
                          axis: .vertical)
                    .lineLimit(4...10)
                Toggle("Notify my phone", isOn: $d.notify)
            }
            Section {
                DisclosureGroup("Advanced limits") {
                numberField("Max steps", $d.maxSteps)
                numberField("Max reply length", $d.maxTokens)
                numberField("Max seconds", $d.maxSeconds)
                Text("Leave blank to use your server's limits.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .disabled(saving)
        .interactiveDismissDisabled(dirty || saving)
        .navigationTitle(existing == nil ? "New automation" : "Edit automation")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { if dirty { discard = true } else { dismiss() } }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button(existing == nil ? "Add" : "Save") { Task { await save() } }
                    .disabled(saving || d.name.trimmingCharacters(in: .whitespaces).isEmpty
                              || d.prompt.trimmingCharacters(in: .whitespaces).isEmpty || d.expr.isEmpty)
            }
        }
        .task(id: "\(d.kind)|\(d.expr)|\(d.tz)") { await updatePreview() }
        .onChange(of: d.kind) { _, kind in
            switch kind {
            case "interval": d.expr = "24h"
            case "once": d.expr = LifeDates.encode(once)
            case "cron": d.expr = "0 7 * * *"
            default: d.expr = "FREQ=WEEKLY;BYDAY=MO;BYHOUR=8;BYMINUTE=0"
            }
        }
        .confirmationDialog("Discard changes?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
        }
        .dismissKeyboardToolbar()
    }

    private func numberField(_ title: String, _ value: Binding<Int?>) -> some View {
        TextField(title, text: Binding(get: { value.wrappedValue.map(String.init) ?? "" },
                                       set: { value.wrappedValue = Int($0.filter(\.isNumber)) }))
            .keyboardType(.numberPad)
    }

    private func updatePreview() async {
        try? await Task.sleep(for: .milliseconds(400))
        guard !Task.isCancelled, let client = app.client, !d.expr.isEmpty else { preview = ""; return }
        do {
            let result = try await client.previewSchedule(kind: d.kind, expr: d.expr, tz: d.tz)
            guard !Task.isCancelled else { return }
            preview = result.nextLocal.prefix(3).map(scheduleRunText).joined(separator: " · ")
            previewError = nil
        } catch {
            guard !Task.isCancelled else { return }
            preview = ""
            previewError = error.localizedDescription
        }
    }

    private func save() async {
        guard let client = app.client else { return }
        saving = true
        defer { saving = false }
        do {
            if let existing { _ = try await client.updateSchedule(existing.id, d) } else { _ = try await client.createSchedule(d) }
            onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Admin-only controls that pause, resume or stop automations for every user.
struct AdminAutomationsView: View {
    @Environment(AppModel.self) private var app
    @State private var busy = false
    @State private var confirmKill = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Button("Pause everyone's automations", systemImage: "pause.circle") { Task { await run("pause") } }
                Button("Resume everyone's automations", systemImage: "play.circle") { Task { await run("resume") } }
                Button("Stop all runs now", systemImage: "xmark.octagon", role: .destructive) { confirmKill = true }
            } footer: {
                Text("Affects every user on this server. Users see that an admin paused their automations.")
            }
            .disabled(busy)
            if let message { Section { Text(message).foregroundStyle(.secondary) } }
        }
        .navigationTitle("Automations for everyone")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Stop every run for every user?", isPresented: $confirmKill, titleVisibility: .visible) {
            Button("Stop all runs", role: .destructive) { Task { await run("kill") } }
        }
    }

    private func run(_ action: String) async {
        guard let client = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.adminEstop(action)
            message = ["pause": "Paused for everyone.", "resume": "Resumed for everyone.", "kill": "Stopped all runs and paused automations."][action]
        } catch { message = error.localizedDescription; app.report(error, from: client) }
    }
}
