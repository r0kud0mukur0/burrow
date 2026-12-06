import HarnessKit
import SwiftUI
import WebKit

/// The inspector belongs to its conversation; dismissing it leaves VM work running.
struct ChatWorkspaceView: View {
    @Environment(AppModel.self) private var app
    let conversationId: String
    let panel: String
    @State private var path = ""
    @State private var files: [WorkspaceFile] = []
    @State private var content: String?
    @State private var error: String?
    @State private var loading = true
    @State private var generation = 0
    @State private var runs: [WorkspaceRun] = []

    var body: some View {
        Group {
            if panel == "Browser" { WorkspaceBrowserView(conversationId: conversationId) }
            else if panel == "Quick notes" { CapturesView(showsDone: false) }
            else if panel == "Terminal" { WorkspaceTerminalView(conversationId: conversationId) }
            else {
                VStack(alignment: .leading) {
                    if panel == "Changes" {
                        NavigationLink("Publish changes", destination: ShipView(conversationId: conversationId)).padding(.horizontal)
                        Text("Project working tree, including changes from other chats.").font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                    }
                    if loading { ProgressView().frame(maxWidth: .infinity) }
                    if let error { Text(error).foregroundStyle(.secondary).padding(); Button("Retry") { reload() }.padding(.horizontal) }
                    if let content {
                        if panel == "Files" { Button("Back to files", systemImage: "arrow.left") { self.content=nil; reload() }.padding(.horizontal) }
                        ScrollView([.horizontal,.vertical]) { Text(content).font(.system(.caption,design:.monospaced)).textSelection(.enabled).padding() }
                    } else if panel == "Files" {
                        List {
                            if !path.isEmpty { Button("Parent folder",systemImage:"arrow.up") { path=path.split(separator:"/").dropLast().joined(separator:"/"); reload() } }
                            ForEach(files) { file in
                                Button { open(file) } label: { Label(file.name,systemImage:file.kind == "directory" || file.kind == "dir" ? "folder" : "doc") }
                            }
                            if !loading && error == nil && files.isEmpty { Text("This folder is empty.").foregroundStyle(.secondary) }
                        }.listStyle(.plain)
                    } else if panel == "Background tasks" {
                        List {
                            ForEach(runs) { run in HStack { Text(run.title ?? "Active reply"); Spacer(); Button("Stop") { stop(run) } } }
                            if !loading && error == nil && runs.isEmpty { Text("No active replies in this chat.").foregroundStyle(.secondary) }
                            Button("Refresh") { reload() }
                        }.listStyle(.plain)
                    }
                }
            }
        }
        .id("\(conversationId):\(panel):\(app.client?.credentials.sessionToken ?? "")")
        .navigationTitle(panel)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(conversationId):\(panel):\(app.client?.credentials.sessionToken ?? "")") { path=""; content=nil; await load() }
    }
    private func reload() { Task { await load() } }
    @MainActor private func load() async {
        guard let client=app.client else { return }
        generation += 1; let version=generation; loading=true; error=nil
        do {
            if panel == "Files" {
                let result=try await client.workspaceFiles(conversationId,path:path)
                guard version == generation, app.client?.credentials == client.credentials, !Task.isCancelled else { return }
                files=result.data; content=nil
            } else if panel == "Changes" {
                let result=try await client.workspaceChanges(conversationId)
                guard version == generation, app.client?.credentials == client.credentials, !Task.isCancelled else { return }
                content=result.output.isEmpty ? (result.error.isEmpty ? "No changes." : result.error) : result.output
            } else if panel == "Background tasks" {
                let result=try await client.workspaceRuns()
                guard version == generation, app.client?.credentials == client.credentials, !Task.isCancelled else { return }
                runs=result.filter { $0.conversationId == conversationId }
            }
        } catch { if version == generation && !Task.isCancelled { self.error=error.localizedDescription } }
        if version == generation { loading=false }
    }
    private func open(_ file: WorkspaceFile) {
        let target=([path,file.name].filter { !$0.isEmpty }).joined(separator:"/")
        if file.kind == "directory" || file.kind == "dir" { path=target; reload(); return }
        Task {
            guard let client=app.client else { return }; generation += 1; let version=generation
            do { let result=try await client.workspaceFile(conversationId,path:target)
                guard version == generation, app.client?.credentials == client.credentials else { return }; content=result.content
            } catch { if version == generation { self.error=error.localizedDescription } }
        }
    }
    private func stop(_ run: WorkspaceRun) { Task { do { try await app.client?.cancelRun(run.id); await load() } catch { self.error=error.localizedDescription } } }
}

private struct WorkspaceBrowserView: View {
    @Environment(AppModel.self) private var app
    let conversationId: String
    @State private var vm = false
    @State private var address = ""
    @State private var preview: URL?
    @State private var snapshot: WorkspaceBrowser?
    @State private var error: String?
    @State private var text = ""
    @State private var busy = false
    @State private var stopped = false
    var body: some View {
        VStack(spacing:12) {
            Picker("Browser mode",selection:$vm) { Text("Preview").tag(false); Text("VM browser").tag(true) }.pickerStyle(.segmented)
            HStack { TextField("https://example.com",text:$address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL); Button("Go") { navigate() }.disabled(busy) }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
            if vm {
                ScrollView {
                    Text(snapshot?.title ?? "Project browser shared with the agent").font(.caption).foregroundStyle(.secondary)
                    if let image=snapshot?.image, let data=Data(base64Encoded:image), let uiImage=UIImage(data:data) {
                        Image(uiImage:uiImage).resizable().aspectRatio(contentMode:.fit)
                            .accessibilityLabel("Live project browser")
                            .overlay { GeometryReader { geometry in Color.clear.contentShape(Rectangle()).onTapGesture { location in
                                perform(BrowserAction("click",x:location.x / geometry.size.width * 1280,y:location.y / geometry.size.height * 800))
                            } } }
                    }
                    HStack { TextField("Type in selected field",text:$text); Button("Type") { perform(BrowserAction("type",text:text)) } }.disabled(busy)
                    HStack { ForEach(["Enter","Tab","Escape"],id:\.self) { key in Button { perform(BrowserAction("press",key:key)) } label: { Text(key).frame(maxWidth:.infinity) } }; Button { perform(BrowserAction("scroll",delta:600)) } label: { Text("Scroll").frame(maxWidth:.infinity) } }.buttonStyle(.bordered).disabled(busy)
                    Button(stopped ? "Reconnect" : "Close VM browser") { if stopped { stopped=false; perform(BrowserAction("snapshot")) } else { perform(BrowserAction("close")) } }.disabled(busy)
                }
            } else if let preview {
                Link("Open in browser",destination:preview).font(.caption)
                WorkspacePreview(url:preview)
            } else { ContentUnavailableView("Website preview",systemImage:"globe",description:Text("Enter an address above. Some websites only allow opening in your browser.")) }
        }.padding()
        .task(id:vm) {
            guard vm else { return }; stopped=false
            while !Task.isCancelled {
                if !stopped { await act(BrowserAction("snapshot")) }
                do { try await Task.sleep(for:.milliseconds(1500)) } catch { return }
            }
        }
    }
    private func navigate() {
        guard let url=URL(string:address), ["http","https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil, url.user == nil, url.password == nil else { error="Enter an HTTP or HTTPS address without credentials."; return }
        if vm { perform(BrowserAction("navigate",url:url.absoluteString)) } else { error=nil; preview=url }
    }
    private func perform(_ action: BrowserAction) { Task { await act(action) } }
    @MainActor private func act(_ action: BrowserAction) async {
        guard !busy, let client=app.client else { return }; busy=true; defer { busy=false }
        do { let result=try await client.workspaceBrowser(conversationId,action:action)
            guard !Task.isCancelled, app.client?.credentials == client.credentials else { return }
            snapshot=result; error=nil; if result.closed == true { stopped=true }
        } catch { if !Task.isCancelled { self.error=error.localizedDescription; stopped=true } }
    }
}

private struct WorkspacePreview: UIViewRepresentable {
    let url: URL
    final class Coordinator { var requested: URL? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView { let config=WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent(); return WKWebView(frame:.zero,configuration:config) }
    func updateUIView(_ view: WKWebView, context: Context) { if context.coordinator.requested != url { context.coordinator.requested=url; view.load(URLRequest(url:url)) } }
}

@MainActor @Observable private final class WorkspaceTerminalModel {
    var webView: WKWebView?
    var status = "Closing this panel keeps the terminal running. Idle terminals close after 30 minutes."
    var session: String?
    var client: HarnessClient?
    var conversation = ""
    var pending = [String]()
    var sending = false
    var active = false
    var ready = false
    var buffered = [TerminalChunk]()
    func send(_ data: String) {
        guard active, !data.isEmpty else { return }
        guard data.utf8.count <= 16384, pending.count < 32 else { status="Input is too large. Paste a smaller amount."; return }
        pending.append(data)
        guard !sending else { return }; sending=true
        Task { defer { sending=false }; while active, !pending.isEmpty, let client, let session {
            let next=pending.removeFirst()
            do { try await client.terminalInput(conversation,session:session,data:next) }
            catch { pending.removeAll(); status="Input failed. Check the terminal before retrying."; break }
        } }
    }
    func write(_ chunks: [TerminalChunk], reset: Bool) {
        if !ready { if reset { buffered.removeAll() }; buffered.append(contentsOf:chunks); return }
        guard let data=try? JSONSerialization.data(withJSONObject:chunks.map(\.data)), let json=String(data:data,encoding:.utf8) else { return }
        webView?.evaluateJavaScript("window.receive(\(json),\(reset ? "true" : "false"))",completionHandler:nil)
    }
}

private struct WorkspaceTerminalView: View {
    @Environment(AppModel.self) private var app
    let conversationId: String
    @State private var model=WorkspaceTerminalModel()
    @State private var started=false
    @State private var launchCommand: String?
    var body: some View {
        VStack(alignment:.leading) {
            Text(model.status).font(.caption).foregroundStyle(.secondary).padding(.horizontal)
            if started {
                WorkspaceTerminalSurface(model:model)
                Button("End terminal") { Task { if let c=model.client, let id=model.session { do { try await c.terminalInput(conversationId,session:id,close:true) } catch { model.status=error.localizedDescription } } } }.padding()
            } else {
                Button("Start terminal") { launchCommand=nil; started=true }.padding(.horizontal)
                ForEach(["claude", "codex"], id: \.self) { provider in
                    HStack {
                        Button(provider == "claude" ? "Claude Code" : "Codex") { launchCommand="/usr/local/bin/harness-provider \(provider) open\n"; started=true }
                        Spacer()
                        Button("Sign in") { launchCommand="/usr/local/bin/harness-provider \(provider) login\n"; started=true }
                            .accessibilityLabel("Sign in to \(provider)")
                    }.padding(.horizontal)
                }
                Text("The official CLI opens in a separate persistent session. Complete its sign-in link yourself. Provider conversations remain in that CLI.").font(.caption).foregroundStyle(.secondary).padding()
                Spacer()
            }
        }
        .task(id:started) {
            guard started, let client=app.client else { return }
            model.client=client; model.conversation=conversationId; model.active=true
            defer { model.active=false; model.pending.removeAll() }
            do {
                let terminal: WorkspaceTerminal
                if launchCommand != nil { terminal=try await client.openWorkspaceTerminal(conversationId) }
                else {
                    let existing=try await client.workspaceTerminals(conversationId)
                    if let live=existing.data.first(where: { $0.ended != true }) { terminal=live } else { terminal=try await client.openWorkspaceTerminal(conversationId) }
                }
                model.session=terminal.id; model.status="Connected"; var after: UInt64=0
                model.webView?.evaluateJavaScript("window.resizeTerminal?.()",completionHandler:nil)
                if let launchCommand { try await client.terminalInput(conversationId,session:terminal.id,data:launchCommand) }
                while !Task.isCancelled, app.client?.credentials == client.credentials {
                    let output=try await client.terminalOutput(conversationId,session:terminal.id,after:after)
                    guard !Task.isCancelled, app.client?.credentials == client.credentials else { return }
                    model.write(output.chunks,reset:output.truncated); after=output.sequence
                    if output.ended { model.status="Terminal closed"; return }
                    try await Task.sleep(for:.milliseconds(400))
                }
            } catch { if !Task.isCancelled { model.status=error.localizedDescription; started=false } }
        }
    }
}

private struct WorkspaceTerminalSurface: UIViewRepresentable {
    let model: WorkspaceTerminalModel
    func makeCoordinator() -> Coordinator { Coordinator(model:model) }
    func makeUIView(context: Context) -> WKWebView {
        let config=WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator,name:"terminal")
        let view=WKWebView(frame:.zero,configuration:config); view.isOpaque=false; model.webView=view
        if let url=Bundle.main.url(forResource:"terminal",withExtension:"html") { view.loadFileURL(url,allowingReadAccessTo:url.deletingLastPathComponent()) }
        return view
    }
    func updateUIView(_ view: WKWebView,context: Context) {}
    static func dismantleUIView(_ view: WKWebView,coordinator: Coordinator) { view.configuration.userContentController.removeScriptMessageHandler(forName:"terminal"); coordinator.model.webView=nil; coordinator.model.ready=false; coordinator.model.buffered.removeAll() }
    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler {
        let model: WorkspaceTerminalModel
        init(model: WorkspaceTerminalModel) { self.model=model }
        func userContentController(_ controller: WKUserContentController,didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body=message.body as? [String:Any] else { return }
            if body["ready"] as? Bool == true { model.ready=true; model.write(model.buffered,reset:false); model.buffered.removeAll() }
            if let data=body["data"] as? String { model.send(data) }
            if let cols=body["cols"] as? Int, let rows=body["rows"] as? Int { Task { if let client=model.client, let session=model.session, model.active { try? await client.terminalInput(model.conversation,session:session,cols:cols,rows:rows) } } }
        }
    }
}
