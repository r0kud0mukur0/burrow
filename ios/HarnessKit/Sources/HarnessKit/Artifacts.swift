import Foundation

// MARK: - JSON value

/// A JSON value that preserves null, string, number, bool, array and object fidelity.
public enum ArtifactJSON: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([ArtifactJSON])
    case object([String: ArtifactJSON])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([ArtifactJSON].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: ArtifactJSON].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var numberValue: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [ArtifactJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var objectValue: [String: ArtifactJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

// MARK: - Kinds

public enum ArtifactKind: String, Codable, Sendable, Equatable {
    case whiteboard
    case sheet
    case dashboard
}

public enum ArtifactAccess: String, Codable, Sendable, Equatable {
    case owner
    case edit
    case view
}

public enum ArtifactMemberRole: String, Codable, Sendable, Equatable {
    case view
    case edit
}

public enum WhiteboardElementType: String, Codable, Sendable, Equatable {
    case note
    case rectangle
    case ellipse
}

public enum ChartType: String, Codable, Sendable, Equatable {
    case bar
    case line
    case table
}

// MARK: - Artifact

public struct Artifact: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var ownerId: String
    public var kind: ArtifactKind
    public var title: String
    public var revision: Int
    public var document: ArtifactJSON?
    public var createdAt: String
    public var updatedAt: String
    public var access: ArtifactAccess
    public var canEdit: Bool
    /// Chat the artifact was made in (owner only).
    public var conversationId: String? = nil
    /// Project the artifact belongs to (owner only).
    public var projectId: String? = nil

    enum CodingKeys: String, CodingKey {
        case id, kind, title, revision, document, access
        case ownerId = "owner_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case canEdit = "can_edit"
        case conversationId = "conversation_id"
        case projectId = "project_id"
    }

    public init(id: String, ownerId: String, kind: ArtifactKind, title: String,
                revision: Int, document: ArtifactJSON? = nil, createdAt: String,
                updatedAt: String, access: ArtifactAccess, canEdit: Bool,
                conversationId: String? = nil, projectId: String? = nil) {
        self.conversationId = conversationId
        self.projectId = projectId
        self.id = id
        self.ownerId = ownerId
        self.kind = kind
        self.title = title
        self.revision = revision
        self.document = document
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.access = access
        self.canEdit = canEdit
    }
}

// MARK: - Documents

public struct WhiteboardDocument: Codable, Sendable, Equatable {
    public var elements: [BoardElement]
    public var connectors: [BoardConnector]

    public init(elements: [BoardElement] = [], connectors: [BoardConnector] = []) {
        self.elements = elements
        self.connectors = connectors
    }
}

public struct BoardElement: Codable, Sendable, Equatable {
    public var id: String
    public var type: WhiteboardElementType
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var text: String
    public var color: String

    public init(id: String, type: WhiteboardElementType, x: Double, y: Double,
                width: Double, height: Double, text: String, color: String) {
        self.id = id
        self.type = type
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.text = text
        self.color = color
    }
}

public struct BoardConnector: Codable, Sendable, Equatable {
    public var id: String
    public var from: String
    public var to: String
    public var label: String
    public var color: String

    public init(id: String, from: String, to: String, label: String, color: String) {
        self.id = id
        self.from = from
        self.to = to
        self.label = label
        self.color = color
    }
}

public struct SheetDocument: Codable, Sendable, Equatable {
    public var tabs: [SheetTab]
    public var activeTab: String

    enum CodingKeys: String, CodingKey {
        case tabs
        case activeTab = "active_tab"
    }

    public init(tabs: [SheetTab], activeTab: String) {
        self.tabs = tabs
        self.activeTab = activeTab
    }
}

public struct SheetTab: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var rows: Int
    public var columns: Int
    public var cells: [String: SheetCell]

    public init(id: String, name: String, rows: Int, columns: Int, cells: [String: SheetCell] = [:]) {
        self.id = id
        self.name = name
        self.rows = rows
        self.columns = columns
        self.cells = cells
    }
}

/// A sheet cell. `value` is the raw string the server stores (formulas start with `=`).
/// Numeric/formula text stays a string; only computed values/matrix/series use `ArtifactJSON`.
public struct SheetCell: Codable, Sendable, Equatable {
    public var value: String
    public var format: SheetFormat?

    public init(value: String, format: SheetFormat? = nil) {
        self.value = value
        self.format = format
    }
}

public struct SheetFormat: Codable, Sendable, Equatable {
    public var bold: Bool?
    public var italic: Bool?
    public var color: String?
    public var background: String?

    public init(bold: Bool? = nil, italic: Bool? = nil, color: String? = nil, background: String? = nil) {
        self.bold = bold
        self.italic = italic
        self.color = color
        self.background = background
    }
}

public struct DashboardDocument: Codable, Sendable, Equatable {
    public var charts: [DashboardChart]

    public init(charts: [DashboardChart] = []) {
        self.charts = charts
    }
}

public struct DashboardChart: Codable, Sendable, Equatable {
    public var id: String
    public var type: ChartType
    public var title: String
    public var sourceId: String
    public var tabId: String
    public var range: String

    enum CodingKeys: String, CodingKey {
        case id, type, title, range
        case sourceId = "source_id"
        case tabId = "tab_id"
    }

    public init(id: String, type: ChartType, title: String, sourceId: String,
                tabId: String, range: String) {
        self.id = id
        self.type = type
        self.title = title
        self.sourceId = sourceId
        self.tabId = tabId
        self.range = range
    }
}

// MARK: - History

public struct ArtifactRevision: Codable, Sendable, Equatable {
    public var revision: Int
    public var actorId: String?
    public var actorEmail: String
    public var document: ArtifactJSON
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case revision, document
        case actorId = "actor_id"
        case actorEmail = "actor_email"
        case createdAt = "created_at"
    }

    public init(revision: Int, actorId: String?, actorEmail: String,
                document: ArtifactJSON, createdAt: String) {
        self.revision = revision
        self.actorId = actorId
        self.actorEmail = actorEmail
        self.document = document
        self.createdAt = createdAt
    }
}

/// `GET /v1/artifacts/{id}/revision`.
public struct ArtifactRevisionStatus: Codable, Sendable, Equatable {
    public var revision: Int
    public var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case revision
        case updatedAt = "updated_at"
    }

    public init(revision: Int, updatedAt: String) {
        self.revision = revision
        self.updatedAt = updatedAt
    }
}

// MARK: - Sharing

public struct ArtifactMember: Codable, Sendable, Equatable {
    public var userId: String
    public var email: String
    public var name: String
    public var role: ArtifactMemberRole
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case email, name, role
        case userId = "user_id"
        case createdAt = "created_at"
    }

    public init(userId: String, email: String, name: String,
                role: ArtifactMemberRole, createdAt: String) {
        self.userId = userId
        self.email = email
        self.name = name
        self.role = role
        self.createdAt = createdAt
    }
}

// MARK: - Computed

/// `GET /v1/artifacts/{id}/computed`. Server-authoritative, caller-scoped.
public struct ComputedArtifact: Codable, Sendable, Equatable {
    public var artifactId: String
    public var revision: Int
    public var kind: ArtifactKind
    public var computed: ArtifactJSON

    enum CodingKeys: String, CodingKey {
        case revision, kind, computed
        case artifactId = "artifact_id"
    }

    public init(artifactId: String, revision: Int, kind: ArtifactKind, computed: ArtifactJSON) {
        self.artifactId = artifactId
        self.revision = revision
        self.kind = kind
        self.computed = computed
    }

    /// Throwing typed decode of the sheet payload; invalid payloads fail instead of dropping rows.
    public func sheetValue() throws -> ComputedSheet {
        try ArtifactCoding.decode(ComputedSheet.self, from: computed)
    }

    /// Throwing typed decode of the dashboard payload.
    public func dashboardValue() throws -> ComputedDashboard {
        try ArtifactCoding.decode(ComputedDashboard.self, from: computed)
    }

    public var sheet: ComputedSheet? {
        guard kind == .sheet else { return nil }
        return try? sheetValue()
    }

    public var dashboard: ComputedDashboard? {
        guard kind == .dashboard else { return nil }
        return try? dashboardValue()
    }
}

public struct ComputedSheet: Codable, Sendable, Equatable {
    public var tabId: String
    public var name: String
    public var range: String
    public var rows: Int
    public var columns: Int
    public var cells: [String: SheetCell]
    public var values: [String: ArtifactJSON]
    public var matrix: [[ArtifactJSON]]

    enum CodingKeys: String, CodingKey {
        case name, range, rows, columns, cells, values, matrix
        case tabId = "tab_id"
    }

    public init(tabId: String, name: String, range: String, rows: Int, columns: Int,
                cells: [String: SheetCell], values: [String: ArtifactJSON],
                matrix: [[ArtifactJSON]]) {
        self.tabId = tabId
        self.name = name
        self.range = range
        self.rows = rows
        self.columns = columns
        self.cells = cells
        self.values = values
        self.matrix = matrix
    }
}

public struct ComputedDashboard: Codable, Sendable, Equatable {
    public var charts: [ComputedChart]

    public init(charts: [ComputedChart]) {
        self.charts = charts
    }
}

public struct ComputedChart: Codable, Sendable, Equatable {
    public var id: String
    public var sourceId: String?
    public var sourceRevision: Int?
    public var tabId: String?
    public var range: String?
    public var matrix: [[ArtifactJSON]]?
    public var series: ComputedSeries?
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case id, range, matrix, series, error
        case sourceId = "source_id"
        case sourceRevision = "source_revision"
        case tabId = "tab_id"
    }

    public init(id: String, sourceId: String? = nil, sourceRevision: Int? = nil,
                tabId: String? = nil, range: String? = nil, matrix: [[ArtifactJSON]]? = nil,
                series: ComputedSeries? = nil, error: String? = nil) {
        self.id = id
        self.sourceId = sourceId
        self.sourceRevision = sourceRevision
        self.tabId = tabId
        self.range = range
        self.matrix = matrix
        self.series = series
        self.error = error
    }
}

public struct ComputedSeries: Codable, Sendable, Equatable {
    public var headers: [String]
    public var rows: [ComputedSeriesRow]

    public init(headers: [String], rows: [ComputedSeriesRow]) {
        self.headers = headers
        self.rows = rows
    }
}

public struct ComputedSeriesRow: Codable, Sendable, Equatable {
    public var label: String
    public var values: [ArtifactJSON]

    public init(label: String, values: [ArtifactJSON]) {
        self.label = label
        self.values = values
    }
}

// MARK: - Coding helpers

enum ArtifactCoding {
    static func decode<T: Decodable>(_ type: T.Type, from value: ArtifactJSON) throws -> T {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func encode<T: Encodable>(_ value: T) throws -> ArtifactJSON {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(ArtifactJSON.self, from: data)
    }
}

// MARK: - Safe document conversions

extension ArtifactJSON {
    /// Decodes this JSON value into any `Decodable` document type.
    public func decodeDocument<T: Decodable>(_ type: T.Type) throws -> T {
        try ArtifactCoding.decode(type, from: self)
    }

    /// Encodes any `Encodable` document type into this JSON representation.
    public static func document<T: Encodable>(_ value: T) throws -> ArtifactJSON {
        try ArtifactCoding.encode(value)
    }
}

public extension WhiteboardDocument {
    init(json: ArtifactJSON) throws { self = try json.decodeDocument(Self.self) }
    func json() throws -> ArtifactJSON { try .document(self) }
}

public extension SheetDocument {
    init(json: ArtifactJSON) throws { self = try json.decodeDocument(Self.self) }
    func json() throws -> ArtifactJSON { try .document(self) }
}

public extension DashboardDocument {
    init(json: ArtifactJSON) throws { self = try json.decodeDocument(Self.self) }
    func json() throws -> ArtifactJSON { try .document(self) }
}

// MARK: - Requests

/// `POST /v1/artifacts`.
public struct CreateArtifactRequest: Encodable, Sendable, Equatable {
    public var kind: ArtifactKind
    public var title: String
    public var document: ArtifactJSON?
    /// Make it inside this chat (its project is filled in by the server).
    public var conversationId: String?
    /// Or make it in this project.
    public var projectId: String?

    enum CodingKeys: String, CodingKey {
        case kind, title, document
        case conversationId = "conversation_id"
        case projectId = "project_id"
    }

    public init(kind: ArtifactKind, title: String, document: ArtifactJSON? = nil,
                conversationId: String? = nil, projectId: String? = nil) {
        self.kind = kind
        self.title = title
        self.document = document
        self.conversationId = conversationId
        self.projectId = projectId
    }
}

/// `PATCH /v1/artifacts/{id}`. `revision` is required whenever `document` is set.
public struct UpdateArtifactRequest: Encodable, Sendable, Equatable {
    public var title: String?
    public var document: ArtifactJSON?
    public var revision: Int?

    public init(title: String? = nil, document: ArtifactJSON? = nil, revision: Int? = nil) {
        self.title = title
        self.document = document
        self.revision = revision
    }
}

/// `POST /v1/artifacts/{id}/history/{revision}/restore`.
public struct RestoreArtifactRequest: Encodable, Sendable, Equatable {
    public var revision: Int

    public init(revision: Int) {
        self.revision = revision
    }
}

/// `POST /v1/artifacts/{id}/members`.
public struct GrantArtifactMemberRequest: Encodable, Sendable, Equatable {
    public var email: String
    public var role: ArtifactMemberRole

    public init(email: String, role: ArtifactMemberRole) {
        self.email = email
        self.role = role
    }
}

// MARK: - Client

extension HarnessClient {
    // MARK: Paths

    private static func artifactPath(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else {
            throw HarnessError.http(400, "artifact id must be a UUID")
        }
        return "v1/artifacts/\(id)"
    }

    private static func memberPath(_ artifactId: String, _ memberId: String) throws -> String {
        guard UUID(uuidString: memberId) != nil else {
            throw HarnessError.http(400, "member id must be a UUID")
        }
        return "\(try artifactPath(artifactId))/members/\(memberId)"
    }

    // MARK: Artifacts

    /// All visible artifacts, or those of one chat, or of one project (including its chats).
    public func artifacts(conversationId: String? = nil, projectId: String? = nil) async throws -> [Artifact] {
        struct R: Decodable { let data: [Artifact] }
        var q: [URLQueryItem] = []
        if let conversationId { q.append(.init(name: "conversation_id", value: conversationId)) }
        else if let projectId { q.append(.init(name: "project_id", value: projectId)) }
        return try await send(request("v1/artifacts", query: q), as: R.self).data
    }

    public func createArtifact(_ body: CreateArtifactRequest) async throws -> Artifact {
        struct R: Decodable { let artifact: Artifact }
        return try await send(request("v1/artifacts", method: "POST", body: body), as: R.self).artifact
    }

    public func artifact(_ id: String) async throws -> Artifact {
        struct R: Decodable { let artifact: Artifact }
        return try await send(request(try Self.artifactPath(id)), as: R.self).artifact
    }

    /// Saves a document against an expected revision. A 409 surfaces as
    /// `HarnessError.http(409, …)` and is never retried here.
    public func updateArtifact(_ id: String, _ body: UpdateArtifactRequest) async throws -> Artifact {
        struct R: Decodable { let artifact: Artifact }
        return try await send(request(try Self.artifactPath(id), method: "PATCH", body: body), as: R.self).artifact
    }

    public func renameArtifact(_ id: String, title: String) async throws -> Artifact {
        try await updateArtifact(id, UpdateArtifactRequest(title: title))
    }

    public func deleteArtifact(_ id: String) async throws {
        try await sendEmpty(request(try Self.artifactPath(id), method: "DELETE"))
    }

    public func artifactRevision(_ id: String) async throws -> ArtifactRevisionStatus {
        try await send(request("\(try Self.artifactPath(id))/revision"))
    }

    // MARK: History

    public func artifactHistory(_ id: String) async throws -> [ArtifactRevision] {
        struct R: Decodable { let data: [ArtifactRevision] }
        return try await send(request("\(try Self.artifactPath(id))/history"), as: R.self).data
    }

    public func restoreArtifact(_ id: String, revision: Int, expectedRevision: Int) async throws -> Artifact {
        struct R: Decodable { let artifact: Artifact }
        return try await send(
            request("\(try Self.artifactPath(id))/history/\(revision)/restore",
                    method: "POST", body: RestoreArtifactRequest(revision: expectedRevision)),
            as: R.self
        ).artifact
    }

    // MARK: Members

    public func artifactMembers(_ id: String) async throws -> [ArtifactMember] {
        struct R: Decodable { let data: [ArtifactMember] }
        return try await send(request("\(try Self.artifactPath(id))/members"), as: R.self).data
    }

    public func shareArtifact(_ id: String, email: String, role: ArtifactMemberRole) async throws -> ArtifactMember {
        struct R: Decodable { let member: ArtifactMember }
        return try await send(
            request("\(try Self.artifactPath(id))/members", method: "POST",
                    body: GrantArtifactMemberRequest(email: email, role: role)),
            as: R.self
        ).member
    }

    public func revokeArtifactMember(_ id: String, memberId: String) async throws {
        try await sendEmpty(request(try Self.memberPath(id, memberId), method: "DELETE"))
    }

    // MARK: Computed

    /// Opaque tab/chart/range selections travel only as query items.
    public func computedArtifact(_ id: String, tabId: String? = nil, range: String? = nil,
                                 chartId: String? = nil) async throws -> ComputedArtifact {
        var query: [URLQueryItem] = []
        if let tabId { query.append(URLQueryItem(name: "tab_id", value: tabId)) }
        if let range { query.append(URLQueryItem(name: "range", value: range)) }
        if let chartId { query.append(URLQueryItem(name: "chart_id", value: chartId)) }
        return try await send(request("\(try Self.artifactPath(id))/computed", query: query))
    }
}
