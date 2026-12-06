import HarnessKit
import SwiftUI
import UniformTypeIdentifiers

struct ArtifactSheetView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: ArtifactEditorModel
    var onSelectCell: (() -> Void)? = nil
    @State private var selected = "A1"
    @State private var addressInput = "A1"
    @State private var firstRow = 1
    @State private var firstColumn = 1
    @State private var tabEditor: ArtifactPresentation<SheetTab?>?
    @State private var formatting: ArtifactPresentation<(tabID: String, address: String, format: SheetFormat?)>?
    private enum Input: Hashable { case address, value }
    @FocusState private var focusedInput: Input?
    @State private var importing = false
    @State private var importText: String?
    @State private var confirmImport = false
    @State private var exporting = false
    @State private var exportFile: ArtifactFile?
    private var tab: SheetTab? { model.sheet?.tabs.first(where: { $0.id == model.sheetTabID }) }
    private var rows: [Int] { guard let tab else { return [] }; return Array(min(firstRow, tab.rows)...min(tab.rows, firstRow + 11)) }
    private var columns: [Int] { guard let tab else { return [] }; return Array(min(firstColumn, tab.columns)...min(tab.columns, firstColumn + 7)) }
    private var visibleCoordinates: [String] { rows.flatMap { row in columns.map { address(row, $0) } } }
    private var range: String {
        guard let firstR = rows.first, let lastR = rows.last, let firstC = columns.first, let lastC = columns.last else { return "A1:A1" }
        return "\(address(firstR, firstC)):\(address(lastR, lastC))"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 12) {
                        tabControls
                        ArtifactField(title: "Cell address") { addressField }
                        addressActions
                    }
                } else {
                    ViewThatFits(in: .horizontal) { HStack { tabControls }; VStack(alignment: .leading) { tabControls } }
                    HStack { addressField.frame(maxWidth: 100); addressActions }
                }
            }.padding(.horizontal)
            ArtifactField(title: "Value or formula for \(selected)") {
                TextField("Value or formula for \(selected)", text: cellBinding, axis: .vertical)
                    .font(.body.monospaced()).textInputAutocapitalization(.never).autocorrectionDisabled().lineLimit(1...4)
                    .accessibilityLabel("Value or formula for \(selected)").focused($focusedInput, equals: .value)
                    .padding(8).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .disabled(!model.canEdit || tab == nil)
            }.padding(.horizontal).id("artifact-sheet-value")
            Text(model.dirty ? "Unsaved cells show raw input. Save to calculate on the server." : "Server-calculated values · Saved revision \(model.computed?.revision ?? model.baseRevision)")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal)
            if let error = model.computedError { Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal) }
            if let tab {
                if dynamicTypeSize.isAccessibilitySize {
                    rangeControls(tab)
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Text("Cells in \(range)").font(.headline).fixedSize(horizontal: false, vertical: true)
                        ForEach(visibleCoordinates, id: \.self) { coordinate in accessibleCell(coordinate, tab: tab) }
                    }.padding(.horizontal)
                } else {
                    ScrollView([.horizontal, .vertical]) {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 1) { Text("Row").frame(width: 60, height: 44); ForEach(columns, id: \.self) { column in Text(columnName(column)).font(.headline).frame(width: 120, height: 44) } }
                            ForEach(rows, id: \.self) { row in
                                HStack(spacing: 1) {
                                    Text(row.formatted()).monospacedDigit().frame(width: 60, height: 48)
                                    ForEach(columns, id: \.self) { column in cell(address(row, column), tab: tab) }
                                }
                            }
                        }.padding(8)
                    }.scrollDismissesKeyboard(.interactively)
                    rangeControls(tab)
                }
            }
        }
        .task(id: "\(model.sheetTabID)|\(range)|\(model.baseRevision)") { model.sheetRange = range; await model.refreshComputed() }
        .onChange(of: model.sheetTabID) { _, _ in selected = "A1"; addressInput = "A1"; firstRow = 1; firstColumn = 1 }
        .onChange(of: "\(tab?.rows ?? 0)|\(tab?.columns ?? 0)") { _, _ in clampSelection() }
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Hide keyboard") { focusedInput = nil }.frame(minHeight: 44) } }
        .sheet(item: $tabEditor) { item in NavigationStack { ArtifactTabForm(model: model, tab: item.value) } }
        .sheet(item: $formatting) { item in NavigationStack { ArtifactCellFormatForm(model: model, tabID: item.value.tabID, address: item.value.address, format: item.value.format) } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            do { let bytes = try ArtifactFile.read(result.get()); guard let text = String(data: bytes, encoding: .utf8) else { throw ArtifactEditorError("CSV must be UTF-8 text.") }; _ = try ArtifactEditing.parseCSV(text); importText = text; confirmImport = true }
            catch { model.error = error.localizedDescription }
        }
        .confirmationDialog("Replace this tab's cells with CSV?", isPresented: $confirmImport, titleVisibility: .visible) {
            Button("Replace tab cells", role: .destructive) {
                model.editSheet { document in
                    guard let importText else { return }; document.activeTab = model.sheetTabID
                    document = try ArtifactEditing.importCSV(importText, into: document)
                }; firstRow = 1; firstColumn = 1
            }
        } message: { Text("Other tabs are retained. Text beginning with formula-like characters is neutralized as literal text. Save explicitly to commit the imported draft.") }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .commaSeparatedText, defaultFilename: tab?.name ?? "sheet") { result in if case .failure(let error) = result { model.error = error.localizedDescription } }
    }
    private var addressField: some View {
        TextField("Cell address", text: $addressInput).textInputAutocapitalization(.characters).autocorrectionDisabled()
            .accessibilityLabel("Cell address").focused($focusedInput, equals: .address).onSubmit { selectAddress() }
            .frame(minHeight: 44)
    }
    @ViewBuilder private var addressActions: some View {
        Button("Select") { selectAddress() }.fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
        Button("Format") { if let tab { formatting = .init(value: (tab.id, selected, tab.cells[selected]?.format)) } }
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 44).disabled(tab == nil || !model.canEdit)
    }
    private func rangeControls(_ tab: SheetTab) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                Text("First row: \(firstRow)").fixedSize(horizontal: false, vertical: true)
                Stepper("First row", value: $firstRow, in: 1...max(1, tab.rows)).labelsHidden().accessibilityLabel("First row").accessibilityValue(firstRow.formatted())
                Text("First column: \(columnName(firstColumn))").fixedSize(horizontal: false, vertical: true)
                Stepper("First column", value: $firstColumn, in: 1...max(1, tab.columns)).labelsHidden().accessibilityLabel("First column").accessibilityValue(columnName(firstColumn))
            } else {
                Stepper("First row: \(firstRow)", value: $firstRow, in: 1...max(1, tab.rows))
                Stepper("First column: \(columnName(firstColumn))", value: $firstColumn, in: 1...max(1, tab.columns))
            }
            Text("Visible range \(range). Use Cell address to reach any cell in this tab.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal)
    }
    @ViewBuilder private var tabControls: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Menu {
                ForEach(model.sheet?.tabs ?? [], id: \.id) { item in Button(item.name) { selectTab(item.id) } }
            } label: {
                Text("Tab: \(tab?.name ?? "Choose a tab")").fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            }.frame(minHeight: 44)
        } else {
            Picker("Tab", selection: Binding(get: { model.sheetTabID }, set: selectTab)) {
                ForEach(model.sheet?.tabs ?? [], id: \.id) { Text($0.name).tag($0.id) }
            }.pickerStyle(.menu)
        }
        Menu("Tab actions") {
            Button("Add tab") { tabEditor = .init(value: nil) }.disabled(!model.canEdit)
            Button("Edit tab") { tabEditor = .init(value: tab) }.disabled(!model.canEdit || tab == nil)
            Button("Import CSV") { importing = true }.disabled(!model.canEdit || tab == nil)
            Button("Export safe CSV") { do { if let tab { exportFile = ArtifactFile(Data(try ArtifactEditing.csv(from: tab).utf8)); exporting = true } } catch { model.error = error.localizedDescription } }
        }.fixedSize(horizontal: false, vertical: true).frame(minHeight: 44)
    }
    private func selectTab(_ value: String) {
        model.sheetTabID = value
        if model.canEdit { model.editSheet { $0.activeTab = value } }
    }
    private var cellBinding: Binding<String> {
        Binding(get: { tab?.cells[selected]?.value ?? "" }, set: { text in
            let id = model.sheetTabID, coordinate = selected
            model.editSheet { document in
                guard let index = document.tabs.firstIndex(where: { $0.id == id }) else { return }
                let format = document.tabs[index].cells[coordinate]?.format
                if text.isEmpty && format == nil { document.tabs[index].cells.removeValue(forKey: coordinate) }
                else { document.tabs[index].cells[coordinate] = .init(value: text, format: format) }
            }
        })
    }
    private func value(_ coordinate: String, tab: SheetTab) -> String {
        let raw = tab.cells[coordinate]
        let computed = model.computed?.sheet
        return !model.dirty && computed?.tabId == tab.id ? computed?.values[coordinate].map(artifactValue) ?? raw?.value ?? "" : raw?.value ?? ""
    }
    private func accessibleCell(_ coordinate: String, tab: SheetTab) -> some View {
        let text = value(coordinate, tab: tab)
        return Button {
            focusedInput = nil; selected = coordinate; addressInput = coordinate; onSelectCell?()
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(coordinate + (selected == coordinate ? " · Selected" : "")).font(.headline)
                Text(text.isEmpty ? "Empty" : text).font(.body.monospaced())
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(12).background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                .overlay { if selected == coordinate { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2) } }
        }.buttonStyle(.plain).accessibilityLabel("\(coordinate), \(text.isEmpty ? "empty" : text)")
            .accessibilityHint("Select and return to the value and formula field")
    }
    private func cell(_ coordinate: String, tab: SheetTab) -> some View {
        let raw = tab.cells[coordinate]
        let text = value(coordinate, tab: tab)
        return Button { focusedInput = nil; selected = coordinate; addressInput = coordinate } label: {
            Text(text.isEmpty ? " " : text).font(.body).fontWeight(raw?.format?.bold == true ? .bold : .regular)
                .italic(raw?.format?.italic == true).foregroundStyle(raw?.format?.color.map(artifactHex) ?? .primary)
                .lineLimit(2).frame(width: 120, height: 48, alignment: .leading)
                .background(raw?.format?.background.map(artifactHex) ?? Color(uiColor: .secondarySystemBackground))
                .overlay { if selected == coordinate { RoundedRectangle(cornerRadius: 2).stroke(Color.accentColor, lineWidth: 2) } }
        }.buttonStyle(.plain).accessibilityLabel("\(coordinate), \(text.isEmpty ? "empty" : text)")
            .accessibilityHint("Select to edit in the value and formula field")
    }
    private func selectAddress() {
        do { let point = try SheetCoordinate(address: addressInput); guard let tab, point.row <= tab.rows, point.column <= tab.columns else { throw ArtifactEditorError("The cell is outside this tab's dimensions.") }; focusedInput = nil; selected = point.address; firstRow = point.row; firstColumn = point.column; model.error = nil }
        catch { model.error = error.localizedDescription }
    }
    private func address(_ row: Int, _ column: Int) -> String { (try? SheetCoordinate(row: row, column: column).address) ?? "A1" }
    private func clampSelection() {
        guard let tab else { selected = "A1"; addressInput = "A1"; firstRow = 1; firstColumn = 1; return }
        firstRow = min(max(1, firstRow), tab.rows); firstColumn = min(max(1, firstColumn), tab.columns)
        if let point = try? SheetCoordinate(address: selected) { selected = address(min(point.row, tab.rows), min(point.column, tab.columns)) }
        else { selected = "A1" }
        addressInput = selected
    }
    private func columnName(_ column: Int) -> String { address(1, column).filter { $0.isLetter } }
}

private struct ArtifactTabForm: View {
    @Environment(\.dismiss) private var dismiss
    let model: ArtifactEditorModel
    let original: SheetTab?
    @State private var name: String
    @State private var rows: Int
    @State private var columns: Int
    @State private var deleting = false
    init(model: ArtifactEditorModel, tab: SheetTab?) { self.model = model; original = tab; _name = State(initialValue: tab?.name ?? "New tab"); _rows = State(initialValue: tab?.rows ?? 12); _columns = State(initialValue: tab?.columns ?? 8) }
    var body: some View {
        ArtifactForm(title: original == nil ? "Add tab" : "Edit tab", dirty: name != original?.name || rows != original?.rows || columns != original?.columns, canSave: model.canEdit, save: {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.unicodeScalars.count <= 80, var document = model.sheet else { throw ArtifactEditorError("Use a tab name from 1 to 80 characters.") }
            if let original, let index = document.tabs.firstIndex(where: { $0.id == original.id }) {
                for key in document.tabs[index].cells.keys { let point = try SheetCoordinate(address: key); guard point.row <= rows, point.column <= columns else { throw ArtifactEditorError("This size would remove populated cells. Clear those cells first, then resize.") } }
                document.tabs[index].name = name; document.tabs[index].rows = rows; document.tabs[index].columns = columns
            } else {
                guard document.tabs.count < 20 else { throw ArtifactEditorError("A sheet can contain at most 20 tabs.") }
                let id = UUID().uuidString; document.tabs.append(.init(id: id, name: name, rows: rows, columns: columns)); document.activeTab = id
            }
            try model.change(.sheet(document))
            model.sheetTabID = document.activeTab
        }) {
            ArtifactField(title: "Tab name") { TextField("Tab name", text: $name).accessibilityLabel("Tab name") }
            Stepper("Rows: \(rows)", value: $rows, in: 1...200)
            Stepper("Columns: \(columns)", value: $columns, in: 1...52)
            if original != nil { Button("Delete tab", role: .destructive) { deleting = true }.disabled((model.sheet?.tabs.count ?? 0) <= 1 || !model.canEdit) }
            Text("Shrinking cannot silently delete cells. A sheet must retain at least one tab.").font(.callout).foregroundStyle(.secondary)
        }.onAppear { model.beginForm() }.onDisappear { model.endForm() }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
        .confirmationDialog("Delete this tab and all its cells?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete tab from draft", role: .destructive) {
            model.editSheet { document in guard document.tabs.count > 1, let original else { return }; document.tabs.removeAll { $0.id == original.id }; if document.activeTab == original.id, let next = document.tabs.first { document.activeTab = next.id; model.sheetTabID = next.id } }; dismiss()
        } }
    }
}

private struct ArtifactCellFormatForm: View {
    @Environment(\.dismiss) private var dismiss
    let model: ArtifactEditorModel
    let tabID: String
    let address: String
    let original: SheetFormat?
    @State private var bold: Bool
    @State private var italic: Bool
    @State private var color: String
    @State private var background: String
    init(model: ArtifactEditorModel, tabID: String, address: String, format: SheetFormat?) { self.model = model; self.tabID = tabID; self.address = address; original = format; _bold = State(initialValue: format?.bold ?? false); _italic = State(initialValue: format?.italic ?? false); _color = State(initialValue: format?.color ?? ""); _background = State(initialValue: format?.background ?? "") }
    var body: some View {
        ArtifactForm(title: "Format \(address)", dirty: bold != (original?.bold ?? false) || italic != (original?.italic ?? false) || color != (original?.color ?? "") || background != (original?.background ?? ""), canSave: model.canEdit, save: {
            guard color.isEmpty || artifactValidColor(color), background.isEmpty || artifactValidColor(background), var document = model.sheet, let index = document.tabs.firstIndex(where: { $0.id == tabID }) else { throw ArtifactEditorError("Colors must be #RRGGBB, or empty for the default.") }
            let raw = document.tabs[index].cells[address]?.value ?? ""
            let format = !bold && !italic && color.isEmpty && background.isEmpty ? nil : SheetFormat(bold: bold ? true : nil, italic: italic ? true : nil, color: color.isEmpty ? nil : color, background: background.isEmpty ? nil : background)
            if raw.isEmpty && format == nil { document.tabs[index].cells.removeValue(forKey: address) } else { document.tabs[index].cells[address] = .init(value: raw, format: format) }
            try model.change(.sheet(document))
        }) {
            Toggle("Bold", isOn: $bold); Toggle("Italic", isOn: $italic)
            ArtifactField(title: "Text color") { TextField("Text color (#RRGGBB or empty)", text: $color).textInputAutocapitalization(.characters).accessibilityLabel("Text color (#RRGGBB or empty)") }
            ArtifactField(title: "Background color") { TextField("Background (#RRGGBB or empty)", text: $background).textInputAutocapitalization(.characters).accessibilityLabel("Background (#RRGGBB or empty)") }
        }.onAppear { model.beginForm() }.onDisappear { model.endForm() }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
    }
}
