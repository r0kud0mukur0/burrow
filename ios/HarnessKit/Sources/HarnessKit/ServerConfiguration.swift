import Foundation

public struct ServerConfiguration: Decodable, Sendable {
    public let revision: String
    public let pendingRestart: Bool
    public let fields: [ServerConfigurationRow]
    public let apply: String
    public let deploymentNote: String
    enum CodingKeys: String, CodingKey { case revision, fields, apply; case pendingRestart = "pending_restart", deploymentNote = "deployment_note" }
}
public struct ServerConfigurationRow: Decodable, Identifiable, Sendable {
    public let definition: ServerConfigurationField
    public let effective: String
    public let value: String
    public let configured: Bool
    public let source: String
    public let hasOverride: Bool
    public let pending: Bool
    public var id: String { definition.key }
    enum CodingKeys: String, CodingKey { case definition, effective, value, configured, source, pending; case hasOverride = "override" }
}
public struct ServerConfigurationField: Decodable, Sendable {
    public let key: String
    public let label: String
    public let group: String
    public let kind: String
    public let choices: [String]
    public let editable: Bool
}
extension HarnessClient {
    public func serverConfiguration() async throws -> ServerConfiguration {
        try await send(request("v1/admin/settings/server"))
    }
    public func updateServerConfiguration(revision: String, changes: [String: String?]) async throws -> ServerConfiguration {
        struct Body: Encodable { let revision: String; let changes: [String: String?] }
        return try await send(request("v1/admin/settings/server", method: "PUT", body: Body(revision: revision, changes: changes)))
    }
}
