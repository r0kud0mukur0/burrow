import HarnessKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The "+" menu in the composer: photos, files, or a knowledge base.
struct AttachMenu: View {
    @Environment(AppModel.self) private var app
    let vm: ChatViewModel
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showKnowledge = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var storedFiles: StoredFiles?
    private struct StoredFiles: Identifiable { let id = UUID(); let client: HarnessClient }

    static let documentTypes: [UTType] = [.pdf, .plainText, .utf8PlainText, .html, .json, .commaSeparatedText, .sourceCode, .text, .image,
                                          UTType("org.openxmlformats.wordprocessingml.document") ?? .data,
                                          UTType("net.daringfireball.markdown") ?? .plainText]

    var body: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle") { showPhotos = true }
            Button("Files", systemImage: "folder") { showFiles = true }
            Button("Stored files & connector uploads", systemImage: "externaldrive") { if let client = app.client { storedFiles = StoredFiles(client: client) } }
            Button("Knowledge base", systemImage: "books.vertical") { showKnowledge = true }
        } label: {
            Image(systemName: "plus").font(.body).foregroundStyle(.secondary)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Attach")
        .disabled(vm.isStreaming)
        .photosPicker(isPresented: $showPhotos, selection: $photoItems, maxSelectionCount: 5, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty, let client = app.client else { return }
            photoItems = []
            for (n, item) in items.enumerated() {
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                    let type = item.supportedContentTypes.first(where: { $0.conforms(to: .image) }) ?? .jpeg
                    let ext = type.preferredFilenameExtension ?? "jpg"
                    vm.attach(data: data, filename: "photo-\(n + 1).\(ext)", mimeType: type.preferredMIMEType ?? "image/jpeg", client: client)
                }
            }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: Self.documentTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let client = app.client else { return }
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { continue }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                vm.attach(data: data, filename: url.lastPathComponent, mimeType: mime, client: client)
            }
        }
        .sheet(isPresented: $showKnowledge) {
            NavigationStack {
                KnowledgePicker { kb in vm.attach(knowledge: kb); showKnowledge = false }
            }
        }
        .sheet(item: $storedFiles) { selection in
            NavigationStack { MCPFilesView(client: selection.client, onAttach: { file in vm.attach(storedFile: file) }) }
        }
    }
}

/// Chips above the composer for what will be sent.
struct PendingAttachmentsRow: View {
    @Environment(AppModel.self) private var app
    let vm: ChatViewModel

    var body: some View {
        if !vm.pending.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(vm.pending) { p in
                        HStack(spacing: 4) {
                            Image(systemName: p.isKnowledge ? "books.vertical" : p.isImage ? "photo" : "doc.text")
                            Text(p.name).lineLimit(1).frame(maxWidth: 160)
                            switch p.status {
                            case "uploading", "processing": ProgressView().controlSize(.mini)
                            case "failed": Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            default: EmptyView()
                            }
                            Button { vm.removePending(p, client: app.client) } label: { Image(systemName: "xmark.circle.fill").frame(minWidth: 44, minHeight: 44) }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Remove \(p.name)")
                                .disabled(vm.awaitingAcceptance)
                        }
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.thinMaterial, in: Capsule())
                        .help(p.error ?? p.name)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(p.error.map { "\(p.name): \($0)" } ?? p.name)
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

/// Attachment chips on a sent user message.
struct SentAttachmentsRow: View {
    let attachments: [Attachment]

    var body: some View {
        HStack(spacing: 6) {
            Spacer(minLength: 40)
            ForEach(attachments, id: \.id) { a in
                Label(a.name ?? (a.type == "knowledge" ? "Knowledge base" : "File"),
                      systemImage: a.type == "knowledge" ? "books.vertical" : "doc.text")
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.thinMaterial, in: Capsule())
            }
        }
    }
}

/// Pick one knowledge base to attach.
struct KnowledgePicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let onPick: (KnowledgeBase) -> Void
    @State private var bases: [KnowledgeBase] = []
    @State private var loaded = false
    @State private var errorText: String?

    var body: some View {
        List(bases) { kb in
            Button { onPick(kb) } label: { KnowledgeRow(kb: kb) }
                .foregroundStyle(.primary)
        }
        .overlay {
            if let errorText {
                VStack {
                    ContentUnavailableView("Could not load documents", systemImage: "wifi.exclamationmark", description: Text(errorText))
                    Button("Retry") { Task { await load() } }.frame(minHeight: 44)
                }
            } else if !loaded { HarnessProgressView(title: "Loading documents…") }
            else if bases.isEmpty {
                ContentUnavailableView("No knowledge bases", systemImage: "books.vertical",
                                       description: Text("Create one from the Library button in Chats, then attach it here."))
            }
        }
        .navigationTitle("Attach knowledge")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
            guard let client = app.client else { return }
            do { bases = try await client.knowledgeBases(); errorText = nil } catch { errorText = error.localizedDescription; app.report(error, from: client) }
            loaded = true
    }
}

struct KnowledgeRow: View {
    let kb: KnowledgeBase

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kb.name)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
            if kb.sharedWithMe, let access = kb.access {
                HStack(spacing: 6) {
                    if access.hasDirect {
                        Text("Direct").font(.caption2).foregroundStyle(.secondary)
                    }
                    if access.groupManaged {
                        Text("Group").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var subtitle: String {
        let files = "\(kb.fileCount) file\(kb.fileCount == 1 ? "" : "s")"
        return kb.sharedWithMe ? "\(files) · shared by \(kb.ownerName ?? "someone")" : files
    }
}

/// A citation of an uploaded document: "[2] report.pdf · p. 3", snippet on tap.
struct FileSourceView: View {
    let source: Source
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { expanded.toggle() } label: {
                Label((source.n.map { "[\($0)] " } ?? "") + (source.title ?? "Document"), systemImage: "doc.text")
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
            if expanded, let s = source.snippet {
                Text(s).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }
}
