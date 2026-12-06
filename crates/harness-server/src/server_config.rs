//! Admin-managed deployment overrides. A process uses one immutable snapshot;
//! saving settings never changes the provider of an already-running task.
use std::{collections::BTreeMap, sync::OnceLock};
use axum::{Json, extract::State};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use sqlx::PgPool;
use uuid::Uuid;
use crate::{AppState, auth::AdminUser, error::{ApiError, ApiResult}, secrets::Sealer};

const KEY: &str = "server_configuration";
static ACTIVE: OnceLock<BTreeMap<String, String>> = OnceLock::new();

pub fn var(key: impl AsRef<std::ffi::OsStr>) -> Result<String, std::env::VarError> {
    let key = key.as_ref();
    if let Some(value) = key.to_str().and_then(|k| ACTIVE.get().and_then(|s| s.get(k))) { return Ok(value.clone()); }
    std::env::var(key)
}
pub fn overridden(key: &str) -> bool { ACTIVE.get().is_some_and(|s| s.contains_key(key)) }

#[derive(Clone, Serialize)]
pub struct Field {
    key: &'static str, label: &'static str, group: &'static str,
    kind: &'static str, default: &'static str, min: u64, max: u64,
    choices: &'static [&'static str], editable: bool,
}
fn field(key: &'static str, label: &'static str, group: &'static str, kind: &'static str, default: &'static str) -> Field {
    Field { key, label, group, kind, default, min: 1, max: 1_000_000, choices: &[], editable: true }
}
fn number(key: &'static str, label: &'static str, group: &'static str, default: &'static str, min: u64, max: u64) -> Field {
    Field { min, max, ..field(key, label, group, "number", default) }
}
pub fn fields() -> Vec<Field> {
    let mut f = vec![
        field("ENGINE_BASE_URL", "Local AI API address", "Local AI", "url", "http://127.0.0.1:11434/v1"),
        field("ENGINE_API_KEY", "Local AI API key", "Local AI", "secret", ""),
        field("HARNESS_DEFAULT_MODEL", "Default local model ID", "Local AI", "text", ""),
        field("HARNESS_TITLE_MODEL", "Chat title model ID", "Local AI", "text", ""),
        number("HARNESS_MAX_CONCURRENT_RUNS", "Concurrent local model requests", "Local AI", "2", 1, 64),
        field("HARNESS_PUBLIC_URL", "Public Burrow address", "Instance", "origin", ""),
        number("HARNESS_SESSION_DAYS", "Session lifetime (days)", "Instance", "90", 1, 365),
        field("SEARXNG_URL", "Search service address", "Search and knowledge", "url", ""),
        field("HARNESS_TOOLS", "Enable tools", "Search and knowledge", "boolean", "1"),
        field("HARNESS_RAG", "Enable knowledge indexing", "Search and knowledge", "boolean", "1"),
        number("HARNESS_MAX_UPLOAD_MB", "Upload limit (MiB)", "Search and knowledge", "25", 1, 1024),
        number("HARNESS_RAG_TOP_K", "Retrieved passages", "Search and knowledge", "8", 1, 100),
        number("HARNESS_RAG_FULL_CONTEXT_CHARS", "Inline attachment characters", "Search and knowledge", "24000", 1000, 500000),
        field("HARNESS_VISION_MODEL", "Image understanding model ID", "Search and knowledge", "text", ""),
        field("HARNESS_IMPORT_CLOUD_FALLBACK", "Import fallback providers (comma-separated, or off)", "Search and knowledge", "providers", "claude,codex"),
        field("HARNESS_COMPACT_MODEL", "Long-chat summary model ID", "Conversation defaults", "text", ""),
        number("HARNESS_CONTEXT_TOKENS", "Context token limit", "Conversation defaults", "200000", 1024, 2000000),
        field("HARNESS_COMPACT_AT", "Compact at fraction of context (0.1–0.95)", "Conversation defaults", "ratio", "0.5"),
        field("HARNESS_MCP", "Enable MCP integrations", "Workspaces", "boolean", "1"),
        field("HARNESS_EGRESS_USER_RULES", "Allow users to add network rules", "Workspaces", "boolean", "1"),
        number("HARNESS_EGRESS_LOG_DAYS", "Network log retention (days)", "Workspaces", "30", 1, 3650),
        field("HARNESS_LEARNING", "Enable memory and skill learning", "Learning", "boolean", "1"),
        number("HARNESS_MEMORY_BUDGET_TOKENS", "Memory context tokens", "Learning", "700", 0, 100000),
        number("HARNESS_SKILLS_BUDGET_TOKENS", "Skill context tokens", "Learning", "1500", 0, 100000),
        number("HARNESS_REVIEW_EVERY_TURNS", "Review every N turns", "Learning", "4", 1, 1000),
        number("HARNESS_REVIEW_EVERY_TOOL_STEPS", "Review every N tool steps", "Learning", "6", 1, 1000),
        field("HARNESS_REVIEW_MODEL", "Learning review model ID", "Learning", "text", ""),
        number("HARNESS_CURATOR_EVERY_DAYS", "Curator interval (days)", "Learning", "7", 1, 365),
        field("HARNESS_SCHEDULER", "Enable scheduled tasks", "Automations and agents", "boolean", "1"),
        field("HARNESS_AUTONOMY_TOOLS", "Enable automation tools", "Automations and agents", "boolean", "1"),
        number("HARNESS_SCHEDULER_TICK_SECS", "Scheduler interval (seconds)", "Automations and agents", "15", 1, 300),
        field("HARNESS_JOB_MODEL", "Default automation model ID", "Automations and agents", "text", ""),
        field("HARNESS_DEFAULT_TZ", "Default time zone", "Automations and agents", "timezone", "UTC"),
        number("HARNESS_JOB_MAX_STEPS", "Automation tool rounds", "Automations and agents", "12", 1, 50),
        number("HARNESS_JOB_MAX_TOKENS", "Automation token limit", "Automations and agents", "150000", 1000, 10000000),
        number("HARNESS_JOB_MAX_SECONDS", "Automation time limit (seconds)", "Automations and agents", "1800", 60, 86400),
        number("HARNESS_SUBAGENT_MAX_STEPS", "Subagent tool rounds", "Automations and agents", "24", 1, 50),
        number("HARNESS_SUBAGENT_MAX_TOKENS", "Subagent token limit", "Automations and agents", "60000", 1000, 10000000),
        number("HARNESS_SUBAGENT_MAX_SECONDS", "Subagent time limit (seconds)", "Automations and agents", "900", 60, 86400),
        number("HARNESS_SUBAGENT_MAX_PARALLEL", "Parallel subagents", "Automations and agents", "3", 1, 10),
        number("HARNESS_USER_DAILY_TOKENS", "Daily tokens per user", "Automations and agents", "1500000", 1, 100000000),
        number("HARNESS_USER_DAILY_RUNS", "Daily runs per user", "Automations and agents", "60", 1, 10000),
        number("HARNESS_USER_MAX_SCHEDULES", "Schedules per user", "Automations and agents", "25", 1, 1000),
    ];
    f.push(Field { choices: &["admins", "all", "none"], ..field("HARNESS_SANDBOX_USERS", "Workspace access", "Workspaces", "choice", "admins") });
    // These require host mounts, network listeners or external provisioning. Expose
    // their source and effective value without pretending a DB edit provisions them.
    for (key, label, group) in [
        ("ENGINE_KEY_FILE", "Local AI key file", "Deployment-managed"),
        ("HARNESS_WORKSPACE_BACKEND", "Workspace backend", "Deployment-managed"),
        ("HARNESS_PROVISIONER_CONFIG", "Workspace configuration file", "Deployment-managed"),
        ("HARNESS_DATA_DIR", "Knowledge storage directory", "Deployment-managed"),
        ("HARNESS_EMBEDDER", "Embedding backend", "Deployment-managed"),
        ("HARNESS_EMBED_MODEL_DIR", "Embedding model directory", "Deployment-managed"),
        ("HARNESS_LAN_DOMAIN", "Local TLS domain", "Deployment-managed"),
        ("HARNESS_LAN_BIND", "Local HTTPS listener", "Deployment-managed"),
        ("HARNESS_TLS_DIR", "TLS storage", "Deployment-managed"),
        ("HARNESS_GOOGLE_CLIENT_FILE", "Google sign-in credentials file", "Deployment-managed"),
        ("HARNESS_APPLE_AUDIENCES", "Apple sign-in audiences", "Deployment-managed"),
        ("HARNESS_APPLE_KEY_FILE", "Apple sign-in credentials file", "Deployment-managed"),
        ("HARNESS_APNS_KEY_FILE", "iOS push credentials file", "Deployment-managed"),
        ("HARNESS_APNS_TOPIC", "iOS push app ID", "Deployment-managed"),
        ("HARNESS_FCM_SERVICE_ACCOUNT_FILE", "Android push credentials file", "Deployment-managed"),
        ("HARNESS_FCM_PACKAGE", "Android push app ID", "Deployment-managed"),
        ("HARNESS_EGRESS_MODE", "Workspace network policy", "Deployment-managed"),
        ("HARNESS_EGRESS_PROXY_URL", "Workspace egress proxy", "Deployment-managed"),
        ("HARNESS_PROVIDER_BRIDGE_URL", "Subscription bridge address", "Deployment-managed"),
        ("HARNESS_PHONES_URL", "Legacy Android phone service", "Deployment-managed"),
        ("HARNESS_WHATSAPP_DIR", "WhatsApp session directory", "Deployment-managed"),
    ] { f.push(Field { editable: false, ..field(key, label, group, "text", "") }); }
    f
}

fn validate(f: &Field, value: &str) -> Result<(), String> {
    let invalid = || format!("Invalid value for {}", f.label);
    if value.len() > 4096 || value.chars().any(|c| c.is_control()) { return Err(invalid()); }
    match f.kind {
        "number" => { let n = value.parse::<u64>().map_err(|_| invalid())?; if n < f.min || n > f.max { return Err(format!("{} must be between {} and {}", f.label, f.min, f.max)); } }
        "boolean" if value != "0" && value != "1" => return Err(invalid()),
        "choice" if !f.choices.contains(&value) => return Err(invalid()),
        "timezone" => { value.parse::<chrono_tz::Tz>().map_err(|_| invalid())?; }
        "providers" => { crate::provider_bridge::import_fallback(Some(value)).map_err(|_| invalid())?; }
        "ratio" => { let n = value.parse::<f64>().map_err(|_| invalid())?; if !(0.1..=0.95).contains(&n) { return Err(invalid()); } }
        "url" | "origin" if !value.is_empty() || f.key == "ENGINE_BASE_URL" => {
            let url = reqwest::Url::parse(value).map_err(|_| invalid())?;
            if !matches!(url.scheme(), "https" | "http") || url.host_str().is_none() || !url.username().is_empty() || url.password().is_some() || url.query().is_some() || url.fragment().is_some()
                || (f.kind == "origin" && url.path() != "/") { return Err(invalid()); }
        }
        _ => {}
    }
    Ok(())
}
fn sealer() -> anyhow::Result<Sealer> {
    let path = std::env::var("HARNESS_SECRETS_KEY_FILE").map_err(|_| anyhow::anyhow!("Configure HARNESS_SECRETS_KEY_FILE to save API keys"))?;
    Sealer::load_or_create(std::path::Path::new(&path))
}
fn decode(key: &str, value: &Value) -> anyhow::Result<String> {
    if value.as_str() == Some("") { return Ok(String::new()); }
    if key != "ENGINE_API_KEY" { return value.as_str().map(str::to_owned).ok_or_else(|| anyhow::anyhow!("Invalid saved setting {key}")); }
    let nonce: Vec<u8> = serde_json::from_value(value["nonce"].clone())?;
    let ciphertext: Vec<u8> = serde_json::from_value(value["ciphertext"].clone())?;
    sealer()?.open(Uuid::nil(), "server_configuration:ENGINE_API_KEY", &nonce, &ciphertext)
}
async fn saved(db: &PgPool) -> Result<Value, sqlx::Error> {
    Ok(sqlx::query_scalar::<_, Value>("SELECT value FROM server_settings WHERE key=$1").bind(KEY).fetch_optional(db).await?.unwrap_or(json!({})))
}
pub async fn load(db: &PgPool) -> anyhow::Result<()> {
    let value = saved(db).await?;
    let mut snapshot = BTreeMap::new();
    for f in fields().into_iter().filter(|f| f.editable) {
        if let Some(v) = value.get(f.key) {
            let text = decode(f.key, v)?;
            validate(&f, &text).map_err(anyhow::Error::msg)?;
            snapshot.insert(f.key.to_string(), text);
        }
    }
    ACTIVE.set(snapshot).map_err(|_| anyhow::anyhow!("Server configuration already loaded"))?;
    Ok(())
}
fn revision(v: &Value) -> String { hex::encode(Sha256::digest(v.to_string().as_bytes())) }
fn view(v: &Value) -> anyhow::Result<Value> {
    let mut pending = false;
    let mut rows = vec![];
    for f in fields() {
        let effective = var(f.key).unwrap_or_else(|_| f.default.into());
        let configured = v.get(f.key).map(|value| decode(f.key, value)).transpose()?;
        let next = configured.clone().unwrap_or_else(|| std::env::var(f.key).unwrap_or_else(|_| f.default.into()));
        // A saved empty key also disables a deployment key file; comparing
        // plaintext alone would miss that authentication change.
        let changed = f.editable && (effective != next || (f.kind == "secret" && overridden(f.key) != configured.is_some()));
        pending |= changed;
        let secret = f.kind == "secret";
        rows.push(json!({"definition": f, "effective": if secret { "" } else { &effective },
            "value": if secret { "" } else { &next }, "configured": !next.is_empty() || (secret && configured.is_none() && std::env::var("ENGINE_KEY_FILE").is_ok_and(|p| !p.is_empty())),
            "source": if overridden(f.key) { "admin" } else if std::env::var(f.key).is_ok() { "deployment" } else { "default" },
            "override": configured.is_some(), "pending": changed}));
    }
    Ok(json!({"revision":revision(v), "pending_restart":pending, "fields":rows,
        "apply": "Restart Burrow after active work finishes to apply saved changes.",
        "deployment_note": "Deployment-managed fields need environment or volume changes on the host. Public address changes also need DNS, TLS and sign-in callback updates."}))
}
pub async fn get(State(st): State<AppState>, _admin: AdminUser) -> ApiResult<Json<Value>> {
    Ok(Json(view(&saved(&st.db).await?).map_err(ApiError::Internal)?))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Update { revision: String, changes: BTreeMap<String, Option<String>> }
pub async fn put(State(st): State<AppState>, AdminUser(a): AdminUser, Json(update): Json<Update>) -> ApiResult<Json<Value>> {
    let catalog = fields();
    for (key, value) in &update.changes {
        let f = catalog.iter().find(|f| f.key == key && f.editable).ok_or_else(|| ApiError::BadRequest(format!("{key} is not editable here")))?;
        if let Some(v) = value { validate(f, v).map_err(ApiError::BadRequest)?; }
    }
    if update.changes.contains_key("ENGINE_BASE_URL") && !matches!(update.changes.get("ENGINE_API_KEY"), Some(Some(_))) {
        return Err(ApiError::BadRequest("When changing the local AI address, enter its API key again or explicitly clear it. Existing credentials are never forwarded to a new service.".into()));
    }
    let mut tx = st.db.begin().await?;
    sqlx::query("INSERT INTO server_settings(key,value,updated_by) VALUES($1,'{}',$2) ON CONFLICT DO NOTHING").bind(KEY).bind(a.user.id).execute(&mut *tx).await?;
    let mut value: Value = sqlx::query_scalar("SELECT value FROM server_settings WHERE key=$1 FOR UPDATE").bind(KEY).fetch_one(&mut *tx).await?;
    if revision(&value) != update.revision { return Err(ApiError::Conflict("Settings changed in another session. Reload before saving.".into())); }
    for (key, text) in &update.changes {
        if let Some(text) = text {
            let stored = if key == "ENGINE_API_KEY" && !text.is_empty() {
                if std::env::var("HARNESS_SECRETS_KEY_FILE").is_err() { return Err(ApiError::BadRequest("Configure the server secrets key file before saving API keys.".into())); }
                let (nonce, ciphertext) = sealer().and_then(|s| s.seal(Uuid::nil(), "server_configuration:ENGINE_API_KEY", text)).map_err(ApiError::Internal)?;
                json!({"nonce":nonce,"ciphertext":ciphertext})
            } else { json!(text) };
            value[key] = stored;
        } else { value.as_object_mut().expect("settings object").remove(key); }
    }
    if value.get("ENGINE_BASE_URL").is_some() && value.get("ENGINE_API_KEY").is_none() {
        return Err(ApiError::BadRequest("A saved local AI address needs an explicit API key or an empty key. Restore the deployment address before restoring its credentials.".into()));
    }
    sqlx::query("UPDATE server_settings SET value=$2,updated_by=$3,updated_at=now() WHERE key=$1").bind(KEY).bind(&value).bind(a.user.id).execute(&mut *tx).await?;
    sqlx::query("INSERT INTO admin_audit(id,actor_id,action,detail) VALUES($1,$2,'server_configuration.update',$3)")
        .bind(Uuid::now_v7()).bind(a.user.id).bind(json!({"keys":update.changes.keys().collect::<Vec<_>>(),"restart_required":true})).execute(&mut *tx).await?;
    tx.commit().await?;
    tracing::info!(admin = %a.user.id, keys = ?update.changes.keys().collect::<Vec<_>>(), "server configuration saved; restart required");
    Ok(Json(view(&value).map_err(ApiError::Internal)?))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn validates_operator_inputs() {
        let fields = fields();
        let f = |key| fields.iter().find(|f| f.key == key).unwrap();
        for bad in ["file:///etc/passwd", "http://user:pass@example.com/v1", "https://example.com/?key=x", ""] { assert!(validate(f("ENGINE_BASE_URL"), bad).is_err()); }
        assert!(validate(f("ENGINE_BASE_URL"), "http://127.0.0.1:8080/v1").is_ok());
        assert!(validate(f("HARNESS_PUBLIC_URL"), "https://burrow.example.com/path").is_err());
        assert!(validate(f("HARNESS_MAX_CONCURRENT_RUNS"), "0").is_err());
        assert!(validate(f("HARNESS_MAX_CONCURRENT_RUNS"), "4").is_ok());
        assert!(validate(f("HARNESS_DEFAULT_TZ"), "Asia/Kuwait").is_ok());
        assert!(validate(f("HARNESS_DEFAULT_TZ"), "not-a-zone").is_err());
        assert!(fields.iter().all(|f| fields.iter().filter(|x| x.key == f.key).count() == 1));
    }
    #[tokio::test]
    async fn admin_only_validated_persistence_and_conflicts() {
        use crate::{accounts, autonomy::tests::{pool, test_state}};
        let _guard = crate::db::TEST_FIXTURES.write().await;
        let Some(db) = pool().await else { return };
        let state = test_state(db.clone(), "127.0.0.1:9".parse().unwrap()).await;
        let admin = accounts::create_user(&db, &format!("config-{}@example.test",Uuid::now_v7()), "Config admin", "admin", None).await.unwrap();
        let user = accounts::create_user(&db, &format!("config-{}@example.test",Uuid::now_v7()), "Config user", "user", None).await.unwrap();
        let admin_token = accounts::create_session(&db, admin.id, "test", 1).await.unwrap().0;
        let user_token = accounts::create_session(&db, user.id, "test", 1).await.unwrap().0;
        let router = axum::Router::new().route("/settings", axum::routing::get(get).put(put)).with_state(state);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/settings",listener.local_addr().unwrap());
        let task = tokio::spawn(async move { axum::serve(listener,router).await.unwrap() });
        let http = reqwest::Client::new();
        assert_eq!(http.get(&url).send().await.unwrap().status(),401);
        assert_eq!(http.get(&url).bearer_auth(user_token).send().await.unwrap().status(),403);
        let original = saved(&db).await.unwrap();
        let first: Value = http.get(&url).bearer_auth(&admin_token).send().await.unwrap().json().await.unwrap();
        assert!(!first.to_string().contains("test-key"));
        let update = |changes: Value| json!({"revision":first["revision"],"changes":changes});
        for changes in [json!({"DATABASE_URL":"bad"}),json!({"HARNESS_JOB_MAX_STEPS":"0"}),json!({"ENGINE_BASE_URL":"http://127.0.0.1:1234/v1"})] {
            assert_eq!(http.put(&url).bearer_auth(&admin_token).json(&update(changes)).send().await.unwrap().status(),400);
        }
        let response = http.put(&url).bearer_auth(&admin_token).json(&update(json!({"HARNESS_JOB_MAX_STEPS":"17"}))).send().await.unwrap();
        assert!(response.status().is_success());
        let result: Value = response.json().await.unwrap();
        assert_eq!(result["pending_restart"],true);
        assert_eq!(saved(&db).await.unwrap()["HARNESS_JOB_MAX_STEPS"],"17");
        assert_ne!(var("HARNESS_JOB_MAX_STEPS").ok().as_deref(),Some("17"));
        assert_eq!(http.put(&url).bearer_auth(&admin_token).json(&update(json!({"HARNESS_JOB_MAX_STEPS":"18"}))).send().await.unwrap().status(),409);
        let reset = json!({"revision":result["revision"],"changes":{"HARNESS_JOB_MAX_STEPS":null}});
        assert!(http.put(&url).bearer_auth(&admin_token).json(&reset).send().await.unwrap().status().is_success());
        assert!(saved(&db).await.unwrap().get("HARNESS_JOB_MAX_STEPS").is_none());
        sqlx::query("UPDATE server_settings SET value=$2 WHERE key=$1").bind(KEY).bind(original).execute(&db).await.unwrap();
        task.abort();
    }
}
