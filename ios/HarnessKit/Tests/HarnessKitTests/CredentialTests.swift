import Foundation
import Testing
@testable import HarnessKit

struct CredentialTests {
    @Test func decodesReusableCredentialsAndProjectGrants() throws {
        let data = Data("""
        {"data":[{"id":"key","name":"DEPLOY","kind":"ssh","config":{}},
        {"id":"login","name":"SSH_LOGIN","kind":"ssh_password","config":{"username":"deploy"}},
        {"id":"site","name":"WEBSITE","kind":"website","config":{"username":"user@example.com"}},
        {"id":"api","name":"TOKEN","kind":"api","config":{}}],"allowed":["key","site"]}
        """.utf8)
        let list = try JSONDecoder().decode(SavedCredentialList.self, from: data)
        #expect(list.data.count == 4)
        #expect(list.data[0].config.username == nil)
        #expect(list.data[1].config.username == "deploy")
        #expect(list.data[2].typeLabel == "Website login")
        #expect(list.allowed == ["key", "site"])
    }
}
