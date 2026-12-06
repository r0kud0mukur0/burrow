import Foundation
import Testing
@testable import HarnessKit

@Suite struct ModelCatalogTests {
    static let current = #"""
    {"object":"list","source":"offered","default":"deepseek-low","data":[
      {"id":"deepseek-max","object":"model","name":"DeepSeek","provider":null,"group":"DeepSeek","efforts":["deepseek-low","deepseek-max"],"effort":"Max"},
      {"id":"deepseek-low","object":"model","name":"DeepSeek","provider":null,"group":"DeepSeek","efforts":["deepseek-low","deepseek-max"],"effort":"Fast"},
      {"id":"meta-llama/llama-3.3-70b-instruct:free","object":"model","name":"Llama 3.3 70B Instruct (free)","provider":"meta-llama","group":"Free","efforts":null,"effort":null,"owned_by":"meta-llama","context_length":131072},
      {"id":"openai/gpt-4o","object":"model","name":"GPT-4o","provider":"openai","group":"OpenAI","efforts":null,"effort":null},
      {"id":"local","object":"model","name":"Local","provider":null,"group":null,"efforts":null,"effort":null}
    ]}
    """#

    static func decode(_ json: String) throws -> ModelList {
        try JSONDecoder().decode(ModelList.self, from: Data(json.utf8))
    }

    @Test func decodesFriendlyModelInfo() throws {
        let list = try Self.decode(Self.current)
        #expect(list.source == "offered")
        #expect(list.default == "deepseek-low")
        #expect(list.data.map(\.displayName) == ["DeepSeek", "DeepSeek", "Llama 3.3 70B Instruct (free)", "GPT-4o", "Local"])
        let llama = list.data[2]
        #expect(llama.provider == "meta-llama")
        #expect(llama.group == "Free")
        #expect(llama.efforts == nil)
        #expect(llama.ownedBy == "meta-llama")
        #expect(llama.contextLength == 131072)
        #expect(list.data[0].effortFamily == ["deepseek-low", "deepseek-max"])
        #expect(list.data[0].effortName == "Max")
        #expect(list.data[4].group == nil)
        // Lists that pick one exact model tell effort variants apart.
        #expect(list.data.map(\.choiceName) == ["DeepSeek · Max", "DeepSeek · Fast", "Llama 3.3 70B Instruct (free)", "GPT-4o", "Local"])
    }

    @Test func decodesOlderServersWithOnlyIds() throws {
        let list = try Self.decode(#"{"object":"list","data":[{"id":"deepseek-deep","object":"model","owned_by":"ds4"},{"id":"qwen3"}]}"#)
        #expect(list.source == nil)
        #expect(list.default == nil)
        #expect(list.data.map(\.id) == ["deepseek-deep", "qwen3"])
        // No name: the known name, else the raw id.
        #expect(list.data.map(\.displayName) == ["DeepSeek Deep", "qwen3"])
        #expect(list.data[0].effortName == "Deep")
        #expect(list.data.allSatisfy { $0.effortFamily == nil && $0.group == nil })
        // A blank name also falls back.
        #expect(ModelInfo(id: "x/y", name: "  ").displayName == "x/y")
        // Each model is its own row under "Other".
        let groups = ModelCatalog.groups(list.data, current: "qwen3")
        #expect(groups.map(\.name) == [ModelCatalog.otherGroup])
        #expect(groups[0].rows.map(\.id) == ["deepseek-deep", "qwen3"])
        #expect(groups[0].rows.map(\.selected) == [false, true])
        #expect(groups[0].rows[0].detail == "deepseek-deep")
        #expect(groups[0].rows[1].detail == "", "no detail when the name is the id")
    }

    @Test func groupsInFirstSeenOrderAndCollapsesEffortFamilies() throws {
        let models = try Self.decode(Self.current).data
        let groups = ModelCatalog.groups(models, current: "openai/gpt-4o")
        #expect(groups.map(\.name) == ["DeepSeek", "Free", "OpenAI", "Other"])
        let family = try #require(groups.first?.rows)
        #expect(family.count == 1, "an effort family is one row")
        #expect(family[0].id == "deepseek-max", "the first listed variant when the current model is elsewhere")
        #expect(family[0].name == "DeepSeek")
        #expect(family[0].detail == "Fast · Max")
        #expect(family[0].efforts == ["deepseek-low", "deepseek-max"])
        #expect(!family[0].selected)
        #expect(groups[1].rows[0].detail == "meta-llama/llama-3.3-70b-instruct:free")
        #expect(groups[2].rows.map(\.selected) == [true])

        // The current variant represents its family, and the family row is selected.
        let picked = ModelCatalog.groups(models, current: "deepseek-low")
        #expect(picked[0].rows.map(\.id) == ["deepseek-low"])
        #expect(picked[0].rows[0].selected)

        // The effort menu lists the family's variants lowest first, and only for families.
        #expect(ModelCatalog.effortChoices(for: "deepseek-max", in: models).map(\.effortName) == ["Fast", "Max"])
        #expect(ModelCatalog.effortChoices(for: "openai/gpt-4o", in: models).isEmpty)
        #expect(ModelCatalog.effortChoices(for: "unknown", in: models).isEmpty)
    }

    @Test func searchMatchesEveryTermAcrossNameIdGroupAndProvider() throws {
        let models = try Self.decode(Self.current).data
        #expect(ModelCatalog.groups(models, query: "llama free").flatMap(\.rows).map(\.id) == ["meta-llama/llama-3.3-70b-instruct:free"])
        #expect(ModelCatalog.groups(models, query: "OPENAI").flatMap(\.rows).map(\.id) == ["openai/gpt-4o"])
        #expect(ModelCatalog.groups(models, query: "deepseek-low").flatMap(\.rows).map(\.name) == ["DeepSeek"])
        #expect(ModelCatalog.groups(models, query: "llama openai").isEmpty)
        #expect(ModelCatalog.groups(models, query: "   ").flatMap(\.rows).count == 4)
    }

    @Test func mergeKeepsTheFullListFirstAndInfoSearchesListsInOrder() {
        let offered = [ModelInfo(id: "a", name: "Offered A"), ModelInfo(id: "local")]
        let all = [ModelInfo(id: "a", name: "All A"), ModelInfo(id: "b")]
        #expect(ModelCatalog.merge(all: all, offered: offered).map(\.id) == ["a", "b", "local"])
        #expect(ModelCatalog.info(for: "a", in: offered, all)?.name == "Offered A")
        #expect(ModelCatalog.info(for: "b", in: offered, all)?.id == "b")
        #expect(ModelCatalog.info(for: "c", in: offered, all) == nil)
    }

    @Test func allModelsRequestsTheFullList() async throws {
        let fixture = HTTPFixture { request in
            #expect(request.url?.path == "/v1/models")
            let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
            let all = query.first(where: { $0.name == "all" })?.value
            let body = all == "1"
                ? #"{"object":"list","source":"all","default":null,"data":[{"id":"x/one","name":"One","group":"X","efforts":null,"effort":null}]}"#
                : #"{"object":"list","source":"auto","default":"local","data":[{"id":"local"}]}"#
            return (200, Data(body.utf8))
        }
        defer { fixture.close() }
        let offered = try await fixture.client.models()
        #expect(offered.source == "auto")
        #expect(offered.data.map(\.id) == ["local"])
        let everything = try await fixture.client.models(all: true)
        #expect(everything.source == "all")
        #expect(everything.data.map(\.displayName) == ["One"])
    }
}
