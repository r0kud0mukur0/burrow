import Foundation

/// Display-only formatting. A quoted request is never an executable tool call.
enum CodePresentation {
    static func fenced(_ text: String, language: String) -> String {
        let runs = text.split(whereSeparator: { $0 != "`" }).map(\.count)
        let fence = String(repeating: "`", count: max(2, runs.max() ?? 0) + 1)
        return "\(fence)\(language)\n\(text)\n\(fence)"
    }

    static func structured(_ text: String) -> String? {
        guard let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return nil }
        return String(data: pretty, encoding: .utf8)
    }

    static func present(_ source: String) -> String {
        let prefix = "[Previously requested tools: "
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var output: [String] = []
        var fence: String?
        var i = 0
        while i < lines.count {
            let line = lines[i], trimmed = line.trimmingCharacters(in: .whitespaces)
            let marker = String(trimmed.prefix { $0 == trimmed.first && ($0 == "`" || $0 == "~") })
            if let open = fence {
                output.append(line)
                if marker.count >= open.count && marker.first == open.first && trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).isEmpty { fence = nil }
            } else if marker.count >= 3 {
                fence = marker; output.append(line)
            } else if trimmed.hasPrefix(prefix) {
                let raw = String(trimmed.dropFirst(prefix.count))
                let json = raw.hasSuffix("]") ? structured(String(raw.dropLast())) : nil
                output += ["", "**Recorded tool request · display only**", "", fenced(json ?? raw, language: json == nil ? "text" : "json"), ""]
            } else if (trimmed.hasPrefix("{") || trimmed.hasPrefix("[")) && (i == 0 || lines[i - 1].trimmingCharacters(in: .whitespaces).isEmpty) {
                var end = i
                while end + 1 < lines.count && !lines[end + 1].trimmingCharacters(in: .whitespaces).isEmpty { end += 1 }
                if let json = structured(lines[i...end].joined(separator: "\n")) {
                    output.append(fenced(json, language: "json")); i = end
                } else { output.append(line) }
            } else { output.append(line) }
            i += 1
        }
        return output.joined(separator: "\n")
    }
}
