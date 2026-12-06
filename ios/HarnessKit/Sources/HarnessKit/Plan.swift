import Foundation

// MARK: - Patch fields (omitted vs explicit null vs set)

/// A PATCH field with three states: omitted (don't send), explicit null (clear on
/// the server), or a concrete value. Containing PATCH encoders skip `.omitted`.
/// Decoding `null` yields `.null`; any other value yields `.set`.
public enum PatchField<Value: Codable & Sendable>: Sendable {
    case omitted
    case null
    case set(Value)

    public var value: Value? {
        if case .set(let value) = self { return value }
        return nil
    }

    public var isSet: Bool {
        if case .set = self { return true }
        return false
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    public var isOmitted: Bool {
        if case .omitted = self { return true }
        return false
    }

    public init(_ value: Value?) {
        self = value.map(PatchField.set) ?? .null
    }
}

extension PatchField: Equatable where Value: Equatable {}

extension PatchField: Encodable {
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .omitted:
            break
        case .null:
            try c.encodeNil()
        case .set(let value):
            try c.encode(value)
        }
    }
}

extension PatchField: Decodable {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else {
            self = .set(try c.decode(Value.self))
        }
    }
}

/// Encodes only the `.set` and `.null` fields of a patch; omitted keys are absent.
extension KeyedEncodingContainer {
    mutating func encodePatch<T>(_ value: PatchField<T>, forKey key: Key) throws {
        switch value {
        case .omitted: break
        case .null: try encodeNil(forKey: key)
        case .set(let value): try encode(value, forKey: key)
        }
    }
}

// MARK: - Profile

/// The plan profile. `PUT` replaces every field, so all are required to send.
public struct PlanProfile: Codable, Hashable, Sendable {
    public var mission: String
    public var values: String
    public var currentSituation: String
    public var desiredState: String
    public var constraints: String
    public var includeInChat: Bool
    public var updatedAt: String?

    public init(mission: String = "", values: String = "", currentSituation: String = "",
                desiredState: String = "", constraints: String = "", includeInChat: Bool = false,
                updatedAt: String? = nil) {
        self.mission = mission
        self.values = values
        self.currentSituation = currentSituation
        self.desiredState = desiredState
        self.constraints = constraints
        self.includeInChat = includeInChat
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case mission, values, constraints
        case currentSituation = "current_situation"
        case desiredState = "desired_state"
        case includeInChat = "include_in_chat"
        case updatedAt = "updated_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mission = try c.decodeIfPresent(String.self, forKey: .mission) ?? ""
        values = try c.decodeIfPresent(String.self, forKey: .values) ?? ""
        currentSituation = try c.decodeIfPresent(String.self, forKey: .currentSituation) ?? ""
        desiredState = try c.decodeIfPresent(String.self, forKey: .desiredState) ?? ""
        constraints = try c.decodeIfPresent(String.self, forKey: .constraints) ?? ""
        includeInChat = try c.decodeIfPresent(Bool.self, forKey: .includeInChat) ?? false
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt)
    }
}

/// Body for `PUT /v1/plan/profile`. Replaces the whole profile; the opt-in is explicit.
public struct PlanProfileBody: Codable, Sendable {
    public var mission: String
    public var values: String
    public var currentSituation: String
    public var desiredState: String
    public var constraints: String
    public var includeInChat: Bool

    public init(mission: String = "", values: String = "", currentSituation: String = "",
                desiredState: String = "", constraints: String = "", includeInChat: Bool) {
        self.mission = mission
        self.values = values
        self.currentSituation = currentSituation
        self.desiredState = desiredState
        self.constraints = constraints
        self.includeInChat = includeInChat
    }

    public init(_ profile: PlanProfile) {
        self.init(mission: profile.mission, values: profile.values,
                  currentSituation: profile.currentSituation, desiredState: profile.desiredState,
                  constraints: profile.constraints, includeInChat: profile.includeInChat)
    }

    enum CodingKeys: String, CodingKey {
        case mission, values, constraints
        case currentSituation = "current_situation"
        case desiredState = "desired_state"
        case includeInChat = "include_in_chat"
    }
}

// MARK: - Item

/// A plan item. `actualValue`/`targetValue` are kept exactly as sent — absent
/// stays `nil`, and a present `null` stays `nil` rather than being coerced to zero.
public struct PlanItem: Codable, Hashable, Identifiable, Sendable {
    public var projectId: String? = nil
    public var id: String
    /// `project`, `goal` or `work_item`.
    public var kind: String
    public var title: String
    public var currentState: String
    public var desiredState: String
    public var actualValue: Double?
    public var targetValue: Double?
    public var unit: String
    public var dueDate: String?
    public var status: String
    public var parentId: String?
    public var includeInChat: Bool
    public var revision: Int
    public var createdAt: String
    public var updatedAt: String
    /// Present on `GET /v1/plan` only; absent everywhere else.
    public var criteriaTotal: Int?
    public var criteriaPassed: Int?

    public init(id: String, kind: String = "goal", title: String = "", currentState: String = "",
                desiredState: String = "", actualValue: Double? = nil, targetValue: Double? = nil,
                unit: String = "", dueDate: String? = nil, status: String = "active",
                parentId: String? = nil, includeInChat: Bool = false, revision: Int = 0,
                createdAt: String = "", updatedAt: String = "",
                criteriaTotal: Int? = nil, criteriaPassed: Int? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.currentState = currentState
        self.desiredState = desiredState
        self.actualValue = actualValue
        self.targetValue = targetValue
        self.unit = unit
        self.dueDate = dueDate
        self.status = status
        self.parentId = parentId
        self.includeInChat = includeInChat
        self.revision = revision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.criteriaTotal = criteriaTotal
        self.criteriaPassed = criteriaPassed
    }

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case id, kind, title, unit, status, revision
        case currentState = "current_state"
        case desiredState = "desired_state"
        case actualValue = "actual_value"
        case targetValue = "target_value"
        case dueDate = "due_date"
        case parentId = "parent_id"
        case includeInChat = "include_in_chat"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case criteriaTotal = "criteria_total"
        case criteriaPassed = "criteria_passed"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projectId = try c.decodeIfPresent(String.self, forKey: .projectId)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "goal"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        currentState = try c.decodeIfPresent(String.self, forKey: .currentState) ?? ""
        desiredState = try c.decodeIfPresent(String.self, forKey: .desiredState) ?? ""
        actualValue = try c.decodeIfPresent(Double.self, forKey: .actualValue)
        targetValue = try c.decodeIfPresent(Double.self, forKey: .targetValue)
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        includeInChat = try c.decodeIfPresent(Bool.self, forKey: .includeInChat) ?? false
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
        criteriaTotal = try c.decodeIfPresent(Int.self, forKey: .criteriaTotal)
        criteriaPassed = try c.decodeIfPresent(Int.self, forKey: .criteriaPassed)
    }

    /// A stable display string for status, tolerant of future server values.
    public var statusLabel: String {
        switch status {
        case "active": "Active"
        case "in_progress": "In progress"
        case "completed": "Completed"
        case "archived": "Archived"
        default: status
        }
    }
}

/// `GET /v1/plan` envelope.
public struct PlanSnapshot: Codable, Sendable {
    public var profile: PlanProfile
    public var items: [PlanItem]

    public init(profile: PlanProfile, items: [PlanItem]) {
        self.profile = profile
        self.items = items
    }
}

/// Body for `POST /v1/plan/items` and `PATCH /v1/plan/items/{id}`.
/// Omitted fields are left alone on PATCH; `.null` clears nullable fields.
public struct PlanItemPatch: Encodable, Sendable {
    public var projectId: String? = nil
    public var kind: String?
    public var title: String?
    public var currentState: String?
    public var desiredState: String?
    public var actualValue: PatchField<Double>
    public var targetValue: PatchField<Double>
    public var unit: String?
    public var dueDate: PatchField<String>
    public var status: String?
    public var parentId: PatchField<String>
    public var includeInChat: Bool?

    public init(kind: String? = nil, title: String? = nil, currentState: String? = nil,
                desiredState: String? = nil, actualValue: PatchField<Double> = .omitted,
                targetValue: PatchField<Double> = .omitted, unit: String? = nil,
                dueDate: PatchField<String> = .omitted, status: String? = nil,
                parentId: PatchField<String> = .omitted, includeInChat: Bool? = nil) {
        self.kind = kind
        self.title = title
        self.currentState = currentState
        self.desiredState = desiredState
        self.actualValue = actualValue
        self.targetValue = targetValue
        self.unit = unit
        self.dueDate = dueDate
        self.status = status
        self.parentId = parentId
        self.includeInChat = includeInChat
    }

    enum CodingKeys: String, CodingKey {
        case projectId = "project_id"
        case kind, title, unit, status
        case currentState = "current_state"
        case desiredState = "desired_state"
        case actualValue = "actual_value"
        case targetValue = "target_value"
        case dueDate = "due_date"
        case parentId = "parent_id"
        case includeInChat = "include_in_chat"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(projectId, forKey: .projectId)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(currentState, forKey: .currentState)
        try c.encodeIfPresent(desiredState, forKey: .desiredState)
        try c.encodePatch(actualValue, forKey: .actualValue)
        try c.encodePatch(targetValue, forKey: .targetValue)
        try c.encodeIfPresent(unit, forKey: .unit)
        try c.encodePatch(dueDate, forKey: .dueDate)
        try c.encodeIfPresent(status, forKey: .status)
        try c.encodePatch(parentId, forKey: .parentId)
        try c.encodeIfPresent(includeInChat, forKey: .includeInChat)
    }
}

// MARK: - Criterion

/// An acceptance criterion (or constraint) attached to an item.
public struct PlanCriterion: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var itemId: String
    public var conversationId: String?
    /// `criterion` or `constraint`.
    public var kind: String
    public var text: String
    /// `pending`, `pass` or `fail`; kept as a String for forward compatibility.
    public var status: String
    public var previousStatus: String?
    public var stale: Bool
    public var evidence: String
    public var sourceKind: String
    public var observedAt: String?
    public var evidenceMessageId: String?
    public var evidenceRunId: String?
    public var revision: Int
    public var reviewedItemRevision: Int?
    public var createdAt: String
    public var updatedAt: String

    public init(id: String, itemId: String, conversationId: String? = nil,
                kind: String = "criterion", text: String = "", status: String = "pending",
                previousStatus: String? = nil, stale: Bool = false, evidence: String = "",
                sourceKind: String = "user_attested", observedAt: String? = nil,
                evidenceMessageId: String? = nil, evidenceRunId: String? = nil,
                revision: Int = 0, reviewedItemRevision: Int? = nil,
                createdAt: String = "", updatedAt: String = "") {
        self.id = id
        self.itemId = itemId
        self.conversationId = conversationId
        self.kind = kind
        self.text = text
        self.status = status
        self.previousStatus = previousStatus
        self.stale = stale
        self.evidence = evidence
        self.sourceKind = sourceKind
        self.observedAt = observedAt
        self.evidenceMessageId = evidenceMessageId
        self.evidenceRunId = evidenceRunId
        self.revision = revision
        self.reviewedItemRevision = reviewedItemRevision
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, text, status, stale, evidence, revision
        case itemId = "item_id"
        case conversationId = "conversation_id"
        case previousStatus = "previous_status"
        case sourceKind = "source_kind"
        case observedAt = "observed_at"
        case evidenceMessageId = "evidence_message_id"
        case evidenceRunId = "evidence_run_id"
        case reviewedItemRevision = "reviewed_item_revision"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        itemId = try c.decode(String.self, forKey: .itemId)
        conversationId = try c.decodeIfPresent(String.self, forKey: .conversationId)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "criterion"
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "pending"
        previousStatus = try c.decodeIfPresent(String.self, forKey: .previousStatus)
        stale = try c.decodeIfPresent(Bool.self, forKey: .stale) ?? false
        evidence = try c.decodeIfPresent(String.self, forKey: .evidence) ?? ""
        sourceKind = try c.decodeIfPresent(String.self, forKey: .sourceKind) ?? "user_attested"
        observedAt = try c.decodeIfPresent(String.self, forKey: .observedAt)
        evidenceMessageId = try c.decodeIfPresent(String.self, forKey: .evidenceMessageId)
        evidenceRunId = try c.decodeIfPresent(String.self, forKey: .evidenceRunId)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        reviewedItemRevision = try c.decodeIfPresent(Int.self, forKey: .reviewedItemRevision)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    }

    public var isPassed: Bool { status == "pass" && !stale }
    public var statusLabel: String {
        switch status {
        case "pass": "Passed"
        case "fail": "Failed"
        case "pending": "Pending"
        default: status
        }
    }
}

/// Body for `POST /v1/plan/items/{item_id}/criteria`.
public struct PlanCriterionDraft: Encodable, Sendable {
    public var conversationId: String?
    public var kind: String
    public var text: String

    public init(conversationId: String? = nil, kind: String = "criterion", text: String) {
        self.conversationId = conversationId
        self.kind = kind
        self.text = text
    }

    enum CodingKeys: String, CodingKey {
        case kind, text
        case conversationId = "conversation_id"
    }
}

/// Body for `PATCH /v1/plan/criteria/{id}`. Omitted fields are left alone;
/// `.null` clears the conversation link.
public struct PlanCriterionPatch: Encodable, Sendable {
    public var conversationId: PatchField<String>
    public var kind: String?
    public var text: String?

    public init(conversationId: PatchField<String> = .omitted, kind: String? = nil, text: String? = nil) {
        self.conversationId = conversationId
        self.kind = kind
        self.text = text
    }

    enum CodingKeys: String, CodingKey {
        case kind, text
        case conversationId = "conversation_id"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodePatch(conversationId, forKey: .conversationId)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(text, forKey: .text)
    }
}

/// Body for `POST /v1/plan/criteria/{id}/review`.
public struct PlanCriterionReview: Encodable, Sendable {
    /// `pass` or `fail`.
    public var status: String
    public var evidence: String
    /// `user_attested`, `message`, `run`, `tool` or `test`.
    public var sourceKind: String
    public var observedAt: String?
    public var messageId: String?
    public var runId: String?

    public init(status: String, evidence: String, sourceKind: String = "user_attested",
                observedAt: String? = nil, messageId: String? = nil, runId: String? = nil) {
        self.status = status
        self.evidence = evidence
        self.sourceKind = sourceKind
        self.observedAt = observedAt
        self.messageId = messageId
        self.runId = runId
    }

    enum CodingKeys: String, CodingKey {
        case status, evidence
        case sourceKind = "source_kind"
        case observedAt = "observed_at"
        case messageId = "message_id"
        case runId = "run_id"
    }
}

// MARK: - Export / import

/// `GET /v1/plan/export` envelope. Import criteria carry only `kind` and `text`.
public struct PlanExport: Codable, Sendable {
    public var version: Int
    public var profile: PlanProfile
    public var items: [PlanExportItem]

    public init(version: Int = 1, profile: PlanProfile, items: [PlanExportItem]) {
        self.version = version
        self.profile = profile
        self.items = items
    }
}

public struct PlanExportItem: Codable, Sendable {
    public var id: String?
    public var input: PlanItemInput
    public var criteria: [PlanExportCriterion]

    public init(id: String? = nil, input: PlanItemInput, criteria: [PlanExportCriterion] = []) {
        self.id = id
        self.input = input
        self.criteria = criteria
    }

    enum CodingKeys: String, CodingKey {
        case id, criteria
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        criteria = try c.decodeIfPresent([PlanExportCriterion].self, forKey: .criteria) ?? []
        input = try PlanItemInput(from: decoder)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encode(criteria, forKey: .criteria)
        try input.encode(to: encoder)
    }
}

/// The full item input used on export and on import. All fields are sent.
public struct PlanItemInput: Codable, Hashable, Sendable {
    public var kind: String
    public var title: String
    public var currentState: String
    public var desiredState: String
    public var actualValue: Double?
    public var targetValue: Double?
    public var unit: String
    public var dueDate: String?
    public var status: String
    public var parentId: String?
    public var includeInChat: Bool

    public init(kind: String = "goal", title: String = "", currentState: String = "",
                desiredState: String = "", actualValue: Double? = nil, targetValue: Double? = nil,
                unit: String = "", dueDate: String? = nil, status: String = "active",
                parentId: String? = nil, includeInChat: Bool = false) {
        self.kind = kind
        self.title = title
        self.currentState = currentState
        self.desiredState = desiredState
        self.actualValue = actualValue
        self.targetValue = targetValue
        self.unit = unit
        self.dueDate = dueDate
        self.status = status
        self.parentId = parentId
        self.includeInChat = includeInChat
    }

    public init(_ item: PlanItem) {
        self.init(kind: item.kind, title: item.title, currentState: item.currentState,
                  desiredState: item.desiredState, actualValue: item.actualValue,
                  targetValue: item.targetValue, unit: item.unit, dueDate: item.dueDate,
                  status: item.status, parentId: item.parentId, includeInChat: item.includeInChat)
    }

    enum CodingKeys: String, CodingKey {
        case kind, title, unit, status
        case currentState = "current_state"
        case desiredState = "desired_state"
        case actualValue = "actual_value"
        case targetValue = "target_value"
        case dueDate = "due_date"
        case parentId = "parent_id"
        case includeInChat = "include_in_chat"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "goal"
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        currentState = try c.decodeIfPresent(String.self, forKey: .currentState) ?? ""
        desiredState = try c.decodeIfPresent(String.self, forKey: .desiredState) ?? ""
        actualValue = try c.decodeIfPresent(Double.self, forKey: .actualValue)
        targetValue = try c.decodeIfPresent(Double.self, forKey: .targetValue)
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? ""
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "active"
        parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
        includeInChat = try c.decodeIfPresent(Bool.self, forKey: .includeInChat) ?? false
    }
}

/// Export/import criterion: `kind` and `text` only. Evidence is not carried.
public struct PlanExportCriterion: Codable, Hashable, Sendable {
    public var kind: String
    public var text: String

    public init(kind: String = "criterion", text: String) {
        self.kind = kind
        self.text = text
    }

    enum CodingKeys: String, CodingKey { case kind, text }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "criterion"
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }
}

/// Body for `POST /v1/plan/import`. The server resets item opt-ins and evidence.
public struct PlanImport: Codable, Sendable {
    public var profile: PlanProfileBody?
    public var items: [PlanExportItem]

    public init(profile: PlanProfileBody? = nil, items: [PlanExportItem]) {
        self.profile = profile
        self.items = items
    }
}

/// Result of `POST /v1/plan/import`.
public struct PlanImportResult: Codable, Sendable {
    public var profile: PlanProfile?
    public var items: Int
    public var criteria: Int
    public var itemOptInsReset: Bool
    public var profileOptInPreserved: Bool
    public var evidenceReset: Bool

    public init(profile: PlanProfile? = nil, items: Int, criteria: Int,
                itemOptInsReset: Bool, profileOptInPreserved: Bool, evidenceReset: Bool) {
        self.profile = profile
        self.items = items
        self.criteria = criteria
        self.itemOptInsReset = itemOptInsReset
        self.profileOptInPreserved = profileOptInPreserved
        self.evidenceReset = evidenceReset
    }

    enum CodingKeys: String, CodingKey {
        case profile, items, criteria
        case itemOptInsReset = "item_opt_ins_reset"
        case profileOptInPreserved = "profile_opt_in_preserved"
        case evidenceReset = "evidence_reset"
    }
}

// MARK: - Client

extension HarnessClient {
    // Plan

    public func plan(projectId: String? = nil) async throws -> PlanSnapshot {
        try await send(request("v1/plan", query: projectId.map { [URLQueryItem(name: "project_id", value: $0)] } ?? []))
    }

    public func putProfile(_ body: PlanProfileBody) async throws -> PlanProfile {
        try await send(request("v1/plan/profile", method: "PUT", body: body))
    }

    // Items

    public func createPlanItem(_ patch: PlanItemPatch) async throws -> PlanItem {
        try await send(request("v1/plan/items", method: "POST", body: patch))
    }

    public func patchPlanItem(_ id: String, _ patch: PlanItemPatch) async throws -> PlanItem {
        try await send(request("v1/plan/items/\(id)", method: "PATCH", body: patch))
    }

    public func deletePlanItem(_ id: String) async throws {
        try await sendEmpty(request("v1/plan/items/\(id)", method: "DELETE"))
    }

    // Export / import

    public func exportPlan() async throws -> PlanExport {
        try await send(request("v1/plan/export"))
    }

    public func importPlan(_ body: PlanImport) async throws -> PlanImportResult {
        try await send(request("v1/plan/import", method: "POST", body: body))
    }

    // Criteria

    public func itemCriteria(_ itemId: String) async throws -> [PlanCriterion] {
        struct R: Decodable { let data: [PlanCriterion] }
        return try await send(request("v1/plan/items/\(itemId)/criteria"), as: R.self).data
    }

    public func conversationCriteria(_ conversationId: String) async throws -> [PlanCriterion] {
        struct R: Decodable { let data: [PlanCriterion] }
        return try await send(request("v1/conversations/\(conversationId)/criteria"), as: R.self).data
    }

    public func createCriterion(_ itemId: String, _ draft: PlanCriterionDraft) async throws -> PlanCriterion {
        try await send(request("v1/plan/items/\(itemId)/criteria", method: "POST", body: draft))
    }

    public func patchCriterion(_ id: String, _ patch: PlanCriterionPatch) async throws -> PlanCriterion {
        try await send(request("v1/plan/criteria/\(id)", method: "PATCH", body: patch))
    }

    public func deleteCriterion(_ id: String) async throws {
        try await sendEmpty(request("v1/plan/criteria/\(id)", method: "DELETE"))
    }

    public func reviewCriterion(_ id: String, _ review: PlanCriterionReview) async throws -> PlanCriterion {
        try await send(request("v1/plan/criteria/\(id)/review", method: "POST", body: review))
    }

    public func resetCriterion(_ id: String) async throws -> PlanCriterion {
        try await send(request("v1/plan/criteria/\(id)/reset", method: "POST"))
    }
}
