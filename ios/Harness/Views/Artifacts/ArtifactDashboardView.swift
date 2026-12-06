import Charts
import HarnessKit
import SwiftUI

struct ArtifactDashboardView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: ArtifactEditorModel
    @State private var configuring: ArtifactPresentation<DashboardChart?>?
    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize { content }
            else { ScrollView { content } }
        }
        .sheet(item: $configuring) { item in NavigationStack { ArtifactChartForm(model: model, chart: item.value) } }
    }
    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 24) {
            let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout())
            layout {
                Button("Add chart", systemImage: "plus") { configuring = .init(value: nil) }.disabled(!model.canEdit || (model.dashboard?.charts.count ?? 0) >= 20)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
                if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                Button("Refresh data", systemImage: "arrow.clockwise") { Task { await model.refreshComputed() } }.disabled(model.computing || model.dirty)
                    .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
            }
            Text(model.dirty ? "Save the dashboard to load authoritative chart data for this configuration." : "Values come from source sheets you can access. Source access is checked on every refresh.").font(.callout).foregroundStyle(.secondary)
            if let error = model.computedError { Text(error).foregroundStyle(.red) }
            if model.dashboard?.charts.isEmpty == true { ContentUnavailableView("No charts yet", systemImage: "chart.bar", description: Text("Add a chart using an accessible sheet.")) }
            ForEach(model.dashboard?.charts ?? [], id: \.id) { chart in
                VStack(alignment: .leading, spacing: 12) {
                    Text(chart.title.isEmpty ? "Untitled chart" : chart.title).font(.headline)
                    if model.canEdit { Button("Configure \(chart.title.isEmpty ? "chart" : chart.title)") { configuring = .init(value: chart) }.fixedSize(horizontal: false, vertical: true).frame(minHeight: 44) }
                    if let data = model.computed?.dashboard?.charts.first(where: { $0.id == chart.id }), !model.dirty {
                        if let error = data.error { Text(error == "source_unavailable" ? "Source unavailable. Previous values have been cleared." : "The selected range is unavailable. Previous values have been cleared.").foregroundStyle(.secondary) }
                        else {
                            Text("Source revision \(data.sourceRevision ?? 0) · \(data.range ?? chart.range)").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                            if chart.type != .table, let series = data.series { ArtifactNativeChart(series: series, type: chart.type) }
                            if let matrix = data.matrix {
                                if chart.type == .table { ArtifactDataTable(matrix: matrix) }
                                else { DisclosureGroup { ArtifactDataTable(matrix: matrix) } label: { Text("Table of all values").fixedSize(horizontal: false, vertical: true) } }
                            }
                        }
                    } else { Text(model.computing ? "Refreshing values…" : "No current saved values.").foregroundStyle(.secondary) }
                }.padding(.bottom, 16)
                Divider()
            }
        }.padding().frame(maxWidth: 900)
    }
}

private struct ArtifactChartPoint: Identifiable {
    let id: String
    let row: String
    let series: String
    let segment: String
    let value: Double
}

private struct ArtifactNativeChart: View {
    let series: ComputedSeries
    let type: ChartType
    private var points: [ArtifactChartPoint] {
        var output: [ArtifactChartPoint] = []
        for column in series.headers.indices {
            var segment = 0
            for (index, row) in series.rows.prefix(100).enumerated() {
                guard row.values.indices.contains(column), let value = row.values[column].numberValue, value.isFinite else { segment += 1; continue }
                output.append(.init(id: "\(index)-\(column)", row: "\(index + 1). \(row.label)", series: "\(column + 1). \(series.headers[column])", segment: "\(column)-\(segment)", value: value))
            }
        }
        return output
    }
    var body: some View {
        if points.isEmpty { Text("No numeric data in this range.").foregroundStyle(.secondary) }
        else {
            Chart(points) { point in
                if type == .bar {
                    BarMark(x: .value("Row", point.row), y: .value("Value", point.value))
                        .foregroundStyle(by: .value("Series", point.series)).position(by: .value("Series", point.series))
                        .accessibilityLabel("\(point.row), \(point.series)").accessibilityValue(point.value.formatted())
                } else {
                    LineMark(x: .value("Row", point.row), y: .value("Value", point.value), series: .value("Segment", point.segment))
                        .foregroundStyle(by: .value("Series", point.series)).symbol(by: .value("Series", point.series))
                        .accessibilityLabel("\(point.row), \(point.series)").accessibilityValue(point.value.formatted())
                }
            }.frame(height: 280).chartScrollableAxes(.horizontal).chartXVisibleDomain(length: min(8, max(1, series.rows.count)))
                .chartLegend(position: .bottom, alignment: .leading)
            if series.rows.count > 100 { Text("The chart shows the first 100 rows. The table contains all returned values.").font(.callout).foregroundStyle(.secondary) }
        }
    }
}

private struct ArtifactDataTable: View {
    let matrix: [[ArtifactJSON]]
    var body: some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(matrix.indices, id: \.self) { row in
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(matrix[row].indices, id: \.self) { column in
                            Text(artifactValue(matrix[row][column])).fontWeight(row == 0 ? .semibold : .regular)
                                .monospacedDigit().frame(width: 140, alignment: .leading).frame(minHeight: 44, alignment: .leading)
                                .accessibilityLabel("Row \(row + 1), column \(column + 1), \(artifactValue(matrix[row][column]))")
                        }
                    }.padding(.vertical, 4)
                    Divider()
                }
            }
        }.accessibilityLabel("Chart data table")
    }
}

private struct ArtifactChartForm: View {
    @Environment(\.dismiss) private var dismiss
    let model: ArtifactEditorModel
    let original: DashboardChart?
    @State private var value: DashboardChart
    @State private var sources: [Artifact] = []
    @State private var tabs: [SheetTab] = []
    @State private var loading = false
    @State private var sourceRequest = 0
    @State private var error: String?
    @State private var deleting = false
    init(model: ArtifactEditorModel, chart: DashboardChart?) {
        self.model = model; original = chart
        _value = State(initialValue: chart ?? .init(id: UUID().uuidString, type: .bar, title: "", sourceId: "", tabId: "", range: "A1:B8"))
    }
    var body: some View {
        ArtifactForm(title: original == nil ? "Add chart" : "Chart configuration", dirty: value != original, canSave: model.canEdit && !loading && tabs.contains(where: { $0.id == value.tabId }), save: {
            guard value.title.unicodeScalars.count <= 160, var document = model.dashboard else { throw ArtifactEditorError("Chart titles are limited to 160 characters.") }
            let parts = value.range.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 1 || parts.count == 2, let first = parts.first, let last = parts.last else { throw ArtifactEditorError("Use a range such as A1:C12.") }
            let a = try SheetCoordinate(address: String(first)), b = try SheetCoordinate(address: String(last))
            guard a.row <= b.row, a.column <= b.column, let tab = tabs.first(where: { $0.id == value.tabId }), b.row <= tab.rows, b.column <= tab.columns, (b.row-a.row+1) * (b.column-a.column+1) <= 10_000 else { throw ArtifactEditorError("Choose an ordered range within the source tab, up to 10,000 cells.") }
            if let index = document.charts.firstIndex(where: { $0.id == value.id }) { document.charts[index] = value }
            else { guard document.charts.count < 20 else { throw ArtifactEditorError("A dashboard can contain at most 20 charts.") }; document.charts.append(value) }
            try model.change(.dashboard(document))
        }) {
            ArtifactField(title: "Chart title") { TextField("Chart title", text: $value.title).accessibilityLabel("Chart title") }
            Picker("Chart type", selection: $value.type) { Text("Bar").tag(ChartType.bar); Text("Line").tag(ChartType.line); Text("Table").tag(ChartType.table) }
            Picker("Source sheet", selection: $value.sourceId) {
                if !sources.contains(where: { $0.id == value.sourceId }) { Text(value.sourceId.isEmpty ? "Choose a sheet" : "Unavailable source").tag(value.sourceId) }
                ForEach(sources) { Text($0.title).tag($0.id) }
            }
            Picker("Source tab", selection: $value.tabId) {
                if !tabs.contains(where: { $0.id == value.tabId }) { Text("Choose a tab").tag(value.tabId) }
                ForEach(tabs, id: \.id) { Text($0.name).tag($0.id) }
            }
            ArtifactField(title: "Range") { TextField("Range, for example A1:C12", text: $value.range).textInputAutocapitalization(.characters).autocorrectionDisabled().accessibilityLabel("Range, for example A1:C12") }
            Text("The first row supplies series names, and the first column supplies row labels. Values are calculated by the server after Save.").font(.callout).foregroundStyle(.secondary)
            if loading { ProgressView("Loading accessible source…") }
            if let error { Text(error).foregroundStyle(.red) }
            if original != nil { Button("Delete chart", role: .destructive) { deleting = true }.disabled(!model.canEdit) }
        }
        .onAppear { model.beginForm() }.onDisappear { model.endForm() }
        .onChange(of: model.revoked) { _, revoked in if revoked { tabs = []; sources = []; dismiss() } }
        .task { do { let rows = try await model.client.artifacts(); guard !Task.isCancelled else { return }; sources = rows.filter { $0.kind == .sheet }; if value.sourceId.isEmpty, let first = sources.first { value.sourceId = first.id } } catch { if !Task.isCancelled { self.error = error.localizedDescription } } }
        .task(id: value.sourceId) {
            sourceRequest += 1; let request = sourceRequest
            tabs = []; loading = false; guard !value.sourceId.isEmpty else { return }; loading = true
            defer { if sourceRequest == request { loading = false } }
            let source = value.sourceId
            do {
                let artifact = try await model.client.artifact(source); guard !Task.isCancelled, value.sourceId == source, artifact.kind == .sheet, let json = artifact.document else { return }
                tabs = try SheetDocument(json: json).tabs
                if !tabs.contains(where: { $0.id == value.tabId }), let first = tabs.first { value.tabId = first.id }
                error = nil
            } catch { if !Task.isCancelled, value.sourceId == source { tabs = []; self.error = error.localizedDescription } }
        }
        .confirmationDialog("Delete this chart from the draft?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete chart", role: .destructive) { model.editDashboard { $0.charts.removeAll { $0.id == value.id } }; dismiss() } }
    }
}
