import Foundation

public struct SavedCredential: Decodable, Identifiable, Sendable {
    public struct Config: Decodable, Sendable { public let username: String? }
    public let id: String
    public let name: String
    public let kind: String
    public let config: Config
    public var typeLabel: String {
        switch kind {
        case "ssh": "SSH private key"
        case "ssh_password": "SSH username & password"
        case "website": "Website login"
        default: "API key"
        }
    }
}
public struct SavedCredentialList: Decodable, Sendable {
    public let data: [SavedCredential]
    public let allowed: [String]?
}
extension HarnessClient {
    public func savedCredentials(project: String? = nil) async throws -> SavedCredentialList {
        try await send(request(project.map { "v1/projects/\($0)/credentials" } ?? "v1/me/credentials"))
    }
    public func saveCredential(name: String, kind: String, username: String, value: String) async throws -> SavedCredential {
        struct Config: Encodable { let username: String }
        struct Body: Encodable { let name: String; let kind: String; let value: String; let config: Config }
        return try await send(request("v1/me/credentials", method: "POST", body: Body(name: name, kind: kind, value: value, config: Config(username: username))))
    }
    public func deleteCredential(_ id: String) async throws {
        try await sendEmpty(request("v1/me/credentials/\(id)", method: "DELETE"))
    }
    public func grantCredential(_ id: String, project: String, allowed: Bool) async throws {
        try await sendEmpty(request("v1/projects/\(project)/credentials/\(id)", method: "PUT", body: ["allowed": allowed]))
    }
}
