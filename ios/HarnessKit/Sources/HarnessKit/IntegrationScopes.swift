import Foundation

public struct IntegrationScope: Codable, Sendable {
    public var allProjects: Bool
    public var projectIds: [String]
    enum CodingKeys: String, CodingKey { case allProjects = "all_projects", projectIds = "project_ids" }
    public init(allProjects: Bool, projectIds: [String]) { self.allProjects = allProjects; self.projectIds = projectIds }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A missing flag never widens access to "all".
        allProjects = try c.decodeIfPresent(Bool.self, forKey: .allProjects) ?? false
        projectIds = try c.decodeIfPresent([String].self, forKey: .projectIds) ?? []
    }
    /// The server keeps `all_projects: false` with no projects when a scope's only project is deleted.
    /// It means "no projects", never "all projects".
    public var coversNoProjects: Bool { !allProjects && projectIds.isEmpty }
    public var summary: String {
        if allProjects { return "All projects and personal chats" }
        if projectIds.isEmpty { return "No projects (its project was deleted)" }
        return projectIds.count == 1 ? "1 project" : "\(projectIds.count) projects"
    }
}
extension HarnessClient {
    public func integrationScope(kind: String, id: String) async throws -> IntegrationScope {
        try await send(request("v1/integration-scopes/\(kind)/\(id)"))
    }
    public func updateIntegrationScope(kind: String, id: String, scope: IntegrationScope) async throws -> IntegrationScope {
        try await send(request("v1/integration-scopes/\(kind)/\(id)", method: "PUT", body: scope))
    }
}

public struct ConversationMode: Codable, Sendable {
    public var mode: String
    public init(mode: String) { self.mode = mode }
}
extension HarnessClient {
    public func conversationMode(_ id: String) async throws -> ConversationMode {
        try await send(request("v1/conversations/\(id)/mode"))
    }
    public func setConversationMode(_ id: String, mode: String) async throws -> ConversationMode {
        try await send(request("v1/conversations/\(id)/mode", method: "PUT", body: ConversationMode(mode: mode)))
    }
}
