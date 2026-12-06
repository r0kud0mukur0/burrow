import Foundation

public enum HarnessConnectionRoute: String, Sendable {
    case direct
    case tailscale
    case configured
}

/// A bounded, shared route cache. Account identity never changes with transport.
/// Only the configured origin is probed; no discovery, alternate host or credential forwarding.
public actor HarnessTransport {
    private struct Cached {
        let identity: HarnessCredentials
        let route: HarnessConnectionRoute
        let expires: Date
    }
    private struct Pending {
        let id: UUID
        let identity: HarnessCredentials
        let task: Task<HarnessConnectionRoute, Never>
    }
    private var cached: Cached?
    private var pending: Pending?

    public init() {}

    public func invalidate() {
        cached = nil
        pending?.task.cancel()
        pending = nil
    }

    func route(for credentials: HarnessCredentials, session: URLSession) async -> HarnessConnectionRoute {
        var identity = credentials
        identity.sessionToken = nil // The anonymous network gate is independent of the account session.
        if let cached, cached.identity == identity, cached.expires > Date() { return cached.route }
        if let pending, pending.identity == identity { return await pending.task.value }
        pending?.task.cancel()
        let id = UUID()
        let task = Task { await Self.probe(credentials.baseURL, using: session) }
        pending = Pending(id: id, identity: identity, task: task)
        let route = await task.value
        if pending?.id == id {
            cached = Cached(identity: identity, route: route, expires: Date().addingTimeInterval(30))
            pending = nil
        }
        return route
    }

    private static func probe(_ base: URL, using source: URLSession) async -> HarnessConnectionRoute {
        let url = base.appending(path: "v1/connection")
        guard url.user == nil, url.password == nil else { return .configured }
        // A separate ephemeral session prevents cookies, stored HTTP credentials and
        // additional session headers from entering the credential-free request.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = source.configuration.protocolClasses
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        let probe = URLSession(configuration: config)
        defer { probe.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 2)
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await probe.bytes(for: request, delegate: HarnessNoRedirect())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let receivedURL = http.url, HarnessServerAddress.sameOrigin(url, receivedURL), receivedURL.path == url.path,
                  response.expectedContentLength <= 16_384 else { return .configured }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 16_384 else { return .configured }
                data.append(byte)
            }
            struct Marker: Decodable {
                let name, version: String
                let connection_probe: Int
                let access, tailscale: Bool
            }
            let marker = try JSONDecoder().decode(Marker.self, from: data)
            guard ["Burrow", "AI Harness"].contains(marker.name), marker.connection_probe == 1, !marker.version.isEmpty else { return .configured }
            return marker.tailscale ? .tailscale : .direct
        } catch { return .configured }
    }
}

/// Refuse redirects for both probes and authenticated API requests.
final class HarnessNoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

extension HarnessClient {
    public func connectionRoute(refresh: Bool = false) async -> HarnessConnectionRoute {
        guard let transport else { return .configured }
        if refresh { await transport.invalidate() }
        return await transport.route(for: credentials, session: session)
    }

    private func prepared(_ request: URLRequest) async throws -> (URLRequest, HarnessConnectionRoute) {
        guard let url = request.url, url.user == nil, url.password == nil,
              HarnessServerAddress.sameOrigin(url, credentials.baseURL) else { throw HarnessError.invalidResponse }
        let route = await connectionRoute()
        try Task.checkCancellation()
        var prepared = request
        prepared.httpShouldHandleCookies = false
        if route != .configured {
            prepared.setValue(nil, forHTTPHeaderField: "CF-Access-Client-Id")
            prepared.setValue(nil, forHTTPHeaderField: "CF-Access-Client-Secret")
        }
        return (prepared, route)
    }

    private func received(_ response: URLResponse, route: HarnessConnectionRoute) async throws {
        guard let transport, let http = response as? HTTPURLResponse else { return }
        if route != .configured, [301, 302, 303, 307, 308, 401, 403].contains(http.statusCode) {
            // An Access-gate 401 can look like an expired Burrow session. Re-probe
            // without credentials before allowing that old route to sign the user out.
            await transport.invalidate()
            let current = await connectionRoute()
            try Task.checkCancellation()
            if current == .configured { throw HarnessError.connectionChanged }
        }
    }

    /// Executes once. In particular, no failed POST is automatically replayed.
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let (request, route) = try await prepared(request)
        do {
            let result = try await session.data(for: request, delegate: HarnessNoRedirect())
            try await received(result.1, route: route)
            return result
        } catch {
            if error is URLError { await transport?.invalidate() }
            throw error
        }
    }

    /// Upload a file from disk (large media from the share extension) without loading it into memory.
    func upload(for request: URLRequest, fromFile file: URL) async throws -> (Data, URLResponse) {
        let (request, route) = try await prepared(request)
        do {
            let result = try await session.upload(for: request, fromFile: file, delegate: HarnessNoRedirect())
            try await received(result.1, route: route)
            return result
        } catch {
            if error is URLError { await transport?.invalidate() }
            throw error
        }
    }

    func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        let (request, route) = try await prepared(request)
        do {
            let result = try await session.bytes(for: request, delegate: HarnessNoRedirect())
            try await received(result.1, route: route)
            return result
        } catch {
            if error is URLError { await transport?.invalidate() }
            throw error
        }
    }
}
