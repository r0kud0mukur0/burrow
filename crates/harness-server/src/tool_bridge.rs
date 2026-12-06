//! Burrow's tools for a chat answered by the user's own Claude or Codex CLI.
//!
//! For one reply, the run opens a bridge: a random capability (`htb_…`) that
//! the CLI's MCP proxy in the workspace sends back through the egress route
//! `/v1/provider-bridge/tools`. Every call goes through the run's own
//! [`Dispatch`], so it is the same tool list, approvals, limits and activity
//! log as a chat on the local model. The bridge closes when the reply ends.

use std::{
    collections::HashMap,
    sync::{
        Arc, LazyLock, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
};

use axum::{
    Json,
    http::{HeaderMap, StatusCode, header},
    response::{IntoResponse, Response},
};
use serde_json::{Value, json};
use tokio_util::sync::CancellationToken;

use crate::{accounts, tool_dispatch::Dispatch};

/// Longest tool result handed back to the CLI, in characters.
const MAX_RESULT: usize = 100_000;
/// The local model, offered as a tool of its own instead of `delegate_agent`.
pub const LOCAL_MODEL_TOOL: &str = "ask_local_model";
/// The user's roles, offered as `delegate_agent` without direct providers.
pub const ROLE_TOOL: &str = "ask_role";

struct Bridge {
    dispatch: Arc<Dispatch>,
    tools: Vec<Value>,
    cancel: CancellationToken,
    seq: AtomicUsize,
}

static BRIDGES: LazyLock<Mutex<HashMap<Vec<u8>, Arc<Bridge>>>> = LazyLock::new(Default::default);

/// Open while held; dropping it closes the bridge.
pub struct Lease {
    hash: Vec<u8>,
}

impl Drop for Lease {
    fn drop(&mut self) {
        BRIDGES.lock().unwrap().remove(&self.hash);
    }
}

/// The MCP tool list for a run's OpenAI-style tool definitions. Delegation
/// becomes [`LOCAL_MODEL_TOOL`]: Claude or Codex asking themselves again would
/// only loop, but the local model is worth having.
pub fn mcp_tools(defs: &Value) -> Vec<Value> {
    let mut out = Vec::new();
    for d in defs.as_array().into_iter().flatten() {
        let f = &d["function"];
        let Some(name) = f["name"].as_str() else { continue };
        if name == "delegate_agent" {
            out.push(json!({
                "name": LOCAL_MODEL_TOOL,
                "description": "Ask the user's own local model (running on their hardware) for an answer, draft, review or second opinion. Give it a self-contained task with all the context it needs; it has no tools and can't see this chat.",
                "inputSchema": { "type": "object", "properties": { "prompt": { "type": "string", "maxLength": 48000 } }, "required": ["prompt"], "additionalProperties": false },
            }));
            if let Some(roles) = f["parameters"]["properties"]["role"]["enum"].as_array().filter(|r| !r.is_empty()) {
                let about = f["description"].as_str().unwrap_or("").split("
 ").next().unwrap_or("");
                out.push(json!({
                    "name": ROLE_TOOL,
                    "description": format!("{about}
Give a self-contained task with all the context it needs; the role can't see this chat. Consult mode returns advice; work mode edits the current project."),
                    "inputSchema": { "type": "object", "properties": {
                        "role": { "type": "string", "enum": roles },
                        "prompt": { "type": "string", "maxLength": 48000 },
                        "mode": { "type": "string", "enum": ["consult", "work"] },
                    }, "required": ["role", "prompt"], "additionalProperties": false },
                }));
            }
            continue;
        }
        let schema = if f["parameters"].is_object() { f["parameters"].clone() } else { json!({ "type": "object", "properties": {} }) };
        out.push(json!({ "name": name, "description": f["description"].as_str().unwrap_or(""), "inputSchema": schema }));
    }
    out
}

/// Open a bridge for one reply. Returns the capability and its lease.
pub fn open(dispatch: Arc<Dispatch>, defs: &Value, cancel: CancellationToken) -> (String, Lease) {
    let token = accounts::random_token("htb_");
    let hash = accounts::hash_token(&token);
    let bridge = Arc::new(Bridge { dispatch, tools: mcp_tools(defs), cancel, seq: AtomicUsize::new(0) });
    BRIDGES.lock().unwrap().insert(hash.clone(), bridge);
    (token, Lease { hash })
}

/// The tool a bridged call runs, with its arguments.
pub fn route(name: &str, args: Value) -> (String, Value) {
    if name == LOCAL_MODEL_TOOL {
        let prompt = args["prompt"].as_str().unwrap_or("").to_string();
        return ("delegate_agent".into(), json!({ "provider": "deepseek", "mode": "consult", "prompt": prompt }));
    }
    if name == ROLE_TOOL {
        let mut a = json!({ "role": args["role"], "prompt": args["prompt"] });
        if let Some(m) = args["mode"].as_str() {
            a["mode"] = json!(m);
        }
        return ("delegate_agent".into(), a);
    }
    (name.to_string(), args)
}

fn rpc_error(id: Value, code: i64, message: &str) -> Response {
    Json(json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })).into_response()
}

/// POST /v1/provider-bridge/tools: one MCP JSON-RPC message from the CLI's proxy.
pub async fn mcp(headers: HeaderMap, Json(msg): Json<Value>) -> Response {
    let token = headers
        .get(header::AUTHORIZATION)
        .and_then(|h| h.to_str().ok())
        .and_then(|h| h.strip_prefix("Bearer "))
        .filter(|t| t.starts_with("htb_"));
    let bridge = token.and_then(|t| BRIDGES.lock().unwrap().get(&accounts::hash_token(t)).cloned());
    let Some(bridge) = bridge else {
        return (StatusCode::UNAUTHORIZED, "This reply's tool access has ended.").into_response();
    };
    let Some(id) = msg.get("id").cloned() else {
        // A notification (`notifications/initialized` and the like): nothing to answer.
        return StatusCode::ACCEPTED.into_response();
    };
    let params = &msg["params"];
    let result = match msg["method"].as_str().unwrap_or("") {
        "initialize" => json!({
            "protocolVersion": params["protocolVersion"].as_str().unwrap_or("2024-11-05"),
            "capabilities": { "tools": {} },
            "serverInfo": { "name": "burrow", "version": "1.0.0" },
        }),
        "ping" => json!({}),
        "tools/list" => json!({ "tools": bridge.tools }),
        "tools/call" => {
            let name = params["name"].as_str().unwrap_or("");
            if !bridge.tools.iter().any(|t| t["name"] == name) {
                return rpc_error(id, -32602, "Unknown tool");
            }
            let args = if params["arguments"].is_object() { params["arguments"].clone() } else { json!({}) };
            let (tool, args) = route(name, args);
            let n = bridge.seq.fetch_add(1, Ordering::SeqCst);
            let record = bridge.dispatch.call(format!("call_cli_{n}"), tool, args, None, bridge.cancel.clone()).await;
            let text: String = record.text.chars().take(MAX_RESULT).collect();
            json!({ "content": [{ "type": "text", "text": text }], "isError": record.status != "completed" })
        }
        _ => return rpc_error(id, -32601, "Method not found"),
    };
    Json(json!({ "jsonrpc": "2.0", "id": id, "result": result })).into_response()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tools_map_to_mcp_and_delegation_becomes_the_local_model() {
        let defs = json!([
            { "type": "function", "function": { "name": "web_search", "description": "Search", "parameters": { "type": "object", "properties": { "q": { "type": "string" } } } } },
            { "type": "function", "function": { "name": "delegate_agent", "description": "Ask one of the user's roles.
- advisor: money
 Supply a task.", "parameters": { "properties": { "role": { "enum": ["advisor"] } } } } },
            { "type": "function", "function": { "name": "memory_list" } },
        ]);
        let t = mcp_tools(&defs);
        assert_eq!(t[0]["name"], "web_search");
        assert_eq!(t[0]["inputSchema"]["properties"]["q"]["type"], "string");
        assert_eq!(t[1]["name"], LOCAL_MODEL_TOOL);
        assert_eq!(t[2]["name"], ROLE_TOOL);
        assert_eq!(t[2]["inputSchema"]["properties"]["role"]["enum"][0], "advisor");
        assert!(t[2]["description"].as_str().unwrap().contains("advisor: money"));
        assert_eq!(t[3]["inputSchema"]["type"], "object");
        let (tool, args) = route(ROLE_TOOL, json!({ "role": "advisor", "prompt": "p", "provider": "claude" }));
        assert_eq!((tool.as_str(), args), ("delegate_agent", json!({ "role": "advisor", "prompt": "p" })));
        let (tool, args) = route(LOCAL_MODEL_TOOL, json!({ "prompt": "hi" }));
        assert_eq!(tool, "delegate_agent");
        assert_eq!(args, json!({ "provider": "deepseek", "mode": "consult", "prompt": "hi" }));
        assert_eq!(route("web_search", json!({ "q": 1 })).0, "web_search");
    }

    #[tokio::test]
    async fn unknown_or_closed_capabilities_are_refused() {
        let mut h = HeaderMap::new();
        h.insert(header::AUTHORIZATION, "Bearer htb_nope".parse().unwrap());
        let r = mcp(h, Json(json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" }))).await;
        assert_eq!(r.status(), StatusCode::UNAUTHORIZED);
        let r = mcp(HeaderMap::new(), Json(json!({ "jsonrpc": "2.0", "id": 1, "method": "tools/list" }))).await;
        assert_eq!(r.status(), StatusCode::UNAUTHORIZED);
    }
}
