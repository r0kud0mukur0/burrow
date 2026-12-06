//! Authenticating OpenAI-compatible gateway for local inference engines.
//!
//! - Bearer-token auth on every route except /health (keys file, constant-time compare).
//! - GET /health: probes the upstream engine's /v1/models.
//! - GET /v1/models: exposes the configured public alias (e.g. `deepseek-deep`).
//! - POST /v1/{chat/completions,completions,responses,messages}: rewrites the alias to the
//!   upstream model id and streams the upstream response back unbuffered. When the client
//!   disconnects, the response stream is dropped, which drops the upstream connection, so the
//!   engine sees the cancellation.
//! - Streaming requests get their response headers immediately, then SSE keep-alive comments
//!   every 10 s while the engine queues or prefills. The engine runs one generation at a time,
//!   so a request queued behind others can wait minutes before the upstream answers, and
//!   clients may abort with "timed out waiting for response headers".

use axum::{
    body::Body,
    extract::{Request, State},
    http::{header, HeaderMap, HeaderValue, StatusCode},
    response::{IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use bytes::Bytes;
use futures_util::{StreamExt, TryStreamExt};
use serde::Deserialize;
use serde_json::{json, Value};
use std::{net::SocketAddr, sync::Arc, time::Duration};
use subtle::ConstantTimeEq;

#[derive(Deserialize, Clone)]
struct Config {
    listen: String,
    upstream: String,
    upstream_model: String,
    alias: String,
    keys_file: String,
    #[serde(default = "default_context")]
    context_length: u64,
    #[serde(default)]
    engine: String,
    /// Source-address allowlist: IPv4 prefixes such as "192.168.1." or exact IPs. Empty = allow all.
    #[serde(default)]
    allow_sources: Vec<String>,
    /// Effort aliases: extra model ids that map to the same upstream model with a preset reasoning effort.
    #[serde(default)]
    efforts: Vec<Effort>,
    /// Single-slot engines choose their model through an external admin control.
    /// Preserve public effort aliases but discover and report the loaded model.
    #[serde(default)]
    follow_active_model: bool,
}

/// One public model id = one reasoning level. Values from the client always win over these defaults.
#[derive(Deserialize, Clone)]
struct Effort {
    name: String,
    /// Sent as `reasoning_effort` (none | low | medium | high | max) when the client did not set one.
    reasoning_effort: String,
    /// Default `max_tokens` when the client did not set one (thinking needs room to finish).
    #[serde(default)]
    max_tokens: Option<u64>,
}

fn default_context() -> u64 {
    32768
}

struct AppState {
    cfg: Config,
    keys: Vec<Vec<u8>>,
    client: reqwest::Client,
}

type Shared = Arc<AppState>;

fn load_keys(path: &str) -> Vec<Vec<u8>> {
    let text = std::fs::read_to_string(path).unwrap_or_else(|e| panic!("cannot read keys file {path}: {e}"));
    let keys: Vec<Vec<u8>> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .map(|l| l.as_bytes().to_vec())
        .collect();
    assert!(!keys.is_empty(), "keys file {path} has no keys");
    keys
}

fn authorized(state: &AppState, headers: &HeaderMap) -> bool {
    let presented = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .or_else(|| headers.get("x-api-key").and_then(|v| v.to_str().ok()));
    let Some(p) = presented else { return false };
    let p = p.trim().as_bytes();
    // Check every key so timing does not reveal which key matched.
    let mut ok = 0u8;
    for k in &state.keys {
        ok |= k.as_slice().ct_eq(p).unwrap_u8();
    }
    ok == 1
}

fn err(status: StatusCode, msg: &str) -> Response {
    (status, Json(json!({"error": {"message": msg, "type": "gateway_error"}}))).into_response()
}

async fn health(State(s): State<Shared>) -> Response {
    if s.cfg.follow_active_model {
        return match active_catalog(&s).await {
            Ok(v) => Json(json!({"status": if v["switching"] == true {"switching"} else {"ok"},
                "model": v["data"][0]["id"], "upstream": s.cfg.upstream})).into_response(),
            Err(e) => e,
        };
    }
    let url = format!("{}/v1/models", s.cfg.upstream);
    match s.client.get(&url).timeout(Duration::from_secs(5)).send().await {
        Ok(r) if r.status().is_success() => Json(json!({
            "status": "ok", "model": s.cfg.alias, "engine": s.cfg.engine, "upstream": s.cfg.upstream
        }))
        .into_response(),
        Ok(r) => err(StatusCode::SERVICE_UNAVAILABLE, &format!("upstream status {}", r.status())),
        Err(e) => err(StatusCode::SERVICE_UNAVAILABLE, &format!("upstream unreachable: {e}")),
    }
}

async fn models(State(s): State<Shared>, headers: HeaderMap) -> Response {
    if !authorized(&s, &headers) {
        return err(StatusCode::UNAUTHORIZED, "missing or invalid API key");
    }
    let active = if s.cfg.follow_active_model {
        match active_catalog(&s).await { Ok(v) => Some(v), Err(e) => return e }
    } else { None };
    Json(public_catalog(&s.cfg, active.as_ref())).into_response()
}

async fn active_catalog(s: &Shared) -> Result<Value, Response> {
    let response = s.client.get(format!("{}/v1/models", s.cfg.upstream))
        .timeout(Duration::from_secs(5)).send().await
        .map_err(|_| err(StatusCode::SERVICE_UNAVAILABLE, "local model status is unreachable"))?;
    if !response.status().is_success() {
        return Err(err(StatusCode::SERVICE_UNAVAILABLE, "local model status is unavailable"));
    }
    let value: Value = response.json().await
        .map_err(|_| err(StatusCode::BAD_GATEWAY, "invalid local model status"))?;
    if value["data"].as_array().map(Vec::len) != Some(1)
        || !value["data"][0]["id"].as_str().is_some_and(|id| !id.is_empty()) {
        return Err(err(StatusCode::SERVICE_UNAVAILABLE, "expected one active local model"));
    }
    Ok(value)
}

fn active_name(id: &str) -> String {
    match id {
        "qwen4" => "Qwen4 (local)".into(),
        "deepseek" | "deepseek-v4.1-flash" => "DeepSeek V4.1 Flash (local)".into(),
        _ => format!("{id} (local)"),
    }
}

fn public_catalog(cfg: &Config, active: Option<&Value>) -> Value {
    let entry = |id: &str, effort: Option<&str>| {
        if let Some(v) = active {
            let model = &v["data"][0];
            let mut entry = json!({"id": id, "object": "model", "owned_by": "local", "created": 0,
                "name": active_name(model["id"].as_str().unwrap_or("Local model")), "group": "Local",
                "active_model": model["id"], "reasoning_effort": effort});
            if let Some(context) = model["context_length"].as_u64() { entry["context_length"] = json!(context); }
            return entry;
        }
        json!({
            "id": id, "object": "model", "owned_by": "local", "created": 0,
            "context_length": cfg.context_length,
            "upstream_model": cfg.upstream_model, "engine": cfg.engine,
            "reasoning_effort": effort
        })
    };
    let mut data = vec![entry(&cfg.alias, None)];
    for e in &cfg.efforts {
        if e.name != cfg.alias {
            data.push(entry(&e.name, Some(&e.reasoning_effort)));
        } else {
            data[0] = entry(&e.name, Some(&e.reasoning_effort));
        }
    }
    json!({"object": "list", "data": data, "switching": active.map(|v| v["switching"] == true).unwrap_or(false)})
}

async fn proxy(State(s): State<Shared>, req: Request) -> Response {
    if !authorized(&s, req.headers()) {
        return err(StatusCode::UNAUTHORIZED, "missing or invalid API key");
    }
    let path = req.uri().path().to_string();
    let bytes = match axum::body::to_bytes(req.into_body(), 64 * 1024 * 1024).await {
        Ok(b) => b,
        Err(_) => return err(StatusCode::PAYLOAD_TOO_LARGE, "request body too large or unreadable"),
    };
    let mut body: Value = match serde_json::from_slice(&bytes) {
        Ok(v) => v,
        Err(e) => return err(StatusCode::BAD_REQUEST, &format!("invalid JSON body: {e}")),
    };
    let requested = body.get("model").and_then(Value::as_str).unwrap_or(&s.cfg.alias).to_string();
    let effort = s.cfg.efforts.iter().find(|e| e.name == requested).cloned();
    if effort.is_none() && requested != s.cfg.alias && requested != s.cfg.upstream_model {
        let mut names: Vec<&str> = vec![s.cfg.alias.as_str()];
        names.extend(s.cfg.efforts.iter().map(|e| e.name.as_str()).filter(|n| *n != s.cfg.alias));
        return err(StatusCode::NOT_FOUND, &format!("unknown model '{requested}'; use one of {}", names.join(", ")));
    }
    if !body.is_object() {
        return err(StatusCode::BAD_REQUEST, "request body must be a JSON object");
    }
    if let Some(e) = effort {
        apply_effort(&mut body, &e);
    }
    set_upstream_model(&mut body, &s.cfg);

    if body.get("stream").and_then(Value::as_bool).unwrap_or(false) {
        return stream_with_keepalive(&s, &path, body);
    }

    let upstream = s
        .client
        .post(format!("{}{}", s.cfg.upstream, path))
        .header(header::CONTENT_TYPE, "application/json")
        .body(serde_json::to_vec(&body).unwrap())
        .send()
        .await;
    let resp = match upstream {
        Ok(r) => r,
        Err(e) => return err(StatusCode::BAD_GATEWAY, &format!("upstream error: {e}")),
    };
    let status = StatusCode::from_u16(resp.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let ctype = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| HeaderValue::from_bytes(v.as_bytes()).ok())
        .unwrap_or(HeaderValue::from_static("application/json"));
    let stream = resp.bytes_stream().map_err(std::io::Error::other);
    let mut out = Response::new(Body::from_stream(stream));
    *out.status_mut() = status;
    out.headers_mut().insert(header::CONTENT_TYPE, ctype);
    out.headers_mut().insert(header::CACHE_CONTROL, HeaderValue::from_static("no-cache"));
    out.headers_mut().insert("x-accel-buffering", HeaderValue::from_static("no"));
    out
}

fn set_upstream_model(body: &mut Value, cfg: &Config) {
    if cfg.follow_active_model {
        // Resolve at execution time, including jobs queued behind an admin switch.
        // This engine supports an omitted model and labels responses with the
        // model that actually generated them. An alias must never impersonate it.
        body.as_object_mut().unwrap().remove("model");
    } else {
        body["model"] = Value::String(cfg.upstream_model.clone());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn config(dynamic: bool) -> Config {
        Config { listen: "127.0.0.1:8080".into(), upstream: "http://127.0.0.1:8000".into(),
            upstream_model: "deepseek-v4.1-flash".into(), alias: "deepseek-deep".into(), keys_file: "unused".into(),
            context_length: 131072, engine: "old description".into(), allow_sources: vec![],
            efforts: vec![Effort { name: "deepseek-instant".into(), reasoning_effort: "none".into(), max_tokens: None }],
            follow_active_model: dynamic }
    }
    #[test]
    fn catalogue_changes_without_changing_saved_aliases() {
        let cfg = config(true);
        for id in ["qwen4", "deepseek"] {
            let v = public_catalog(&cfg, Some(&json!({"data":[{"id":id}],"switching":true})));
            assert_eq!(v["data"][0]["id"], "deepseek-deep");
            assert_eq!(v["data"][0]["active_model"], id);
            assert_eq!(v["data"][0]["name"], active_name(id));
            assert_eq!(v["data"][1]["reasoning_effort"], "none");
            assert!(v["data"][0].get("context_length").is_none());
            assert_eq!(v["switching"], true);
        }
    }
    #[test]
    fn queued_request_uses_execution_time_model() {
        let mut body = json!({"model":"deepseek-instant","messages":[],"reasoning_effort":"none"});
        set_upstream_model(&mut body, &config(true));
        assert!(body.get("model").is_none());
        assert_eq!(body["reasoning_effort"], "none");
        set_upstream_model(&mut body, &config(false));
        assert_eq!(body["model"], "deepseek-v4.1-flash");
    }
    #[test]
    fn fixed_engines_keep_existing_catalogue_and_auth() {
        let cfg = config(false);
        let v = public_catalog(&cfg, None);
        assert_eq!(v["data"][0]["upstream_model"], cfg.upstream_model);
        let s = AppState { cfg, keys: vec![b"fixture-secret".to_vec()], client: reqwest::Client::new() };
        let mut headers = HeaderMap::new();
        assert!(!authorized(&s, &headers));
        headers.insert(header::AUTHORIZATION, HeaderValue::from_static("Bearer fixture-secret"));
        assert!(authorized(&s, &headers));
    }
}

/// Streaming proxy that answers the client at once: `200 text/event-stream`, then `: keepalive`
/// comments every 10 s until the engine responds, then the engine's own SSE bytes. Upstream
/// failures become one SSE error event (OpenAI or Anthropic shape) because the status line has
/// already been sent. Dropping the client stream ends the task, which drops the upstream request.
fn stream_with_keepalive(s: &Shared, path: &str, body: Value) -> Response {
    let (tx, mut rx) = tokio::sync::mpsc::channel::<Bytes>(64);
    let client = s.client.clone();
    let url = format!("{}{}", s.cfg.upstream, path);
    let anthropic = path.ends_with("/messages");
    let fail = move |msg: String| -> Bytes {
        let line = if anthropic {
            format!("event: error
data: {}

", json!({"type": "error", "error": {"type": "api_error", "message": msg}}))
        } else {
            format!("data: {}

", json!({"error": {"message": msg, "type": "upstream_error"}}))
        };
        Bytes::from(line)
    };
    tokio::spawn(async move {
        let send = client
            .post(url)
            .header(header::CONTENT_TYPE, "application/json")
            .body(serde_json::to_vec(&body).unwrap())
            .send();
        tokio::pin!(send);
        let mut tick = tokio::time::interval(Duration::from_secs(10));
        tick.tick().await;
        let resp = loop {
            tokio::select! {
                r = &mut send => break r,
                _ = tick.tick() => {
                    if tx.send(Bytes::from_static(b": keepalive

")).await.is_err() { return; }
                }
            }
        };
        match resp {
            Err(e) => { let _ = tx.send(fail(format!("upstream error: {e}"))).await; }
            Ok(r) if !r.status().is_success() => {
                let st = r.status();
                let text = r.text().await.unwrap_or_default();
                let _ = tx.send(fail(format!("upstream status {st}: {text}"))).await;
            }
            Ok(r) => {
                let mut up = r.bytes_stream();
                while let Some(chunk) = up.next().await {
                    match chunk {
                        Ok(b) => { if tx.send(b).await.is_err() { return; } }
                        Err(e) => { let _ = tx.send(fail(format!("upstream stream error: {e}"))).await; return; }
                    }
                }
            }
        }
    });
    let stream = futures_util::stream::poll_fn(move |cx| rx.poll_recv(cx)).map(Ok::<Bytes, std::io::Error>);
    let mut out = Response::new(Body::from_stream(stream));
    out.headers_mut().insert(header::CONTENT_TYPE, HeaderValue::from_static("text/event-stream"));
    out.headers_mut().insert(header::CACHE_CONTROL, HeaderValue::from_static("no-cache"));
    out.headers_mut().insert("x-accel-buffering", HeaderValue::from_static("no"));
    out
}

/// Fills in the effort preset without overriding anything the client chose itself
/// (reasoning_effort, reasoning.effort, output_config.effort, thinking toggles, max_tokens).
/// Whether the (already effort-resolved) request will run with thinking on.
fn thinking_enabled(body: &Value) -> bool {
    let effort_none = body
        .get("reasoning_effort")
        .and_then(Value::as_str)
        .map(|s| s == "none")
        .unwrap_or(false);
    let template_off = body.pointer("/chat_template_kwargs/enable_thinking") == Some(&Value::Bool(false))
        || body.pointer("/chat_template_kwargs/thinking") == Some(&Value::Bool(false))
        || body.pointer("/thinking/type").and_then(Value::as_str) == Some("disabled");
    !effort_none && !template_off
}

fn apply_effort(body: &mut Value, e: &Effort) {
    let client_chose = body.get("reasoning_effort").is_some()
        || body.pointer("/reasoning/effort").is_some()
        || body.pointer("/output_config/effort").is_some()
        || body.get("thinking").is_some()
        || body.pointer("/chat_template_kwargs/enable_thinking").is_some()
        || body.pointer("/chat_template_kwargs/thinking").is_some();
    if !client_chose {
        body["reasoning_effort"] = Value::String(e.reasoning_effort.clone());
        let think = e.reasoning_effort != "none";
        // oMLX/HF-template engines read the template switch; ds4 reads reasoning_effort. Setting both is harmless.
        if !body.get("chat_template_kwargs").map(Value::is_object).unwrap_or(false) {
            body["chat_template_kwargs"] = json!({});
        }
        body["chat_template_kwargs"]["enable_thinking"] = Value::Bool(think);
    }
    // Thinking runs with DeepSeek's fixed sampling (temperature 1, top_p 1), as the official API does:
    // greedy or low-temperature thinking falls into repetition loops (measured: temperature 0 repeated one
    // reasoning line 97x and never answered). Drop client sampling knobs so the engine defaults apply.
    if thinking_enabled(body) {
        if let Some(obj) = body.as_object_mut() {
            for k in ["temperature", "top_p", "top_k", "min_p"] {
                obj.remove(k);
            }
        }
    }
    if let Some(mt) = e.max_tokens {
        let has = body.get("max_tokens").is_some()
            || body.get("max_completion_tokens").is_some()
            || body.get("max_output_tokens").is_some();
        if !has {
            body["max_tokens"] = json!(mt);
        }
    }
}

/// Rejects connections whose source address is not on the allowlist (defence in depth on top of keys).
async fn source_filter(
    State(s): State<Shared>,
    axum::extract::ConnectInfo(peer): axum::extract::ConnectInfo<SocketAddr>,
    req: Request,
    next: axum::middleware::Next,
) -> Response {
    let ip = peer.ip().to_string();
    let allowed = s.cfg.allow_sources.is_empty()
        || s.cfg.allow_sources.iter().any(|p| if p.ends_with('.') { ip.starts_with(p.as_str()) } else { ip == *p });
    if !allowed {
        eprintln!("gateway: rejected source {ip} {}", req.uri().path());
        return err(StatusCode::FORBIDDEN, "source address not allowed");
    }
    next.run(req).await
}

#[tokio::main]
async fn main() {
    let path = std::env::args().nth(1).unwrap_or_else(|| "gateway.toml".into());
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("cannot read config {path}: {e}"));
    let cfg: Config = toml::from_str(&text).expect("invalid config");
    let keys = load_keys(&cfg.keys_file);
    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(5))
        .pool_idle_timeout(Duration::from_secs(90))
        .tcp_nodelay(true)
        .build()
        .unwrap();
    let addr: SocketAddr = cfg.listen.parse().expect("invalid listen address");
    let state = Arc::new(AppState { cfg, keys, client });
    let app = Router::new()
        .route("/health", get(health))
        .route("/v1/models", get(models))
        .route("/v1/chat/completions", post(proxy))
        .route("/v1/completions", post(proxy))
        .route("/v1/responses", post(proxy))
        .route("/v1/messages", post(proxy))
        .layer(axum::middleware::from_fn_with_state(state.clone(), source_filter))
        .with_state(state.clone());
    eprintln!(
        "gateway: listening on {addr}, alias '{}' -> {} model '{}', {} key(s)",
        state.cfg.alias, state.cfg.upstream, state.cfg.upstream_model, state.keys.len()
    );
    let listener = tokio::net::TcpListener::bind(addr).await.expect("bind failed");
    axum::serve(listener, app.into_make_service_with_connect_info::<SocketAddr>())
        .with_graceful_shutdown(async {
            let _ = tokio::signal::ctrl_c().await;
        })
        .await
        .unwrap();
}
