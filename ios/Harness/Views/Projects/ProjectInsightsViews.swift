import HarnessKit
import SwiftUI

// MARK: Codebase diagram

/// A zoomable picture of the project's repository: files grouped by folder,
/// lines for imports, with the project's feature map layered on top.
struct ProjectCodeGraphView: View {
    @Environment(AppModel.self) private var app
    let project: Project
    let map: ProjectMap?
    @State private var graph: CodeGraph?
    @State private var scannedAt: String?
    @State private var loading = false
    @State private var scanning = false
    @State private var error: String?
    @State private var layout: GraphLayout?
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero
    @State private var selected: String?
    @State private var feature: String?

    private var canScan: Bool { project.kind == "sandbox" && project.access?.role != "member" && !project.archived }
    private var features: [ProjectNode] { (map?.nodes ?? []).filter { $0.kind != "file" && ($0.path ?? "").isEmpty == false } }
    private var highlighted: Set<String> {
        guard let feature, let node = map?.nodes.first(where: { $0.id == feature }), let path = node.path, let graph else { return [] }
        let folder = path.hasSuffix("/") ? path : path + "/"
        return Set(graph.files.map(\.path).filter { $0 == path || $0.hasPrefix(folder) })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let graph, let layout {
                canvas(graph, layout)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .overlay(alignment: .bottom) { if let selected { fileCard(selected, graph) } }
                    .overlay(alignment: .topLeading) { legend(graph) }
            } else if loading {
                HarnessProgressView(title: "Loading the diagram…").frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No diagram yet", systemImage: "point.3.filled.connected.trianglepath.dotted")
                } description: {
                    Text(canScan ? "Scan the project's workspace to draw its folders, files and how they import each other."
                                 : project.kind == "sandbox" ? "Only the project owner can scan its workspace."
                                 : "Diagrams are available for projects that run in your private workspace.")
                } actions: {
                    if canScan { Button("Scan project") { Task { await scan() } }.buttonStyle(.borderedProminent).foregroundStyle(HarnessPalette.onAccent).disabled(scanning) }
                }
                .frame(maxHeight: .infinity)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding() }
        }
        .background(HarnessPalette.canvas)
        .navigationTitle("Codebase")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !features.isEmpty && graph != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Highlight a feature", selection: $feature) {
                            Text("No highlight").tag(String?.none)
                            ForEach(features) { node in Text(node.label).tag(String?.some(node.id)) }
                        }
                    } label: { Label("Features", systemImage: feature == nil ? "sparkles" : "sparkles.rectangle.stack") }
                }
            }
            if canScan && graph != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    if scanning { ProgressView() }
                    else { Button("Scan again", systemImage: "arrow.clockwise") { Task { await scan() } } }
                }
            }
        }
        .task(id: app.accountKey) { await load() }
    }

    private func canvas(_ graph: CodeGraph, _ layout: GraphLayout) -> some View {
        let lit = highlighted
        return GeometryReader { geo in
            let fit = min(geo.size.width / max(layout.size.width, 1), geo.size.height / max(layout.size.height, 1)) * 0.92
            let origin = CGPoint(x: (geo.size.width - layout.size.width * fit * scale) / 2 + offset.width,
                                 y: (geo.size.height - layout.size.height * fit * scale) / 2 + offset.height)
            let k = fit * scale
            Canvas { ctx, _ in
                ctx.translateBy(x: origin.x, y: origin.y)
                ctx.scaleBy(x: k, y: k)
                for cluster in layout.clusters {
                    let r = CGRect(x: cluster.center.x - cluster.radius, y: cluster.center.y - cluster.radius, width: cluster.radius * 2, height: cluster.radius * 2)
                    ctx.fill(Path(ellipseIn: r), with: .color(HarnessPalette.accent.opacity(0.05)))
                    ctx.stroke(Path(ellipseIn: r), with: .color(HarnessPalette.accent.opacity(0.18)), lineWidth: 1 / k)
                }
                var lines = Path(), hot = Path()
                for edge in graph.edges {
                    guard let a = layout.points[edge.from], let b = layout.points[edge.to] else { continue }
                    let linked = selected == edge.from || selected == edge.to || (lit.contains(edge.from) && lit.contains(edge.to))
                    if linked { hot.move(to: a); hot.addLine(to: b) } else { lines.move(to: a); lines.addLine(to: b) }
                }
                ctx.stroke(lines, with: .color(.secondary.opacity(lit.isEmpty && selected == nil ? 0.22 : 0.08)), lineWidth: 0.6 / k)
                ctx.stroke(hot, with: .color(HarnessPalette.accent.opacity(0.9)), lineWidth: 1.4 / k)
                let dot = max(3, 5 / k)
                for file in graph.files {
                    guard let p = layout.points[file.path] else { continue }
                    let size = dot * (selected == file.path ? 2.2 : lit.contains(file.path) ? 1.6 : 1)
                    let dim = !lit.isEmpty && !lit.contains(file.path) && selected != file.path
                    ctx.fill(Path(ellipseIn: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)),
                             with: .color(langColor(file.lang).opacity(dim ? 0.25 : 1)))
                }
                for cluster in layout.clusters {
                    let font = Font.system(size: max(11, 13 / k), weight: .semibold)
                    ctx.draw(Text(cluster.name).font(font).foregroundStyle(.primary),
                             at: CGPoint(x: cluster.center.x, y: cluster.center.y - cluster.radius - 10 / k), anchor: .bottom)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                SimultaneousGesture(
                    MagnifyGesture().onChanged { scale = min(12, max(0.4, baseScale * $0.magnification)) }.onEnded { _ in baseScale = scale },
                    DragGesture(minimumDistance: 4).onChanged { offset = CGSize(width: baseOffset.width + $0.translation.width, height: baseOffset.height + $0.translation.height) }
                        .onEnded { _ in baseOffset = offset }
                )
            )
            .onTapGesture(count: 2) { withAnimation { scale = 1; baseScale = 1; offset = .zero; baseOffset = .zero } }
            .onTapGesture { location in
                let point = CGPoint(x: (location.x - origin.x) / k, y: (location.y - origin.y) / k)
                let hit = layout.points.min { a, b in a.value.distance(to: point) < b.value.distance(to: point) }
                if let hit, hit.value.distance(to: point) < 14 / k { selected = hit.key } else { selected = nil }
            }
            .accessibilityElement()
            .accessibilityLabel("Diagram of \(graph.files.count) files in \(layout.clusters.count) folders")
            .accessibilityHint("Pinch to zoom, drag to move, double-tap to reset. The file list below is easier to read with VoiceOver.")
        }
    }

    private func legend(_ graph: CodeGraph) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(graph.files.count) files · \(graph.edges.count) imports").font(.caption.weight(.semibold))
            if graph.truncated { Text("Large project: only the first files were drawn.").font(.caption2) }
            if let scannedAt { Text("Scanned \(scannedAt.prefix(16).replacingOccurrences(of: "T", with: " "))").font(.caption2).foregroundStyle(.secondary) }
            NavigationLink("List view") { CodeGraphListView(graph: graph) }.font(.caption)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .padding(8)
    }

    private func fileCard(_ path: String, _ graph: CodeGraph) -> some View {
        let file = graph.files.first { $0.path == path }
        let out = graph.edges.filter { $0.from == path }.count
        let into = graph.edges.filter { $0.to == path }.count
        let owners = (map?.nodes ?? []).filter { n in n.kind != "file" && n.path.map { path.hasPrefix($0) } == true }.map(\.label)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(path).font(.callout.monospaced()).lineLimit(2).textSelection(.enabled)
                Spacer()
                Button { selected = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .accessibilityLabel("Close")
            }
            Text("\(file?.lang ?? "file") · \(file?.lines ?? 0) lines · imports \(out) · imported by \(into)").font(.caption).foregroundStyle(.secondary)
            if !owners.isEmpty { Text("Part of: " + owners.joined(separator: ", ")).font(.caption) }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .padding(12)
    }

    private func load() async {
        guard let client = app.client else { return }
        loading = true; defer { loading = false }
        do { apply(try await client.codeGraph(projectId: project.id)) }
        catch { self.error = error.localizedDescription }
    }

    private func scan() async {
        guard let client = app.client, !scanning else { return }
        scanning = true; defer { scanning = false }
        do { apply(try await client.scanProject(project.id)); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func apply(_ response: CodeGraphResponse) {
        graph = response.graph
        scannedAt = response.scannedAt
        layout = response.graph.map(GraphLayout.init)
        selected = nil
    }
}

private func langColor(_ lang: String) -> Color {
    switch lang {
    case "rust": Color(red: 0.80, green: 0.36, blue: 0.20)
    case "swift": Color(red: 0.95, green: 0.45, blue: 0.25)
    case "python": Color(red: 0.22, green: 0.45, blue: 0.70)
    case "typescript", "javascript": Color(red: 0.85, green: 0.70, blue: 0.10)
    case "go": Color(red: 0.0, green: 0.62, blue: 0.75)
    case "c", "cpp": Color(red: 0.40, green: 0.40, blue: 0.70)
    case "sql": Color(red: 0.45, green: 0.55, blue: 0.35)
    default: HarnessPalette.accent
    }
}

private extension CGPoint {
    func distance(to p: CGPoint) -> CGFloat { hypot(x - p.x, y - p.y) }
}

/// Folders become circles packed in rows; files spiral out from each centre.
struct GraphLayout {
    struct Cluster { let name: String; let center: CGPoint; let radius: CGFloat }
    var clusters: [Cluster] = []
    var points: [String: CGPoint] = [:]
    var size: CGSize = .zero

    init(_ graph: CodeGraph) {
        func key(_ path: String, depth: Int) -> String {
            let parts = path.split(separator: "/").dropLast()
            return parts.isEmpty ? "(root)" : parts.prefix(depth).joined(separator: "/")
        }
        var depth = 1
        var groups = Dictionary(grouping: graph.files.map(\.path)) { key($0, depth: depth) }
        while groups.count < 4 && depth < 4 && graph.files.count > 20 {
            let deeper = Dictionary(grouping: graph.files.map(\.path)) { key($0, depth: depth + 1) }
            if deeper.count == groups.count { break }
            depth += 1; groups = deeper
        }
        let ordered = groups.sorted { $0.value.count == $1.value.count ? $0.key < $1.key : $0.value.count > $1.value.count }
        let spacing: CGFloat = 9
        let radii = ordered.map { CGFloat(spacing * sqrt(Double($0.value.count)) + 18) }
        let area = radii.reduce(0) { $0 + pow($1 * 2 + 40, 2) }
        let rowWidth = max(sqrt(area) * 1.3, (radii.first ?? 0) * 2 + 40)
        var x: CGFloat = 0, y: CGFloat = 30, rowHeight: CGFloat = 0
        for (i, group) in ordered.enumerated() {
            let r = radii[i], d = r * 2 + 40
            if x + d > rowWidth && x > 0 { x = 0; y += rowHeight; rowHeight = 0 }
            let center = CGPoint(x: x + d / 2, y: y + d / 2)
            clusters.append(.init(name: group.key, center: center, radius: r))
            for (j, path) in group.value.sorted().enumerated() {
                let angle = Double(j) * 2.399963
                let dist = spacing * sqrt(Double(j) + 0.5)
                points[path] = CGPoint(x: center.x + CGFloat(cos(angle) * dist), y: center.y + CGFloat(sin(angle) * dist))
            }
            x += d; rowHeight = max(rowHeight, d + 24)
            size.width = max(size.width, x)
        }
        size.height = y + rowHeight
    }
}

/// The same scan as a list, for reading and for VoiceOver.
private struct CodeGraphListView: View {
    let graph: CodeGraph
    var body: some View {
        let imports = Dictionary(grouping: graph.edges, by: \.from)
        let importedBy = Dictionary(grouping: graph.edges, by: \.to)
        let folders = Dictionary(grouping: graph.files) { f -> String in
            let parts = f.path.split(separator: "/").dropLast()
            return parts.isEmpty ? "(root)" : parts.joined(separator: "/")
        }
        List {
            ForEach(folders.keys.sorted(), id: \.self) { folder in
                Section(folder) {
                    ForEach(folders[folder] ?? [], id: \.path) { file in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.path.split(separator: "/").last.map(String.init) ?? file.path).font(.body.monospaced())
                            Text("\(file.lang) · \(file.lines) lines · imports \(imports[file.path]?.count ?? 0) · imported by \(importedBy[file.path]?.count ?? 0)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("Files")
    }
}

// MARK: Skills and connectors

struct ProjectIntegrationsView: View {
    @Environment(AppModel.self) private var app
    let projectId: String
    @State private var value: ProjectIntegrations?
    @State private var error: String?

    var body: some View {
        List {
            if let value {
                Section {
                    ForEach(value.skills) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(s.name); Spacer(); scopeBadge(s.scope) }
                            if !s.description.isEmpty { Text(s.description).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                        }
                    }
                    if value.skills.isEmpty { Text("No skills available.").foregroundStyle(.secondary) }
                } header: { Text("Skills") }
                Section {
                    ForEach(value.connectors) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(c.name); Spacer(); scopeBadge(c.scope) }
                            Text("\(c.toolCount) tools · \(c.global ? "Shared by an admin" : "Yours")").font(.caption).foregroundStyle(.secondary)
                            if let e = c.lastError, !e.isEmpty { Text(e).font(.caption).foregroundStyle(.red).lineLimit(2) }
                        }
                    }
                    if value.connectors.isEmpty { Text("No connectors available.").foregroundStyle(.secondary) }
                } header: { Text("Connectors") } footer: {
                    Text("Change which projects can use a skill or connector from the Memory and Integrations tabs.")
                }
            } else if let error {
                Text(error).foregroundStyle(.red)
            } else { HarnessProgressView(title: "Loading…") }
        }
        .navigationTitle("Skills & connectors")
        .refreshable { await load() }
        .task(id: app.accountKey) { await load() }
    }

    private func scopeBadge(_ scope: String) -> some View {
        Text(scope == "project" ? "This project" : "All projects")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((scope == "project" ? HarnessPalette.accent : Color.secondary).opacity(0.15), in: Capsule())
    }

    private func load() async {
        guard let client = app.client else { return }
        do { value = try await client.projectIntegrations(projectId); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
