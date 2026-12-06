import Foundation
import Testing
@testable import HarnessKit

@Suite struct ArtifactEditingTests {
    // MARK: CSV parsing

    @Test func parseCSVHandlesQuotesMultilineAndCRLF() throws {
        let rows = try ArtifactEditing.parseCSV(
            "Name,Note\r\n\"Doe, Jane\",\"He said \"\"hi\"\"\"\r\n\"Two\nlines\",42\r\n")
        #expect(rows == [["Name", "Note"], ["Doe, Jane", "He said \"hi\""], ["Two\nlines", "42"]])
    }

    @Test func parseCSVPreservesEmbeddedCRLFInsideQuotes() throws {
        let rows = try ArtifactEditing.parseCSV("a,\"x\r\ny\"\r\nb,c\r\n")
        #expect(rows == [["a", "x\r\ny"], ["b", "c"]])
    }

    @Test func parseCSVHandlesLoneCRAndMixedBreaks() throws {
        let rows = try ArtifactEditing.parseCSV("a,b\rc,d\ne,f\r\n")
        #expect(rows == [["a", "b"], ["c", "d"], ["e", "f"]])
    }

    @Test func parseCSVRejectsUnclosedAndTrailingJunk() {
        #expect(throws: ArtifactEditingError.csvUnclosedQuote) {
            try ArtifactEditing.parseCSV("\"unterminated")
        }
        #expect(throws: ArtifactEditingError.csvUnexpectedTextAfterQuote) {
            try ArtifactEditing.parseCSV("\"closed\"unexpected")
        }
    }

    @Test func parseCSVEnforcesLimits() {
        #expect(throws: ArtifactEditingError.csvTooManyColumns(53)) {
            try ArtifactEditing.parseCSV(Array(repeating: "x", count: 53).joined(separator: ","))
        }
        #expect(throws: ArtifactEditingError.csvTooManyRows(201)) {
            try ArtifactEditing.parseCSV(Array(repeating: "x", count: 201).joined(separator: "\n"))
        }
        #expect(throws: ArtifactEditingError.csvCellTooLong(4001)) {
            try ArtifactEditing.parseCSV(String(repeating: "x", count: 4001))
        }
    }

    @Test func parseCSVCountsScalarsNotGraphemes() throws {
        let combining = "e" + String(repeating: "\u{0301}", count: 3999)
        #expect(combining.unicodeScalars.count == 4000)
        #expect(combining.count == 1)
        #expect(throws: ArtifactEditingError.csvCellTooLong(4001)) {
            try ArtifactEditing.parseCSV(combining + "\u{0301}")
        }
        let parsed = try ArtifactEditing.parseCSV(combining)
        #expect(parsed == [[combining]])
        #expect(parsed[0][0].unicodeScalars.count == 4000)
        #expect(parsed[0][0].count == 1)
    }

    @Test func parseCSVEnforcesByteLimit() {
        let text = String(repeating: "x", count: 512 * 1024 + 1)
        #expect(throws: ArtifactEditingError.self) {
            try ArtifactEditing.parseCSV(text)
        }
    }

    // MARK: CSV export/import

    @Test func csvExportNeutralizesFormulasAndRoundTrips() throws {
        let tab = SheetTab(id: "tab-1", name: "Sheet 1", rows: 12, columns: 8, cells: [
            "A1": SheetCell(value: "=1+1"),
            "B1": SheetCell(value: "+cmd"),
            "C1": SheetCell(value: "Doe, Jane"),
            "A2": SheetCell(value: "He said \"hi\""),
            "B2": SheetCell(value: "<script>alert(1)</script>"),
        ])
        let csv = try ArtifactEditing.csv(from: tab)
        #expect(csv.hasPrefix("'=1+1,'+cmd,\"Doe, Jane\"\r\n"))
        #expect(csv.contains("\"He said \"\"hi\"\"\""))
        #expect(csv.hasSuffix("\r\n"))
        #expect(!csv.contains("\n\n"))

        let parsed = try ArtifactEditing.parseCSV(csv)
        #expect(parsed[0][0] == "'=1+1")
        #expect(parsed[1][0] == "He said \"hi\"")
    }

    @Test func csvExportRejectsOutOfGridAndOversize() throws {
        #expect(throws: ArtifactEditingError.csvTooManyRows(201)) {
            try ArtifactEditing.csv(from: SheetTab(id: "t", name: "S", rows: 201, columns: 8))
        }
        #expect(throws: ArtifactEditingError.csvTooManyColumns(53)) {
            try ArtifactEditing.csv(from: SheetTab(id: "t", name: "S", rows: 12, columns: 53))
        }
        #expect(throws: ArtifactEditingError.csvTooManyRows(0)) {
            try ArtifactEditing.csv(from: SheetTab(id: "t", name: "S", rows: 0, columns: 8))
        }
        #expect(throws: ArtifactEditingError.csvTooManyColumns(0)) {
            try ArtifactEditing.csv(from: SheetTab(id: "t", name: "S", rows: 12, columns: 0))
        }
        let huge = String(repeating: "x", count: 4000)
        let cells = Dictionary(uniqueKeysWithValues: try (1...200).map { row -> (String, SheetCell) in
            (try SheetCoordinate(row: row, column: 1).address, SheetCell(value: huge))
        })
        let tab = SheetTab(id: "t", name: "S", rows: 200, columns: 1, cells: cells)
        #expect(throws: ArtifactEditingError.self) {
            try ArtifactEditing.csv(from: tab)
        }
        let small = SheetTab(id: "t", name: "S", rows: 200, columns: 1, cells: [
            "A1": SheetCell(value: "x"),
        ])
        let smallCSV = try ArtifactEditing.csv(from: small)
        #expect(smallCSV.utf8.count < 512 * 1024)
        #expect(smallCSV.hasPrefix("x\r\n"))
    }

    @Test func csvExportIncludesCellsInsideDeclaredGrid() throws {
        let tab = SheetTab(id: "t", name: "S", rows: 3, columns: 3, cells: [
            "C3": SheetCell(value: "corner"),
        ])
        let csv = try ArtifactEditing.csv(from: tab)
        #expect(csv == "\r\n\r\n,,corner\r\n")
        let parsed = try ArtifactEditing.parseCSV(csv)
        #expect(parsed.count == 3)
        #expect(parsed[2] == ["", "", "corner"])
    }

    @Test func csvExportQuotesEmbeddedCRLF() throws {
        let tab = SheetTab(id: "t", name: "S", rows: 1, columns: 1,
                           cells: ["A1": SheetCell(value: "first\r\nsecond")])
        let csv = try ArtifactEditing.csv(from: tab)
        #expect(csv == "\"first\r\nsecond\"\r\n")
        #expect(try ArtifactEditing.parseCSV(csv) == [["first\r\nsecond"]])
    }

    @Test func csvExportRejectsStoredCellsOutsideGridAndInvalidLengths() {
        for address in ["B1", "A2", "a1", "A01", "BA1"] {
            let tab = SheetTab(id: "t", name: "S", rows: 1, columns: 1,
                               cells: [address: SheetCell(value: "must not disappear")])
            #expect(throws: ArtifactEditingError.self) { try ArtifactEditing.csv(from: tab) }
        }
        for value in [String(repeating: "x", count: 4001), "=" + String(repeating: "x", count: 3999)] {
            let tab = SheetTab(id: "t", name: "S", rows: 1, columns: 1,
                               cells: ["A1": SheetCell(value: value)])
            #expect(throws: ArtifactEditingError.csvCellTooLong(4001)) {
                try ArtifactEditing.csv(from: tab)
            }
        }
    }

    @Test func csvTextNeutralizesFormulaPrefixesWithoutEvaluating() {
        for value in ["=\u{0301}SUM(A1)", "+cmd", "-2", "@data", " \t=1+1", "\r\n+1"] {
            #expect(ArtifactEditing.safeCSVText(value) == "'" + value)
        }
        for value in ["ordinary", "123", "'already safe", "", " \t"] {
            #expect(ArtifactEditing.safeCSVText(value) == value)
        }
    }

    @Test func importReplacesActiveTabAndKeepsOtherTab() throws {
        let other = SheetTab(id: "tab-2", name: "Other", rows: 12, columns: 8,
                             cells: ["A1": SheetCell(value: "keep")])
        let document = SheetDocument(tabs: [
            SheetTab(id: "tab-1", name: "Sheet 1", rows: 12, columns: 8,
                     cells: ["A1": SheetCell(value: "old")]),
            other,
        ], activeTab: "tab-1")

        let next = try ArtifactEditing.importCSV("A,B\r\n=1+1,\"@literal\"\r\n", into: document)
        #expect(next.tabs[0].cells["A2"]?.value == "'=1+1")
        #expect(next.tabs[0].cells["B2"]?.value == "'@literal")
        #expect(next.tabs[0].cells["A1"]?.value == "A")
        #expect(next.tabs[0].cells["B1"]?.value == "B")
        #expect(next.tabs[0].rows == 12 && next.tabs[0].columns == 8)
        #expect(next.tabs[1] == other)
    }

    @Test func importGrowsBoundsAndEnforcesPopulatedLimit() throws {
        let wide = try ArtifactEditing.parseCSV(Array(repeating: "v", count: 52).joined(separator: ","))
        let grown = try ArtifactEditing.importCSV(
            Array(repeating: wide[0].joined(separator: ","), count: 30).joined(separator: "\n"),
            into: SheetDocument(tabs: [SheetTab(id: "tab-1", name: "S", rows: 12, columns: 8)],
                                activeTab: "tab-1"))
        #expect(grown.tabs[0].rows == 30 && grown.tabs[0].columns == 52)

        let otherCells = Dictionary(uniqueKeysWithValues: try (1...52).map { column -> (String, SheetCell) in
            (try SheetCoordinate(row: 1, column: column).address, SheetCell(value: "x"))
        })
        let other = SheetTab(id: "tab-2", name: "Other", rows: 12, columns: 52, cells: otherCells)
        let document = SheetDocument(tabs: [
            SheetTab(id: "tab-1", name: "S", rows: 12, columns: 8),
            other,
        ], activeTab: "tab-1")
        let rows = (1...200).map { _ in Array(repeating: "x", count: 52).joined(separator: ",") }
        #expect(throws: ArtifactEditingError.csvTooManyPopulatedCells(10_452)) {
            try ArtifactEditing.importCSV(rows.joined(separator: "\n"), into: document)
        }
        let shortRows = (1...191).map { _ in Array(repeating: "x", count: 52).joined(separator: ",") }
        let fits = try ArtifactEditing.importCSV(shortRows.joined(separator: "\n"), into: document)
        #expect(fits.tabs[0].cells.count == 191 * 52)
        #expect(fits.tabs[1] == other)
    }

    @Test func importCountsPrefixAndCombiningMarksAsScalars() throws {
        let atLimit = "=" + String(repeating: "\u{0301}", count: 3998)
        let next = try ArtifactEditing.importCSV(atLimit, into: SheetDocument(
            tabs: [SheetTab(id: "tab-1", name: "S", rows: 12, columns: 8)], activeTab: "tab-1"))
        let imported = next.tabs[0].cells["A1"]?.value
        #expect(imported == "'" + atLimit)
        #expect(imported?.unicodeScalars.count == 4000)

        let overLimit = "=" + String(repeating: "\u{0301}", count: 3999)
        #expect(throws: ArtifactEditingError.csvCellTooLong(4001)) {
            try ArtifactEditing.importCSV(overLimit, into: SheetDocument(
                tabs: [SheetTab(id: "tab-1", name: "S", rows: 12, columns: 8)], activeTab: "tab-1"))
        }
    }

    // MARK: Coordinates

    @Test func coordinateRoundTripsAtBoundaries() throws {
        for address in ["A1", "Z20", "AA1", "AZ200"] {
            let coordinate = try SheetCoordinate(address: address)
            #expect(coordinate.address == address)
        }
        let bottomRight = try SheetCoordinate(row: 200, column: 52)
        #expect(bottomRight.address == "AZ200")
    }

    @Test func coordinateRejectsMalformedAndOutOfBounds() {
        #expect(throws: ArtifactEditingError.invalidCoordinate("A0")) {
            try SheetCoordinate(address: "A0")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("a1")) {
            try SheetCoordinate(address: "a1")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("A1x")) {
            try SheetCoordinate(address: "A1x")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("")) {
            try SheetCoordinate(address: "")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("AAA1")) {
            try SheetCoordinate(address: "AAA1")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("A1000")) {
            try SheetCoordinate(address: "A1000")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("A1 ")) {
            try SheetCoordinate(address: "A1 ")
        }
        #expect(throws: ArtifactEditingError.invalidCoordinate("A 1")) {
            try SheetCoordinate(address: "A 1")
        }
        #expect(throws: ArtifactEditingError.coordinateOutOfBounds("BA1")) {
            try SheetCoordinate(address: "BA1")
        }
        #expect(throws: ArtifactEditingError.coordinateOutOfBounds("A201")) {
            try SheetCoordinate(address: "A201")
        }
        #expect(throws: ArtifactEditingError.coordinateOutOfBounds("1:0")) {
            try SheetCoordinate(row: 0, column: 1)
        }
        #expect(throws: ArtifactEditingError.coordinateOutOfBounds("53:1")) {
            try SheetCoordinate(row: 1, column: 53)
        }
        #expect(throws: ArtifactEditingError.coordinateOutOfBounds("1:201")) {
            try SheetCoordinate(row: 201, column: 1)
        }
    }

    // MARK: Whiteboard

    @Test func removingElementDeletesAttachedConnectors() {
        let document = WhiteboardDocument(
            elements: [
                BoardElement(id: "a", type: .note, x: 0, y: 0, width: 10, height: 10, text: "", color: "#fff"),
                BoardElement(id: "b", type: .note, x: 0, y: 0, width: 10, height: 10, text: "", color: "#fff"),
            ],
            connectors: [
                BoardConnector(id: "c1", from: "a", to: "b", label: "", color: "#000"),
                BoardConnector(id: "c2", from: "b", to: "b", label: "", color: "#000"),
            ])
        let next = ArtifactEditing.removingElement("a", from: document)
        #expect(next.elements.map(\.id) == ["b"])
        #expect(next.connectors.map(\.id) == ["c2"])
    }

    @Test func movingAndResizingRejectNonFiniteAndOutOfRange() throws {
        let document = WhiteboardDocument(elements: [
            BoardElement(id: "a", type: .note, x: 0, y: 0, width: 10, height: 10, text: "", color: "#fff"),
        ])
        let moved = try ArtifactEditing.movingElement("a", x: 5, y: -7, in: document)
        #expect(moved.elements[0].x == 5 && moved.elements[0].y == -7)
        let resized = try ArtifactEditing.resizingElement("a", width: 2, height: 3, in: document)
        #expect(resized.elements[0].width == 2 && resized.elements[0].height == 3)

        #expect(throws: ArtifactEditingError.invalidNumber("x")) {
            try ArtifactEditing.movingElement("a", x: .infinity, y: 0, in: document)
        }
        #expect(throws: ArtifactEditingError.numberOutOfRange("x")) {
            try ArtifactEditing.movingElement("a", x: 1_000_001, y: 0, in: document)
        }
        #expect(throws: ArtifactEditingError.numberOutOfRange("width")) {
            try ArtifactEditing.resizingElement("a", width: 0.5, height: 3, in: document)
        }
        #expect(throws: ArtifactEditingError.missingElement("z")) {
            try ArtifactEditing.movingElement("z", x: 0, y: 0, in: document)
        }
    }

    // MARK: Viewport

    @Test func viewportCoordinateRoundTrip() throws {
        let viewport = BoardViewport(scale: 2, offsetX: 30, offsetY: -10)
        let world = try viewport.worldPoint(x: 50, y: 10)
        #expect(world.x == 10 && world.y == 10)
        let screen = try viewport.screenPoint(x: world.x, y: world.y)
        #expect(screen.x == 50 && screen.y == 10)
    }

    @Test func viewportRejectsInvalidScaleAndOffsets() {
        #expect(throws: ArtifactEditingError.numberOutOfRange("viewport scale")) {
            try BoardViewport(scale: 0.05).worldPoint(x: 0, y: 0)
        }
        #expect(throws: ArtifactEditingError.invalidNumber("viewport")) {
            try BoardViewport(offsetX: .nan).screenPoint(x: 0, y: 0)
        }
    }

    @Test func viewportRejectsNonFiniteInputAndOverflow() throws {
        let viewport = BoardViewport(scale: 2, offsetX: 30, offsetY: -10)
        #expect(throws: ArtifactEditingError.invalidNumber("x")) {
            try viewport.worldPoint(x: .infinity, y: 0)
        }
        #expect(throws: ArtifactEditingError.invalidNumber("y")) {
            try viewport.screenPoint(x: 0, y: .nan)
        }
        #expect(throws: ArtifactEditingError.numberOutOfRange("viewport point")) {
            try viewport.screenPoint(x: .greatestFiniteMagnitude, y: 0)
        }
        let finite = try viewport.worldPoint(x: .greatestFiniteMagnitude, y: 0)
        #expect(finite.x.isFinite)
        let tiny = BoardViewport(scale: 0.1, offsetX: 0, offsetY: 0)
        #expect(throws: ArtifactEditingError.numberOutOfRange("viewport point")) {
            try tiny.worldPoint(x: .greatestFiniteMagnitude, y: 0)
        }
        let scaled = BoardViewport(scale: 4, offsetX: 0, offsetY: 0)
        #expect(throws: ArtifactEditingError.numberOutOfRange("viewport point")) {
            try scaled.screenPoint(x: .greatestFiniteMagnitude, y: 0)
        }
        let offset = BoardViewport(scale: 1, offsetX: .greatestFiniteMagnitude, offsetY: 0)
        #expect(throws: ArtifactEditingError.numberOutOfRange("viewport point")) {
            try offset.worldPoint(x: -.greatestFiniteMagnitude, y: 0)
        }
        #expect(throws: ArtifactEditingError.numberOutOfRange("viewport point")) {
            try offset.screenPoint(x: .greatestFiniteMagnitude, y: 0)
        }
    }
}
