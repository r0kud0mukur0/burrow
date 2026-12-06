//! Cloud API connections: a user's own OpenAI-compatible services.
//!
//! Each connection holds a base URL, the user's API key (sealed with the
//! server's secrets key and never returned) and the models the user chose to
//! keep. Kept models appear in the picker as `api:<slug>/<model>` (with
//! `@low|medium|high` effort variants) and run as full Burrow chats: the same
//! tool loop, memory and approvals as the local model, just another endpoint.
//!
//! Non-admin users may only reach public HTTPS hosts: the host is resolved, every
//! address is checked, the client is pinned to the checked address and never
//! follows redirects, so a connection can't be pointed at the home network.
//! Admins may also use private addresses and plain HTTP (a LAN inference box).

use std::net::{IpAddr, SocketAddr};

use axum::{
    Json,
    extract::{Path, State},
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::{
    AppState, accounts,
    auth::{AdminUser, AuthUser},
    db::{self, Tx},
    engine::Engine,
    error::{ApiError, ApiResult},
};

/// Ready-made services: `(id, name, base_url)`.
pub const PRESETS: [(&str, &str, &str); 6] = [
    ("openrouter", "OpenRouter", "https://openrouter.ai/api/v1"),
    ("openai", "OpenAI", "https://api.openai.com/v1"),
    ("anthropic", "Anthropic", "https://api.anthropic.com/v1"),
    ("google", "Google Gemini", "https://generativelanguage.googleapis.com/v1beta/openai"),
    ("groq", "Groq", "https://api.groq.com/openai/v1"),
    ("custom", "Other (OpenAI-compatible)", ""),
];

/// Effort levels offered for cloud models, sent as the service's reasoning effort.
pub const EFFORTS: [&str; 3] = ["low", "medium", "high"];
const MAX_MODELS: usize = 100;
const MAX_CONNECTIONS: i64 = 20;

#[derive(Clone, Debug, Serialize, sqlx::FromRow)]
pub struct Connection {
    pub id: Uuid,
    pub slug: String,
    pub name: String,
    pub preset: String,
    pub base_url: String,
    pub key_hint: String,
    pub models: Vec<String>,
    pub updated_at: DateTime<Utc>,
}

const COLS: &str = "id, slug, name, preset, base_url, key_hint, models, updated_at";

// ---------- model ids ----------

/// `api:<slug>/<model>[@effort]` → (slug, model, effort). Model names may hold
/// `/`, `:` and `@` themselves; only a known effort after the last `@` counts.
pub fn parse_id(id: &str) -> Option<(&str, &str, Option<&str>)> {
    let rest = id.strip_prefix("api:")?;
    let (slug, model) = rest.split_once('/')?;
    let (model, effort) = match model.rsplit_once('@') {
        Some((m, e)) if EFFORTS.contains(&e) => (m, Some(e)),
        _ => (model, None),
    };
    (!slug.is_empty() && !model.is_empty()).then_some((slug, model, effort))
}

pub fn model_id(slug: &str, model: &str) -> String {
    format!("api:{slug}/{model}")
}

fn valid_model(m: &str) -> bool {
    !m.is_empty() && m.len() <= 200 && !m.chars().any(|c| c.is_whitespace() || c.is_control())
}

/// Picker entries for every kept model, each with its effort variants.
pub fn entries(conns: &[Connection]) -> Vec<Value> {
    let mut out = Vec::new();
    for c in conns {
        for m in &c.models {
            let id = model_id(&c.slug, m);
            let mut variants = vec![(id.clone(), "Default")];
            variants.extend([("low", "Low"), ("medium", "Medium"), ("high", "High")].map(|(e, l)| (format!("{id}@{e}"), l)));
            let ids: Vec<&str> = variants.iter().map(|(v, _)| v.as_str()).collect();
            for (vid, label) in &variants {
                out.push(json!({ "id": vid, "object": "model", "name": m, "provider": "api", "group": c.name, "efforts": ids, "effort": label, "account": true, "connection": c.slug }));
            }
        }
    }
    out
}

// ---------- admin switch ----------

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default)]
pub struct AdminSettings {
    pub enabled: bool,
}

impl Default for AdminSettings {
    fn default() -> Self {
        Self { enabled: true }
    }
}

const SETTINGS_KEY: &str = "cloud_apis";

pub async fn admin_settings(db: &sqlx::PgPool) -> sqlx::Result<AdminSettings> {
    let v: Option<Value> = sqlx::query_scalar("SELECT value FROM server_settings WHERE key = $1").bind(SETTINGS_KEY).fetch_optional(db).await?;
    Ok(v.and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default())
}

pub async fn get_admin(State(st): State<AppState>, _a: AdminUser) -> ApiResult<Json<AdminSettings>> {
    Ok(Json(admin_settings(&st.db).await?))
}

pub async fn put_admin(State(st): State<AppState>, a: AdminUser, Json(s): Json<AdminSettings>) -> ApiResult<Json<AdminSettings>> {
    sqlx::query(
        "INSERT INTO server_settings (key, value, updated_by) VALUES ($1, $2, $3)
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = now()",
    )
    .bind(SETTINGS_KEY)
    .bind(serde_json::to_value(&s).unwrap_or_default())
    .bind(a.0.user.id)
    .execute(&st.db)
    .await?;
    Ok(Json(s))
}

// ---------- address checks ----------

fn private_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v) => {
            let o = v.octets();
            v.is_private() || v.is_loopback() || v.is_link_local() || v.is_unspecified() || v.is_broadcast() || v.is_multicast()
                || o[0] == 0 || (o[0] == 100 && (64..128).contains(&o[1])) || (o[0] == 192 && o[1] == 0 && o[2] == 0) || o[0] >= 240
        }
        IpAddr::V6(v) => {
            if let Some(v4) = v.to_ipv4_mapped() {
                return private_ip(IpAddr::V4(v4));
            }
            let s = v.segments();
            v.is_loopback() || v.is_unspecified() || v.is_multicast() || (s[0] & 0xfe00) == 0xfc00 || (s[0] & 0xffc0) == 0xfe80
        }
    }
}

/// Checks a base URL's shape (no network): what [`reach`] will accept.
pub fn check_url(raw: &str, admin: bool) -> Result<url::Url, String> {
    let u = url::Url::parse(raw.trim()).map_err(|_| "Enter the service's address, like https://api.example.com/v1".to_string())?;
    match u.scheme() {
        "https" => {}
        "http" if admin => {}
        _ => return Err("The address must start with https://".into()),
    }
    if !u.username().is_empty() || u.password().is_some() || u.query().is_some() || u.fragment().is_some() {
        return Err("Leave the key out of the address; paste it in the API key box".into());
    }
    let host = u.host_str().ok_or("The address needs a host name")?;
    if !admin {
        if let Ok(ip) = host.trim_matches(['[', ']']).parse::<IpAddr>() {
            if private_ip(ip) {
                return Err("Only public services can be added; ask your admin to add a service on your own network".into());
            }
        }
        if host == "localhost" || host.ends_with(".localhost") || host.ends_with(".local") || host.ends_with(".internal") || !host.contains('.') {
            return Err("Only public services can be added; ask your admin to add a service on your own network".into());
        }
    }
    if raw.len() > 300 {
        return Err("The address is too long".into());
    }
    Ok(u)
}

/// Resolves the host and, for non-admins, refuses private addresses. Returns the
/// address to pin the client to.
async fn reach(u: &url::Url, admin: bool) -> anyhow::Result<Option<(String, SocketAddr)>> {
    let host = u.host_str().unwrap_or_default().to_string();
    let port = u.port_or_known_default().unwrap_or(443);
    if host.trim_matches(['[', ']']).parse::<IpAddr>().is_ok() {
        return Ok(None);
    }
    let addrs: Vec<SocketAddr> = tokio::net::lookup_host((host.as_str(), port)).await?.collect();
    anyhow::ensure!(!addrs.is_empty(), "{host} could not be found");
    if !admin {
        anyhow::ensure!(!addrs.iter().any(|a| private_ip(a.ip())), "{host} points to a private address, so it can't be used");
    }
    Ok(Some((host, addrs[0])))
}

// ---------- storage ----------

fn aad(id: Uuid) -> String {
    format!("api-connection:{id}")
}

fn sealer(st: &AppState) -> anyhow::Result<&crate::secrets::Sealer> {
    st.sbx.sealer.as_deref().ok_or_else(|| anyhow::anyhow!("Cloud APIs need the server's secrets key (HARNESS_SECRETS_KEY_FILE)"))
}

pub async fn list(tx: &mut Tx) -> sqlx::Result<Vec<Connection>> {
    sqlx::query_as(&format!("SELECT {COLS} FROM api_connections ORDER BY name, slug")).fetch_all(&mut **tx).await
}

async fn get(tx: &mut Tx, id: Uuid) -> sqlx::Result<Option<Connection>> {
    sqlx::query_as(&format!("SELECT {COLS} FROM api_connections WHERE id = $1")).bind(id).fetch_optional(&mut **tx).await
}

/// A ready client for one connection and the model to send.
pub struct Remote {
    pub engine: Engine,
    pub model: String,
    /// `reasoning_effort` (or OpenRouter's `reasoning`) when an effort was chosen.
    pub params: Option<Value>,
    pub label: String,
}

fn effort_params(preset: &str, effort: Option<&str>) -> Option<Value> {
    let e = effort?;
    Some(if preset == "openrouter" { json!({ "reasoning": { "effort": e } }) } else { json!({ "reasoning_effort": e }) })
}

async fn client(st: &AppState, owner: Uuid, admin: bool, slug: &str) -> anyhow::Result<(Engine, Connection)> {
    anyhow::ensure!(admin_settings(&st.db).await?.enabled, "Cloud APIs are switched off on this server");
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let row: Option<(Uuid, String, String, String, Vec<u8>, Vec<u8>)> = sqlx::query_as(
        "SELECT id, base_url, preset, name, key_nonce, key_sealed FROM api_connections WHERE slug = $1",
    )
    .bind(slug)
    .fetch_optional(&mut *tx)
    .await?;
    let (id, base, _, _, nonce, ct) = row.ok_or_else(|| anyhow::anyhow!("The API connection {slug:?} no longer exists"))?;
    let conn = get(&mut tx, id).await?.ok_or_else(|| anyhow::anyhow!("The API connection {slug:?} no longer exists"))?;
    tx.commit().await?;
    let key = sealer(st)?.open(owner, &aad(id), &nonce, &ct)?;
    let u = check_url(&base, admin).map_err(anyhow::Error::msg)?;
    let pin = reach(&u, admin).await?;
    let mut engine = Engine::remote(&base, key.clone(), pin)?;
    if conn.preset == "anthropic" {
        engine = engine.with_header("x-api-key", &key)?.with_header("anthropic-version", "2023-06-01")?;
    }
    Ok((engine, conn))
}

/// The client for an `api:` model id, or `None` for any other id.
pub async fn remote_for(st: &AppState, owner: Uuid, id: &str) -> anyhow::Result<Option<Remote>> {
    let Some((slug, model, effort)) = parse_id(id) else { return Ok(None) };
    let admin = accounts::get_user(&st.db, owner).await?.is_admin();
    let (engine, conn) = client(st, owner, admin, slug).await?;
    Ok(Some(Remote { engine, model: model.to_string(), params: effort_params(&conn.preset, effort), label: format!("{} ({model})", conn.name) }))
}

/// The user's kept cloud models as picker entries (none when switched off).
pub async fn picker_entries(st: &AppState, owner: Uuid) -> Vec<Value> {
    if !admin_settings(&st.db).await.map(|s| s.enabled).unwrap_or(false) {
        return vec![];
    }
    let Ok(mut tx) = db::tenant_tx(&st.db, owner).await else { return vec![] };
    let conns = list(&mut tx).await.unwrap_or_default();
    let _ = tx.commit().await;
    entries(&conns)
}

// ---------- API ----------

fn presets_json() -> Value {
    Value::Array(PRESETS.iter().map(|(id, name, url)| json!({ "id": id, "name": name, "base_url": url })).collect())
}

pub async fn http_list(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    let enabled = admin_settings(&st.db).await?.enabled;
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let conns = list(&mut tx).await?;
    tx.commit().await?;
    Ok(Json(json!({
        "enabled": enabled,
        "keys_supported": st.sbx.sealer.is_some(),
        "presets": presets_json(),
        "connections": conns,
    })))
}

#[derive(Deserialize)]
pub struct CreateInput {
    name: Option<String>,
    preset: Option<String>,
    base_url: Option<String>,
    api_key: String,
    #[serde(default)]
    models: Vec<String>,
}

fn clean_models(models: Vec<String>) -> Result<Vec<String>, ApiError> {
    let mut out: Vec<String> = Vec::new();
    for m in models {
        let m = m.trim().to_string();
        if !valid_model(&m) {
            return Err(ApiError::BadRequest(format!("{m:?} isn't a model name")));
        }
        if !out.contains(&m) {
            out.push(m);
        }
    }
    if out.len() > MAX_MODELS {
        return Err(ApiError::BadRequest(format!("Keep at most {MAX_MODELS} models per connection")));
    }
    Ok(out)
}

fn slug_of(name: &str) -> String {
    let mut s: String = name.to_lowercase().chars().map(|c| if c.is_ascii_alphanumeric() { c } else { '-' }).collect();
    while s.contains("--") {
        s = s.replace("--", "-");
    }
    let s = s.trim_matches('-').chars().take(24).collect::<String>();
    if s.is_empty() { "api".into() } else { s }
}

fn hint(key: &str) -> String {
    let tail: String = key.chars().rev().take(4).collect::<Vec<_>>().into_iter().rev().collect();
    if key.chars().count() > 8 { format!("…{tail}") } else { "…".into() }
}

fn check_key(key: &str) -> Result<(), ApiError> {
    if key.trim().is_empty() || key.len() > 500 || key.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err(ApiError::BadRequest("Paste the API key exactly as the service shows it".into()));
    }
    Ok(())
}

pub async fn http_create(State(st): State<AppState>, u: AuthUser, Json(input): Json<CreateInput>) -> ApiResult<Json<Connection>> {
    if !admin_settings(&st.db).await?.enabled {
        return Err(ApiError::Forbidden("Cloud APIs are switched off on this server".into()));
    }
    let sealer = sealer(&st).map_err(|e| ApiError::BadRequest(e.to_string()))?;
    let preset = input.preset.unwrap_or_else(|| "custom".into());
    let Some((_, pname, purl)) = PRESETS.iter().find(|(id, _, _)| *id == preset) else {
        return Err(ApiError::BadRequest("Choose one of the listed services, or Other".into()));
    };
    let base = input.base_url.filter(|b| !b.trim().is_empty()).unwrap_or_else(|| purl.to_string());
    let admin = u.user.is_admin();
    let parsed = check_url(&base, admin).map_err(ApiError::BadRequest)?;
    let base = parsed.as_str().trim_end_matches('/').to_string();
    let key = input.api_key.trim().to_string();
    check_key(&key)?;
    let name = input.name.map(|n| n.trim().to_string()).filter(|n| !n.is_empty()).unwrap_or_else(|| pname.to_string());
    if name.chars().count() > 60 {
        return Err(ApiError::BadRequest("Use a name up to 60 characters".into()));
    }
    let models = clean_models(input.models)?;
    let id = db::new_id();
    let (nonce, ct) = sealer.seal(u.user.id, &aad(id), &key)?;
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM api_connections").fetch_one(&mut *tx).await?;
    if count >= MAX_CONNECTIONS {
        return Err(ApiError::BadRequest(format!("You can have up to {MAX_CONNECTIONS} API connections")));
    }
    let taken: Vec<String> = sqlx::query_scalar("SELECT slug FROM api_connections").fetch_all(&mut *tx).await?;
    let base_slug = slug_of(&name);
    let mut slug = base_slug.clone();
    let mut n = 2;
    while taken.contains(&slug) {
        slug = format!("{base_slug}-{n}");
        n += 1;
    }
    let row: Connection = sqlx::query_as(&format!(
        "INSERT INTO api_connections (id, owner_id, slug, name, preset, base_url, key_nonce, key_sealed, key_hint, models)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) RETURNING {COLS}"
    ))
    .bind(id)
    .bind(u.user.id)
    .bind(&slug)
    .bind(&name)
    .bind(&preset)
    .bind(&base)
    .bind(nonce)
    .bind(ct)
    .bind(hint(&key))
    .bind(&models)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(row))
}

#[derive(Deserialize)]
pub struct PatchInput {
    name: Option<String>,
    base_url: Option<String>,
    api_key: Option<String>,
    models: Option<Vec<String>>,
}

pub async fn http_patch(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Json(input): Json<PatchInput>) -> ApiResult<Json<Connection>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let cur = get(&mut tx, id).await?.ok_or(ApiError::NotFound)?;
    let name = match input.name {
        Some(n) if n.trim().is_empty() || n.trim().chars().count() > 60 => return Err(ApiError::BadRequest("Use a name of 1-60 characters".into())),
        Some(n) => n.trim().to_string(),
        None => cur.name.clone(),
    };
    let base = match input.base_url {
        Some(b) => check_url(&b, u.user.is_admin()).map_err(ApiError::BadRequest)?.as_str().trim_end_matches('/').to_string(),
        None => cur.base_url.clone(),
    };
    let models = match input.models {
        Some(m) => clean_models(m)?,
        None => cur.models.clone(),
    };
    if let Some(key) = input.api_key.as_deref().map(str::trim).filter(|k| !k.is_empty()) {
        check_key(key)?;
        let sealer = sealer(&st).map_err(|e| ApiError::BadRequest(e.to_string()))?;
        let (nonce, ct) = sealer.seal(u.user.id, &aad(id), key)?;
        sqlx::query("UPDATE api_connections SET key_nonce = $2, key_sealed = $3, key_hint = $4 WHERE id = $1")
            .bind(id)
            .bind(nonce)
            .bind(ct)
            .bind(hint(key))
            .execute(&mut *tx)
            .await?;
    }
    let row: Connection = sqlx::query_as(&format!(
        "UPDATE api_connections SET name = $2, base_url = $3, models = $4, updated_at = now() WHERE id = $1 RETURNING {COLS}"
    ))
    .bind(id)
    .bind(&name)
    .bind(&base)
    .bind(&models)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(row))
}

pub async fn http_delete(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let slug: Option<String> = sqlx::query_scalar("DELETE FROM api_connections WHERE id = $1 RETURNING slug").bind(id).fetch_optional(&mut *tx).await?;
    let slug = slug.ok_or(ApiError::NotFound)?;
    let prefix = format!("api:{slug}/");
    let roles: Vec<String> = sqlx::query_scalar("SELECT name FROM user_roles WHERE EXISTS (SELECT 1 FROM unnest(models) m WHERE starts_with(m, $1)) ORDER BY position, name")
        .bind(&prefix)
        .fetch_all(&mut *tx)
        .await?;
    tx.commit().await?;
    let warnings: Vec<String> = roles.iter().map(|r| format!("The {r} role still lists models from this connection; they'll be skipped until you change it.")).collect();
    Ok(Json(json!({ "deleted": true, "roles_using": roles, "warnings": warnings })))
}

/// POST /v1/api-connections/{id}/models: ask the service which models it has.
pub async fn http_discover(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let conn = get(&mut tx, id).await?.ok_or(ApiError::NotFound)?;
    tx.commit().await?;
    let (engine, _) = client(&st, u.user.id, u.user.is_admin(), &conn.slug).await.map_err(|e| ApiError::BadRequest(e.to_string()))?;
    let v = engine.models().await.map_err(|e| ApiError::Upstream(format!("{} didn't list its models: {e}", conn.name)))?;
    let mut ids: Vec<String> = v["data"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|m| m["id"].as_str())
        .map(|m| m.strip_prefix("models/").unwrap_or(m).to_string())
        .filter(|m| valid_model(m))
        .collect();
    ids.sort();
    ids.dedup();
    ids.truncate(3000);
    Ok(Json(json!({ "models": ids, "kept": conn.models })))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ids_parse_with_slashes_colons_and_efforts() {
        assert_eq!(parse_id("api:openrouter/anthropic/claude-x:free@high"), Some(("openrouter", "anthropic/claude-x:free", Some("high"))));
        assert_eq!(parse_id("api:oa/gpt-5"), Some(("oa", "gpt-5", None)));
        assert_eq!(parse_id("api:oa/name@v2"), Some(("oa", "name@v2", None)));
        assert_eq!(parse_id("api:/x"), None);
        assert_eq!(parse_id("claude"), None);
        let c = Connection { id: Uuid::nil(), slug: "oa".into(), name: "OpenAI".into(), preset: "openai".into(), base_url: String::new(), key_hint: String::new(), models: vec!["gpt-5".into()], updated_at: Utc::now() };
        let e = entries(&[c]);
        assert_eq!(e.len(), 4);
        assert_eq!(e[3]["id"], "api:oa/gpt-5@high");
        assert_eq!(e[0]["efforts"][1], "api:oa/gpt-5@low");
        assert_eq!(effort_params("openrouter", Some("low")), Some(json!({"reasoning":{"effort":"low"}})));
        assert_eq!(effort_params("openai", Some("low")), Some(json!({"reasoning_effort":"low"})));
    }

    #[test]
    fn non_admins_only_reach_public_https() {
        assert!(check_url("https://api.openai.com/v1", false).is_ok());
        assert!(check_url("http://api.openai.com/v1", false).is_err());
        assert!(check_url("http://192.168.1.40:8080/v1", true).is_ok());
        for bad in ["https://192.168.1.1/v1", "https://127.0.0.1/v1", "https://[::1]/v1", "https://localhost/v1", "https://box.local/v1", "https://nas/v1", "https://169.254.169.254/x", "https://100.100.1.1/x", "https://user:pw@api.x.com/v1", "https://api.x.com/v1?key=1"] {
            assert!(check_url(bad, false).is_err(), "{bad}");
        }
        assert!(private_ip("::ffff:10.0.0.1".parse().unwrap()));
        assert!(private_ip("fd00::1".parse().unwrap()));
        assert!(!private_ip("1.1.1.1".parse().unwrap()));
        assert_eq!(slug_of("My OpenRouter!"), "my-openrouter");
        assert_eq!(hint("sk-abcdefghijkl"), "…ijkl");
    }
}
