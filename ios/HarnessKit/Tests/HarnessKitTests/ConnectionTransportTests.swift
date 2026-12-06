import Foundation
import Synchronization
import Testing
@testable import HarnessKit

@Suite struct ConnectionTransportTests {
    private static let marker = Data(#"{"name":"Burrow","version":"0.1.0","connection_probe":1,"access":false,"tailscale":false}"#.utf8)

    private func routed(_ fixture: HTTPFixture) -> HarnessClient {
        var credentials = fixture.client.credentials
        credentials.serviceTokenId = "fixture-access-id"
        credentials.serviceTokenSecret = "fixture-access-secret"
        return HarnessClient(credentials: credentials, session: fixture.client.session, transport: HarnessTransport())
    }

    @Test func directProbeIsAnonymousAndAccountRequestKeepsOnlyHarnessToken() async throws {
        let calls = Mutex<[String]>([])
        let fixture = HTTPFixture { request in
            let path = try #require(request.url?.path)
            calls.withLock { $0.append(path) }
            #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == nil)
            #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil)
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            if path == "/v1/connection" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                return (200, Self.marker)
            }
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
            return (200, Data("{}".utf8))
        }
        defer { fixture.close() }
        let client = routed(fixture)
        #expect(await client.connectionRoute() == .direct)
        _ = try await client.data(for: client.request("v1/test"))
        #expect(calls.withLock { $0 } == ["/v1/connection", "/v1/test"])
    }

    @Test(arguments: [401, 403, 404, 302, 503])
    func deniedOrOlderServerPreservesConfiguredAccess(status: Int) async throws {
        let fixture = HTTPFixture { request in
            if request.url?.path == "/v1/connection" {
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == nil)
                return (status, Data("{}".utf8))
            }
            #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "fixture-access-id")
            #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Secret") == "fixture-access-secret")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only")
            return (200, Data("{}".utf8))
        }
        defer { fixture.close() }
        let client = routed(fixture)
        #expect(await client.connectionRoute() == .configured)
        _ = try await client.data(for: client.request("v1/test"))
    }

    @Test(arguments: ["<html>Login</html>", "{}", String(repeating: "x", count: 17_000)])
    func invalidOrOversizedMarkerFailsConservatively(body: String) async {
        let fixture = HTTPFixture { _ in (200, Data(body.utf8)) }
        defer { fixture.close() }
        #expect(await routed(fixture).connectionRoute() == .configured)
    }

    @Test func changedRouteDoesNotReplayMutationOrExpireAccount() async throws {
        let calls = Mutex((probes: 0, posts: 0))
        let fixture = HTTPFixture { request in
            if request.url?.path == "/v1/connection" {
                let count = calls.withLock { $0.probes += 1; return $0.probes }
                return count == 1 ? (200, Self.marker) : (401, Data("{}".utf8))
            }
            #expect(request.httpMethod == "POST")
            calls.withLock { $0.posts += 1 }
            return (401, Data("{}".utf8))
        }
        defer { fixture.close() }
        let client = routed(fixture)
        await #expect(throws: HarnessError.connectionChanged) {
            _ = try await client.data(for: client.request("v1/test", method: "POST"))
        }
        #expect(calls.withLock { $0.posts } == 1)
        #expect(calls.withLock { $0.probes } == 2)
        #expect(client.credentials.sessionToken == "fixture-only")
    }

    @Test func genuineExpiredSessionStillRequiresSignIn() async throws {
        let fixture = HTTPFixture { request in
            request.url?.path == "/v1/connection" ? (200, Self.marker) : (401, Data("{}".utf8))
        }
        defer { fixture.close() }
        let client = routed(fixture)
        await #expect(throws: HarnessError.signedOut) { _ = try await client.me() }
    }
}
