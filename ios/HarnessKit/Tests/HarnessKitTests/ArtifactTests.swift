import Foundation
import Testing
import Synchronization
@testable import HarnessKit

@Suite struct ArtifactTests {
    static let artifactId = "11111111-1111-1111-1111-111111111111"
    static let memberId = "22222222-2222-2222-2222-222222222222"

    // MARK: Raw document roundtrip

    @Test func whiteboardDocumentRoundTrips() throws {
        let json = ##"{"elements":[{"id":"e1","type":"note","x":1.5,"y":2,"width":10,"height":20,"text":"hi","color":"#fff"}],"connectors":[{"id":"c1","from":"e1","to":"e1","label":"l","color":"#000"}]}"##
        let doc = try WhiteboardDocument(json: JSONDecoder().decode(ArtifactJSON.self, from: Data(json.utf8)))
        #expect(doc.elements.count == 1)
        #expect(doc.elements[0].type == .note)
        #expect(doc.connectors == [BoardConnector(id: "c1", from: "e1", to: "e1", label: "l", color: "#000")])
        let back = try doc.json()
        guard case .object(let object) = back else { Issue.record("not object"); return }
        #expect(object["elements"] != nil && object["connectors"] != nil)
    }

    @Test func sheetDocumentRoundTripsWithStringCellValues() throws {
        let json = #"{"tabs":[{"id":"tab-1","name":"Sheet 1","rows":12,"columns":8,"cells":{"A1":{"value":"=1+1"}}}],"active_tab":"tab-1"}"#
        let doc = try SheetDocument(json: JSONDecoder().decode(ArtifactJSON.self, from: Data(json.utf8)))
        #expect(doc.activeTab == "tab-1")
        #expect(doc.tabs.first?.cells["A1"]?.value == "=1+1")
        let back = try doc.json()
        guard case .object(let object) = back else { Issue.record("not object"); return }
        #expect(object["active_tab"]?.stringValue == "tab-1")
        guard case .array(let tabs)? = object["tabs"],
              case .object(let tab) = tabs[0],
              case .object(let cells)? = tab["cells"],
              case .object(let cell) = cells["A1"] else { Issue.record("shape"); return }
        #expect(cell["value"]?.stringValue == "=1+1")
    }

    @Test func dashboardDocumentRoundTrips() throws {
        let json = #"{"charts":[{"id":"chart-1","type":"bar","title":"T","source_id":"11111111-1111-1111-1111-111111111111","tab_id":"tab-1","range":"A1:B2"}]}"#
        let doc = try DashboardDocument(json: JSONDecoder().decode(ArtifactJSON.self, from: Data(json.utf8)))
        #expect(doc.charts.first?.type == .bar)
        #expect(doc.charts.first?.sourceId == Self.artifactId)
        let back = try doc.json()
        guard case .object(let object) = back,
              case .array(let charts)? = object["charts"],
              case .object(let chart) = charts[0] else { Issue.record("shape"); return }
        #expect(chart["source_id"]?.stringValue == Self.artifactId)
        #expect(chart["tab_id"]?.stringValue == "tab-1")
    }

    // MARK: Computed

    @Test func computedSheetDecodesScalarsAndPreservesMatrix() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"sheet","computed":{"tab_id":"tab-1","name":"Sheet 1","range":"A1:B2","rows":12,"columns":8,"cells":{"A1":{"value":"=1+1"}},"values":{"A1":2},"matrix":[[2,""],["",null]]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        #expect(computed.revision == 2)
        let sheet = try computed.sheetValue()
        #expect(sheet.tabId == "tab-1")
        #expect(sheet.rows == 12 && sheet.columns == 8)
        #expect(sheet.cells["A1"]?.value == "=1+1")
        #expect(sheet.values["A1"] == .number(2))
        #expect(sheet.matrix == [[.number(2), .string("")], [.string(""), .null]])
        #expect(computed.sheet == sheet)
    }

    @Test func computedSheetRejectsMalformedMatrix() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"sheet","computed":{"tab_id":"tab-1","name":"Sheet 1","range":"A1:B2","rows":12,"columns":8,"cells":{},"values":{},"matrix":[2,""]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try computed.sheetValue() }
        #expect(computed.sheet == nil)
    }

    @Test func computedSheetRejectsNonStringCellValue() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"sheet","computed":{"tab_id":"tab-1","name":"Sheet 1","range":"A1:B2","rows":12,"columns":8,"cells":{"A1":{"value":2}},"values":{},"matrix":[]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try computed.sheetValue() }
    }

    @Test func computedSheetRejectsFractionalDimensions() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"sheet","computed":{"tab_id":"tab-1","name":"Sheet 1","range":"A1:B2","rows":12.5,"columns":8,"cells":{},"values":{},"matrix":[]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try computed.sheetValue() }
    }

    @Test func computedSheetRejectsHugeDimensions() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"sheet","computed":{"tab_id":"tab-1","name":"Sheet 1","range":"A1:B2","rows":1e300,"columns":8,"cells":{},"values":{},"matrix":[]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try computed.sheetValue() }
    }

    @Test func computedDashboardDecodesSeriesAndUnavailableChart() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"dashboard","computed":{"charts":[{"id":"chart-1","source_id":"11111111-1111-1111-1111-111111111111","source_revision":2,"tab_id":"tab-1","range":"A1:B2","matrix":[["Label","Value"],["A",2]],"series":{"headers":["Value"],"rows":[{"label":"A","values":[2]}]}},{"id":"chart-2","error":"source_unavailable"}]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        let dashboard = try computed.dashboardValue()
        #expect(dashboard.charts.count == 2)
        let chart = dashboard.charts[0]
        #expect(chart.sourceId == Self.artifactId)
        #expect(chart.sourceRevision == 2)
        #expect(chart.matrix == [[.string("Label"), .string("Value")], [.string("A"), .number(2)]])
        #expect(chart.series?.headers == ["Value"])
        #expect(chart.series?.rows == [ComputedSeriesRow(label: "A", values: [.number(2)])])
        let unavailable = dashboard.charts[1]
        #expect(unavailable.error == "source_unavailable")
        #expect(unavailable.sourceId == nil && unavailable.matrix == nil && unavailable.series == nil)
        #expect(computed.dashboard == dashboard)
    }

    @Test func computedDashboardRejectsMalformedChart() throws {
        let json = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"dashboard","computed":{"charts":[{"id":"chart-1","matrix":[["A"],"B"]}]}}"#
        let computed = try JSONDecoder().decode(ComputedArtifact.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try computed.dashboardValue() }
    }

    // MARK: Requests

    @Test func updateSendsExpectedRevisionAndDoesNotRetryOn409() async throws {
        let counter = Mutex(0)
        let fixture = HTTPFixture { request in
            counter.withLock { $0 += 1 }
            let body = try #require(request.httpBody)
            guard case .object(let object) = try JSONDecoder().decode(ArtifactJSON.self, from: body) else {
                throw HarnessError.invalidResponse
            }
            #expect(object["revision"] == .number(3))
            #expect(object["document"] == .object(["elements": .array([]), "connectors": .array([])]))
            return (409, Data(#"{"error":{"code":"conflict","message":"Revision changed"}}"#.utf8))
        }
        defer { fixture.close() }
        do {
            _ = try await fixture.client.updateArtifact(Self.artifactId, .init(document: WhiteboardDocument().json(), revision: 3))
            Issue.record("expected conflict")
        } catch let HarnessError.http(status, _) {
            #expect(status == 409)
        }
        #expect(counter.withLock { $0 } == 1)
    }

    @Test func updateEncodesDocumentRevision() async throws {
        let fixture = HTTPFixture { request in
            let body = try #require(request.httpBody)
            guard case .object(let object) = try JSONDecoder().decode(ArtifactJSON.self, from: body) else {
                throw HarnessError.invalidResponse
            }
            #expect(object["revision"] == .number(4))
            guard case .object(let document)? = object["document"] else { throw HarnessError.invalidResponse }
            #expect(document["active_tab"]?.stringValue == "tab-1")
            let response = #"{"artifact":{"id":"11111111-1111-1111-1111-111111111111","owner_id":"o","kind":"sheet","title":"T","revision":5,"document":null,"created_at":"t","updated_at":"t","access":"edit","can_edit":true}}"#
            return (200, Data(response.utf8))
        }
        defer { fixture.close() }
        let doc = SheetDocument(tabs: [], activeTab: "tab-1")
        let updated = try await fixture.client.updateArtifact(
            Self.artifactId, UpdateArtifactRequest(document: try doc.json(), revision: 4))
        #expect(updated.revision == 5)
    }

    @Test func computedQueryItemsEscapeOpaqueSelections() async throws {
        let fixture = HTTPFixture { request in
            let items = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items == [
                URLQueryItem(name: "tab_id", value: "tab 1&x"),
                URLQueryItem(name: "range", value: "A1:B2 #1"),
                URLQueryItem(name: "chart_id", value: "chart/1?"),
            ])
            #expect(request.url?.path == "/v1/artifacts/\(Self.artifactId)/computed")
            let response = #"{"artifact_id":"11111111-1111-1111-1111-111111111111","revision":2,"kind":"sheet","computed":{"tab_id":"tab-1","name":"Sheet 1","range":"A1:B2","rows":1,"columns":1,"cells":{},"values":{},"matrix":[]}}"#
            return (200, Data(response.utf8))
        }
        defer { fixture.close() }
        let computed = try await fixture.client.computedArtifact(
            Self.artifactId, tabId: "tab 1&x", range: "A1:B2 #1", chartId: "chart/1?")
        #expect(computed.revision == 2)
    }

    @Test func rejectsNonUUIDArtifactPath() async throws {
        let fixture = HTTPFixture { _ in
            Issue.record("should not reach server")
            return (200, Data())
        }
        defer { fixture.close() }
        await #expect(throws: (any Error).self) {
            _ = try await fixture.client.artifact("not-a-uuid")
        }
    }

    @Test func membershipRestPaths() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.httpMethod == "DELETE")
            #expect(request.url?.path == "/v1/artifacts/\(Self.artifactId)/members/\(Self.memberId)")
            return (204, Data())
        }
        defer { fixture.close() }
        try await fixture.client.revokeArtifactMember(Self.artifactId, memberId: Self.memberId)
    }

    @Test func rejectsNonUUIDMemberPath() async throws {
        let fixture = HTTPFixture { _ in
            Issue.record("should not reach server")
            return (200, Data())
        }
        defer { fixture.close() }
        await #expect(throws: (any Error).self) {
            try await fixture.client.revokeArtifactMember(Self.artifactId, memberId: "nope")
        }
    }
}
