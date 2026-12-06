import Foundation

public struct SSEMessage: Equatable, Sendable {
    public var event: String
    public var data: String
    public var id: String?
}

/// Line-oriented Server-Sent Events parser (WHATWG rules, minus `retry`).
///
/// Feed it lines *including empty ones*. Note: `URLSession.AsyncBytes.lines`
/// drops empty lines, which are the SSE event separators, so use `SSELineSplitter`.
public struct SSEParser: Sendable {
    private var event = ""
    private var data: [String] = []
    private var id: String?

    public init() {}

    public mutating func feed(_ line: String) -> SSEMessage? {
        if line.isEmpty {
            defer { event = ""; data = [] }
            guard !data.isEmpty else { return nil }
            return SSEMessage(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"), id: id)
        }
        if line.hasPrefix(":") { return nil }  // comment / keep-alive
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.first == " " { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        case "id": id = String(value)
        default: break
        }
        return nil
    }
}

/// Splits a byte stream into lines on LF, stripping a trailing CR, keeping empty lines.
public struct SSELineSplitter<Base: AsyncSequence>: AsyncSequence where Base.Element == UInt8 {
    public typealias Element = String
    let base: Base
    public init(_ base: Base) { self.base = base }

    public struct AsyncIterator: AsyncIteratorProtocol {
        var it: Base.AsyncIterator
        var buffer: [UInt8] = []
        var done = false

        public mutating func next() async throws -> String? {
            if done { return nil }
            while let byte = try await it.next() {
                if byte == 0x0A {
                    if buffer.last == 0x0D { buffer.removeLast() }
                    defer { buffer.removeAll(keepingCapacity: true) }
                    return String(decoding: buffer, as: UTF8.self)
                }
                buffer.append(byte)
            }
            done = true
            return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
        }
    }

    public func makeAsyncIterator() -> AsyncIterator { AsyncIterator(it: base.makeAsyncIterator()) }
}
