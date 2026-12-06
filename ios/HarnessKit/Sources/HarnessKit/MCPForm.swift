import Foundation

public struct MCPChoice: Hashable, Sendable, Identifiable {
    public let value, title: String
    public var id: String { value }
}
public struct MCPFormField: Sendable, Identifiable {
    public let name, title, description, type: String
    public let required: Bool
    public let definition: MCPValue
    public var id: String { name }
    public var choices: [MCPChoice] { Self.choices(type == "array" ? definition["items"] : definition) }
    static func choices(_ definition: MCPValue) -> [MCPChoice] {
        if let values = definition["enum"].array {
            return values.enumerated().compactMap { index, item in
                guard let value = item.string else { return nil }
                let titles = definition["enumNames"].array ?? []
                return MCPChoice(value: value, title: index < titles.count ? titles[index].string ?? value : value)
            }
        }
        return (definition["oneOf"].array ?? definition["anyOf"].array ?? []).compactMap {
            guard let value = $0["const"].string else { return nil }
            return MCPChoice(value: value, title: $0["title"].string ?? value)
        }
    }
}
public struct MCPFieldDraft: Sendable {
    public var included: Bool
    public var text: String
    public var boolean: Bool
    public var selected: Set<String>
    public init(field: MCPFormField) {
        let value = field.definition.object?["default"]
        included = field.required || value != nil
        text = value?.string ?? value?.number.map { $0.rounded() == $0 ? String(format: "%.0f", $0) : String($0) } ?? ""
        boolean = value?.bool ?? false
        selected = Set(value?.array?.compactMap(\.string) ?? [])
    }
}
public struct MCPForm: Sendable {
    public let fields: [MCPFormField]
    public init(schema: MCPValue) throws {
        let allowed: Set<String> = ["type", "title", "description", "default", "format", "minLength", "maxLength", "minimum", "maximum", "enum", "enumNames", "oneOf", "items", "minItems", "maxItems"]
        guard schema["type"].string == "object", let properties = schema["properties"].object,
              Set(schema.object?.keys.map { $0 } ?? []).isSubset(of: ["$schema", "type", "properties", "required"]) else { throw HarnessError.http(400, "Unsupported form schema. You can decline or cancel this request.") }
        let required = Set(schema["required"].array?.compactMap(\.string) ?? [])
        fields = try properties.keys.sorted().map { name in
            let definition = properties[name]!
            guard let type = definition["type"].string, ["string", "boolean", "number", "integer", "array"].contains(type),
                  let object = definition.object, Set(object.keys).isSubset(of: allowed),
                  type != "array" || (definition["items"]["type"].string == "string" && !MCPFormField.choices(definition["items"]).isEmpty) else { throw HarnessError.http(400, "Unsupported field: \(name). You can decline or cancel this request.") }
            return MCPFormField(name: name, title: definition["title"].string ?? name, description: definition["description"].string ?? "", type: type, required: required.contains(name), definition: definition)
        }
    }
    public var initialDraft: [String: MCPFieldDraft] { Dictionary(uniqueKeysWithValues: fields.map { ($0.name, MCPFieldDraft(field: $0)) }) }
    public func answer(_ draft: [String: MCPFieldDraft]) -> (content: [String: MCPValue], errors: [String: String]) {
        var content: [String: MCPValue] = [:], errors: [String: String] = [:]
        for field in fields {
            let d = draft[field.name] ?? MCPFieldDraft(field: field)
            if !field.required && !d.included { continue }
            let schema = field.definition
            switch field.type {
            case "boolean": content[field.name] = .bool(d.boolean)
            case "integer", "number":
                guard !d.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let n = Double(d.text), n.isFinite else { errors[field.name] = "Enter a finite number."; continue }
                if field.type == "integer" && (n.rounded() != n || abs(n) > 9_007_199_254_740_991) { errors[field.name] = "Enter an integer in the safe numeric range."; continue }
                if let min = schema["minimum"].number, n < min { errors[field.name] = "Minimum: \(min)"; continue }
                if let max = schema["maximum"].number, n > max { errors[field.name] = "Maximum: \(max)"; continue }
                content[field.name] = field.type == "integer" ? .integer(Int64(n)) : .number(n)
            case "array":
                let allowed = Set(field.choices.map(\.value))
                guard d.selected.isSubset(of: allowed), Double(d.selected.count) >= (schema["minItems"].number ?? 0), Double(d.selected.count) <= min(schema["maxItems"].number ?? 100, 100) else { errors[field.name] = "Select the allowed number of choices."; continue }
                content[field.name] = .array(d.selected.sorted().map { .string($0) })
            default:
                let text = d.text
                guard Double(text.unicodeScalars.count) >= (schema["minLength"].number ?? 0), Double(text.unicodeScalars.count) <= min(schema["maxLength"].number ?? 4000, 4000) else { errors[field.name] = "Text length is outside the allowed range."; continue }
                guard field.choices.isEmpty || field.choices.contains(where: { $0.value == text }) else { errors[field.name] = "Choose an allowed value."; continue }
                if let format = schema["format"].string, !Self.valid(text, format: format) { errors[field.name] = "Enter a valid \(format)."; continue }
                content[field.name] = .string(text)
            }
        }
        return (content, errors)
    }
    private static func valid(_ text: String, format: String) -> Bool {
        switch format {
        case "email": return text.contains("@") && text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
        case "uri": return URL(string: text)?.scheme != nil
        case "date":
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(secondsFromGMT: 0); f.dateFormat = "yyyy-MM-dd"; f.isLenient = false
            return f.date(from: text).map { f.string(from: $0) == text } ?? false
        case "date-time": return MCPElicitation.date(text) != nil && text.contains("T")
        default: return false
        }
    }
}
