import HarnessKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Send to Burrow": the share sheet extension. It reads what was shared (a link,
/// text, screenshots or a video), starts an import on the user's server and shows
/// its progress. Nothing is added from here; the user reviews it in the app.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let root = ShareSheetView(model: model,
                                  close: { [weak self] in self?.finish() },
                                  openApp: { [weak self] url in self?.openApp(url) })
        let host = UIHostingController(rootView: root)
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { await model.load(items) }
    }

    private func finish() {
        model.cleanUp()
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Share extensions cannot call `open` directly; the hosting application can.
    private func openApp(_ url: URL) {
        var responder: UIResponder? = self
        while let r = responder {
            if let app = r as? UIApplication {
                app.open(url)
                break
            }
            responder = r.next
        }
        finish()
    }
}

/// What was shared, read off the extension's input items.
struct SharedPayload: Sendable {
    var url: String?
    var text: String?
    /// Local copies in the extension's temporary directory, with their MIME types.
    var files: [(URL, String)] = []

    var isEmpty: Bool { (url ?? "").isEmpty && (text ?? "").isEmpty && files.isEmpty }
    var summary: String {
        var parts: [String] = []
        if let url, !url.isEmpty { parts.append(url) }
        else if let text, !text.isEmpty { parts.append(String(text.prefix(140))) }
        let images = files.filter { $0.1.hasPrefix("image/") }.count
        let videos = files.count - images
        if images > 0 { parts.append(images == 1 ? "1 screenshot" : "\(images) screenshots") }
        if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos) videos") }
        return parts.joined(separator: " · ")
    }
}

@MainActor
enum PayloadReader {
    static let maxImages = 4
    static let maxVideos = 1

    static func read(_ items: [NSExtensionItem]) async -> SharedPayload {
        var p = SharedPayload()
        var images = 0, videos = 0
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), p.url == nil,
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                   let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                    p.url = url.absoluteString
                } else if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier), videos < maxVideos,
                          let file = await copy(provider, type: .movie) {
                    p.files.append(file); videos += 1
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier), images < maxImages,
                          let file = await copy(provider, type: .image) {
                    p.files.append(file); images += 1
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    // A shared link often arrives as text; keep it as the link.
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if p.url == nil, !trimmed.contains(" "), let u = URL(string: trimmed), u.scheme?.lowercased() == "https" { p.url = trimmed }
                    else { p.text = [p.text, text].compactMap { $0 }.joined(separator: "\n\n") }
                }
            }
        }
        return p
    }

    /// Copy an image or movie to a temporary file we own, with a MIME type the server accepts.
    private static func copy(_ provider: NSItemProvider, type: UTType) async -> (URL, String)? {
        let typeId = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: type) == true } ?? type.identifier
        let ext = UTType(typeId)?.preferredFilenameExtension ?? (type == .movie ? "mov" : "jpg")
        guard let mime = ImportMedia.mimeType(forExtension: ext) else { return nil }
        return await withCheckedContinuation { cont in
            _ = provider.loadFileRepresentation(forTypeIdentifier: typeId) { url, _ in
                guard let url else { cont.resume(returning: nil); return }
                let dest = FileManager.default.temporaryDirectory.appending(path: "burrow-share-\(UUID().uuidString).\(ext)")
                do {
                    try FileManager.default.copyItem(at: url, to: dest)
                    let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    guard ImportMedia.fits(bytes: size, mimeType: mime) else {
                        try? FileManager.default.removeItem(at: dest)
                        cont.resume(returning: nil)
                        return
                    }
                    cont.resume(returning: (dest, mime))
                } catch { cont.resume(returning: nil) }
            }
        }
    }
}

@MainActor @Observable
final class ShareModel {
    enum Phase: Equatable { case loading, signedOut, empty, ready, sending, sent, failed(String) }

    var phase: Phase = .loading
    var payload = SharedPayload()
    var projects: [Project] = []
    var projectId = ""
    var job: ImportJob?
    private var client: HarnessClient?

    func load(_ items: [NSExtensionItem]) async {
        guard let creds = ShareCredentials.load() else { phase = .signedOut; return }
        client = HarnessClient(credentials: creds)
        payload = await PayloadReader.read(items)
        guard !payload.isEmpty else { phase = .empty; return }
        phase = .ready
        projects = (try? await client?.projects(limit: 100).data) ?? []
    }

    func send() async {
        guard let client else { return }
        phase = .sending
        do {
            var media: [String] = []
            for (file, mime) in payload.files {
                media.append(try await client.uploadImportMedia(file: file, mimeType: mime))
            }
            var j = try await client.startImport(url: payload.url, text: payload.text, mediaIds: media, projectId: projectId.isEmpty ? nil : projectId)
            job = j
            phase = .sent
            // Show a little live progress, but never wait on the whole job.
            for _ in 0..<20 where !j.isFinal {
                try? await Task.sleep(for: .seconds(1))
                guard let next = try? await client.importJob(j.id) else { break }
                j = next
                job = j
            }
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    func cleanUp() {
        for (file, _) in payload.files { try? FileManager.default.removeItem(at: file) }
    }
}

struct ShareSheetView: View {
    @Bindable var model: ShareModel
    let close: () -> Void
    let openApp: (URL) -> Void

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle("Send to Burrow")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(model.phase == .sent ? "Done" : "Cancel", action: close) }
                    if model.phase == .ready {
                        ToolbarItem(placement: .confirmationAction) { Button("Send") { Task { await model.send() } } }
                    }
                }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            Section { ProgressView() }
        case .signedOut:
            Section { Text("Open Burrow and sign in first, then share again.") }
        case .empty:
            Section { Text("There’s nothing here Burrow can read. Share a link, text, screenshots or a video.") }
        case .ready:
            Section("Sharing") { Text(model.payload.summary).lineLimit(4) }
            Section {
                Picker("Project", selection: $model.projectId) {
                    Text("Let Burrow pick").tag("")
                    ForEach(model.projects) { p in Text(p.name).tag(p.id) }
                }
            } footer: {
                Text("Burrow finds the skills and MCP servers this mentions and checks them. Nothing is added until you approve it in the app.")
            }
        case .sending:
            Section { Label("Sending…", systemImage: "arrow.up.circle") }
        case .sent:
            Section {
                if let job = model.job {
                    Text(job.isFinal ? statusLine(job) : (job.stageNote.isEmpty ? "Working…" : job.stageNote))
                    if let url = ImportDeepLink.url(importId: job.id) {
                        Button("Open in Burrow") { openApp(url) }
                    }
                }
            } footer: {
                Text("You can close this. The import keeps going, and it’s in Burrow under Library → Imports.")
            }
        case .failed(let message):
            Section { Text(message).foregroundStyle(.red) }
        }
    }

    private func statusLine(_ job: ImportJob) -> String {
        switch job.status {
        case "ready":
            let n = job.visibleCandidates.count
            return n == 0 ? "Nothing to add was mentioned." : (n == 1 ? "Found 1 thing to review." : "Found \(n) things to review.")
        case "needs_input": return "Burrow couldn’t read this post. Open it in Burrow to add a screenshot or the text."
        default: return job.error ?? "The import failed."
        }
    }
}
