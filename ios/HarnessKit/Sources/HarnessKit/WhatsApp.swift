import Foundation

// MARK: - WhatsApp (linked device)

/// Burrow joined to a WhatsApp number as a linked device (like WhatsApp Web).
/// `GET /v1/whatsapp`; the device sign-in itself is never sent to clients.
public struct WhatsAppStatus: Codable, Sendable, Equatable {
    /// false when the server has no secrets key, so nothing can be linked.
    public var available: Bool
    /// "unlinked" | "pairing" | "connected" | "disconnected" | "logged_out"
    public var status: String
    /// A live connection is open right now.
    public var live: Bool?
    public var linkedNumber: String?
    public var linkedAt: String?
    public var lastConnectedAt: String?
    public var lastError: String?
    public var pairing: WhatsAppPairing?
    public var owners: [WhatsAppOwner]
    public var settings: WhatsAppSettings
    public var currentChat: WhatsAppChat?
    /// The server can run a Burrow phone for this account.
    public var phoneAvailable: Bool?

    enum CodingKeys: String, CodingKey {
        case available, status, live, pairing, owners, settings
        case phoneAvailable = "phone_available"
        case linkedNumber = "linked_number"
        case linkedAt = "linked_at"
        case lastConnectedAt = "last_connected_at"
        case lastError = "last_error"
        case currentChat = "current_chat"
    }

    public var isLinked: Bool { linkedNumber != nil && status != "pairing" && status != "unlinked" && status != "logged_out" }
    public var hasVerifiedOwner: Bool { owners.contains { $0.verified } }
}

/// `GET /v1/whatsapp/phone`: the Android phone Burrow runs for this account,
/// holding the official WhatsApp app for its dedicated number.
public struct WhatsAppPhoneInfo: Codable, Sendable, Equatable {
    public var available: Bool
    public var phone: WhatsAppPhone?
}

public struct WhatsAppPhone: Codable, Sendable, Equatable {
    /// Docker's state: "running" when awake, otherwise asleep.
    public var state: String
    public var booted: Bool
    public var whatsappInstalled: Bool
    /// Starting or installing WhatsApp in the background.
    public var preparing: Bool
    public var width: Int?
    public var height: Int?
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case state, booted, preparing, width, height, error
        case whatsappInstalled = "whatsapp_installed"
    }

    public var isAwake: Bool { state == "running" }
    public var isReady: Bool { isAwake && booted && whatsappInstalled && !preparing && error == nil }
}

/// Something done on the phone's screen.
public enum WhatsAppPhoneInput: Encodable, Sendable {
    case tap(x: Int, y: Int)
    case swipe(x1: Int, y1: Int, x2: Int, y2: Int)
    case text(String)
    /// "back", "home", "enter", "delete" or "app_switch".
    case key(String)

    private enum K: String, CodingKey { case kind, x, y, x1, y1, x2, y2, text, key }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: K.self)
        switch self {
        case let .tap(x, y): try c.encode("tap", forKey: .kind); try c.encode(x, forKey: .x); try c.encode(y, forKey: .y)
        case let .swipe(x1, y1, x2, y2):
            try c.encode("swipe", forKey: .kind)
            try c.encode(x1, forKey: .x1); try c.encode(y1, forKey: .y1); try c.encode(x2, forKey: .x2); try c.encode(y2, forKey: .y2)
        case let .text(t): try c.encode("text", forKey: .kind); try c.encode(t, forKey: .text)
        case let .key(k): try c.encode("key", forKey: .kind); try c.encode(k, forKey: .key)
        }
    }
}

/// While linking: the QR text to draw, or the 8-character code to type on the phone.
public struct WhatsAppPairing: Codable, Sendable, Equatable {
    public var qr: String?
    public var qrExpiresAt: String?
    public var code: String?
    public var phone: String?
    public var error: String?
    public var startedAt: String?

    enum CodingKeys: String, CodingKey {
        case qr, code, phone, error
        case qrExpiresAt = "qr_expires_at"
        case startedAt = "started_at"
    }
}

/// A personal number allowed to give instructions once verified.
public struct WhatsAppOwner: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var number: String
    public var verified: Bool
    public var verifiedAt: String?
    public var codeExpiresAt: String?
    public var createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id, number, verified
        case verifiedAt = "verified_at"
        case codeExpiresAt = "code_expires_at"
        case createdAt = "created_at"
    }
}

public struct WhatsAppSettings: Codable, Sendable, Equatable {
    /// Copies of notifications go to WhatsApp.
    public var notify: Bool
    /// Per kind: job_result, job_failed, notice, ship_update, import_ready, skill_suggestion.
    public var kinds: [String: Bool]
    /// Replies to chats started on WhatsApp are sent back there.
    public var replies: Bool

    public static let kindOrder: [(key: String, title: String)] = [
        ("job_result", "Finished jobs"),
        ("job_failed", "Failed jobs"),
        ("notice", "Notices"),
        ("ship_update", "Ship updates"),
        ("import_ready", "Imports"),
        ("skill_suggestion", "Skill suggestions"),
    ]
}

public struct WhatsAppChat: Codable, Sendable, Equatable {
    public var id: String
    public var title: String?
}

extension HarnessClient {
    private func waCall<T: Decodable>(_ path: String, method: String = "GET", body: (any Encodable)? = nil, as: T.Type = T.self) async throws -> T {
        let (data, resp) = try await self.data(for: try request(path, method: method, body: body))
        try Self.check(resp, body: data)
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func waEmpty(_ path: String, method: String, body: (any Encodable)? = nil) async throws {
        let (data, resp) = try await self.data(for: try request(path, method: method, body: body))
        try Self.check(resp, body: data)
    }

    public func whatsAppStatus() async throws -> WhatsAppStatus { try await waCall("v1/whatsapp") }

    /// Start linking. With `phone`, the server returns an 8-character code to
    /// type on that phone; without it, a QR to scan. Poll `whatsAppStatus()`
    /// until `status` is "connected" (or no longer "pairing").
    public func linkWhatsApp(phone: String? = nil) async throws -> WhatsAppStatus {
        struct B: Encodable { let phone: String? }
        return try await waCall("v1/whatsapp/link", method: "POST", body: B(phone: phone))
    }

    /// Remove the linked device from WhatsApp and forget it (also cancels linking).
    public func unlinkWhatsApp() async throws -> WhatsAppStatus {
        try await waCall("v1/whatsapp/unlink", method: "POST")
    }

    /// Add a personal number; Burrow sends it a 6-digit code on WhatsApp.
    @discardableResult
    public func addWhatsAppOwner(number: String) async throws -> WhatsAppOwner {
        struct B: Encodable { let number: String }
        return try await waCall("v1/whatsapp/owners", method: "POST", body: B(number: number))
    }

    public func verifyWhatsAppOwner(id: String, code: String) async throws -> WhatsAppStatus {
        struct B: Encodable { let code: String }
        return try await waCall("v1/whatsapp/owners/\(id)/verify", method: "POST", body: B(code: code))
    }

    public func resendWhatsAppCode(id: String) async throws {
        try await waEmpty("v1/whatsapp/owners/\(id)/resend", method: "POST")
    }

    public func removeWhatsAppOwner(id: String) async throws {
        try await waEmpty("v1/whatsapp/owners/\(id)", method: "DELETE")
    }

    /// Only the fields given are changed; `kinds` merges into the saved ones.
    public func updateWhatsAppSettings(notify: Bool? = nil, kinds: [String: Bool]? = nil, replies: Bool? = nil) async throws -> WhatsAppStatus {
        struct B: Encodable { let notify: Bool?; let kinds: [String: Bool]?; let replies: Bool? }
        return try await waCall("v1/whatsapp/settings", method: "PATCH", body: B(notify: notify, kinds: kinds, replies: replies))
    }

    // Burrow phone

    public func whatsAppPhone() async throws -> WhatsAppPhoneInfo { try await waCall("v1/whatsapp/phone") }

    /// Create the phone if needed and wake it; it installs WhatsApp by itself.
    public func setUpWhatsAppPhone() async throws -> WhatsAppPhoneInfo { try await waCall("v1/whatsapp/phone", method: "POST") }

    public func sleepWhatsAppPhone() async throws { try await waEmpty("v1/whatsapp/phone/stop", method: "POST") }

    /// Deletes the phone and the WhatsApp registration on it.
    public func deleteWhatsAppPhone() async throws { try await waEmpty("v1/whatsapp/phone", method: "DELETE") }

    /// A PNG of the phone's screen.
    public func whatsAppPhoneScreen() async throws -> Data {
        let (data, resp) = try await self.data(for: try request("v1/whatsapp/phone/screen", accept: "image/png"))
        try Self.check(resp, body: data)
        return data
    }

    public func whatsAppPhoneInput(_ input: WhatsAppPhoneInput) async throws {
        try await waEmpty("v1/whatsapp/phone/input", method: "POST", body: input)
    }

    /// Sends a test message to each verified number; returns how many were sent.
    public func sendWhatsAppTest() async throws -> Int {
        struct R: Decodable { let sent: Int }
        return try await waCall("v1/whatsapp/test", method: "POST", as: R.self).sent
    }
}
