import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Knowledge: your knowledge bases and the ones shared with you.
struct KnowledgeListView: View {
    @Environment(AppModel.self) private var app
    @State private var bases: [KnowledgeBase] = []
    @State private var loaded = false
    @State private var creating = false
    @State private var newName = ""
    @State private var loadID = 0
    @State private var errorText: String?

    var body: some View {
        List {
            if let errorText {
                Text(errorText).foregroundStyle(.red)
                Button("Retry loading documents") { Task { await load() } }
            }
            ForEach(bases) { kb in
                NavigationLink { KnowledgeDetailView(id: kb.id) } label: { KnowledgeRow(kb: kb) }
            }
        }
        .overlay {
            if !loaded && errorText == nil { HarnessProgressView(title: "Loading documents…") }
            else if loaded && bases.isEmpty && errorText == nil {
                ContentUnavailableView("No knowledge bases", systemImage: "books.vertical",
                                       description: Text("Collect documents in a knowledge base, then attach it to a chat with the + button."))
            }
        }
        .navigationTitle("Knowledge")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { creating = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel("New knowledge base")
            }
        }
        .alert("New knowledge base", isPresented: $creating) {
            TextField("Name", text: $newName)
            Button("Create") { Task { await create() } }
            Button("Cancel", role: .cancel) {}
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        guard let client = app.client else { return }
        loadID += 1
        let current = loadID
        do {
            let value = try await client.knowledgeBases()
            guard current == loadID, !Task.isCancelled else { return }
            bases = value
            errorText = nil
        } catch is CancellationError {
            return
        } catch {
            guard current == loadID else { return }
            if knowledgeAccessLost(error) { bases = [] }
            errorText = error.localizedDescription
            app.report(error, from: client)
        }
        loaded = true
    }

    private func create() async {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let client = app.client else { return }
        do {
            bases.insert(try await client.createKnowledge(name: name), at: 0)
            newName = ""; errorText = nil
        } catch is CancellationError {
            return
        } catch {
            errorText = "Could not create the document collection: \(error.localizedDescription)"
            app.report(error, from: client)
        }
    }
}

struct KnowledgeDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let id: String
    @State private var detail: KnowledgeDetail?
    @State private var showImporter = false
    @State private var uploading = 0
    @State private var shareEmail = ""
    @State private var confirmDelete = false
    @State private var grants: [Grant] = []
    @State private var groups: [GroupSummary] = []
    @State private var newGroupId = ""
    @State private var searchQuery = ""
    @State private var searchHits: [KnowledgeSearchHit] = []
    @State private var searching = false
    @State private var searched = false
    @State private var searchError: String?
    @State private var notice: String?
    @State private var accessLost = false
    @State private var loadID = 0
    @State private var editName = ""
    @State private var editDescription = ""
    @State private var editInitialized = false
    @State private var saving = false
    @State private var confirmDiscard = false
    @State private var detailError: String?

    private var kb: KnowledgeBase? { detail?.knowledge }
    private var owned: Bool { kb?.sharedWithMe == false }
    private var access: KnowledgeAccess? { kb?.access }
    private var hasProcessingFiles: Bool { detail?.files.contains(where: { $0.status == "processing" }) ?? false }
    private var dirty: Bool {
        guard editInitialized, let kb, owned else { return false }
        return editName != kb.name || editDescription != kb.description
    }

    var body: some View {
        List {
            if let message = detailError {
                Section {
                    Text(message).foregroundStyle(.red)
                    Button("Retry loading documents") { Task { await load() } }
                    Button("Dismiss error") { self.detailError = nil }
                }
            }
            if let kb {
                if !kb.description.isEmpty {
                    Section { Text(kb.description).foregroundStyle(.secondary) }
                }
                if kb.sharedWithMe {
                    Section {
                        Text("Shared with you by \(kb.ownerName ?? "someone"). Read-only.")
                        if let access {
                            if access.hasDirect {
                                Label("Direct access", systemImage: "person.crop.circle")
                            }
                            if access.groupManaged {
                                Label("Group access", systemImage: "person.3")
                                Text("Group access is managed by the group owner or an admin.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if access.canLeave {
                                Button(access.groupManaged ? "Leave direct access" : "Leave", role: .destructive) {
                                    Task { await leave() }
                                }
                            }
                        }
                        if let notice {
                            Text(notice).font(.caption).foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("Access")
                    }
                }
                if owned {
                    Section {
                        TextField("Name", text: $editName)
                            .textInputAutocapitalization(.words)
                        TextField("Description", text: $editDescription, axis: .vertical)
                        Button("Save") { Task { await saveDetails() } }
                            .disabled(editName.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                    } header: {
                        Text("Name and description")
                    }.disabled(saving)
                }
                Section {
                    ForEach(detail?.files ?? []) { f in
                        NavigationLink { KnowledgeFileView(file: f) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.name)
                                Text(kbStatus(f)).font(.caption).foregroundStyle(f.status == "failed" ? .red : .secondary)
                            }
                        }
                        .swipeActions {
                            if owned { Button("Remove", role: .destructive) { Task { await remove(f) } } }
                        }
                    }
                    if uploading > 0 {
                        Label("Uploading \(uploading)…", systemImage: "arrow.up.circle").foregroundStyle(.secondary)
                    }
                    if owned {
                        Button("Add documents", systemImage: "doc.badge.plus") { showImporter = true }
                    }
                } header: {
                    Text("Files")
                }
                if owned {
                    Section {
                        if (detail?.shares ?? []).isEmpty {
                            Text("No direct people shares yet.").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(detail?.shares ?? []) { s in
                            VStack(alignment: .leading) {
                                Text(s.name)
                                Text(s.email).font(.caption).foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Remove", role: .destructive) { Task { await unshare(s) } } }
                        }
                        HStack {
                            TextField("Email", text: $shareEmail)
                                .textContentType(.emailAddress)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button("Share") { Task { await share() } }
                                .disabled(shareEmail.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    } header: {
                        Text("People")
                    } footer: {
                        Text("People you share with can read and search this base in their chats. They cannot change it.")
                    }
                    Section {
                        if grants.isEmpty {
                            Text("No group or direct grants yet.").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(grants) { grant in
                            VStack(alignment: .leading) {
                                Text(grant.principalName ?? grantKind(grant))
                                Text("\(grantKind(grant)) · \(grant.permission) access")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .swipeActions { Button("Remove", role: .destructive) { Task { await removeGrant(grant) } } }
                        }
                        if groups.isEmpty {
                            Text("No groups available. An admin creates groups in Admin → Groups.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Picker("Add group", selection: $newGroupId) {
                                ForEach(groups) { group in Text(group.name).tag(group.id) }
                            }
                            Button("Add group") { Task { await addGroup() } }
                                .disabled(newGroupId.isEmpty)
                        }
                    } header: {
                        Text("Groups and grants")
                    } footer: {
                        Text("Group members and people with a direct grant can read and search this base. Knowledge base permissions are read-only.")
                    }
                    Section {
                        Button("Delete knowledge base", role: .destructive) { confirmDelete = true }
                    }
                }
                Section {
                    HStack {
                        TextField("Search this base", text: $searchQuery)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { Task { await search() } }
                        Button("Search") { Task { await search() } }
                            .disabled(searchQuery.trimmingCharacters(in: .whitespaces).isEmpty || searching)
                    }
                    if searching {
                        ProgressView()
                    }
                    if let searchError {
                        Text(searchError).font(.caption).foregroundStyle(.red)
                    }
                    ForEach(searchHits) { hit in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.fileName).font(.headline)
                            Text("Page \(hit.page.map { "\($0)" } ?? "—") · chunk \(hit.chunk) · score \(hit.score.formatted(.number.precision(.fractionLength(2))))")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(hit.content).font(.callout)
                        }
                    }
                    if searched && !searching && searchHits.isEmpty && searchError == nil {
                        Text("No matches.").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Search")
                }
            }
        }
        .overlay {
            if accessLost {
                VStack(spacing: 12) {
                    ContentUnavailableView("No longer shared", systemImage: "lock",
                                           description: Text("This knowledge base is no longer shared with you."))
                    Button("Back to Knowledge") { dismiss() }
                }
            }
        }
        .navigationTitle(kb?.name ?? "Knowledge")
        .navigationBarBackButtonHidden(dirty || saving)
        .interactiveDismissDisabled(dirty || saving)
        .toolbar {
            if dirty || saving {
                ToolbarItem(placement: .cancellationAction) { Button("Back") { confirmDiscard = true }.disabled(saving) }
            }
        }
        .confirmationDialog("Discard document collection changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard changes", role: .destructive) { dismiss() }
        }
        .dismissKeyboardToolbar()
        .fileImporter(isPresented: $showImporter, allowedContentTypes: AttachMenu.documentTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { await upload(urls) }
        }
        .confirmationDialog("Delete this knowledge base?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete base, keep files", role: .destructive) { Task { await delete(files: false) } }
            Button("Delete base and its files", role: .destructive) { Task { await delete(files: true) } }
        } message: {
            Text("Chats that used it keep their answers. Files that are in another knowledge base are kept either way.")
        }
        .refreshable { await load() }
        .task { await load() }
        .task(id: hasProcessingFiles) {
            // Refresh while documents are being processed; honor cancellation.
            while !Task.isCancelled && hasProcessingFiles {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                await load()
            }
        }
    }

    private func reportDetail(_ error: Error, from client: HarnessClient) {
        detailError = error.localizedDescription
        app.report(error, from: client)
    }

    private func load() async {
        guard let client = app.client else { return }
        loadID += 1
        let current = loadID
        do {
            let value = try await client.knowledge(id)
            guard current == loadID, !Task.isCancelled else { return }
            let keepDraft = dirty
            detail = value
            accessLost = false
            if !editInitialized || !keepDraft {
                editName = value.knowledge.name
                editDescription = value.knowledge.description
                editInitialized = true
            }
            if value.knowledge.access?.owner == true {
                do {
                    async let loadedGrants = client.knowledgeGrants(id)
                    async let loadedGroups = client.groups()
                    let (grantValue, groupValue) = try await (loadedGrants, loadedGroups)
                    guard current == loadID, !Task.isCancelled else { return }
                    grants = grantValue
                    groups = groupValue
                    if newGroupId.isEmpty { newGroupId = groupValue.first?.id ?? "" }
                } catch is CancellationError {
                    return
                } catch {
                    guard current == loadID else { return }
                    reportDetail(error, from: client)
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard current == loadID else { return }
            if knowledgeAccessLost(error) {
                detail = nil
                accessLost = true
                grants = []
                groups = []
                editName = ""; editDescription = ""; editInitialized = false
            }
            reportDetail(error, from: client)
        }
    }

    private func upload(_ urls: [URL]) async {
        guard let client = app.client else { return }
        for url in urls {
            if Task.isCancelled { return }
            do {
                try Task.checkCancellation()
                let data = try readBounded(url, maxBytes: 25 << 20)
                try Task.checkCancellation()
                uploading += 1
                defer { uploading -= 1 }
                let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
                _ = try await client.upload(data, filename: url.lastPathComponent, mimeType: mime, knowledgeId: id)
            } catch is CancellationError {
                return
            } catch {
                reportDetail(error, from: client)
            }
        }
        if !Task.isCancelled { await load() }
    }

    /// Reads one picked file without loading an unbounded file into memory.
    private func readBounded(_ url: URL, maxBytes: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        if data.count > maxBytes {
            throw HarnessError.http(413, "\(url.lastPathComponent) is larger than \(maxBytes) bytes.")
        }
        return data
    }

    private func saveDetails() async {
        let name = editName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !saving, let client = app.client else { return }
        saving = true
        defer { saving = false }
        do {
            let updated = try await client.updateKnowledge(id, name: name, description: editDescription)
            guard !Task.isCancelled else { return }
            editName = updated.name
            editDescription = updated.description
            await load()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func remove(_ f: FileInfo) async {
        guard let client = app.client else { return }
        do {
            try await client.removeFromKnowledge(id, fileId: f.id)
            await load()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func share() async {
        guard let client = app.client else { return }
        do {
            _ = try await client.shareKnowledge(id, email: shareEmail.trimmingCharacters(in: .whitespaces))
            shareEmail = ""
            await load()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func unshare(_ s: KnowledgeShare) async {
        guard let client = app.client else { return }
        do {
            try await client.unshareKnowledge(id, userId: s.userId)
            await load()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func leave() async {
        guard let client = app.client else { return }
        do {
            let left = try await client.leaveKnowledge(id)
            guard !Task.isCancelled else { return }
            if left.groupManaged {
                notice = "Left direct access. Group access remains."
                await load()
            } else {
                dismiss()
            }
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func addGroup() async {
        guard let client = app.client, !newGroupId.isEmpty else { return }
        do {
            _ = try await client.createKnowledgeGrant(id, principalType: "group", principalId: newGroupId)
            await load()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func removeGrant(_ grant: Grant) async {
        guard let client = app.client else { return }
        do {
            try await client.deleteGrant(grant.id)
            await load()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }

    private func search() async {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, let client = app.client else { return }
        searching = true
        searchError = nil
        defer { searching = false }
        do {
            let hits = try await client.knowledgeSearch(id, query: query)
            guard !Task.isCancelled else { return }
            searchHits = hits
            searched = true
        } catch is CancellationError {
            return
        } catch {
            searchError = error.localizedDescription
            reportDetail(error, from: client)
        }
    }

    private func delete(files: Bool) async {
        guard let client = app.client else { return }
        do {
            try await client.deleteKnowledge(id, deleteFiles: files)
            dismiss()
        } catch is CancellationError {
            return
        } catch {
            reportDetail(error, from: client)
        }
    }
}

/// File metadata, extracted text and a bounded download.
struct KnowledgeFileView: View {
    @Environment(AppModel.self) private var app
    let file: FileInfo
    @State private var text: FileText?
    @State private var loadingText = false
    @State private var textError: String?
    @State private var exporting = false
    @State private var exportDocument: DataDocument?
    @State private var downloadError: String?
    @State private var downloading = false

    var body: some View {
        List {
            Section("File") {
                LabeledContent("Name", value: file.name)
                LabeledContent("Kind", value: file.kind.capitalized)
                LabeledContent("Type", value: file.mime)
                LabeledContent("Size", value: kbSize(file))
                LabeledContent("Status", value: kbStatus(file))
                if let pages = file.pages {
                    LabeledContent("Pages", value: "\(pages)")
                }
                LabeledContent("Added", value: kbDate(file.createdAt))
            }
            Section("Extracted text") {
                if loadingText {
                    ProgressView()
                } else if let textError {
                    Text(textError).foregroundStyle(.red)
                } else if let pages = text?.pages, !pages.isEmpty {
                    ForEach(pages.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Page \(index + 1)").font(.caption).foregroundStyle(.secondary)
                            Text(pages[index])
                        }
                    }
                } else {
                    Text(file.isImage ? "This image has no extracted text." : "No extracted text yet.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Button { Task { await download() } } label: {
                    Label(downloading ? "Downloading…" : "Download", systemImage: "arrow.down.circle")
                }
                .disabled(downloading)
                if let downloadError {
                    Text(downloadError).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(file.name)
        .task { await loadText() }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .data,
                      defaultFilename: file.name.replacingOccurrences(of: "/", with: "-")) { result in
            if case .failure(let error) = result, (error as NSError).code != NSUserCancelledError {
                downloadError = error.localizedDescription
            }
        }
    }

    private func loadText() async {
        guard let client = app.client else { return }
        loadingText = true
        defer { loadingText = false }
        do {
            let value = try await client.fileText(file.id)
            guard !Task.isCancelled else { return }
            text = value
        } catch is CancellationError {
            return
        } catch {
            textError = error.localizedDescription
            app.report(error, from: client)
        }
    }

    private func download() async {
        guard let client = app.client else { return }
        downloading = true
        defer { downloading = false }
        do {
            let data = try await client.fileContent(file.id)
            guard !Task.isCancelled else { return }
            exportDocument = DataDocument(data: data)
            exporting = true
        } catch is CancellationError {
            return
        } catch {
            downloadError = error.localizedDescription
            app.report(error, from: client)
        }
    }
}

private struct DataDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private func knowledgeAccessLost(_ error: Error) -> Bool {
    switch error {
    case HarnessError.signedOut, HarnessError.accessDenied, HarnessError.http(403, _), HarnessError.http(404, _):
        true
    default:
        false
    }
}

private func grantKind(_ grant: Grant) -> String {
    grant.principalType == "group" ? "Group" : "Person"
}

private func kbStatus(_ f: FileInfo) -> String {
    switch f.status {
    case "processing": return "Processing…"
    case "failed": return f.error ?? "Failed"
    default:
        let size = kbSize(f)
        if let p = f.pages { return "\(size) · \(p) pages" }
        return size
    }
}

private func kbSize(_ f: FileInfo) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(f.sizeBytes), countStyle: .file)
}

private func kbDate(_ value: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    return date?.formatted(date: .abbreviated, time: .shortened) ?? value
}
