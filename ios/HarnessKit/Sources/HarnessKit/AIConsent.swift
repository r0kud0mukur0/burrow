import Foundation

/// Consent belongs to the account, server and disclosed model services, never the whole app.
public enum AIConsent {
    public static func scope(server: String, user: String, services: [String]) -> String {
        let parts = ["2", server, user] + Set(services).sorted()
        return String(data: try! JSONEncoder().encode(parts), encoding: .utf8)!
    }
}
