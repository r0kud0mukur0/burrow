import Foundation

// MARK: - Errors

public enum ArtifactEditingError: Error, LocalizedError, Equatable, Sendable {
    case invalidCoordinate(String)
    case coordinateOutOfBounds(String)
    case csvTooLarge(Int)
    case csvUnexpectedTextAfterQuote
    case csvUnexpectedQuote
    case csvUnclosedQuote
    case csvTooManyRows(Int)
    case csvTooManyColumns(Int)
    case csvCellTooLong(Int)
    case csvTooManyPopulatedCells(Int)
    case missingTab(String)
    case missingElement(String)
    case invalidNumber(String)
    case numberOutOfRange(String)

    public var errorDescription: String? {
        switch self {
        case .invalidCoordinate(let value):
            return "Invalid cell coordinate: \(value)"
        case .coordinateOutOfBounds(let value):
            return "Cell is out of bounds: \(value)"
        case .csvTooLarge(let bytes):
            return "CSV files are limited to 512 KiB (received \(bytes) bytes)."
        case .csvUnexpectedTextAfterQuote:
            return "Unexpected text after a quoted CSV field."
        case .csvUnexpectedQuote:
            return "Unexpected quote in CSV field."
        case .csvUnclosedQuote:
            return "Unclosed quoted CSV field."
        case .csvTooManyRows(let count):
            return "CSV exceeds the 200 row limit (received \(count))."
        case .csvTooManyColumns(let count):
            return "CSV exceeds the 52 column limit (received \(count))."
        case .csvCellTooLong(let length):
            return "CSV cell exceeds the 4000 character limit (received \(length))."
        case .csvTooManyPopulatedCells(let count):
            return "Sheets are limited to 10,000 populated cells (import would produce \(count))."
        case .missingTab(let id):
            return "The selected tab no longer exists: \(id)"
        case .missingElement(let id):
            return "No whiteboard element with id \(id)"
        case .invalidNumber(let field):
            return "\(field) must be a finite number."
        case .numberOutOfRange(let field):
            return "\(field) is out of range."
        }
    }
}

// MARK: - Coordinates

/// A one-based cell coordinate within the 200 row by 52 column sheet grid.
public struct SheetCoordinate: Equatable, Sendable {
    public let row: Int
    public let column: Int

    public static let maxRows = 200
    public static let maxColumns = 52

    /// Parses an uppercase `A1`-style address (`A1` … `AZ200`).
    public init(address: String) throws {
        let scalars = Array(address.unicodeScalars)
        var split = 0
        while split < scalars.count, scalars[split].value >= 65, scalars[split].value <= 90 {
            split += 1
        }
        let letters = Array(scalars[0..<split])
        let digits = Array(scalars[split...])
        guard !letters.isEmpty, letters.count <= 2,
              !digits.isEmpty, digits.count <= 3,
              digits.allSatisfy({ $0.value >= 48 && $0.value <= 57 }),
              digits[0].value != 48 else {
            throw ArtifactEditingError.invalidCoordinate(address)
        }
        var column = 0
        for letter in letters {
            column = column * 26 + Int(letter.value - 64)
        }
        var row = 0
        for digit in digits {
            row = row * 10 + Int(digit.value - 48)
        }
        guard row >= 1, row <= Self.maxRows, column >= 1, column <= Self.maxColumns else {
            throw ArtifactEditingError.coordinateOutOfBounds(address)
        }
        self.row = row
        self.column = column
    }

    /// Builds a coordinate from one-based row and column values.
    public init(row: Int, column: Int) throws {
        guard row >= 1, row <= Self.maxRows, column >= 1, column <= Self.maxColumns else {
            throw ArtifactEditingError.coordinateOutOfBounds("\(column):\(row)")
        }
        self.row = row
        self.column = column
    }

    /// The uppercase `A1`-style address for this coordinate.
    public var address: String {
        var value = column
        var letters = ""
        while value > 0 {
            let remainder = (value - 1) % 26
            letters = String(UnicodeScalar(UInt8(65 + remainder))) + letters
            value = (value - 1) / 26
        }
        return "\(letters)\(row)"
    }
}

// MARK: - Editing

public enum ArtifactEditing {
    static let maxCSVBytes = 512 * 1024
    static let maxRows = 200
    static let maxColumns = 52
    static let maxCellCharacters = 4000
    static let maxPopulatedCells = 10_000
    static let minRows = 12
    static let minColumns = 8
    static let maxCoordinate = 1_000_000.0
    static let minDimension = 1.0
    static let maxDimension = 10_000.0

    // MARK: CSV parsing

    /// Parses RFC-style CSV: quoted fields, doubled quotes, embedded newlines,
    /// CRLF or LF row breaks, and a single trailing line break removed.
    ///
    /// Scans Unicode scalars rather than `Character`s: Swift treats CRLF as a
    /// single grapheme cluster, which would otherwise hide the `\r`/`\n` row
    /// separator. CRLF inside quotes is preserved verbatim; only separators
    /// outside quotes are normalized. Cell lengths are measured in scalars to
    /// match the server's `chars().count()` limit.
    public static func parseCSV(_ text: String) throws -> [[String]] {
        let bytes = text.utf8.count
        guard bytes <= maxCSVBytes else { throw ArtifactEditingError.csvTooLarge(bytes) }

        var rows: [[String]] = [[]]
        var field = ""
        var quoted = false
        var afterQuote = false
        let scalars = Array(text.unicodeScalars)
        var index = 0

        func pushField() {
            rows[rows.count - 1].append(field)
            field = ""
            afterQuote = false
        }

        func pushRow() {
            pushField()
            rows.append([])
        }

        while index < scalars.count {
            let scalar = scalars[index]
            if quoted {
                if scalar == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                        field.unicodeScalars.append("\"")
                        index += 2
                        continue
                    }
                    quoted = false
                    afterQuote = true
                } else {
                    field.unicodeScalars.append(scalar)
                }
                index += 1
                continue
            }
            if afterQuote, scalar != ",", scalar != "\n", scalar != "\r" {
                throw ArtifactEditingError.csvUnexpectedTextAfterQuote
            }
            if scalar == "\"" {
                if !field.isEmpty || afterQuote {
                    throw ArtifactEditingError.csvUnexpectedQuote
                }
                quoted = true
            } else if scalar == "," {
                pushField()
            } else if scalar == "\n" || scalar == "\r" {
                if scalar == "\r", index + 1 < scalars.count, scalars[index + 1] == "\n" {
                    index += 1
                }
                pushRow()
            } else {
                field.unicodeScalars.append(scalar)
            }
            index += 1
        }
        guard !quoted else { throw ArtifactEditingError.csvUnclosedQuote }
        pushField()

        if rows.count > 1, rows[rows.count - 1].count == 1, rows[rows.count - 1][0].isEmpty,
           scalars.last?.value == 10 || scalars.last?.value == 13 {
            rows.removeLast()
        }

        guard rows.count <= maxRows else { throw ArtifactEditingError.csvTooManyRows(rows.count) }
        for row in rows {
            guard row.count <= maxColumns else { throw ArtifactEditingError.csvTooManyColumns(row.count) }
            for value in row {
                let length = value.unicodeScalars.count
                guard length <= maxCellCharacters else {
                    throw ArtifactEditingError.csvCellTooLong(length)
                }
            }
        }
        return rows
    }

    /// Prefixes an apostrophe when the text would otherwise be read as a formula.
    public static func safeCSVText(_ value: String) -> String {
        // Match the web client's ECMAScript \s, including the byte-order mark.
        // Scalars keep a combining mark from hiding a leading formula operator.
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A,
                 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
                continue
            case 0x3D, 0x2B, 0x2D, 0x40:
                return "'" + value
            default:
                return value
            }
        }
        return value
    }

    // MARK: CSV export

    /// Renders a tab as CRLF CSV with formula-neutralized, properly quoted fields.
    ///
    /// Validates the grid bounds and every cell coordinate before looping, and
    /// fails if the rendered output would exceed the 512 KiB limit. Cells inside
    /// the declared grid are always emitted (never silently dropped).
    public static func csv(from tab: SheetTab) throws -> String {
        guard tab.rows >= 1, tab.rows <= maxRows else {
            throw ArtifactEditingError.csvTooManyRows(tab.rows)
        }
        guard tab.columns >= 1, tab.columns <= maxColumns else {
            throw ArtifactEditingError.csvTooManyColumns(tab.columns)
        }
        var lastColumns: [Int: Int] = [:]
        var lastRow = 0
        for (address, cell) in tab.cells {
            let coordinate = try SheetCoordinate(address: address)
            guard coordinate.row <= tab.rows, coordinate.column <= tab.columns else {
                throw ArtifactEditingError.coordinateOutOfBounds(address)
            }
            let length = cell.value.unicodeScalars.count
            guard length <= maxCellCharacters else {
                throw ArtifactEditingError.csvCellTooLong(length)
            }
            let safeLength = safeCSVText(cell.value).unicodeScalars.count
            guard safeLength <= maxCellCharacters else {
                throw ArtifactEditingError.csvCellTooLong(safeLength)
            }
            if !cell.value.isEmpty {
                lastRow = max(lastRow, coordinate.row)
                lastColumns[coordinate.row] = max(lastColumns[coordinate.row] ?? 0, coordinate.column)
            }
        }

        var output = ""
        var bytes = 0
        func append(_ text: String) throws {
            bytes += text.utf8.count
            guard bytes <= maxCSVBytes else { throw ArtifactEditingError.csvTooLarge(bytes) }
            output += text
        }
        for row in 1...max(1, lastRow) {
            if let lastColumn = lastColumns[row] {
                for column in 1...lastColumn {
                    if column > 1 { try append(",") }
                    let coordinate = try SheetCoordinate(row: row, column: column).address
                    let text = safeCSVText(tab.cells[coordinate]?.value ?? "")
                    if text.unicodeScalars.contains(where: { $0 == "\"" || $0 == "," || $0 == "\r" || $0 == "\n" }) {
                        try append("\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
                    } else {
                        try append(text)
                    }
                }
            }
            try append("\r\n")
        }
        return output
    }

    // MARK: CSV import

    /// Replaces the active tab's cells with the parsed CSV, growing to at least 12x8.
    /// Other tabs are preserved. Leading `=`, `+`, `-`, `@` text is neutralized.
    public static func importCSV(_ text: String, into document: SheetDocument) throws -> SheetDocument {
        let rows = try parseCSV(text)
        var next = document
        guard let tabIndex = next.tabs.firstIndex(where: { $0.id == next.activeTab }) else {
            throw ArtifactEditingError.missingTab(next.activeTab)
        }

        var cells: [String: SheetCell] = [:]
        var populated = 0
        for (rowIndex, row) in rows.enumerated() {
            for (columnIndex, value) in row.enumerated() where value != "" {
                let coordinate = try SheetCoordinate(row: rowIndex + 1, column: columnIndex + 1).address
                let safe = safeCSVText(value)
                let length = safe.unicodeScalars.count
                guard length <= maxCellCharacters else {
                    throw ArtifactEditingError.csvCellTooLong(length)
                }
                cells[coordinate] = SheetCell(value: safe)
                populated += 1
            }
        }

        var otherPopulated = 0
        for tab in next.tabs where tab.id != next.activeTab {
            otherPopulated += tab.cells.count
        }
        let total = otherPopulated + populated
        guard total <= maxPopulatedCells else {
            throw ArtifactEditingError.csvTooManyPopulatedCells(total)
        }

        let maxRowCount = rows.count
        let maxColumnCount = rows.map(\.count).max() ?? 0
        next.tabs[tabIndex].cells = cells
        next.tabs[tabIndex].rows = max(minRows, maxRowCount)
        next.tabs[tabIndex].columns = max(minColumns, maxColumnCount)
        return next
    }

    // MARK: Whiteboard

    /// Removes an element and every connector attached to it.
    public static func removingElement(_ id: String, from document: WhiteboardDocument) -> WhiteboardDocument {
        var next = document
        next.elements.removeAll { $0.id == id }
        next.connectors.removeAll { $0.from == id || $0.to == id }
        return next
    }

    /// Moves an element to a new top-left position.
    public static func movingElement(_ id: String, x: Double, y: Double,
                                     in document: WhiteboardDocument) throws -> WhiteboardDocument {
        try validateCoordinate(x, field: "x")
        try validateCoordinate(y, field: "y")
        var next = document
        guard let index = next.elements.firstIndex(where: { $0.id == id }) else {
            throw ArtifactEditingError.missingElement(id)
        }
        next.elements[index].x = x
        next.elements[index].y = y
        return next
    }

    /// Resizes an element.
    public static func resizingElement(_ id: String, width: Double, height: Double,
                                       in document: WhiteboardDocument) throws -> WhiteboardDocument {
        try validateDimension(width, field: "width")
        try validateDimension(height, field: "height")
        var next = document
        guard let index = next.elements.firstIndex(where: { $0.id == id }) else {
            throw ArtifactEditingError.missingElement(id)
        }
        next.elements[index].width = width
        next.elements[index].height = height
        return next
    }

    private static func validateCoordinate(_ value: Double, field: String) throws {
        guard value.isFinite else { throw ArtifactEditingError.invalidNumber(field) }
        guard value >= -maxCoordinate, value <= maxCoordinate else {
            throw ArtifactEditingError.numberOutOfRange(field)
        }
    }

    private static func validateDimension(_ value: Double, field: String) throws {
        guard value.isFinite else { throw ArtifactEditingError.invalidNumber(field) }
        guard value >= minDimension, value <= maxDimension else {
            throw ArtifactEditingError.numberOutOfRange(field)
        }
    }
}

// MARK: - Viewport

/// A scale/offset transform between screen points and whiteboard world points.
public struct BoardViewport: Equatable, Sendable {
    public var scale: Double
    public var offsetX: Double
    public var offsetY: Double

    public init(scale: Double = 1, offsetX: Double = 0, offsetY: Double = 0) {
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
    }

    /// Converts a screen point to a world point: `(screen - offset) / scale`.
    public func worldPoint(x: Double, y: Double) throws -> (x: Double, y: Double) {
        try validate()
        try validateInput(x, field: "x")
        try validateInput(y, field: "y")
        let worldX = (x - offsetX) / scale
        let worldY = (y - offsetY) / scale
        guard worldX.isFinite, worldY.isFinite else {
            throw ArtifactEditingError.numberOutOfRange("viewport point")
        }
        return (worldX, worldY)
    }

    /// Converts a world point to a screen point: `world * scale + offset`.
    public func screenPoint(x: Double, y: Double) throws -> (x: Double, y: Double) {
        try validate()
        try validateInput(x, field: "x")
        try validateInput(y, field: "y")
        let screenX = x * scale + offsetX
        let screenY = y * scale + offsetY
        guard screenX.isFinite, screenY.isFinite else {
            throw ArtifactEditingError.numberOutOfRange("viewport point")
        }
        return (screenX, screenY)
    }

    private func validate() throws {
        guard scale.isFinite, offsetX.isFinite, offsetY.isFinite else {
            throw ArtifactEditingError.invalidNumber("viewport")
        }
        guard scale >= 0.1, scale <= 4 else {
            throw ArtifactEditingError.numberOutOfRange("viewport scale")
        }
    }

    private func validateInput(_ value: Double, field: String) throws {
        guard value.isFinite else { throw ArtifactEditingError.invalidNumber(field) }
    }
}
