import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

struct MCPFilesView: View {
    let client: HarnessClient
    var onAttach: ((FileInfo) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var activity = MCPActivity()
    @State private var rows: [FileInfo] = []
    @State private var importing = false
    @State private var deletion: FileInfo?
    @State private var exported: MCPFileExport?
    @State private var detail: FileInfo?
    @State private var nextBefore: String?
    var body: some View {
        List {
            Section {
                MCPActivityRow(activity: activity)
                Button("Import file", systemImage: "square.and.arrow.down") { importing = true }.disabled(activity.busy)
            } footer: { Text("Files are stored privately without indexing. Sending a file to a connector needs a separate approval.") }
            ForEach(rows) { file in
                Section {
                    Text(file.name).font(.headline)
                    Text("\(file.kind) · \(Int64(file.sizeBytes).formatted(.byteCount(style: .file))) · \(file.status)").foregroundStyle(.secondary)
                    Button("Details") { detail = file }
                    Button("Export file", systemImage: "square.and.arrow.up") {
                        activity.run({ try await client.downloadMCPFile(file.id) }) { data in exported = MCPFileExport(file: file, data: data) }
                    }.disabled(activity.busy)
                    if let onAttach, file.status == "ready" { Button("Attach to chat") { onAttach(file); dismiss() }.disabled(activity.busy) }
                    Button("Delete file", role: .destructive) { deletion = file }.disabled(activity.busy)
                }
            }
            if rows.isEmpty && !activity.busy { Text("No files yet.").foregroundStyle(.secondary) }
            if nextBefore != nil { Button("Load older files") { load(more: true) }.disabled(activity.busy) }
        }.navigationTitle(onAttach == nil ? "Files" : "Attach stored file").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if onAttach != nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                ToolbarItem(placement: .primaryAction) { Button("Refresh") { load() }.disabled(activity.busy) }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data], allowsMultipleSelection: false) { result in
                switch result {
                case .success(let urls): if let url = urls.first { importFile(url) }
                case .failure(let error): activity.error = error.localizedDescription
                }
            }
            .sheet(item: $exported) { file in NavigationStack { MCPFileExportView(export: file) } }
            .sheet(item: $detail) { file in NavigationStack { MCPFileDetailView(file: file) } }
            .sheet(item: $deletion) { file in
                NavigationStack {
                    Form { Text("Delete \(file.name)?"); Text("This removes the stored file from Burrow.").foregroundStyle(.secondary)
                        Button("Delete file", role: .destructive) { deletion = nil; activity.run({ try await client.deleteFile(file.id); return try await client.filePage() }) { apply($0) } }
                    }.navigationTitle("Delete file").toolbar { Button("Keep") { deletion = nil } }
                }
            }
            .task { load() }.mcpLifecycle(client, activity)
    }
    private func load(more: Bool = false) {
        let cursor = more ? nextBefore : nil
        activity.run({ try await client.filePage(before: cursor) }) { apply($0, more: more) }
    }
    private func apply(_ page: FilePage, more: Bool = false) {
        if more {
            let ids = Set(rows.map(\.id))
            rows += page.data.filter { !ids.contains($0.id) }
        } else { rows = page.data }
        nextBefore = page.nextBefore
    }
    private func importFile(_ url: URL) {
        activity.run({
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
            let data = try handle.read(upToCount: 25 * 1024 * 1024 + 1) ?? Data()
            try Task.checkCancellation()
            _ = try await client.uploadMCPFile(data, filename: url.lastPathComponent)
            return try await client.filePage()
        }) { apply($0) }
    }
}
private struct MCPFileDetailView: View {
    let file: FileInfo
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        Form { LabeledContent("Name", value: file.name); LabeledContent("Kind", value: file.kind); LabeledContent("Size", value: "\(file.sizeBytes) bytes"); LabeledContent("MIME", value: file.mime); LabeledContent("Status", value: file.status); Text(file.id).textSelection(.enabled); if let error = file.error { Text(error).foregroundStyle(.red) } }
            .navigationTitle("File details").toolbar { Button("Done") { dismiss() } }
    }
}
private struct MCPFileExport: Identifiable { let id = UUID(); let file: FileInfo; let data: Data }
private struct MCPFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
private struct MCPFileExportView: View {
    let export: MCPFileExport
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    var body: some View {
        Form {
            Text(export.file.name); Text("\(export.data.count) bytes").foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
            Button("Choose save location") { saving = true }
        }.navigationTitle("Export file").toolbar { Button("Done") { dismiss() } }
            .fileExporter(isPresented: $saving, document: MCPFileDocument(data: export.data), contentType: .data,
                          defaultFilename: export.file.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "\\", with: "_")) { result in
                switch result { case .success: dismiss(); case .failure(let failure): error = failure.localizedDescription }
            }
    }
}
