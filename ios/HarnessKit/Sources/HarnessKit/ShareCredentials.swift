import Foundation
import Security

/// The signed-in session, shared with the "Send to Burrow" share extension through
/// a keychain access group both targets are entitled to. The app writes it whenever
/// the account changes; the extension only reads it.
public enum ShareCredentials {
    /// `$(AppIdentifierPrefix)com.example.harness.shared` in both entitlements files.
    public static let accessGroup = "YOURTEAMID.com.example.harness.shared"
    static let service = "com.example.harness.share"
    static let account = "session"

    private struct Stored: Codable {
        let base: String
        let token: String
        let serviceTokenId: String?
        let serviceTokenSecret: String?
    }

    static func encode(_ c: HarnessCredentials) -> Data? {
        guard let token = c.sessionToken, !token.isEmpty else { return nil }
        return try? JSONEncoder().encode(Stored(base: c.baseURL.absoluteString, token: token,
                                                serviceTokenId: c.serviceTokenId, serviceTokenSecret: c.serviceTokenSecret))
    }

    static func decode(_ data: Data) -> HarnessCredentials? {
        guard let s = try? JSONDecoder().decode(Stored.self, from: data), let url = URL(string: s.base),
              url.scheme?.lowercased() == "https", !s.token.isEmpty else { return nil }
        return HarnessCredentials(baseURL: url, sessionToken: s.token, serviceTokenId: s.serviceTokenId, serviceTokenSecret: s.serviceTokenSecret)
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrAccessGroup as String: accessGroup]
    }

    /// Save (or, with nil or a signed-out session, remove) the shared session.
    public static func save(_ credentials: HarnessCredentials?) {
        SecItemDelete(query as CFDictionary)
        guard let credentials, let data = encode(credentials) else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    public static func load() -> HarnessCredentials? {
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return decode(data)
    }
}

/// `burrow://import/<id>`: open an import in the app.
public enum ImportDeepLink {
    public static func url(importId: String) -> URL? { URL(string: "burrow://import/\(importId)") }

    /// The import id when `url` is a well-formed import link.
    public static func importId(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "burrow", url.host()?.lowercased() == "import" else { return nil }
        let id = url.pathComponents.dropFirst().first ?? ""
        return UUID(uuidString: id) != nil ? id.lowercased() : nil
    }
}
