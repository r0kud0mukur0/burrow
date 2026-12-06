//! Share to Burrow: import a skill, MCP server or connector from a post.
//!
//! `POST /v1/imports` starts a background job that decodes the post, finds and
//! resolves what it mentions, scans each candidate and recommends where it
//! fits. Nothing installs here: staging creates a pending learning card that
//! the user approves in the app (see `stage`).

pub mod extract;
pub mod fetch;
pub mod generate;
pub mod job;
pub mod media;
pub mod recommend;
pub mod repo_scan;
pub mod resolve;
pub mod stage;
#[cfg(test)]
mod tests;

use std::{
    collections::HashMap,
    sync::{Arc, LazyLock, Mutex},
};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::Semaphore;
use uuid::Uuid;

use crate::{AppState, db};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Queued,
    Fetching,
    Decoding,
    Extracting,
    Resolving,
    Scanning,
    Recommending,
    Ready,
    NeedsInput,
    Failed,
}

impl Status {
    pub fn as_str(self) -> &'static str {
        match self {
            Status::Queued => "queued",
            Status::Fetching => "fetching",
            Status::Decoding => "decoding",
            Status::Extracting => "extracting",
            Status::Resolving => "resolving",
            Status::Scanning => "scanning",
            Status::Recommending => "recommending",
            Status::Ready => "ready",
            Status::NeedsInput => "needs_input",
            Status::Failed => "failed",
        }
    }
    pub fn is_final(s: &str) -> bool {
        matches!(s, "ready" | "needs_input" | "failed")
    }
}

#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct Import {
    pub id: Uuid,
    pub project_hint: Option<Uuid>,
    pub source_kind: String,
    pub url: Option<String>,
    pub input_text: String,
    pub media_ids: Vec<Uuid>,
    pub status: String,
    pub stage_note: String,
    pub decoded: Value,
    pub needs: Option<String>,
    pub error: Option<String>,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
}

pub const IMPORT_COLS: &str =
    "id, project_hint, source_kind, url, input_text, media_ids, status, stage_note, decoded, needs, error, created_at, updated_at";

#[derive(Debug, Clone, Serialize, sqlx::FromRow)]
pub struct Candidate {
    pub id: Uuid,
    pub import_id: Uuid,
    pub kind: String,
    pub name: String,
    pub source: Value,
    pub evidence: Value,
    /// Stored with file bodies; the API shows `scan_summary` instead.
    #[serde(skip)]
    pub scan: Value,
    pub recommendation: Value,
    pub state: String,
    pub card_id: Option<Uuid>,
    /// Where the person chose to put it (`later` = saved archived).
    pub target: Option<String>,
    pub created_at: DateTime<Utc>,
}

pub const CANDIDATE_COLS: &str = "id, import_id, kind, name, source, evidence, scan, recommendation, state, card_id, target, created_at";

impl Candidate {
    pub fn report(&self) -> repo_scan::Report {
        serde_json::from_value(self.scan.clone()).unwrap_or_default()
    }
    pub fn view(&self) -> Value {
        let mut v = json!(self);
        v["scan"] = if self.scan.is_object() && self.scan.get("verdict").is_some() { self.report().summary() } else { json!({}) };
        v
    }
}

#[derive(Debug, Clone, Default, Deserialize)]
pub struct NewImport {
    pub url: Option<String>,
    pub text: Option<String>,
    #[serde(default)]
    pub media_ids: Vec<Uuid>,
    pub project_id: Option<Uuid>,
}

/// Per-user job slots (two imports at a time).
static SLOTS: LazyLock<Mutex<HashMap<Uuid, Arc<Semaphore>>>> = LazyLock::new(Default::default);

fn slots(owner: Uuid) -> Arc<Semaphore> {
    SLOTS.lock().unwrap().entry(owner).or_insert_with(|| Arc::new(Semaphore::new(2))).clone()
}

pub const MAX_TEXT: usize = 20_000;

/// Requests from the `burrow` CLI. It may start and stage imports, but approving
/// one (or one-tap accept) happens in the app, where the scan details are shown.
pub fn from_cli(headers: &axum::http::HeaderMap) -> bool {
    headers.get("x-burrow-client").and_then(|v| v.to_str().ok()).is_some_and(|v| v.eq_ignore_ascii_case("cli"))
}

/// Validate, insert (or return the running import for the same link) and start the job.
pub async fn create(st: &AppState, owner: Uuid, req: NewImport) -> anyhow::Result<(Import, bool)> {
    let url = req.url.as_deref().map(str::trim).filter(|s| !s.is_empty()).map(str::to_string);
    let text = req.text.as_deref().map(str::trim).unwrap_or("").to_string();
    if let Some(u) = &url {
        let p = url::Url::parse(u).map_err(|_| anyhow::anyhow!("That doesn't look like a link."))?;
        if p.scheme() != "https" && p.scheme() != "http" {
            anyhow::bail!("Only http and https links can be imported.");
        }
    }
    if url.is_none() && text.is_empty() && req.media_ids.is_empty() {
        anyhow::bail!("Share a link, some text or a screenshot.");
    }
    if text.chars().count() > MAX_TEXT {
        anyhow::bail!("That text is too long (at most {MAX_TEXT} characters).");
    }
    if req.media_ids.len() > 5 {
        anyhow::bail!("Add at most 4 screenshots and 1 video.");
    }
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    if let Some(p) = req.project_id {
        let ok: Option<Uuid> = sqlx::query_scalar("SELECT id FROM projects WHERE id = $1").bind(p).fetch_optional(&mut *tx).await?;
        if ok.is_none() {
            anyhow::bail!("That project was not found.");
        }
    }
    for m in &req.media_ids {
        if !media::upload_path(st, owner, *m).exists() {
            anyhow::bail!("An uploaded file is missing; add it again.");
        }
    }
    if let Some(u) = &url {
        let running: Option<Import> = sqlx::query_as(&format!(
            "SELECT {IMPORT_COLS} FROM imports WHERE url = $1 AND status NOT IN ('ready','needs_input','failed') ORDER BY created_at DESC LIMIT 1"
        ))
        .bind(u)
        .fetch_optional(&mut *tx)
        .await?;
        if let Some(r) = running {
            tx.commit().await?;
            return Ok((r, false));
        }
    }
    let kind = if url.is_some() { "url" } else if !req.media_ids.is_empty() { "media" } else { "text" };
    let row: Import = sqlx::query_as(&format!(
        "INSERT INTO imports (id, owner_id, project_hint, source_kind, url, input_text, media_ids) VALUES ($1,$2,$3,$4,$5,$6,$7) RETURNING {IMPORT_COLS}"
    ))
    .bind(db::new_id())
    .bind(owner)
    .bind(req.project_id)
    .bind(kind)
    .bind(&url)
    .bind(&text)
    .bind(&req.media_ids)
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    spawn(st.clone(), owner, row.id);
    Ok((row, true))
}

pub fn spawn(st: AppState, owner: Uuid, id: Uuid) {
    tokio::spawn(async move {
        let sem = slots(owner);
        let _permit = sem.acquire_owned().await;
        let res = tokio::time::timeout(job::BUDGET, job::run(&st, owner, id)).await;
        let err = match res {
            Ok(Ok(())) => None,
            Ok(Err(e)) => Some(format!("{e:#}")),
            Err(_) => Some("Took too long. Try again, or paste the post's text.".to_string()),
        };
        if let Some(e) = err {
            tracing::warn!(import = %id, "import failed: {e}");
            let _ = fail(&st, owner, id, &e).await;
        }
        if let Err(e) = notify(&st, owner, id).await {
            tracing::warn!(import = %id, error = format!("{e:#}"), "import notification failed");
        }
    });
}

/// The notification for a finished import: its title and one line on what to do.
pub fn notice(status: &str, title: &str, stage_note: &str, error: Option<&str>, waiting: i64) -> (String, String) {
    let name = if title.trim().is_empty() { "your post".to_string() } else { title.chars().take(80).collect() };
    match status {
        "ready" if waiting > 0 => (
            format!("Import ready: {name}"),
            if waiting == 1 { "1 item is waiting for you to review.".into() } else { format!("{waiting} items are waiting for you to review.") },
        ),
        "ready" => (format!("Import finished: {name}"), stage_note.to_string()),
        "needs_input" => (format!("Import needs you: {name}"), stage_note.to_string()),
        _ => (format!("Import failed: {name}"), error.unwrap_or(stage_note).to_string()),
    }
}

/// Tell the person an import ended, with a push that opens it.
pub async fn notify(st: &AppState, owner: Uuid, id: Uuid) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let imp = get(&mut tx, id).await?;
    let waiting: i64 = sqlx::query_scalar("SELECT count(*) FROM import_candidates WHERE import_id = $1 AND state = 'found'")
        .bind(id)
        .fetch_one(&mut *tx)
        .await?;
    tx.commit().await?;
    if !matches!(imp.status.as_str(), "ready" | "needs_input" | "failed") {
        return Ok(());
    }
    let title = imp.decoded.get("title").and_then(Value::as_str).map(str::to_string).or(imp.url.clone()).unwrap_or_default();
    let (title, body) = notice(&imp.status, &title, &imp.stage_note, imp.error.as_deref(), waiting);
    crate::autonomy::inbox::deliver(
        st,
        owner,
        crate::autonomy::inbox::NewItem {
            kind: "import_ready",
            title: &title,
            body: &body,
            conversation_id: None,
            run_id: None,
            schedule_id: None,
            import_id: Some(id),
        },
        true,
    )
    .await?;
    Ok(())
}

pub async fn get(tx: &mut db::Tx, id: Uuid) -> sqlx::Result<Import> {
    sqlx::query_as(&format!("SELECT {IMPORT_COLS} FROM imports WHERE id = $1")).bind(id).fetch_one(&mut **tx).await
}

pub async fn candidates(tx: &mut db::Tx, id: Uuid) -> sqlx::Result<Vec<Candidate>> {
    sqlx::query_as(&format!("SELECT {CANDIDATE_COLS} FROM import_candidates WHERE import_id = $1 ORDER BY created_at, name"))
        .bind(id)
        .fetch_all(&mut **tx)
        .await
}

pub async fn candidate(tx: &mut db::Tx, import_id: Uuid, id: Uuid) -> sqlx::Result<Candidate> {
    sqlx::query_as(&format!("SELECT {CANDIDATE_COLS} FROM import_candidates WHERE import_id = $1 AND id = $2"))
        .bind(import_id)
        .bind(id)
        .fetch_one(&mut **tx)
        .await
}

/// The full API view of one import.
pub async fn full(st: &AppState, owner: Uuid, id: Uuid) -> anyhow::Result<Value> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let imp = get(&mut tx, id).await?;
    let cands = candidates(&mut tx, id).await?;
    tx.commit().await?;
    let mut v = json!(imp);
    v["candidates"] = Value::Array(cands.iter().map(Candidate::view).collect());
    Ok(v)
}

/// Move to a stage and tell the user's open clients.
pub async fn set_stage(st: &AppState, owner: Uuid, id: Uuid, status: Status, note: &str) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("UPDATE imports SET status = $2, stage_note = $3, updated_at = now() WHERE id = $1")
        .bind(id)
        .bind(status.as_str())
        .bind(note)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    publish(st, owner, id).await;
    Ok(())
}

pub async fn publish(st: &AppState, owner: Uuid, id: Uuid) {
    if let Ok(v) = full(st, owner, id).await {
        st.events.publish(owner, "import.updated", v);
    }
}

pub async fn fail(st: &AppState, owner: Uuid, id: Uuid, error: &str) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("UPDATE imports SET status = 'failed', error = $2, updated_at = now() WHERE id = $1")
        .bind(id)
        .bind(error.chars().take(500).collect::<String>())
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    publish(st, owner, id).await;
    Ok(())
}

/// Startup: imports a restart interrupted are marked failed, never left spinning.
pub async fn sweep_interrupted(pool: &sqlx::PgPool) -> anyhow::Result<u64> {
    let mut tx = db::system_tx(pool).await?;
    let n = sqlx::query(
        "UPDATE imports SET status = 'failed', error = 'Interrupted, try again', updated_at = now()
         WHERE status NOT IN ('ready','needs_input','failed')",
    )
    .execute(&mut *tx)
    .await?
    .rows_affected();
    tx.commit().await?;
    Ok(n)
}

#[cfg(test)]
mod notice_tests {
    use super::notice;

    #[test]
    fn a_finished_import_says_what_waits() {
        let (t, b) = notice("ready", "Colour palette", "Ready", None, 2);
        assert_eq!(t, "Import ready: Colour palette");
        assert_eq!(b, "2 items are waiting for you to review.");
        let (t, b) = notice("needs_input", "", "Paste its text.", None, 0);
        assert_eq!(t, "Import needs you: your post");
        assert_eq!(b, "Paste its text.");
        let (t, b) = notice("failed", "X", "Reading the post", Some("Took too long."), 0);
        assert_eq!(t, "Import failed: X");
        assert_eq!(b, "Took too long.");
    }
}
