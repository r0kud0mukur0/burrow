import HarnessKit
import SwiftUI

struct ChatView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(RemoteModel.self) private var remote
    @Environment(LiveConnectionLifetime.self) private var connectionLifetime
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var sendIconSize = 32
    @State private var vm: ChatViewModel
    @FocusState private var composerFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activityStartedAt = Date.now
    @State private var commandSheet: String?
    @State private var workspacePanel: String?
    @State private var editing: Message?
    @State private var editText = ""
    @State private var followsLatest = true
    @State private var isAtBottom = true
    @State private var userScrolling = false
    @State private var prompts: [Prompt] = []
    @State private var promptsLoaded = false
    @State private var scrollPosition = ScrollPosition(edge: .bottom)
    @AppStorage("aiDisclosureAccepted") private var aiDisclosureAccepted = false
    @State private var showAIDisclosure = false
    @State private var archiveBusy = false
    let onTitle: (String) -> Void

    init(conversationId: String, onTitle: @escaping (String) -> Void) {
        _vm = State(initialValue: ChatViewModel(conversationId: conversationId))
        self.onTitle = onTitle
    }

    var body: some View {
        chatLayout
        .onChange(of: vm.isStreaming) { _, working in
            if working { activityStartedAt = .now }
        }
        .onChange(of: remote.runStarts[vm.conversationId]) { _, _ in
            if let c = app.client { Task { await vm.attach(client: c) } }
        }
        .onChange(of: remote.conversationsVersion) { _, _ in
            if let c = app.client { Task { await vm.attach(client: c) } }
        }
        .navigationTitle(vm.title)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(ChatWorkspacePresentation(conversationId: vm.conversationId, panel: $workspacePanel))
        .toolbar {
            if horizontalSizeClass != .compact {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ForEach([("Files", "folder"), ("Terminal", "terminal"), ("Browser", "globe")], id: \.0) { title, symbol in
                    Button { workspacePanel = workspacePanel == title ? nil : title } label: { Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(workspacePanel == title ? HarnessPalette.accent : .secondary) }
                        .accessibilityLabel(title)
                }
            }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Section("This chat") {
                        Button("Artifacts", systemImage: "square.stack") { commandSheet = "chat-artifacts" }
                        if vm.ownerId == nil || vm.ownerId == app.user?.id {
                            Button("Knowledge", systemImage: "book") { commandSheet = "chat-knowledge" }
                            Button(vm.archived ? "Restore chat" : "Archive chat", systemImage: "archivebox") {
                                guard let client = app.client else { return }
                                archiveBusy = true
                                Task {
                                    defer { archiveBusy = false }
                                    do {
                                        _ = try await client.archiveConversation(vm.conversationId, archived: !vm.archived)
                                            guard app.client?.credentials == client.credentials else { return }
                                        onTitle(vm.title)
                                        dismiss()
                                    } catch { vm.error = error.localizedDescription }
                                }
                            }.disabled(archiveBusy)
                        }
                    }
                    Section("Panels") {
                        ForEach(["Changes", "Browser", "Files", "Terminal", "Background tasks", "Quick notes"], id: \.self) { title in
                            Button(title) { workspacePanel = workspacePanel == title ? nil : title }
                        }
                    }
                } label: { Label("Chat options", systemImage: horizontalSizeClass == .compact ? "ellipsis.circle" : "sidebar.right").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44) }
            }
        }
        .toolbarBackground(HarnessPalette.canvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .background(HarnessPalette.canvas)

        .sheet(item: $editing) { message in
            MessageEditSheet(text: $editText, canSend: vm.canSend && app.client != nil) {
                guard let client = app.client else { return false }
                return vm.edit(message, to: editText, client: client)
            }
        }
        .onAppear {
            // Compact split-view transitions replace the hosting task while opening a chat.
            // Let the initial read finish so the composer receives its model and messages.
            Task { if let c = app.client { await vm.load(client: c, report: { app.report($0, from: c) }) } }
        }
        .sheet(isPresented: Binding(get: { commandSheet != nil }, set: { if !$0 { commandSheet = nil } })) {
            NavigationStack {
                commandDestination
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { commandSheet = nil } } }
            }
        }
        .onDisappear { vm.disconnect() }
        .onChange(of: connectionLifetime.enabled) { _, enabled in
            if !enabled { vm.suspendForBackground() }
            else if let c = app.client { vm.resumeIfNeeded(client: c) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, let c = app.client { vm.resumeIfNeeded(client: c) }
        }
    }

    // Keep the composer outside scroll safe-area preferences. In the iOS 26
    // watchdog reports the main thread is cycling through hosting environment updates.
    private var chatLayout: some View {
        VStack(spacing: 0) {
            if remote.session(for: vm.conversationId) != nil {
                RemoteSessionBar(conversationId: vm.conversationId)
            }
            if vm.messages.isEmpty {
                // An empty chat has no scroll position to maintain. Do not attach
                // bottom anchoring or a two-way ScrollPosition during its first layout.
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) { messageRows }
                        .padding().frame(maxWidth: 760).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .contentShape(Rectangle())
                .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            } else {
                transcript
            }
            RemoteApprovalCards(conversationId: vm.conversationId)
            composer
        }
        .background(HarnessPalette.canvas)
    }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) { messageRows }
                .padding().frame(maxWidth: 760).frame(maxWidth: .infinity)
        }
            .scrollDismissesKeyboard(.interactively)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            .scrollPosition($scrollPosition)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            // Keep the real scroll edge anchored as lazy row heights change;
            // a user reading earlier messages keeps their current position.
            .defaultScrollAnchor(followsLatest ? .bottom : nil, for: .sizeChanges)
            .onScrollPhaseChange { previous, phase in
                userScrolling = phase == .interacting || phase == .decelerating
                if phase == .interacting { followsLatest = false }
                if phase == .idle && (previous == .interacting || previous == .decelerating) {
                    followsLatest = isAtBottom
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                // visibleRect includes the navigation safe-area adjustment that
                // containerSize omits on iOS, including after keyboard changes.
                geometry.visibleRect.maxY >= geometry.contentSize.height - 40
            } action: { _, atBottom in
                // Observe only the boundary. Scrolling again from geometry changes can
                // feed back into lazy row measurement and monopolize the UI thread.
                isAtBottom = atBottom
                if atBottom || userScrolling { followsLatest = atBottom }
            }
            .overlay(alignment: .bottom) {
                if !isAtBottom {
                    Button("Jump to latest", systemImage: "arrow.down") {
                        followsLatest = true
                        scrollPosition.scrollTo(edge: .bottom)
                    }
                    .buttonStyle(.borderedProminent).foregroundStyle(HarnessPalette.onAccent)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("jump-to-latest")
                    .padding(.bottom, 8)
                }
            }
            .clipped()
    }

    @ViewBuilder private var messageRows: some View {
    if vm.isLoading && vm.messages.isEmpty { HarnessProgressView(title: "Loading chat…") }
    if !vm.isLoading && vm.messages.isEmpty && vm.error == nil {
        VStack(spacing: 12) {
            Text("Start a conversation").font(.title2.weight(.semibold))
            Text("Your chats stay in sync across devices.").foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity).padding(.vertical, 40)
    }
    ForEach(vm.messages) { m in
        MessageRow(
            message: m,
            thinkingSeconds: vm.thinkingSeconds[m.id],
            tools: vm.tools[m.id] ?? m.toolCalls.enumerated().map { index, call in
                ToolActivity(id: call.id ?? "stored-\(index)", name: call.name ?? "tool", summary: "", done: true, ok: call.ok != false, parentCallId: call.parentCallId, status: call.status ?? "completed", output: call.preview ?? "")
            },
            subagents: vm.subagents[m.id] ?? [],
            busy: vm.isStreaming || vm.isLoading || vm.reconnectNeeded,
            onSwitch: { offset in
                Task { if let c = app.client { await vm.switchSibling(of: m, by: offset, client: c) } }
            },
            onRegenerate: { if let c = app.client { vm.regenerate(m, client: c) } },
            onEdit: { editText = vm.recoveryEdit?.id == m.id ? vm.recoveryEditText : m.content; editing = m }
        )
        .id(m.id)
        ForEach(vm.cardsByMessage[m.id] ?? []) { card in
            LearnedCardView(card: card) { what in
                Task { if let c = app.client { await vm.decide(card, what, client: c) } }
            }
        }
    }
    if vm.queued {
        Label("Waiting for the model…", systemImage: "hourglass").foregroundStyle(.secondary)
    }
    if let e = vm.error {
        Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
    }
    if let n = vm.notice {
        Label(n, systemImage: "text.badge.checkmark").foregroundStyle(.secondary).font(.footnote)
    }
    if vm.reconnectNeeded {
        Button("Reconnect to this chat", systemImage: "arrow.clockwise") {
            Task {
                guard let c = app.client else { return }
                await app.refreshConnectionRoute(force: true)
                guard app.client?.credentials == c.credentials else { return }
                await vm.load(client: c, report: { app.report($0, from: c) })
            }
        }.disabled(vm.isLoading).frame(minHeight: 44)
        Text("Checks the existing server run without sending your message again.").font(.footnote).foregroundStyle(.secondary)
    }
    if let m = vm.recoveryEdit, !vm.isStreaming && !vm.reconnectNeeded {
        Button("Review saved edit") { editText = vm.recoveryEditText; editing = m }.frame(minHeight: 44)
    }
    if vm.hasUnconfirmedRequest && !vm.reconnectNeeded {
        Text("Your last request could not be confirmed. Review the chat before continuing. Sending the same text, attachments and model again safely reuses that request.")
            .font(.footnote).foregroundStyle(.secondary)
    }
    }

    private let chatCommands: [(String, String)] = [
        ("new", "Start a new chat"), ("chats", "Return to your conversations"),
        ("model", "Choose your model"), ("projects", "Browse projects"),
        ("connectors", "Connect your apps"), ("artifacts", "Documents, boards and sheets"),
        ("knowledge", "Reference documents"),
        ("notes", "Quick notes"), ("jobs", "Scheduled work"),
        ("inbox", "Notifications"), ("cancel", "Stop the current reply"),
        ("settings", "Account and preferences"), ("help", "Explore Personal")
    ]
    private var builtInMatches: [(String, String)] {
        guard vm.draft.hasPrefix("/"), let q = slashQuery(vm.draft), !vm.draft.contains(where: { $0.isWhitespace }) else { return [] }
        return chatCommands.filter { $0.0.hasPrefix(q) || $0.1.localizedCaseInsensitiveContains(q) }
    }
    private func runCommand(_ command: String) {
        vm.draft = ""
        switch command {
        case "chats": dismiss()
        case "new": app.requestNewChat = true; dismiss()
        case "cancel": if let c = app.client { vm.stop(client: c) }
        default: commandSheet = command
        }
    }
    @ViewBuilder private var commandDestination: some View {
        switch commandSheet {
        case "model": ModelPickerSheet(current: vm.model) { vm.model = $0; commandSheet = nil }
        case "chat-artifacts": ScopedArtifactsView(scope: .chat(vm.conversationId))
        case "chat-knowledge": ContextKnowledgeView(owner: .chat(vm.conversationId))
        case "projects": ProjectsView()
        case "connectors": MCPHomeView()
        case "artifacts": ArtifactListView()
        case "knowledge": KnowledgeListView()
        case "notes": CapturesView()
        case "jobs": JobsView()
        case "inbox": InboxView()
        case "settings": SettingsView()
        default: WorkspaceHubView()
        }
    }

    private var slashMatches: [Prompt] {
        guard let q = slashQuery(vm.draft) else { return [] }
        return matchingPrompts(prompts, q)
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if vm.reconnectNeeded {
                Label("Connection interrupted. Reconnect to check progress.", systemImage: "wifi.exclamationmark")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
            } else if vm.isStreaming {
                let waitingForAnswer = remote.approvals(for: vm.conversationId).contains { $0.isQuestion }
                HStack(spacing: 8) {
                    if reduceMotion || waitingForAnswer { Image(systemName: "hourglass") }
                    else { ProgressView().controlSize(.small).accessibilityHidden(true) }
                    Text(waitingForAnswer ? "Waiting for your answer" : vm.activityLabel)
                    Spacer(minLength: 8)
                    let start = min(LifeDates.parse(vm.activeReply?.createdAt) ?? activityStartedAt, Date.now)
                    Text(start, style: .timer).monospacedDigit().fixedSize()
                        .accessibilityLabel("Elapsed time")
                        .accessibilityValue(Text(start, style: .timer))
                }
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("Chat work status")
            }
            if !vm.queuedMessages.isEmpty {
                ScrollView { VStack(alignment: .leading, spacing: 6) {
                    Text("\(vm.queuedMessages.count) queued · read between steps").font(.caption).foregroundStyle(.secondary)
                    ForEach(vm.queuedMessages) { item in
                        HStack {
                            Text(item.content).font(.callout).lineLimit(3)
                            Spacer()
                            Button { Task { if let c = app.client { await vm.removeQueued(item.id, client: c) } } } label: {
                                Image(systemName: "xmark")
                            }.buttonStyle(HarnessQuietButtonStyle()).accessibilityLabel("Remove queued message")
                        }
                    }
                    if !vm.isStreaming { Button("Run queued messages") { Task { if let c = app.client { await vm.resumeQueued(client: c) } } } }
                }.padding(.horizontal) }.frame(height: min(CGFloat(vm.queuedMessages.count) * 66 + 40, 170))
            }
            PendingAttachmentsRow(vm: vm)
            if vm.hasFailedAttachments {
                Text("An attachment failed. Remove it or attach it again before sending.")
                    .font(.footnote).foregroundStyle(.red).padding(.horizontal)
            }
            if !builtInMatches.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(builtInMatches, id: \.0) { command in
                            Button { runCommand(command.0) } label: {
                                HStack { Text("/" + command.0).font(.callout.monospaced().bold()); Text(command.1).font(.callout).foregroundStyle(.secondary); Spacer() }
                                    .frame(minHeight: 44).padding(.horizontal, 12).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxHeight: 220).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal)
            }
            if !slashMatches.isEmpty {
                SlashSuggestions(prompts: slashMatches) { p in vm.draft = applySlash(vm.draft, p) }
            }
            composerRow
        }
        .padding(.vertical, 8)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(HarnessPalette.canvas)
        .onChange(of: vm.draft) { _, d in
            if !promptsLoaded, slashQuery(d) != nil {
                promptsLoaded = true
                Task { if let c = app.client { prompts = (try? await c.prompts()) ?? [] } }
            }
        }
    }

    private func sendOrDisclose() {
        guard aiDisclosureAccepted else { showAIDisclosure = true; return }
        if let c = app.client { vm.send(client: c, onTitle: onTitle) }
    }

    /// The offered models, plus the chat's current model when it came from the full list.
    private var composerModels: [ModelInfo] {
        guard !vm.model.isEmpty, !app.models.contains(where: { $0.id == vm.model }) else { return app.models }
        return app.models + [app.modelInfo(for: vm.model) ?? ModelInfo(id: vm.model)]
    }
    private var modelGroups: [ModelGroup] { ModelCatalog.groups(composerModels, current: vm.model) }
    /// The family name only: the effort menu beside it shows the effort.
    private var activeModelName: String { vm.model.isEmpty ? "Default model" : (app.modelInfo(for: vm.model) ?? ModelInfo(id: vm.model)).displayName }
    /// Effort variants of the current model; empty when it has none.
    private var effortChoices: [ModelInfo] { ModelCatalog.effortChoices(for: vm.model, in: composerModels + (app.allModels ?? [])) }
    private var activeEffort: String { (effortChoices.first { $0.id == vm.model } ?? ModelInfo(id: vm.model)).effortName }
    private var composerRow: some View {
        VStack(spacing: 4) {
            TextField("Message Burrow", text: $vm.draft, axis: .vertical)
                .focused($composerFocused)
                .accessibilityLabel("Message").disabled(vm.awaitingAcceptance)
                .lineLimit(1...8).padding(.horizontal, 12).padding(.top, 10)
            let controlsLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 4))
            controlsLayout {
                HStack(spacing: 4) {
                AttachMenu(vm: vm)
                Menu {
                    Button { if let c = app.client { Task { await vm.setMode("build", client: c) } } } label: { MenuChoice(title: "Build — run tools and make changes", selected: vm.mode != "plan") }
                    Button { if let c = app.client { Task { await vm.setMode("plan", client: c) } } } label: { MenuChoice(title: "Plan — outline only, no tools", selected: vm.mode == "plan") }
                } label: { Text(vm.mode == "plan" ? "Plan" : "Build").font(.caption).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Chat mode").accessibilityValue(vm.mode == "plan" ? "Plan" : "Build").disabled(vm.isStreaming || vm.isLoading || vm.modeBusy || (vm.ownerId != nil && vm.ownerId != app.user?.id))
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                HStack(spacing: 4) {
                Menu {
                    ForEach(modelGroups) { group in
                        Section(group.name) {
                            ForEach(group.rows) { row in
                                Button { vm.model = row.id } label: { MenuChoice(title: row.name, selected: row.selected) }
                            }
                        }
                    }
                    Section {
                        Button("More Models…", systemImage: "magnifyingglass") { commandSheet = "model" }
                    }
                } label: { Text(activeModelName).font(.caption).lineLimit(1).truncationMode(.middle).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("Model").accessibilityValue(activeModelName)
                if !effortChoices.isEmpty {
                    Menu {
                        ForEach(effortChoices) { model in
                            Button { vm.model = model.id } label: { MenuChoice(title: model.effortName, selected: model.id == vm.model) }
                        }
                    } label: { Label(activeEffort, systemImage: "chevron.down").font(.caption).lineLimit(1).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
                        .accessibilityLabel("Effort").accessibilityValue(activeEffort)
                }
                if vm.isStreaming {
                    Button { if let c = app.client { vm.stop(client: c) } } label: { Image(systemName: "stop").font(.body).frame(minWidth: 44, minHeight: 44) }.accessibilityLabel("Stop").buttonStyle(HarnessQuietButtonStyle())
                }
                Button { sendOrDisclose() } label: {
                    Image(systemName: vm.isStreaming ? "text.badge.plus" : "arrow.up")
                        .font(.body.weight(.semibold)).foregroundStyle(HarnessPalette.onAccent)
                        .frame(width: sendIconSize, height: sendIconSize).background(HarnessPalette.accent, in: Circle())
                        .frame(width: max(44, sendIconSize), height: max(44, sendIconSize)).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(vm.isStreaming ? "Queue message" : "Send").disabled(vm.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(vm.canSend || vm.canQueue))
                }
            }.fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
        }
        .alert("Before your first message", isPresented: $showAIDisclosure) {
            Button("Continue") { aiDisclosureAccepted = true; sendOrDisclose() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(PrivacyText.aiDisclosure)
        }
        .background(HarnessPalette.sidebar, in: RoundedRectangle(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
            .padding(.horizontal)
    }

}

struct MessageEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var text: String
    let canSend: Bool
    let onSend: () -> Bool
    @State private var initialText: String
    @State private var confirmDiscard = false
    @State private var sendFailed = false
    @FocusState private var focused: Bool

    init(text: Binding<String>, canSend: Bool, onSend: @escaping () -> Bool) {
        _text = text; self.canSend = canSend; self.onSend = onSend
        _initialText = State(initialValue: text.wrappedValue)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(dynamicTypeSize.isAccessibilitySize ? "Original kept." : "Sends a new branch. Your original message stays available.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $text)
                    .font(.body).focused($focused)
                    .accessibilityLabel("Edited message")
                    .scrollContentBackground(.hidden)
                    .padding(HarnessShape.inset)
                    .background(HarnessPalette.sidebar, in: RoundedRectangle(cornerRadius: HarnessShape.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: HarnessShape.controlRadius).strokeBorder(.primary.opacity(0.12)))
                if sendFailed {
                    Text("This edit could not start. Your text is kept here; close the editor to check the chat’s status.")
                        .font(.callout).foregroundStyle(.red)
                }
            }
            .padding()
            .navigationTitle("Edit message").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if text != initialText { confirmDiscard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { if onSend() { dismiss() } else { sendFailed = true } }
                        .disabled(!canSend || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .alert("Discard your changes?", isPresented: $confirmDiscard) {
                Button("Discard changes", role: .destructive) { text = initialText; dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(text != initialText)
        .task { focused = true }
    }
}

// A closed inspector still installs a hosting hierarchy. iPhone uses only a
// sheet, so do not install the desktop inspector there at all.
private struct ChatWorkspacePresentation: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    let conversationId: String
    @Binding var panel: String?

    private var isPresented: Binding<Bool> {
        Binding(get: { panel != nil }, set: { if !$0 { panel = nil } })
    }

    private var workspace: some View {
        NavigationStack {
            if let panel {
                ChatWorkspaceView(conversationId: conversationId, panel: panel)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Close") { self.panel = nil } } }
            }
        }
    }

    func body(content: Content) -> some View {
        if sizeClass == .compact {
            content.sheet(isPresented: isPresented) {
                workspace.presentationDetents([.large])
            }
        } else {
            content.inspector(isPresented: isPresented) {
                if panel != nil { workspace.inspectorColumnWidth(min: 300, ideal: 420, max: 620) }
            }
        }
    }
}

/// A menu row that shows a checkmark on the current choice.
private struct MenuChoice: View {
    let title: String
    let selected: Bool
    var body: some View {
        if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

private struct MessageRow: View {
    let message: Message
    let thinkingSeconds: Double?
    let tools: [ToolActivity]
    let subagents: [SubagentActivity]
    let busy: Bool
    let onSwitch: (Int) -> Void
    let onRegenerate: () -> Void
    let onEdit: () -> Void
    @State private var showThinking = false
    @State private var showFeedback = false
    @State private var showAdvisor = false

    var body: some View {
        if message.role == "user" {
            VStack(alignment: .trailing, spacing: 4) {
                if let atts = message.attachments, !atts.isEmpty {
                    SentAttachmentsRow(attachments: atts)
                }
                HStack {
                    Spacer(minLength: 40)
                    Text(message.content)
                        .padding(12)
                        .background(HarnessPalette.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                        .textSelection(.enabled)
                }
                siblingSwitcher
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content; HarnessHaptics.result(.success) }
                if !busy { Button("Edit", systemImage: "pencil", action: onEdit) }
            }
            .accessibilityActions {
                Button("Copy") { UIPasteboard.general.string = message.content; HarnessHaptics.result(.success) }
                if !busy { Button("Edit", action: onEdit) }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if let t = message.thinking, !t.isEmpty {
                    DisclosureGroup(isExpanded: $showThinking) {
                        Text(t).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    } label: {
                        Text(thinkingLabel).font(.callout).foregroundStyle(.secondary)
                    }
                }
                ForEach(tools) { t in
                    Label(t.label, systemImage: t.done ? (t.ok ? "checkmark.circle" : "xmark.circle") : "magnifyingglass")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !t.output.isEmpty { ToolOutputView(output: t.output, running: !t.done) }
                }
                if !subagents.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(subagents) { s in
                            NavigationLink {
                                ChatView(conversationId: s.conversationId, onTitle: { _ in })
                            } label: {
                                SubagentRow(subagent: s)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 2) }
                }
                HarnessMessageText(content: message.content)
                    .font(.system(.body, design: .serif))
                    .textSelection(.enabled)
                if message.status == "cancelled" {
                    Text("Stopped").font(.caption).foregroundStyle(.secondary)
                }
                if message.status == "failed" {
                    Text("Failed").font(.caption).foregroundStyle(.red)
                }
                if let sources = message.sources, !sources.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(sources, id: \.key) { s in
                            if s.isFile {
                                FileSourceView(source: s)
                            } else if let raw = s.url, let url = URL(string: raw) {
                                Link(s.title?.isEmpty == false ? s.title! : (url.host() ?? raw), destination: url)
                                    .font(.caption)
                                    .frame(minHeight: 44, alignment: .leading)
                            }
                        }
                    }
                }
                siblingSwitcher
                if message.status == "done" {
                    HStack(spacing: 0) {
                        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content; HarnessHaptics.result(.success) }
                        Button("Regenerate", systemImage: "arrow.clockwise", action: onRegenerate).disabled(busy)
                        Button("Feedback", systemImage: "text.bubble") { showFeedback = true }
                        Button("Ask Advisor", systemImage: "person.bubble") { showAdvisor = true }
                    }.labelStyle(.iconOnly).buttonStyle(HarnessQuietButtonStyle())
                }
            }
            .contextMenu {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.content; HarnessHaptics.result(.success) }
                if !busy { Button("Regenerate", systemImage: "arrow.clockwise", action: onRegenerate) }
                if message.status == "done" { Button("Ask Advisor", systemImage: "person.bubble") { showAdvisor = true } }
            }
            .accessibilityActions {
                Button("Copy") { UIPasteboard.general.string = message.content; HarnessHaptics.result(.success) }
                if !busy { Button("Regenerate", action: onRegenerate) }
                if message.status == "done" { Button("Feedback") { showFeedback = true } }
                if message.status == "done" { Button("Ask Advisor") { showAdvisor = true } }
            }
            .sheet(isPresented: $showFeedback) { NavigationStack { FeedbackView(messageId: message.id) } }
            .sheet(isPresented: $showAdvisor) { NavigationStack { AdvisorReviewView(messageId: message.id) } }
        }
    }

    /// ‹ 2/3 › when this message has siblings (regenerated replies or edited prompts).
    @ViewBuilder private var siblingSwitcher: some View {
        if message.siblingIds.count > 1, let i = message.siblingIds.firstIndex(of: message.id) {
            HStack(spacing: 8) {
                Button { onSwitch(-1) } label: {
                    Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44)
                }
                    .disabled(i == 0 || busy)
                    .accessibilityLabel("Previous version")
                Text("\(i + 1)/\(message.siblingIds.count)").font(.caption.monospacedDigit())
                    .accessibilityLabel("Version \(i + 1) of \(message.siblingIds.count)")
                Button { onSwitch(1) } label: {
                    Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44)
                }
                    .disabled(i == message.siblingIds.count - 1 || busy)
                    .accessibilityLabel("Next version")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .buttonStyle(.borderless)
        }
    }

    private var thinkingLabel: String {
        if message.status == "streaming" && message.content.isEmpty { return "Thinking…" }
        if let s = thinkingSeconds { return "Thought for \(Int(s.rounded())) s" }
        return "Thoughts"
    }


}

/// A `delegate_task` child run, nested under the reply that started it.
private struct SubagentRow: View {
    let subagent: SubagentActivity

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if subagent.running { ProgressView().controlSize(.mini) } else {
                    Image(systemName: subagent.status == "done" ? "checkmark.circle" : "xmark.circle")
                        .foregroundStyle(subagent.status == "done" ? Color.secondary : Color.red)
                }
            }
            .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(subagent.goal).font(.caption.weight(.medium)).lineLimit(2)
                if !subagent.preview.isEmpty {
                    Text(subagent.preview).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
    }
}
