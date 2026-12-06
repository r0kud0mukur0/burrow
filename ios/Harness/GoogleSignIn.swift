import AuthenticationServices
import CryptoKit
import Foundation
import HarnessKit

/// Google sign-in: the app runs PKCE against Burrow (not Google). Burrow talks
/// to Google and sends a one-time code back to `harness://oauth/callback`.
struct PKCE {
    let verifier: String
    let challenge: String
    let state: String

    init() {
        verifier = PKCE.random(48)
        challenge = PKCE.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        state = PKCE.random(24)
    }

    static func random(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return base64url(Data(bytes))
    }

    static func base64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Sign in with Apple puts the SHA-256 of a one-time value in its token; the server checks it.
enum AppleNonce {
    static func hash(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension AppModel {
    /// Whether this server offers Google sign-in (false when unreachable).
    func googleAvailable() async -> Bool {
        await signInProviders().google
    }

    /// Which outside sign-ins this server offers (none when unreachable).
    func signInProviders() async -> (google: Bool, apple: Bool) {
        saveConnection()
        guard let base, let p = try? await base.providers() else { return (false, false) }
        return (p.google, p.apple ?? false)
    }

    /// Finish Sign in with Apple: the sheet already ran; send its token to Burrow.
    func signInWithApple(_ credential: ASAuthorizationAppleIDCredential, nonce: String) async {
        guard let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else {
            lastError = "Apple didn't return a sign-in token. Try again."; return
        }
        let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
        let name = credential.fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
            .flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        await grant { try await $0.appleSignIn(identityToken: token, nonce: nonce, authorizationCode: code,
                                               name: name, deviceName: deviceName) }
    }

    /// Run the browser part with `authenticate`, then trade the code for a session.
    func signInWithGoogle(invite: String?, authenticate: (URL) async throws -> URL) async {
        saveConnection()
        guard let base else { lastError = addressProblem; return }
        let pkce = PKCE()
        let url = base.googleAuthorizeURL(state: pkce.state, codeChallenge: pkce.challenge, deviceName: deviceName,
                                          invite: invite?.trimmingCharacters(in: .whitespaces))
        let callback: URL
        do {
            callback = try await authenticate(url)
        } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
            return
        } catch {
            lastError = error.localizedDescription
            return
        }
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        guard value("state") == pkce.state else { lastError = "Sign-in was interrupted. Try again."; return }
        if let error = value("error") {
            lastError = Self.googleMessage(error, value("error_description"))
            return
        }
        guard let code = value("code") else { lastError = "Google sign-in failed."; return }
        await grant { try await $0.exchangeCode(code, verifier: pkce.verifier) }
    }

    static func googleMessage(_ code: String, _ description: String?) -> String {
        switch code {
        case "access_denied": "This Google account is not allowed to sign in."
        case "invite_required": "There's no Burrow account for this Google account yet. Ask your server's admin to create one for you."
        case "account_disabled": "This account is disabled."
        case "pending_approval": "Your account is waiting for an admin to approve it."
        default: description ?? "Google sign-in failed."
        }
    }
}
