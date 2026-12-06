//! Roles: names the user picks (advisor, critic, translator, ...) for a job,
//! each with a one-line purpose, optional instructions and an ordered list of
//! models. The first model answers; the others are backups.
//!
//! A model entry is one of:
//! - `current`: the calling chat’s selected model, resolved at invocation;
//! - `local`: the local engine's default model;
//! - an engine model id (`deepseek-v4`);
//! - `claude`, `codex`, `kimi`, `<provider>:<model>`, each with an optional
//!   `@effort`: the user's own subscription CLI in their workspace, trying each of
//!   their accounts in turn; `<provider>.<account>:<model>` uses only that account
//!   (`claude.work:claude-opus-5-5`);
//! - `api:<connection>/<model>[@effort]`: one of their cloud API connections.
//!
//! Chats reach roles through `delegate_agent` (its role list is built from the
//! user's roles) or by @mentioning one. The Review button uses the role named
//! `advisor` when there is one. The first time a user's roles are read, the
//! older fixed roles and the advisor list are written as ordinary roles.

use std::time::Duration;

use axum::{
    Json,
    extract::{Path, State},
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::{
    AppState,
    auth::AuthUser,
    db::{self, Tx},
    engine::ChatMessage,
    engine_sched::Priority,
    error::{ApiError, ApiResult},
};

pub const MAX_ROLES: i64 = 30;
pub const MAX_CHAIN: usize = 4;
/// The role the Review button uses.
pub const ADVISOR: &str = "advisor";

#[derive(Clone, Debug, Serialize, sqlx::FromRow)]
pub struct Role {
    pub id: Uuid,
    pub name: String,
    pub description: String,
    pub instructions: String,
    pub models: Vec<String>,
    pub mode: String,
    pub position: i32,
    pub updated_at: DateTime<Utc>,
}

const COLS: &str = "id, name, description, instructions, models, mode, position, updated_at";

pub fn valid_name(n: &str) -> bool {
    let mut c = n.chars();
    c.next().is_some_and(|f| f.is_ascii_lowercase())
        && n.len() <= 32
        && n.chars().all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '_' || c == '-')
}

/// What kind of model an entry names.
#[derive(Debug, PartialEq)]
pub enum Entry<'a> {
    Current,
    Local,
    Engine(&'a str),
    Cli(crate::provider_bridge::Target, Option<String>),
    Api(&'a str),
}

pub fn classify(entry: &str) -> Result<Entry<'_>, String> {
    if entry == "current" { return Ok(Entry::Current); }
    if matches!(entry, "local" | "deepseek") {
        return Ok(Entry::Local);
    }
    if let Some(choice) = crate::provider_bridge::chat_choice(entry) {
        let (t, e) = choice.map_err(|e| e.to_string())?;
        return Ok(Entry::Cli(t, e));
    }
    if entry.starts_with("api:") {
        return crate::cloud_api::parse_id(entry).map(|_| Entry::Api(entry)).ok_or_else(|| format!("{entry:?} isn't a cloud model id"));
    }
    if entry.is_empty() || entry.len() > 200 || entry.chars().any(|c| c.is_whitespace() || c.is_control()) {
        return Err(format!("{entry:?} isn't a model name"));
    }
    Ok(Entry::Engine(entry))
}

/// A short label for an entry, as answers and errors name it.
pub fn label(entry: &str) -> String {
    match classify(entry) {
        Ok(Entry::Current) => "current chat model".into(),
        Ok(Entry::Local) => "local model".into(),
        Ok(Entry::Cli(t, e)) => {
            let m = t.model.map(|m| format!(" {m}")).unwrap_or_default();
            let e = e.map(|e| format!(", {e} effort")).unwrap_or_default();
            let a = t.account.map(|a| format!(" ({a} account)")).unwrap_or_default();
            format!("{}{m}{e}{a}", t.provider)
        }
        _ => entry.strip_prefix("api:").unwrap_or(entry).to_string(),
    }
}

// ---------- starting roles ----------

const STARTING: [(&str, &str, &str); 5] = [
    ("consultant", "Second opinions and advice on a question", "consult"),
    ("planner", "Plans and breaks work into steps", "consult"),
    ("coder", "Writes and changes code in a project", "work"),
    ("reviewer", "Reviews work for mistakes and risks", "consult"),
    ("qa", "Tests that things actually work", "work"),
];

fn starting_chain(role: &str) -> Vec<String> {
    let chain = crate::provider_bridge::role_chain(std::env::var("HARNESS_DELEGATE_ROLES").ok().as_deref(), role).unwrap_or_default();
    let mut out: Vec<String> = chain
        .into_iter()
        .map(|t| match (t.provider.as_str(), t.model) {
            ("deepseek", _) => "local".to_string(),
            (p, Some(m)) => format!("{p}:{m}"),
            (p, None) => p.to_string(),
        })
        .collect();
    if out.is_empty() {
        out.push("local".into());
    }
    out
}

/// Writes the starting roles once per user: the five delegation roles and, if
/// they had an advisor list, an `advisor` role with it.
async fn seed(tx: &mut Tx, owner: Uuid) -> sqlx::Result<()> {
    let first = sqlx::query("INSERT INTO user_roles_seeded (owner_id) VALUES ($1) ON CONFLICT DO NOTHING")
        .bind(owner)
        .execute(&mut **tx)
        .await?
        .rows_affected()
        > 0;
    if !first {
        return Ok(());
    }
    let advisor: Option<(Option<String>, Vec<String>)> = sqlx::query_as("SELECT model, models FROM advisor_settings").fetch_optional(&mut **tx).await?;
    let advisor = advisor.map(|(m, ms)| if ms.is_empty() { m.into_iter().collect() } else { ms }).unwrap_or_default();
    let mut rows: Vec<(String, String, Vec<String>, String)> =
        STARTING.iter().map(|(n, d, m)| (n.to_string(), d.to_string(), starting_chain(n), m.to_string())).collect();
    if !advisor.is_empty() {
        rows.insert(0, (ADVISOR.into(), "Second opinion on a reply (the Review button uses it too)".into(), advisor.into_iter().take(MAX_CHAIN).collect(), "consult".into()));
    }
    for (i, (name, desc, models, mode)) in rows.into_iter().enumerate() {
        sqlx::query(
            "INSERT INTO user_roles (id, owner_id, name, description, models, mode, position) VALUES ($1, $2, $3, $4, $5, $6, $7)
             ON CONFLICT (owner_id, name) DO NOTHING",
        )
        .bind(db::new_id())
        .bind(owner)
        .bind(name)
        .bind(desc)
        .bind(models)
        .bind(mode)
        .bind(i as i32)
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

pub async fn list(tx: &mut Tx, owner: Uuid) -> sqlx::Result<Vec<Role>> {
    seed(tx, owner).await?;
    sqlx::query_as(&format!("SELECT {COLS} FROM user_roles ORDER BY position, name")).fetch_all(&mut **tx).await
}

pub async fn by_name(tx: &mut Tx, owner: Uuid, name: &str) -> sqlx::Result<Option<Role>> {
    seed(tx, owner).await?;
    sqlx::query_as(&format!("SELECT {COLS} FROM user_roles WHERE name = $1")).bind(name).fetch_optional(&mut **tx).await
}

/// Replace the advisor role's models (the Review settings edit the same list).
pub async fn set_advisor_models(tx: &mut Tx, owner: Uuid, models: &[String]) -> sqlx::Result<()> {
    seed(tx, owner).await?;
    if models.is_empty() {
        return Ok(());
    }
    sqlx::query(
        "INSERT INTO user_roles (id, owner_id, name, description, models, mode, position) VALUES ($1, $2, $3, $4, $5, 'consult', -1)
         ON CONFLICT (owner_id, name) DO UPDATE SET models = EXCLUDED.models, updated_at = now()",
    )
    .bind(db::new_id())
    .bind(owner)
    .bind(ADVISOR)
    .bind("Second opinion on a reply (the Review button uses it too)")
    .bind(models)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

// ---------- instruction mentions ----------

/// `@name` mentions in a text.
pub fn mentions(text: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let b = text.as_bytes();
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'@' && (i == 0 || !(b[i - 1].is_ascii_alphanumeric() || b[i - 1] == b'.' || b[i - 1] == b'_')) {
            let start = i + 1;
            let mut end = start;
            while end < b.len() && (b[end].is_ascii_lowercase() || b[end].is_ascii_digit() || b[end] == b'_' || b[end] == b'-') {
                end += 1;
            }
            // Skip e-mail-like and domain-like text ("@example.com").
            let name = text[start..end].trim_end_matches(['-', '_']);
            let dotted = end < b.len() && b[end] == b'.' && end + 1 < b.len() && b[end + 1].is_ascii_alphanumeric();
            if valid_name(name) && !dotted && !out.iter().any(|n| n == name) {
                out.push(name.to_string());
            }
            i = end.max(i + 1);
        } else {
            i += 1;
        }
    }
    out
}

/// Whether a text refers to a role by name: `@name` or "name role".
pub fn refers_to(text: &str, name: &str) -> bool {
    if mentions(text).iter().any(|m| m == name) {
        return true;
    }
    let lower = text.to_lowercase();
    let needle = format!("{name} role");
    lower.match_indices(&needle).any(|(i, _)| i == 0 || !lower.as_bytes()[i - 1].is_ascii_alphanumeric())
}

/// The user's custom instructions and their projects' instructions: `(where, text)`.
async fn instruction_texts(tx: &mut Tx, owner: Uuid) -> sqlx::Result<Vec<(String, String)>> {
    let mut out = Vec::new();
    let global: Option<String> = sqlx::query_scalar("SELECT instructions FROM user_instructions WHERE owner_id = $1").bind(owner).fetch_optional(&mut **tx).await?;
    if let Some(g) = global.filter(|g| !g.trim().is_empty()) {
        out.push(("your custom instructions".to_string(), g));
    }
    let projects: Vec<(String, String)> =
        sqlx::query_as("SELECT name, instructions FROM projects WHERE owner_id = $1 AND instructions <> '' AND NOT archived").bind(owner).fetch_all(&mut **tx).await.unwrap_or_default();
    out.extend(projects.into_iter().map(|(n, t)| (format!("the {n} project's instructions"), t)));
    Ok(out)
}

/// Remember role names that were renamed or deleted (at most 50).
async fn retire(tx: &mut Tx, owner: Uuid, name: &str) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE user_roles_seeded SET retired = (array_remove(retired, $2) || ARRAY[$2])[greatest(1, cardinality(array_remove(retired, $2)) - 48):] WHERE owner_id = $1",
    )
    .bind(owner)
    .bind(name)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

/// Warnings for instructions that still name a role the user renamed or
/// deleted (as `@name` or "name role"). Other `@words`, like `@ts-ignore` in
/// code notes, are left alone.
async fn stale_warnings(tx: &mut Tx, owner: Uuid, roles: &[Role]) -> sqlx::Result<Vec<String>> {
    let retired: Vec<String> = sqlx::query_scalar("SELECT retired FROM user_roles_seeded WHERE owner_id = $1").bind(owner).fetch_optional(&mut **tx).await?.unwrap_or_default();
    let gone: Vec<&String> = retired.iter().filter(|n| !roles.iter().any(|r| &r.name == *n)).collect();
    let mut out = Vec::new();
    if gone.is_empty() {
        return Ok(out);
    }
    for (place, text) in instruction_texts(tx, owner).await? {
        for name in &gone {
            if refers_to(&text, name) {
                out.push(format!("{} still mention the {name} role, which no longer exists. Update them so they keep working.", capitalize(&place)));
            }
        }
    }
    Ok(out)
}

fn capitalize(s: &str) -> String {
    let mut c = s.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

// ---------- validation ----------

async fn check_models(tx: &mut Tx, models: &[String]) -> Result<Vec<String>, ApiError> {
    let mut out: Vec<String> = Vec::new();
    for m in models.iter().map(|m| m.trim()) {
        match classify(m) {
            Err(e) => return Err(ApiError::BadRequest(e)),
            Ok(Entry::Api(id)) => {
                let (slug, model, _) = crate::cloud_api::parse_id(id).unwrap();
                let kept: Option<Vec<String>> = sqlx::query_scalar("SELECT models FROM api_connections WHERE slug = $1").bind(slug).fetch_optional(&mut **tx).await?;
                match kept {
                    None => return Err(ApiError::BadRequest(format!("You have no API connection called {slug}"))),
                    Some(k) if !k.iter().any(|x| x == model) => return Err(ApiError::BadRequest(format!("{model} isn't one of the models you kept for {slug}"))),
                    _ => {}
                }
            }
            Ok(Entry::Cli(t, _)) => {
                if let Some(a) = &t.account {
                    let known: bool = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM provider_accounts WHERE provider = $1 AND label = $2)")
                        .bind(&t.provider).bind(a).fetch_one(&mut **tx).await?;
                    if !known {
                        let name = crate::provider_bridge::provider_name(&t.provider);
                        return Err(ApiError::BadRequest(format!("You have no {name} account called {a}. Add it in Settings → Subscriptions first.")));
                    }
                }
            }
            Ok(_) => {}
        }
        let m = if m == "deepseek" { "local" } else { m };
        if out.iter().any(|x| x == m) {
            return Err(ApiError::BadRequest(format!("{m} is listed twice")));
        }
        out.push(m.to_string());
    }
    if out.is_empty() || out.len() > MAX_CHAIN {
        return Err(ApiError::BadRequest(format!("Choose 1 to {MAX_CHAIN} models: the first answers, the rest are backups")));
    }
    Ok(out)
}

fn check_text(description: &str, instructions: &str) -> Result<(), ApiError> {
    if description.chars().count() > 200 {
        return Err(ApiError::BadRequest("Keep the description to one line (200 characters)".into()));
    }
    if instructions.chars().count() > 4000 {
        return Err(ApiError::BadRequest("Role instructions can be up to 4000 characters".into()));
    }
    Ok(())
}

fn check_mode(mode: &str) -> Result<(), ApiError> {
    if matches!(mode, "consult" | "work") { Ok(()) } else { Err(ApiError::BadRequest("Mode is consult or work".into())) }
}

// ---------- API ----------

pub async fn http_list(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let roles = list(&mut tx, u.user.id).await?;
    let warnings = stale_warnings(&mut tx, u.user.id, &roles).await?;
    tx.commit().await?;
    Ok(Json(json!({ "roles": roles, "warnings": warnings })))
}

#[derive(Deserialize)]
pub struct CreateInput {
    name: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    instructions: String,
    models: Vec<String>,
    mode: Option<String>,
}

pub async fn http_create(State(st): State<AppState>, u: AuthUser, Json(input): Json<CreateInput>) -> ApiResult<Json<Value>> {
    let name = input.name.trim().to_lowercase();
    if !valid_name(&name) {
        return Err(ApiError::BadRequest("Use a short lowercase name: letters, digits, - or _ (like advisor)".into()));
    }
    check_text(&input.description, &input.instructions)?;
    let mode = input.mode.unwrap_or_else(|| "consult".into());
    check_mode(&mode)?;
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let roles = list(&mut tx, u.user.id).await?;
    if roles.len() as i64 >= MAX_ROLES {
        return Err(ApiError::BadRequest(format!("You can have up to {MAX_ROLES} roles")));
    }
    if roles.iter().any(|r| r.name == name) {
        return Err(ApiError::Conflict(format!("You already have a role called {name}")));
    }
    let models = check_models(&mut tx, &input.models).await?;
    let position = roles.iter().map(|r| r.position).max().unwrap_or(0) + 1;
    let role: Role = sqlx::query_as(&format!(
        "INSERT INTO user_roles (id, owner_id, name, description, instructions, models, mode, position) VALUES ($1, $2, $3, $4, $5, $6, $7, $8) RETURNING {COLS}"
    ))
    .bind(db::new_id())
    .bind(u.user.id)
    .bind(&name)
    .bind(input.description.trim())
    .bind(input.instructions.trim())
    .bind(&models)
    .bind(&mode)
    .bind(position)
    .fetch_one(&mut *tx)
    .await?;
    if role.name == ADVISOR {
        sync_advisor(&mut tx, u.user.id).await?;
    }
    tx.commit().await?;
    Ok(Json(json!({ "role": role, "warnings": [] })))
}

#[derive(Deserialize)]
pub struct PatchInput {
    name: Option<String>,
    description: Option<String>,
    instructions: Option<String>,
    models: Option<Vec<String>>,
    mode: Option<String>,
    position: Option<i32>,
}

pub async fn http_patch(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Json(input): Json<PatchInput>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let roles = list(&mut tx, u.user.id).await?;
    let cur = roles.iter().find(|r| r.id == id).cloned().ok_or(ApiError::NotFound)?;
    let name = match input.name.map(|n| n.trim().to_lowercase()) {
        Some(n) if !valid_name(&n) => return Err(ApiError::BadRequest("Use a short lowercase name: letters, digits, - or _ (like advisor)".into())),
        Some(n) if n != cur.name && roles.iter().any(|r| r.name == n) => return Err(ApiError::Conflict(format!("You already have a role called {n}"))),
        Some(n) => n,
        None => cur.name.clone(),
    };
    let description = input.description.map(|d| d.trim().to_string()).unwrap_or(cur.description.clone());
    let instructions = input.instructions.map(|d| d.trim().to_string()).unwrap_or(cur.instructions.clone());
    check_text(&description, &instructions)?;
    let mode = input.mode.unwrap_or(cur.mode.clone());
    check_mode(&mode)?;
    let models = match input.models {
        Some(m) => check_models(&mut tx, &m).await?,
        None => cur.models.clone(),
    };
    let role: Role = sqlx::query_as(&format!(
        "UPDATE user_roles SET name = $2, description = $3, instructions = $4, models = $5, mode = $6, position = $7, updated_at = now() WHERE id = $1 RETURNING {COLS}"
    ))
    .bind(id)
    .bind(&name)
    .bind(&description)
    .bind(&instructions)
    .bind(&models)
    .bind(&mode)
    .bind(input.position.unwrap_or(cur.position))
    .fetch_one(&mut *tx)
    .await?;
    if role.name == ADVISOR || cur.name == ADVISOR {
        sync_advisor(&mut tx, u.user.id).await?;
    }
    if name != cur.name {
        retire(&mut tx, u.user.id, &cur.name).await?;
    }
    let after = list(&mut tx, u.user.id).await?;
    let warnings = stale_warnings(&mut tx, u.user.id, &after).await?;
    tx.commit().await?;
    Ok(Json(json!({ "role": role, "warnings": warnings })))
}

pub async fn http_delete(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    seed(&mut tx, u.user.id).await?;
    let name: Option<String> = sqlx::query_scalar("DELETE FROM user_roles WHERE id = $1 RETURNING name").bind(id).fetch_optional(&mut *tx).await?;
    let name = name.ok_or(ApiError::NotFound)?;
    if name == ADVISOR {
        sync_advisor(&mut tx, u.user.id).await?;
    }
    retire(&mut tx, u.user.id, &name).await?;
    let after = list(&mut tx, u.user.id).await?;
    let warnings = stale_warnings(&mut tx, u.user.id, &after).await?;
    tx.commit().await?;
    Ok(Json(json!({ "deleted": true, "warnings": warnings })))
}

/// Keep the Review settings' list equal to the advisor role (empty without one).
async fn sync_advisor(tx: &mut Tx, owner: Uuid) -> sqlx::Result<()> {
    let models: Vec<String> = sqlx::query_scalar("SELECT models FROM user_roles WHERE name = $1").bind(ADVISOR).fetch_optional(&mut **tx).await?.unwrap_or_default();
    sqlx::query(
        "INSERT INTO advisor_settings (owner_id, model, models) VALUES ($1, $2, $3)
         ON CONFLICT (owner_id) DO UPDATE SET model = $2, models = $3, updated_at = now()",
    )
    .bind(owner)
    .bind(models.first())
    .bind(&models)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

// ---------- answering ----------

pub const CONSULT_SYSTEM: &str = "You are a bounded consultant to another agent. Answer only the supplied task and context. Return advice, analysis or code as text; do not claim to have executed tests or changed files. You have no tools or access to account history.";

/// The system prompt for a role: the consultant rules plus the role's own instructions.
pub fn system_for(role: Option<&Role>) -> String {
    match role {
        Some(r) if !r.instructions.trim().is_empty() => format!("{CONSULT_SYSTEM}\n\n## Your role: {}\n{}", r.name, r.instructions.trim()),
        Some(r) => format!("{CONSULT_SYSTEM}\n\nYour role: {}. {}", r.name, r.description),
        None => CONSULT_SYSTEM.to_string(),
    }
}

/// One answer from a non-CLI entry: the local model, an engine model or a cloud model.
pub async fn answer_direct(st: &AppState, owner: Uuid, entry: &str, system: &str, prompt: &str, max_tokens: u32) -> anyhow::Result<String> {
    let msgs = [ChatMessage::new("system", system), ChatMessage::new("user", prompt)];
    match classify(entry).map_err(anyhow::Error::msg)? {
        Entry::Api(id) => {
            let r = crate::cloud_api::remote_for(st, owner, id).await?.expect("api id");
            tokio::time::timeout(Duration::from_secs(240), r.engine.complete_with(&r.model, &msgs, max_tokens, r.params.as_ref()))
                .await
                .map_err(|_| anyhow::anyhow!("{} took too long", r.label))?
        }
        Entry::Local | Entry::Engine(_) => tokio::time::timeout(Duration::from_secs(230), async {
            let _permit = st.engine_slots.acquire(Priority::Interactive).await;
            let model = match classify(entry) {
                Ok(Entry::Engine(m)) => m.to_string(),
                _ => st.engine.default_model().await?,
            };
            st.engine.complete(&model, &msgs, max_tokens).await
        })
        .await
        .map_err(|_| anyhow::anyhow!("The local model took too long"))?,
        Entry::Current => anyhow::bail!("Current chat model needs a chat context"),
        Entry::Cli(..) => anyhow::bail!("Claude, Codex and Kimi answer through the workspace"),
    }
}

/// A system note for this turn when the user's message @mentions roles.
pub fn mention_note(text: &str, roles: &[Role]) -> Option<String> {
    let named: Vec<&Role> = mentions(text).iter().filter_map(|m| roles.iter().find(|r| &r.name == m)).collect();
    if named.is_empty() {
        return None;
    }
    let list = named.iter().map(|r| format!("\"{}\"", r.name)).collect::<Vec<_>>().join(", ");
    Some(format!(
        "The user's latest message addresses the role(s) {list} with an @mention. Ask that role for this request with the delegate_agent tool (called ask_role in some clients) (one call per role), giving it the full task and context, then use its answer in your reply and say which role answered."
    ))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entries_classify() {
        assert_eq!(classify("current"), Ok(Entry::Current));
        assert_eq!(classify("local"), Ok(Entry::Local));
        assert_eq!(classify("deepseek"), Ok(Entry::Local));
        assert_eq!(classify("deepseek-v4"), Ok(Entry::Engine("deepseek-v4")));
        assert!(matches!(classify("codex:gpt-6-astra@high"), Ok(Entry::Cli(_, Some(ref e))) if e == "high"));
        assert!(classify("codex@max").is_err());
        assert_eq!(classify("api:or/x/y@low"), Ok(Entry::Api("api:or/x/y@low")));
        assert!(classify("api:nope").is_err());
        assert!(classify("two words").is_err());
        assert_eq!(label("claude:claude-opus-5-5@high"), "claude claude-opus-5-5, high effort");
        assert_eq!(label("api:or/anthropic/x"), "or/anthropic/x");
    }

    #[test]
    fn mentions_and_references() {
        assert_eq!(mentions("Ask @advisor and @critic, not me@example.com or @Bad"), vec!["advisor", "critic"]);
        assert_eq!(mentions("@advisor."), vec!["advisor"]);
        assert!(mentions("mail @example.com").is_empty());
        assert!(refers_to("Before money advice, ask the advisor role.", "advisor"));
        assert!(refers_to("@advisor first", "advisor"));
        assert!(!refers_to("the subadvisor role", "advisor"));
        assert!(valid_name("advisor") && valid_name("qa-2") && !valid_name("2qa") && !valid_name("Advisor"));
        let r = Role { id: Uuid::nil(), name: "advisor".into(), description: "d".into(), instructions: String::new(), models: vec!["local".into()], mode: "consult".into(), position: 0, updated_at: Utc::now() };
        assert!(mention_note("hey @advisor what now", std::slice::from_ref(&r)).unwrap().contains("\"advisor\""));
        assert!(mention_note("hey @nobody", &[r]).is_none());
    }
}
