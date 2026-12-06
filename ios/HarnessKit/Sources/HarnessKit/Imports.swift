import Foundation

// MARK: - Share to Burrow (imports)
//
// A shared post is read on the server, which finds the skills, MCP servers and
// connectors it mentions, scans them and says where each fits best. Nothing is
// added until the user says so: a clean result can be added in one tap, anything
// flagged becomes an approval card.

public struct ImportScan: Codable, Hashable, Sendable {
    /// "clean" | "warn" | "block" | "" (not scanned)
    public var verdict: String
    public var flags: [String]
    public var notes: [String]
    public var files: [String]

    enum CodingKeys: String, CodingKey { case verdict, flags, notes, files }
    public init(verdict: String = "", flags: [String] = [], notes: [String] = [], files: [String] = []) {
        self.verdict = verdict; self.flags = flags; self.notes = notes; self.files = files
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        verdict = (try? c.decodeIfPresent(String.self, forKey: .verdict)) ?? ""
        flags = (try? c.decodeIfPresent([String].self, forKey: .flags)) ?? []
        notes = (try? c.decodeIfPresent([String].self, forKey: .notes)) ?? []
        files = (try? c.decodeIfPresent([String].self, forKey: .files)) ?? []
    }

    public var label: String {
        switch verdict {
        case "clean": "Scan: clean"
        case "warn": "Scan: check first"
        case "block": "Scan: blocked"
        default: ""
        }
    }
}

public struct ImportRecommendation: Codable, Hashable, Sendable {
    /// "library" | "project" | "mcp" | "connector" | "none"
    public var target: String
    public var projectId: String?
    public var projectName: String?
    public var reason: String

    enum CodingKeys: String, CodingKey {
        case target, reason
        case projectId = "project_id", projectName = "project_name"
    }
    public init(target: String, projectId: String? = nil, projectName: String? = nil, reason: String = "") {
        self.target = target; self.projectId = projectId; self.projectName = projectName; self.reason = reason
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target = (try? c.decodeIfPresent(String.self, forKey: .target)) ?? ""
        projectId = try? c.decodeIfPresent(String.self, forKey: .projectId)
        projectName = try? c.decodeIfPresent(String.self, forKey: .projectName)
        reason = (try? c.decodeIfPresent(String.self, forKey: .reason)) ?? ""
    }

    /// Where it would go, in words; empty when there is nowhere to put it.
    public var targetLabel: String {
        switch target {
        case "project": projectName.map { "project \($0)" } ?? "a project"
        case "library": "all projects"
        case "mcp": "MCP servers"
        case "connector": "Connectors"
        default: ""
        }
    }
}

public struct ImportCandidate: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    /// "skill" | "mcp" | "connector" | "repo" | "npm" | "pypi" | "unknown"
    public var kind: String
    public var name: String
    public var evidence: String
    public var source: LifeJSON?
    public var scan: ImportScan
    public var recommendation: ImportRecommendation?
    /// "found" | "unresolved" | "installed" | "staged" | "approved" | "saved" | "rejected" | "dismissed"
    public var state: String
    public var cardId: String?

    enum CodingKeys: String, CodingKey {
        case id, kind, name, evidence, source, scan, recommendation, state
        case cardId = "card_id"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? "unknown"
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        evidence = (try? c.decodeIfPresent(String.self, forKey: .evidence)) ?? ""
        source = try? c.decodeIfPresent(LifeJSON.self, forKey: .source)
        scan = (try? c.decodeIfPresent(ImportScan.self, forKey: .scan)) ?? ImportScan()
        recommendation = try? c.decodeIfPresent(ImportRecommendation.self, forKey: .recommendation)
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "found"
        cardId = try? c.decodeIfPresent(String.self, forKey: .cardId)
    }

    /// Clean, not yet added, and with somewhere to go: one tap adds it.
    public var canOneTap: Bool {
        state == "found" && scan.verdict == "clean" && !(recommendation?.targetLabel ?? "").isEmpty
    }
    /// Can be queued for approval (anything found that the scan did not block).
    public var canStage: Bool { state == "found" && scan.verdict != "block" }

    public var kindLabel: String {
        switch kind {
        case "mcp": "MCP server"
        case "skill": "Skill"
        case "connector": "Connector"
        case "repo": "Repository"
        default: kind.capitalized
        }
    }
    public var stateLabel: String {
        switch state {
        case "installed": "Already added"
        case "staged": "Waiting for your approval"
        case "approved": "Added: every chat can use it"
        case "saved": "Saved for later: no chat uses it yet"
        case "rejected": "Rejected"
        case "dismissed": "Dismissed"
        case "unresolved": "Not found"
        default: ""
        }
    }
    /// Burrow wrote this skill from what the post teaches (nothing was linked).
    public var isGenerated: Bool {
        guard case .object(let o)? = source, case .bool(let g)? = o["generated"] else { return false }
        return g
    }
    /// The full SKILL.md of a written skill, to read before adding it.
    public var preview: String? {
        guard case .object(let o)? = source, case .string(let t)? = o["preview"], !t.isEmpty else { return nil }
        return t
    }
    /// The page to show for its source (always https).
    public var sourceURL: URL? {
        guard case .object(let o)? = source else { return nil }
        var raw: String?
        if case .string(let u)? = o["url"] { raw = u }
        else if case .string(let r)? = o["repo"] { raw = "https://github.com/\(r)" }
        guard let raw, raw.lowercased().hasPrefix("https://") else { return nil }
        return URL(string: raw)
    }
}

public struct ImportDecoded: Codable, Hashable, Sendable {
    public var title: String
    public var via: [String]
    public var notes: [String]
    enum CodingKeys: String, CodingKey { case title, via, notes }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        via = (try? c.decodeIfPresent([String].self, forKey: .via)) ?? []
        notes = (try? c.decodeIfPresent([String].self, forKey: .notes)) ?? []
    }
}

public struct ImportJob: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var url: String?
    /// "queued" | "fetching" | … | "ready" | "needs_input" | "failed"
    public var status: String
    public var stageNote: String
    /// "screenshot" | "paste_text" when the post could not be read
    public var needs: String?
    public var error: String?
    public var decoded: ImportDecoded?
    public var candidates: [ImportCandidate]

    enum CodingKeys: String, CodingKey {
        case id, url, status, needs, error, decoded, candidates
        case stageNote = "stage_note"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        status = try c.decode(String.self, forKey: .status)
        stageNote = (try? c.decodeIfPresent(String.self, forKey: .stageNote)) ?? ""
        needs = try? c.decodeIfPresent(String.self, forKey: .needs)
        error = try? c.decodeIfPresent(String.self, forKey: .error)
        decoded = try? c.decodeIfPresent(ImportDecoded.self, forKey: .decoded)
        candidates = (try? c.decodeIfPresent([ImportCandidate].self, forKey: .candidates)) ?? []
    }

    public var isFinal: Bool { ["ready", "needs_input", "failed"].contains(status) }
    public var title: String {
        if let t = decoded?.title, !t.isEmpty { return t }
        return url ?? "Pasted post"
    }
    /// Candidates worth showing (not dismissed).
    public var visibleCandidates: [ImportCandidate] { candidates.filter { $0.state != "dismissed" } }
    public var dismissedCandidates: [ImportCandidate] { candidates.filter { $0.state == "dismissed" } }
}

public struct ImportSummary: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var url: String?
    public var status: String
    public var stageNote: String
    public var title: String?
    public var candidates: Int
    public var waiting: Int
    public var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, url, status, title, candidates, waiting
        case stageNote = "stage_note", createdAt = "created_at"
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        url = try? c.decodeIfPresent(String.self, forKey: .url)
        status = try c.decode(String.self, forKey: .status)
        stageNote = (try? c.decodeIfPresent(String.self, forKey: .stageNote)) ?? ""
        title = try? c.decodeIfPresent(String.self, forKey: .title)
        candidates = (try? c.decodeIfPresent(Int.self, forKey: .candidates)) ?? 0
        waiting = (try? c.decodeIfPresent(Int.self, forKey: .waiting)) ?? 0
        createdAt = (try? c.decodeIfPresent(String.self, forKey: .createdAt)) ?? ""
    }
    public var displayTitle: String { (title?.isEmpty == false ? title : nil) ?? url ?? "Pasted post" }
    /// Still running, or waiting for the person to answer or choose.
    public var needsYou: Bool {
        !["ready", "needs_input", "failed"].contains(status) || status == "needs_input" || (status == "ready" && waiting > 0)
    }
}

/// How many imports are still running or waiting for the person.
public func importsNeedingYou(_ rows: [ImportSummary]) -> Int { rows.filter(\.needsYou).count }

public struct ImportStageResult: Decodable, Sendable {
    public var candidate: ImportCandidate
    public var card: LearnedCard?
}

/// Where a candidate should go when staged or accepted.
public struct ImportTarget: Encodable, Hashable, Sendable {
    public var target: String
    public var projectId: String?
    enum CodingKeys: String, CodingKey { case target, projectId = "project_id" }
    public init(target: String, projectId: String? = nil) { self.target = target; self.projectId = projectId }
    public init?(_ rec: ImportRecommendation?) {
        guard let rec, !rec.targetLabel.isEmpty else { return nil }
        self.init(target: rec.target, projectId: rec.target == "project" ? rec.projectId : nil)
    }
}

public enum ImportMedia {
    public static let maxImageBytes = 15 * 1024 * 1024
    public static let maxVideoBytes = 200 * 1024 * 1024

    /// The MIME type the server accepts for a file extension, or nil.
    public static func mimeType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "heic": "image/heic"
        case "gif": "image/gif"
        case "mp4": "video/mp4"
        case "mov": "video/quicktime"
        case "webm": "video/webm"
        case "mp3": "audio/mpeg"
        case "m4a": "audio/mp4"
        case "wav": "audio/wav"
        default: nil
        }
    }

    public static func fits(bytes: Int, mimeType: String) -> Bool {
        mimeType.hasPrefix("image/") ? bytes <= maxImageBytes : bytes <= maxVideoBytes
    }
}

extension HarnessClient {
    private struct ImportList: Decodable { let data: [ImportSummary] }
    private struct MediaId: Decodable { let media_id: String }

    private func importsCall<T: Decodable>(_ path: String, method: String = "GET", body: (any Encodable)? = nil) async throws -> T {
        try await send(try request(path, method: method, body: body))
    }

    /// Start an import from a link, pasted text and/or uploaded media.
    public func startImport(url: String? = nil, text: String? = nil, mediaIds: [String] = [], projectId: String? = nil) async throws -> ImportJob {
        struct B: Encodable { let url: String?; let text: String?; let media_ids: [String]; let project_id: String? }
        let clean = { (s: String?) in s.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } }
        return try await importsCall("v1/imports", method: "POST", body: B(url: clean(url), text: clean(text), media_ids: mediaIds, project_id: projectId))
    }

    public func imports() async throws -> [ImportSummary] {
        let list: ImportList = try await importsCall("v1/imports")
        return list.data
    }

    public func importJob(_ id: String) async throws -> ImportJob { try await importsCall("v1/imports/\(id)") }

    /// Run a failed import again with the same link, text and files.
    public func retryImport(_ id: String) async throws -> ImportJob {
        try await importsCall("v1/imports/\(id)/retry", method: "POST")
    }

    /// Answer a "needs input" import with the post's text or a screenshot.
    public func continueImport(_ id: String, text: String?, mediaIds: [String] = []) async throws -> ImportJob {
        struct B: Encodable { let text: String?; let media_ids: [String] }
        return try await importsCall("v1/imports/\(id)/input", method: "POST", body: B(text: text, media_ids: mediaIds))
    }

    /// Upload a screenshot, video or audio file for an import; returns its media id.
    public func uploadImportMedia(_ data: Data, mimeType: String) async throws -> String {
        var req = try request("v1/imports/media", method: "POST")
        req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        req.timeoutInterval = 300
        let r: MediaId = try await send(req)
        return r.media_id
    }

    /// Upload a file from disk (videos up to 200 MB) without reading it into memory.
    public func uploadImportMedia(file: URL, mimeType: String) async throws -> String {
        var req = try request("v1/imports/media", method: "POST")
        req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 600
        let (data, resp) = try await upload(for: req, fromFile: file)
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(MediaId.self, from: data).media_id
    }

    /// Queue a candidate as an approval card.
    public func stageImportCandidate(_ importId: String, _ candidateId: String, to target: ImportTarget) async throws -> ImportStageResult {
        try await importsCall("v1/imports/\(importId)/candidates/\(candidateId)/stage", method: "POST", body: target)
    }

    /// One-tap add for a clean candidate (the server refuses anything flagged).
    public func acceptImportCandidate(_ importId: String, _ candidateId: String, to target: ImportTarget) async throws -> ImportStageResult {
        try await importsCall("v1/imports/\(importId)/candidates/\(candidateId)/accept", method: "POST", body: target)
    }

    public func dismissImportCandidate(_ importId: String, _ candidateId: String) async throws {
        try await sendEmpty(try request("v1/imports/\(importId)/candidates/\(candidateId)/dismiss", method: "POST"))
    }

    /// `restore` (undo a dismiss), `later` (archive an added skill) or `use` (turn a saved skill back on).
    public func importCandidateAction(_ importId: String, _ candidateId: String, _ action: String) async throws {
        try await sendEmpty(try request("v1/imports/\(importId)/candidates/\(candidateId)/\(action)", method: "POST"))
    }

    public func deleteImport(_ id: String) async throws {
        try await sendEmpty(try request("v1/imports/\(id)", method: "DELETE"))
    }
}
