import Foundation

public struct WorkspaceRun: Decodable, Identifiable, Sendable {
    public var id, conversationId: String; public var title: String?
    enum CodingKeys: String, CodingKey { case id = "run_id", conversationId = "conversation_id", title }
}

public struct WorkspaceFile: Decodable, Identifiable, Sendable { public var name, kind: String; public var size: UInt64; public var id: String { name } }
public struct WorkspaceFiles: Decodable, Sendable { public var path: String; public var data: [WorkspaceFile] }
public struct WorkspaceText: Decodable, Sendable { public var content: String }
public struct WorkspaceChanges: Decodable, Sendable { public var output: String; public var error: String }
public struct WorkspaceBrowser: Decodable, Sendable { public var url, title, text, image: String?; public var closed: Bool? }
public struct WorkspaceTerminal: Decodable, Identifiable, Sendable { public var id: String; public var ended: Bool? }
public struct WorkspaceTerminals: Decodable, Sendable { public var data: [WorkspaceTerminal] }
public struct TerminalChunk: Decodable, Sendable {
    public var sequence: UInt64; public var data: String
    public init(from decoder: Decoder) throws { var c = try decoder.unkeyedContainer(); sequence = try c.decode(UInt64.self); data = try c.decode(String.self) }
}
public struct TerminalOutput: Decodable, Sendable { public var chunks: [TerminalChunk]; public var sequence: UInt64; public var ended, truncated: Bool }
public struct BrowserAction: Encodable, Sendable {
    public var action: String; public var url, selector, text, key: String?; public var x, y, delta: Double?; public var image = true
    public init(_ action: String, url: String? = nil, text: String? = nil, key: String? = nil, x: Double? = nil, y: Double? = nil, delta: Double? = nil) { self.action=action; self.url=url; self.text=text; self.key=key; self.x=x; self.y=y; self.delta=delta }
}
extension HarnessClient {
    public func workspaceRuns() async throws -> [WorkspaceRun] { struct Reply: Decodable { let data: [WorkspaceRun] }; let reply: Reply = try await send(request("v1/runs")); return reply.data }
    public func workspaceFiles(_ chat: String, path: String = "") async throws -> WorkspaceFiles { try await send(request("v1/conversations/\(chat)/workspace/files", query: [.init(name:"path",value:path)])) }
    public func workspaceFile(_ chat: String, path: String) async throws -> WorkspaceText { try await send(request("v1/conversations/\(chat)/workspace/files", query: [.init(name:"path",value:path),.init(name:"content",value:"true")])) }
    public func workspaceChanges(_ chat: String) async throws -> WorkspaceChanges { try await send(request("v1/conversations/\(chat)/workspace/changes")) }
    public func workspaceBrowser(_ chat: String, action: BrowserAction) async throws -> WorkspaceBrowser { try await send(request("v1/conversations/\(chat)/workspace/browser",method:"POST",body:action)) }
    public func workspaceTerminals(_ chat: String) async throws -> WorkspaceTerminals { try await send(request("v1/conversations/\(chat)/workspace/terminals")) }
    public func openWorkspaceTerminal(_ chat: String) async throws -> WorkspaceTerminal { try await send(request("v1/conversations/\(chat)/workspace/terminals",method:"POST")) }
    public func terminalOutput(_ chat: String, session: String, after: UInt64) async throws -> TerminalOutput { try await send(request("v1/conversations/\(chat)/workspace/terminals/\(session)",query:[.init(name:"after",value:String(after))])) }
    public func terminalInput(_ chat: String, session: String, data: String = "", cols: Int? = nil, rows: Int? = nil, close: Bool = false) async throws {
        struct Body: Encodable { let data: String; let cols,rows: Int?; let close: Bool }
        struct Reply: Decodable { let ok: Bool }
        let _: Reply = try await send(request("v1/conversations/\(chat)/workspace/terminals/\(session)",method:"POST",body:Body(data:data,cols:cols,rows:rows,close:close)))
    }
}
