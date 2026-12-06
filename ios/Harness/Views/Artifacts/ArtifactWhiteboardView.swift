import HarnessKit
import SwiftUI

struct ArtifactWhiteboardView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: ArtifactEditorModel
    @State private var viewport = BoardViewport()
    @State private var gestureStart: BoardViewport?
    @State private var pinchStart: BoardViewport?
    @State private var pinching = false
    @State private var dragged: BoardElement?
    @State private var selected: String?
    @State private var mode = "select"
    @State private var elementEditor: ArtifactPresentation<BoardElement?>?
    @State private var connectorEditor: ArtifactPresentation<BoardConnector?>?
    @State private var connectingFrom: String?
    @State private var accessibleList = false
    private var board: WhiteboardDocument { model.board ?? .init() }
    var body: some View {
        VStack(spacing: 8) {
            Group {
                if dynamicTypeSize.isAccessibilitySize { VStack(alignment: .leading, spacing: 12) { controls }.frame(maxWidth: .infinity, alignment: .leading) }
                else { ViewThatFits(in: .horizontal) { HStack { controls }; VStack(alignment: .leading) { controls } } }
            }.padding(.horizontal)
            if mode == "connect" { Text(connectingFrom == nil ? "Choose the first element." : "Choose a different destination element.").font(.callout) }
            GeometryReader { geometry in
                Canvas { context, size in draw(context, size: size) }
                    .background(Color(uiColor: .secondarySystemBackground))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag($0) }.onEnded { value in endDrag(value) })
                    .highPriorityGesture(MagnifyGesture().onChanged { value in
                        pinching = true
                        if pinchStart == nil { pinchStart = viewport }
                        guard let start = pinchStart else { return }
                        let anchor = CGPoint(x: value.startAnchor.x * geometry.size.width, y: value.startAnchor.y * geometry.size.height)
                        let scale = min(4, max(0.1, start.scale * value.magnification))
                        viewport = .init(scale: scale, offsetX: anchor.x - (anchor.x - start.offsetX) * scale / start.scale, offsetY: anchor.y - (anchor.y - start.offsetY) * scale / start.scale)
                    }.onEnded { _ in pinchStart = nil; pinching = false; gestureStart = nil; dragged = nil })
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Whiteboard canvas, \(board.elements.count) elements and \(board.connectors.count) connectors")
                    .accessibilityIdentifier("artifact-board-canvas")
                    .accessibilityHint("Use Elements and connectors for accessible selection and editing.")
                    .overlay(alignment: .bottomTrailing) {
                        HStack {
                            Button("Zoom out", systemImage: "minus.magnifyingglass") { zoom(0.8, size: geometry.size) }
                            Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right") { fit(geometry.size) }
                            Button("Zoom in", systemImage: "plus.magnifyingglass") { zoom(1.25, size: geometry.size) }
                        }.labelStyle(.iconOnly).buttonStyle(HarnessQuietButtonStyle()).padding(8).background(.regularMaterial)
                    }
                    .onAppear { fit(geometry.size) }
            }.frame(minHeight: dynamicTypeSize.isAccessibilitySize ? 320 : 250, maxHeight: dynamicTypeSize.isAccessibilitySize ? 320 : nil)
            if let id = selected, let element = board.elements.first(where: { $0.id == id }) {
                let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    Text(element.text.isEmpty ? element.type.rawValue.capitalized : element.text)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1).fixedSize(horizontal: false, vertical: true)
                    if !dynamicTypeSize.isAccessibilitySize { Spacer() }
                    Button("Properties") { elementEditor = .init(value: element) }.frame(minHeight: 44)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            }
        }
        .sheet(item: $elementEditor) { item in NavigationStack { ArtifactElementForm(model: model, element: item.value) } }
        .sheet(item: $connectorEditor) { item in NavigationStack { ArtifactConnectorForm(model: model, connector: item.value) } }
        .sheet(isPresented: $accessibleList) {
            NavigationStack { ArtifactBoardList(model: model) }
        }
    }
    @ViewBuilder private var controls: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Menu {
                Button("Select / move") { mode = "select" }
                Button("Pan") { mode = "pan" }
                Button("Resize") { mode = "resize" }
                Button("Connect") { mode = "connect" }
            } label: {
                Text(mode == "select" ? "Select / move" : mode.capitalized)
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            }.frame(minHeight: 44).accessibilityLabel("Canvas action").accessibilityValue(mode == "select" ? "Select / move" : mode.capitalized)
        } else {
            Picker("Canvas action", selection: $mode) { Text("Select / move").tag("select"); Text("Pan").tag("pan"); Text("Resize").tag("resize"); Text("Connect").tag("connect") }.pickerStyle(.menu)
        }
        Menu("Add", systemImage: "plus") {
            Button("Element") { selected = nil; elementEditor = .init(value: nil) }
            Button("Connector") { connectorEditor = .init(value: nil) }
        }.disabled(!model.canEdit)
        Button { accessibleList = true } label: {
            Label("Elements and connectors", systemImage: "list.bullet")
                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
        }.frame(minHeight: 44)
    }
    private func rect(_ element: BoardElement) -> CGRect {
        CGRect(x: element.x * viewport.scale + viewport.offsetX, y: element.y * viewport.scale + viewport.offsetY, width: element.width * viewport.scale, height: element.height * viewport.scale)
    }
    private func hit(_ point: CGPoint) -> BoardElement? { board.elements.reversed().first { rect($0).contains(point) } }
    private func draw(_ input: GraphicsContext, size: CGSize) {
        let context = input
        for connector in board.connectors {
            guard let a = board.elements.first(where: { $0.id == connector.from }), let b = board.elements.first(where: { $0.id == connector.to }) else { continue }
            let ar = rect(a), br = rect(b); var path = Path(); path.move(to: CGPoint(x: ar.midX, y: ar.midY)); path.addLine(to: CGPoint(x: br.midX, y: br.midY))
            context.stroke(path, with: .color(artifactHex(connector.color)), lineWidth: 2)
            if !connector.label.isEmpty { context.draw(Text(connector.label).font(.callout).foregroundStyle(.primary), at: CGPoint(x: (ar.midX + br.midX) / 2, y: (ar.midY + br.midY) / 2)) }
        }
        for element in board.elements {
            let frame = rect(element)
            let path = element.type == .ellipse ? Path(ellipseIn: frame) : Path(roundedRect: frame, cornerRadius: element.type == .note ? 8 : 0)
            context.fill(path, with: .color(artifactHex(element.color)))
            if selected == element.id { context.stroke(path, with: .color(.accentColor), lineWidth: 3) }
            var clipped = context; clipped.clip(to: path)
            clipped.draw(Text(element.text).font(.body).foregroundStyle(artifactInk(element.color)), in: frame.insetBy(dx: 10, dy: 8))
        }
    }
    private func drag(_ value: DragGesture.Value) {
        if mode == "connect" || pinching { return }
        if gestureStart == nil {
            gestureStart = viewport; dragged = hit(value.startLocation)
            if mode != "pan" { selected = dragged?.id }
        }
        guard let start = gestureStart else { return }
        if mode == "pan" || dragged == nil {
            viewport.offsetX = start.offsetX + value.translation.width; viewport.offsetY = start.offsetY + value.translation.height
        } else if let element = dragged, model.canEdit {
            model.editBoard { doc in
                if mode == "resize" { doc = try ArtifactEditing.resizingElement(element.id, width: max(1, min(10_000, element.width + value.translation.width / start.scale)), height: max(1, min(10_000, element.height + value.translation.height / start.scale)), in: doc) }
                else { doc = try ArtifactEditing.movingElement(element.id, x: max(-1_000_000, min(1_000_000, element.x + value.translation.width / start.scale)), y: max(-1_000_000, min(1_000_000, element.y + value.translation.height / start.scale)), in: doc) }
            }
        }
    }
    private func endDrag(_ value: DragGesture.Value) {
        defer { gestureStart = nil; dragged = nil }
        guard mode == "connect", model.canEdit, let target = hit(value.location) else { return }
        selected = target.id
        if let source = connectingFrom, source != target.id {
            model.editBoard { $0.connectors.append(.init(id: UUID().uuidString, from: source, to: target.id, label: "", color: "#475569")) }; connectingFrom = nil
        } else { connectingFrom = target.id }
    }
    private func zoom(_ factor: Double, size: CGSize) {
        let scale = min(4, max(0.1, viewport.scale * factor)); let x = size.width / 2, y = size.height / 2
        viewport = .init(scale: scale, offsetX: x - (x - viewport.offsetX) * scale / viewport.scale, offsetY: y - (y - viewport.offsetY) * scale / viewport.scale)
    }
    private func fit(_ size: CGSize) {
        let minX = board.elements.map(\.x).min() ?? 0, minY = board.elements.map(\.y).min() ?? 0
        let width = max(100, (board.elements.map { $0.x + $0.width }.max() ?? 800) - minX)
        let height = max(100, (board.elements.map { $0.y + $0.height }.max() ?? 500) - minY)
        let scale = max(0.1, min(4, min(max(1, size.width - 80) / width, max(1, size.height - 80) / height)))
        viewport = .init(scale: scale, offsetX: (size.width - width * scale) / 2 - minX * scale, offsetY: (size.height - height * scale) / 2 - minY * scale)
    }
}

private struct ArtifactBoardList: View {
    @Environment(\.dismiss) private var dismiss
    let model: ArtifactEditorModel
    @State private var editElement: ArtifactPresentation<BoardElement?>?
    @State private var editConnector: ArtifactPresentation<BoardConnector?>?
    var body: some View {
        List {
            Section("Elements") {
                Button("Add element") { editElement = .init(value: nil) }.disabled(!model.canEdit)
                ForEach(model.board?.elements ?? [], id: \.id) { e in Button { editElement = .init(value: e) } label: { VStack(alignment: .leading) { Text(e.text.isEmpty ? e.type.rawValue.capitalized : e.text); Text("Position \(e.x.formatted()), \(e.y.formatted()); size \(e.width.formatted()) × \(e.height.formatted())").font(.callout).foregroundStyle(.secondary) } } }
            }
            Section("Connectors") {
                Button("Add connector") { editConnector = .init(value: nil) }.disabled(!model.canEdit)
                ForEach(model.board?.connectors ?? [], id: \.id) { c in Button { editConnector = .init(value: c) } label: { VStack(alignment: .leading) { Text(c.label.isEmpty ? "Connector" : c.label); Text("\(c.from) → \(c.to)").font(.callout).foregroundStyle(.secondary) } } }
            }
        }.navigationTitle("Elements and connectors")
        .onChange(of: model.revoked) { _, revoked in if revoked { editElement = nil; editConnector = nil; dismiss() } }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $editElement) { item in NavigationStack { ArtifactElementForm(model: model, element: item.value) } }
        .sheet(item: $editConnector) { item in NavigationStack { ArtifactConnectorForm(model: model, connector: item.value) } }
    }
}

private struct ArtifactElementForm: View {
    let model: ArtifactEditorModel
    let original: BoardElement?
    let initial: BoardElement
    @Environment(\.dismiss) private var dismiss
    @State private var value: BoardElement
    @State private var deleting = false
    init(model: ArtifactEditorModel, element: BoardElement?) {
        self.model = model; original = element
        let initial = element ?? BoardElement(id: UUID().uuidString, type: .note, x: 40, y: 40, width: 220, height: 140, text: "", color: "#FEF3C7")
        self.initial = initial; _value = State(initialValue: initial)
    }
    var body: some View {
        ArtifactForm(title: original == nil ? "Add element" : "Element properties", dirty: model.canEdit && value != initial, canSave: model.canEdit, save: {
            guard model.canEdit, artifactValidColor(value.color), value.text.unicodeScalars.count <= 4000 else { throw ArtifactEditorError("Use a valid #RRGGBB color and text up to 4,000 characters.") }
            guard var board = model.board else { return }
            if let index = board.elements.firstIndex(where: { $0.id == value.id }) { board.elements[index] = value } else { board.elements.append(value) }
            board = try ArtifactEditing.movingElement(value.id, x: value.x, y: value.y, in: board)
            board = try ArtifactEditing.resizingElement(value.id, width: value.width, height: value.height, in: board)
            try model.change(.board(board))
        }) {
            Group {
                Picker("Shape", selection: $value.type) { Text("Note").tag(WhiteboardElementType.note); Text("Rectangle").tag(WhiteboardElementType.rectangle); Text("Ellipse").tag(WhiteboardElementType.ellipse) }
                ArtifactField(title: "Text") { TextField("Text", text: $value.text, axis: .vertical).accessibilityLabel("Text") }
                ArtifactField(title: "Color (#RRGGBB)") { TextField("Color (#RRGGBB)", text: $value.color).textInputAutocapitalization(.characters).autocorrectionDisabled().accessibilityLabel("Color (#RRGGBB)") }
                ArtifactField(title: "X position") { TextField("X position", value: $value.x, format: .number).accessibilityLabel("X position") }
                ArtifactField(title: "Y position") { TextField("Y position", value: $value.y, format: .number).accessibilityLabel("Y position") }
                ArtifactField(title: "Width") { TextField("Width", value: $value.width, format: .number).accessibilityLabel("Width") }
                ArtifactField(title: "Height") { TextField("Height", value: $value.height, format: .number).accessibilityLabel("Height") }
                if original != nil { Button("Delete element and attached connectors", role: .destructive) { deleting = true } }
            }.disabled(!model.canEdit)
            Text("Changes remain in this artifact's draft until you Save the artifact.").font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { model.beginForm() }.onDisappear { model.endForm() }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
        .confirmationDialog("Delete this element and its attached connectors?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete from draft", role: .destructive) { model.editBoard { $0 = ArtifactEditing.removingElement(value.id, from: $0) }; dismiss() } }
    }
}

private struct ArtifactConnectorForm: View {
    let model: ArtifactEditorModel
    let original: BoardConnector?
    @Environment(\.dismiss) private var dismiss
    @State private var value: BoardConnector
    @State private var deleting = false
    init(model: ArtifactEditorModel, connector: BoardConnector?) {
        self.model = model; original = connector
        _value = State(initialValue: connector ?? .init(id: UUID().uuidString, from: "", to: "", label: "", color: "#475569"))
    }
    var body: some View {
        ArtifactForm(title: "Connector properties", dirty: model.canEdit && value != original, canSave: model.canEdit, save: {
            guard model.canEdit, let board = model.board, board.elements.contains(where: { $0.id == value.from }), board.elements.contains(where: { $0.id == value.to }), artifactValidColor(value.color), value.label.unicodeScalars.count <= 1000 else { throw ArtifactEditorError("Choose existing endpoint elements, a #RRGGBB color and a label up to 1,000 characters.") }
            var changed = board
            if let index = changed.connectors.firstIndex(where: { $0.id == value.id }) { changed.connectors[index] = value } else { changed.connectors.append(value) }
            try model.change(.board(changed))
        }) {
            Group {
                Picker("From element", selection: $value.from) { Text("Choose element").tag(""); ForEach(model.board?.elements ?? [], id: \.id) { Text($0.text.isEmpty ? $0.id : $0.text).tag($0.id) } }
                Picker("To element", selection: $value.to) { Text("Choose element").tag(""); ForEach(model.board?.elements ?? [], id: \.id) { Text($0.text.isEmpty ? $0.id : $0.text).tag($0.id) } }
                ArtifactField(title: "Label") { TextField("Label", text: $value.label, axis: .vertical).accessibilityLabel("Label") }
                ArtifactField(title: "Color (#RRGGBB)") { TextField("Color (#RRGGBB)", text: $value.color).textInputAutocapitalization(.characters).autocorrectionDisabled().accessibilityLabel("Color (#RRGGBB)") }
                if original != nil { Button("Delete connector", role: .destructive) { deleting = true } }
            }.disabled(!model.canEdit)
        }
        .onAppear { model.beginForm() }.onDisappear { model.endForm() }
        .onChange(of: model.revoked) { _, revoked in if revoked { dismiss() } }
        .confirmationDialog("Delete this connector?", isPresented: $deleting, titleVisibility: .visible) { Button("Delete from draft", role: .destructive) { model.editBoard { $0.connectors.removeAll { $0.id == value.id } }; dismiss() } }
    }
}
