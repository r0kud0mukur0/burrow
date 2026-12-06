import Foundation
import Synchronization
@testable import HarnessKit

/// Each session has its own immutable handler, keyed by a unique fixture host.
/// The synchronized registry supports concurrently running Swift Testing cases.
final class HTTPFixture: Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    fileprivate static let handlers = Mutex<[String: Handler]>([:])
    private let host: String
    private let session: URLSession
    let client: HarnessClient

    init(_ handler: @escaping Handler) {
        let fixtureHost = UUID().uuidString.lowercased() + ".invalid"
        host = fixtureHost
        Self.handlers.withLock { $0[fixtureHost] = handler }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        session = URLSession(configuration: config)
        client = HarnessClient(credentials: .init(baseURL: URL(string: "https://\(host)")!, sessionToken: "fixture-only"), session: session)
    }

    func close() {
        session.invalidateAndCancel()
        Self.handlers.withLock { _ = $0.removeValue(forKey: host) }
    }
    deinit { close() }
}

private final class FixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".invalid") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let url = request.url, let host = url.host,
                  let handler = HTTPFixture.handlers.withLock({ $0[host] }) else { throw HarnessError.invalidResponse }
            // URLSession may turn an HTTP body into a stream before URLProtocol.
            var captured = request
            if captured.httpBody == nil, let stream = captured.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var bytes = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw stream.streamError ?? HarnessError.invalidResponse }
                    if count == 0 { break }
                    guard bytes.count + count <= 1024 * 1024 else { throw HarnessError.invalidResponse }
                    bytes.append(contentsOf: buffer.prefix(count))
                }
                captured.httpBody = bytes
            }
            let (status, data) = try handler(captured)
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil) else { throw HarnessError.invalidResponse }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
