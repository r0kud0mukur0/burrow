import HarnessKit
import PhotosUI
import SwiftUI
import UIKit

// MARK: - Capture

/// A native screenshot of the key window and the name of the screen on top.
@MainActor
enum FeedbackCapture {
    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    static func screenshot() -> UIImage? {
        guard let window = keyWindow, window.bounds.width > 0, window.bounds.height > 0 else { return nil }
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
        return renderer.image { _ in _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
    }

    /// The navigation title of the screen on top (SwiftUI's `navigationTitle`
    /// sets the hosting controller's title), else its type name.
    static func screenName() -> String {
        guard var top = keyWindow?.rootViewController else { return "App" }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let vc = deepest(top)
        let title = vc.navigationItem.title ?? vc.title ?? ""
        if !title.isEmpty { return title }
        let name = String(describing: type(of: vc))
        return name.contains("Hosting") ? "App" : name
    }

    private static func deepest(_ vc: UIViewController) -> UIViewController {
        if let nav = vc as? UINavigationController, let top = nav.topViewController { return deepest(top) }
        if let tabs = vc as? UITabBarController, let sel = tabs.selectedViewController { return deepest(sel) }
        if let split = vc as? UISplitViewController, let last = split.viewControllers.last { return deepest(last) }
        // SwiftUI nests its navigation controllers as children of hosting controllers.
        for child in vc.children.reversed() where child.viewIfLoaded?.window != nil {
            let found = deepest(child)
            if !(found.navigationItem.title ?? found.title ?? "").isEmpty { return found }
        }
        return vc
    }

    /// Capture the current screen, then show the composer over whatever is on
    /// top (a sheet included). Used by shake-to-send and Settings → Send feedback.
    static func present(app: AppModel) {
        guard var top = keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController {
            if presented is FeedbackHostingController { return }
            top = presented
        }
        let draft = FeedbackDraft(screenshot: screenshot(), page: screenName())
        let host = FeedbackHostingController(rootView: AnyView(
            NavigationStack { FeedbackComposerView(draft: draft) }.environment(app)))
        top.present(host, animated: true)
    }

    static var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return b.isEmpty ? "ios-\(v)" : "ios-\(v) (\(b))"
    }
}

/// What the composer opens with: a screenshot taken just before, and where it was taken.
struct FeedbackDraft {
    var screenshot: UIImage?
    var page: String
}

/// Marks the presented composer so a second shake doesn't stack another one.
final class FeedbackHostingController: UIHostingController<AnyView> {}

extension Notification.Name {
    /// Posted when the device is shaken; the root view opens the feedback composer.
    static let burrowDeviceShaken = Notification.Name("burrow.deviceShaken")
}

extension UIWindow {
    /// Shake anywhere to send feedback about the screen you are on.
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake { NotificationCenter.default.post(name: .burrowDeviceShaken, object: nil) }
    }
}

// MARK: - Compose

/// Write to the admins about the app, with the screenshot (keep or remove) and photos.
struct FeedbackComposerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let draft: FeedbackDraft
    @State private var message = ""
    @State private var keepScreenshot = true
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var photos: [UIImage] = []
    @State private var sending = false
    @State private var errorText: String?
    @FocusState private var focused: Bool

    private static let maxPictures = 6

    var body: some View {
        Form {
            Section {
                TextField("What should change?", text: $message, axis: .vertical)
                    .lineLimit(4...12)
                    .focused($focused)
            } header: {
                Text("Message")
            } footer: {
                Text("About: \(draft.page). Admins read this in Settings → Feedback.")
            }
            if let shot = draft.screenshot {
                Section("Screenshot") {
                    if keepScreenshot {
                        Image(uiImage: shot)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 260)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("Screenshot of \(draft.page)")
                    }
                    Toggle("Attach this screenshot", isOn: $keepScreenshot)
                }
            }
            Section {
                ForEach(photos.indices, id: \.self) { i in
                    HStack {
                        Image(uiImage: photos[i]).resizable().scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .accessibilityHidden(true)
                        Text("Photo \(i + 1)")
                        Spacer()
                        Button(role: .destructive) { remove(i) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove photo \(i + 1)")
                    }
                }
                PhotosPicker(selection: $photoItems, maxSelectionCount: max(1, Self.maxPictures - (keepShot ? 1 : 0)), matching: .images) {
                    Label("Attach a photo", systemImage: "photo.on.rectangle")
                }
            } header: {
                Text("Photos")
            }
            if let errorText {
                Section { Text(errorText).foregroundStyle(.red) }
            }
        }
        .navigationTitle("Send feedback")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                if sending { ProgressView() } else {
                    Button("Send") { Task { await send() } }
                        .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onChange(of: photoItems) { _, items in Task { await loadPhotos(items) } }
        .onAppear { focused = true }
        .interactiveDismissDisabled(sending)
    }

    private var keepShot: Bool { keepScreenshot && draft.screenshot != nil }

    private func remove(_ i: Int) {
        photos.remove(at: i)
        if i < photoItems.count { photoItems.remove(at: i) }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        var loaded: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { loaded.append(image) }
        }
        photos = loaded
    }

    private func send() async {
        guard let client = app.client else { return }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        sending = true
        errorText = nil
        defer { sending = false }
        do {
            var ids: [String] = []
            var pictures: [(UIImage, String)] = []
            if keepShot, let shot = draft.screenshot { pictures.append((shot, "screenshot.png")) }
            for (i, p) in photos.enumerated() { pictures.append((p, "photo-\(i + 1).jpg")) }
            for (image, name) in pictures.prefix(Self.maxPictures) {
                // PNG for the screenshot (sharp text), JPEG for photos; both are types the server shows.
                let png = name.hasSuffix(".png")
                guard let data = png ? image.pngData() : image.jpegData(compressionQuality: 0.85) else { continue }
                let file = try await client.upload(data, filename: name, mimeType: png ? "image/png" : "image/jpeg")
                ids.append(file.id)
            }
            let window = FeedbackCapture.keyWindow
            let size = window?.bounds.size ?? .zero
            let scale = window?.traitCollection.displayScale ?? 1
            _ = try await client.sendFeedback(NewFeedback(
                message: text,
                page: draft.page,
                appVersion: FeedbackCapture.appVersion,
                viewport: ["width": Double(size.width), "height": Double(size.height), "dpr": Double(scale)],
                imageIds: ids))
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - Your feedback

struct MyFeedbackView: View {
    @Environment(AppModel.self) private var app
    @State private var items: [FeedbackItem] = []
    @State private var loaded = false

    var body: some View {
        List(items) { f in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    FeedbackStatusBadge(status: f.status, label: f.statusLabel)
                    Text(adminShortDate(f.createdAt)).font(.caption).foregroundStyle(.secondary)
                    if !f.page.isEmpty { Text(f.page).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Text(f.message)
                if !f.images.isEmpty {
                    Text(f.images.count == 1 ? "1 picture" : "\(f.images.count) pictures").font(.caption).foregroundStyle(.secondary)
                }
                if !f.adminNote.isEmpty {
                    Text("Admin: \(f.adminNote)").font(.callout).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            .padding(.vertical, 2)
        }
        .overlay {
            if loaded && items.isEmpty {
                ContentUnavailableView("Nothing sent yet", systemImage: "bubble.left",
                                       description: Text("Shake your phone on any screen, or use Send feedback in Settings."))
            }
        }
        .navigationTitle("Your feedback")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let c = app.client else { return }
        do { items = try await c.myFeedback() } catch { app.report(error, from: c) }
        loaded = true
    }
}

struct FeedbackStatusBadge: View {
    let status: String
    let label: String
    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(color)
            .overlay(Capsule().stroke(color.opacity(0.7)))
    }
    private var color: Color {
        switch status {
        case "new": return HarnessPalette.accent
        case "seen": return .orange
        case "resolved": return .green
        default: return .secondary
        }
    }
}

// MARK: - Admin

/// Admin → Feedback: what people sent, newest first.
struct AdminFeedbackView: View {
    @Environment(AppModel.self) private var app
    @State private var status = "new"
    @State private var list: AdminFeedbackList?

    var body: some View {
        List {
            Section {
                Picker("Show", selection: $status) {
                    Text("New\(count("new"))").tag("new")
                    Text("Seen\(count("seen"))").tag("seen")
                    Text("Resolved\(count("resolved"))").tag("resolved")
                    Text("All").tag("all")
                }
                .pickerStyle(.menu)
            }
            ForEach(list?.data ?? []) { f in
                NavigationLink {
                    AdminFeedbackDetailView(item: f) { updated in
                        if let i = list?.data.firstIndex(where: { $0.id == updated.id }) { list?.data[i] = updated }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            FeedbackStatusBadge(status: f.status, label: f.status)
                            Text(f.author?.name ?? f.author?.email ?? "Someone").font(.subheadline.weight(.semibold)).lineLimit(1)
                            Spacer()
                            Text(adminShortDate(f.createdAt)).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(f.message).lineLimit(3)
                        Text([f.client, f.page, f.images.isEmpty ? "" : "\(f.images.count) pic"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
        .overlay {
            if let list, list.data.isEmpty { ContentUnavailableView("No feedback here", systemImage: "tray") }
        }
        .navigationTitle("Feedback")
        .task(id: status) { await load() }
        .refreshable { await load() }
    }

    private func count(_ s: String) -> String {
        guard let n = list?.counts[s] else { return "" }
        return " (\(n))"
    }

    private func load() async {
        guard let c = app.client else { return }
        do { list = try await c.adminFeedback(status: status == "all" ? nil : status) } catch { app.report(error, from: c) }
    }
}

struct AdminFeedbackDetailView: View {
    @Environment(AppModel.self) private var app
    @State var item: FeedbackItem
    var onChanged: (FeedbackItem) -> Void
    @State private var note = ""
    @State private var images: [String: UIImage] = [:]
    @State private var busy = false
    @State private var fullImage: FeedbackFullImage?

    init(item: FeedbackItem, onChanged: @escaping (FeedbackItem) -> Void) {
        _item = State(initialValue: item)
        self.onChanged = onChanged
        _note = State(initialValue: item.adminNote)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("From", value: item.author?.name ?? item.author?.email ?? "—")
                if let email = item.author?.email { LabeledContent("Email", value: email) }
                LabeledContent("When", value: adminShortDate(item.createdAt))
                LabeledContent("Client", value: [item.client, item.appVersion].filter { !$0.isEmpty }.joined(separator: " · "))
                if !item.page.isEmpty { LabeledContent("Page", value: item.page) }
                LabeledContent("Status") { FeedbackStatusBadge(status: item.status, label: item.status) }
            }
            Section("Message") { Text(item.message).textSelection(.enabled) }
            if let s = item.section {
                Section("Section") {
                    Text(s.selector).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    if !s.text.isEmpty { Text(s.text).font(.callout) }
                    if !s.html.isEmpty {
                        DisclosureGroup("HTML snippet (as text)") {
                            Text(s.html).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                }
            }
            if !item.images.isEmpty {
                Section("Pictures") {
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            ForEach(item.images) { img in
                                Button {
                                    if let ui = images[img.id] { fullImage = FeedbackFullImage(image: ui) }
                                } label: {
                                    Group {
                                        if let ui = images[img.id] {
                                            Image(uiImage: ui).resizable().scaledToFill()
                                        } else if img.missing == true {
                                            Text("Deleted").font(.caption).foregroundStyle(.secondary)
                                        } else {
                                            ProgressView()
                                        }
                                    }
                                    .frame(width: 110, height: 150)
                                    .background(.secondary.opacity(0.1))
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(img.name ?? "Picture")
                            }
                        }
                    }
                }
            }
            Section {
                HStack {
                    statusButton("Mark seen", "seen")
                    statusButton("Resolve", "resolved")
                    statusButton("Reopen", "new")
                }
                TextField("Note (the author sees it)", text: $note, axis: .vertical).lineLimit(2...6)
                Button("Save note") { Task { await save(FeedbackPatch(adminNote: note)) } }
                    .disabled(busy || note == item.adminNote)
            } header: {
                Text("Triage")
            }
        }
        .navigationTitle("Feedback")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadImages() }
        .sheet(item: $fullImage) { f in
            NavigationStack {
                ScrollView([.horizontal, .vertical]) { Image(uiImage: f.image) }
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { fullImage = nil } } }
            }
        }
    }

    @ViewBuilder private func statusButton(_ title: String, _ value: String) -> some View {
        if item.status != value {
            Button(title) { Task { await save(FeedbackPatch(status: value)) } }
                .buttonStyle(.bordered)
                .disabled(busy)
        }
    }

    private func save(_ patch: FeedbackPatch) async {
        guard let c = app.client else { return }
        busy = true
        defer { busy = false }
        do {
            item = try await c.adminUpdateFeedback(item.id, patch)
            note = item.adminNote
            onChanged(item)
        } catch { app.report(error, from: c) }
    }

    private func loadImages() async {
        guard let c = app.client else { return }
        for img in item.images where img.missing != true && images[img.id] == nil {
            if let data = try? await c.feedbackImageData(img), let ui = UIImage(data: data) { images[img.id] = ui }
        }
    }
}

struct FeedbackFullImage: Identifiable {
    let id = UUID()
    let image: UIImage
}
