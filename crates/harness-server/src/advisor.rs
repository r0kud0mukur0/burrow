//! Advisor: an opt-in, user-configured second opinion.
//!
//! The user picks one of the engine's discovered models as their advisor and
//! can then ask for a read-only review of a specific message. A review is a
//! single, bounded, non-streaming engine call (no tools, no run, no memory
//! writes) on the engine's lowest priority class, so foreground chat preempts
//! it. The answer is stored in `advisor_reviews` with the exact model id and
//! the exact message/run revision it looked at — it never edits the
//! conversation, never becomes a message itself, and can therefore never be
//! reviewed again (no recursive advisor loop).
//!
//! The user may list up to three advisors in order: engine models, or their own
//! signed-in Claude or Codex CLI (`claude`, `codex`, `claude:<model>`), which run
//! in their workspace in consult mode (no tools, one turn). A review tries them
//! in that order and stops at the first answer. Only advisors the user listed
//! are ever used, and every attempt is stored with the review, so a fallback is
//! never silent.

use std::{
    collections::HashSet,
    sync::Mutex,
    time::Duration,
};

use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::{Value, json};
use sqlx::FromRow;
use tokio::time::Instant;
use uuid::Uuid;

use crate::{
    AppState, db,
    db::Tx,
    engine::{ChatMessage, Engine},
    engine_sched::Priority,
};

/// Input clipping bounds for the review prompt (≈4 chars per token).
const QUESTION_CHARS: usize = 3_000;
const ANSWER_CHARS: usize = 8_000;
/// One review may occupy the (preemptible) engine lane at most this long.
const REVIEW_DEADLINE: Duration = Duration::from_secs(120);
/// After a preemption, let the foreground burst settle before retrying.
const PREEMPT_SETTLE: Duration = Duration::from_secs(1);

/// One in-flight review per user (a calls bound, on top of the daily cap).
#[derive(Default)]
pub struct Hub {
    reviewing: Mutex<HashSet<Uuid>>,
}

impl Hub {
    /// Claim the review slot for a user; false while one is already running.
    fn begin(&self, owner: Uuid) -> bool {
        self.reviewing.lock().unwrap().insert(owner)
    }

    fn end(&self, owner: Uuid) {
        self.reviewing.lock().unwrap().remove(&owner);
    }
}

/// Why a review could not start or finish. The API maps each to a clear answer.
#[derive(Debug, thiserror::Error)]
pub enum AdvisorError {
    #[error("the advisor is off; enable it and choose a model in Settings")]
    Off,
    #[error("no advisor chosen yet; pick one in Settings")]
    NoModel,
    #[error("advisor model {0:?} is not in the engine's discovered models; choose another in Settings (no automatic fallback)")]
    Unavailable(String),
    #[error("an advisor review is already running; wait for it to finish")]
    Busy,
    #[error("daily advisor review limit reached ({0}); raise it in Settings or try again tomorrow")]
    DailyCap(u32),
    #[error("not found")]
    NotFound,
    #[error("{0}")]
    Engine(#[from] anyhow::Error),
}

impl From<sqlx::Error> for AdvisorError {
    fn from(e: sqlx::Error) -> Self {
        match e {
            sqlx::Error::RowNotFound => AdvisorError::NotFound,
            other => AdvisorError::Engine(other.into()),
        }
    }
}

// ---------- per-user settings ----------

#[derive(Debug, Clone, Serialize, FromRow)]
pub struct Settings {
    pub enabled: bool,
    /// The first advisor (kept for older clients).
    pub model: Option<String>,
    /// Advisors in the order they are tried (at most [`MAX_CHAIN`]).
    pub models: Vec<String>,
    pub max_tokens: i32,
    pub max_reviews_per_day: i32,
    pub updated_at: Option<DateTime<Utc>>,
}

impl Default for Settings {
    fn default() -> Self {
        Self { enabled: false, model: None, models: vec![], max_tokens: 2048, max_reviews_per_day: 20, updated_at: None }
    }
}

pub const MAX_CHAIN: usize = 4;

/// Engine model ids are checked against the engine's list; every other kind of
/// entry (local, Claude, Codex, cloud) is checked when it runs.
pub fn needs_discovery(m: &str) -> bool {
    matches!(crate::roles::classify(m), Ok(crate::roles::Entry::Engine(_)))
}
const SETTINGS_COLS: &str = "enabled, model, models, max_tokens, max_reviews_per_day, updated_at";

impl Settings {
    /// The advisors to try, in order. Rows written before the chain existed
    /// have only `model`.
    pub fn chain(&self) -> Vec<String> {
        if !self.models.is_empty() {
            return self.models.clone();
        }
        self.model.iter().filter(|m| !m.trim().is_empty()).cloned().collect()
    }

    fn normalized(mut self) -> Self {
        self.models = self.chain();
        self.model = self.models.first().cloned();
        self
    }
}

pub async fn settings(tx: &mut Tx) -> sqlx::Result<Settings> {
    Ok(sqlx::query_as::<_, Settings>(&format!("SELECT {SETTINGS_COLS} FROM advisor_settings"))
        .fetch_optional(&mut **tx)
        .await?
        .unwrap_or_default()
        .normalized())
}

/// Replace the advisor chain (already validated); the first entry also becomes `model`.
pub async fn set_chain(tx: &mut Tx, owner: Uuid, models: &[String]) -> sqlx::Result<Settings> {
    let s: Settings = sqlx::query_as(&format!(
        "INSERT INTO advisor_settings (owner_id, model, models) VALUES ($1, $2, $3)
         ON CONFLICT (owner_id) DO UPDATE SET model = $2, models = $3, updated_at = now()
         RETURNING {SETTINGS_COLS}"
    ))
    .bind(owner)
    .bind(models.first())
    .bind(models)
    .fetch_one(&mut **tx)
    .await?;
    // The advisor role and this list are the same thing.
    crate::roles::set_advisor_models(tx, owner, models).await?;
    Ok(s.normalized())
}

/// Checks a requested chain: up to three distinct advisors, each a discovered
/// engine model or a well-formed `claude` / `codex` entry.
pub fn validate_chain(available: &[String], models: &[String]) -> Result<(), String> {
    if models.len() > MAX_CHAIN {
        return Err(format!("choose at most {MAX_CHAIN} advisors"));
    }
    for (i, m) in models.iter().enumerate() {
        if m.trim().is_empty() || m.len() > 200 {
            return Err("each advisor must be 1-200 characters".into());
        }
        if models[..i].contains(m) {
            return Err(format!("{m} is listed twice"));
        }
        match crate::roles::classify(m) {
            Err(e) => return Err(e),
            Ok(crate::roles::Entry::Engine(_)) if !available.iter().any(|a| a == m) => return Err(format!("{m} is not one of the discovered models")),
            Ok(_) => {}
        }
    }
    Ok(())
}

pub async fn update_settings(
    tx: &mut Tx,
    owner: Uuid,
    enabled: Option<bool>,
    model: Option<Option<&str>>,
    max_tokens: Option<i32>,
    max_reviews_per_day: Option<i32>,
) -> sqlx::Result<Settings> {
    sqlx::query_as(
        "INSERT INTO advisor_settings (owner_id, enabled, model, max_tokens, max_reviews_per_day)
         VALUES ($1, coalesce($2, FALSE), $3, coalesce($4, 2048), coalesce($5, 20))
         ON CONFLICT (owner_id) DO UPDATE SET
            enabled = coalesce($2, advisor_settings.enabled),
            model = CASE WHEN $6 THEN $3 ELSE advisor_settings.model END,
            models = CASE WHEN $6 THEN '{}'::text[] ELSE advisor_settings.models END,
            max_tokens = coalesce($4, advisor_settings.max_tokens),
            max_reviews_per_day = coalesce($5, advisor_settings.max_reviews_per_day),
            updated_at = now()
         RETURNING enabled, model, models, max_tokens, max_reviews_per_day, updated_at",
    )
    .bind(owner)
    .bind(enabled)
    .bind(model.flatten())
    .bind(max_tokens)
    .bind(max_reviews_per_day)
    .bind(model.is_some())
    .fetch_one(&mut **tx)
    .await
    .map(Settings::normalized)
}

// ---------- model discovery ----------

/// The engine's discovered model ids (provider-neutral: whatever the engine lists).
pub async fn discover_models(engine: &Engine) -> anyhow::Result<Vec<String>> {
    let v = engine.models().await?;
    Ok(v["data"]
        .as_array()
        .map(|a| a.iter().filter_map(|m| m["id"].as_str().map(str::to_string)).collect())
        .unwrap_or_default())
}

/// A configured advisor model must be one the engine actually lists right now.
pub fn validate_choice(available: &[String], model: &str) -> Result<(), AdvisorError> {
    if available.iter().any(|m| m == model) {
        Ok(())
    } else {
        Err(AdvisorError::Unavailable(model.to_string()))
    }
}

// ---------- reviews ----------

#[derive(Debug, Clone, Serialize, FromRow)]
pub struct Review {
    pub id: Uuid,
    pub conversation_id: Uuid,
    pub message_id: Uuid,
    pub run_id: Option<Uuid>,
    /// The exact model that wrote this advice (attribution).
    pub model: String,
    /// Every advisor tried, in order: `{model, ok, error?}`.
    pub attempts: Value,
    pub status: String,
    pub advice: String,
    pub error: Option<String>,
    /// The exact message/run revision that was reviewed.
    pub reviewed: Value,
    /// The token/call limits the review ran under.
    pub bounds: Value,
    pub created_at: DateTime<Utc>,
}

const REVIEW_COLS: &str =
    "id, conversation_id, message_id, run_id, model, attempts, status, advice, error, reviewed, bounds, created_at";

pub async fn list_reviews(
    tx: &mut Tx,
    message_id: Option<Uuid>,
    conversation_id: Option<Uuid>,
    limit: i64,
) -> sqlx::Result<Vec<Review>> {
    sqlx::query_as(&format!(
        "SELECT {REVIEW_COLS} FROM advisor_reviews
         WHERE ($1::uuid IS NULL OR message_id = $1) AND ($2::uuid IS NULL OR conversation_id = $2)
         ORDER BY created_at DESC LIMIT $3"
    ))
    .bind(message_id)
    .bind(conversation_id)
    .bind(limit)
    .fetch_all(&mut **tx)
    .await
}

pub async fn get_review(tx: &mut Tx, id: Uuid) -> sqlx::Result<Review> {
    sqlx::query_as(&format!("SELECT {REVIEW_COLS} FROM advisor_reviews WHERE id = $1"))
        .bind(id)
        .fetch_one(&mut **tx)
        .await
}

fn clip(s: &str, n: usize) -> String {
    if s.chars().count() <= n {
        s.to_string()
    } else {
        format!("{}…", s.chars().take(n).collect::<String>())
    }
}

const SYSTEM: &str = "You are the user's chosen advisor: a second, read-only opinion on one assistant reply. \
Review the reply against the user's request: say briefly what is sound, what is wrong or missing, and what you \
would change. Your words are shown to the user as a labeled opinion only — they are never executed, never \
applied, and never remembered. Do not write code meant to run unseen; suggest, don't instruct the user to obey. \
Plain text, at most a few short sections.";

/// Engine call on the learning class: waits for an idle engine and retries when
/// foreground work preempts it. Gives up after [`REVIEW_DEADLINE`].
async fn complete_preemptible(state: &AppState, model: &str, messages: &[ChatMessage], max_tokens: u32) -> anyhow::Result<String> {
    let expires = Instant::now() + REVIEW_DEADLINE;
    loop {
        let permit = tokio::select! {
            p = state.engine_slots.acquire(Priority::Learning) => p,
            _ = tokio::time::sleep_until(expires) => {
                anyhow::bail!("advice gave up: foreground work kept the engine busy")
            }
        };
        let preempted = permit.preempted();
        let res = tokio::select! {
            r = state.engine.complete(model, messages, max_tokens) => Some(r),
            _ = preempted.cancelled() => None,
            _ = tokio::time::sleep_until(expires) => {
                anyhow::bail!("advice timed out after {} s", REVIEW_DEADLINE.as_secs())
            }
        };
        drop(permit);
        match res {
            Some(r) => return r,
            None => {
                tracing::info!("advisor yielded the engine to foreground work");
                tokio::select! {
                    _ = tokio::time::sleep(PREEMPT_SETTLE) => {},
                    _ = tokio::time::sleep_until(expires) => {
                        anyhow::bail!("advice timed out after {} s", REVIEW_DEADLINE.as_secs())
                    }
                }
            }
        }
    }
}

/// Review one message with the user's configured advisor model.
pub async fn review(state: &AppState, owner: Uuid, message_id: Uuid) -> Result<Review, AdvisorError> {
    if !state.advisor.begin(owner) {
        return Err(AdvisorError::Busy);
    }
    let r = review_inner(state, owner, message_id).await;
    state.advisor.end(owner);
    r
}

async fn review_inner(state: &AppState, owner: Uuid, message_id: Uuid) -> Result<Review, AdvisorError> {
    // ---- gather context (short transaction; nothing is held during the engine call)
    let mut tx = db::tenant_tx(&state.db, owner).await?;
    let st = settings(&mut tx).await?;
    if !st.enabled {
        return Err(AdvisorError::Off);
    }
    let chain = st.chain();
    if chain.is_empty() {
        return Err(AdvisorError::NoModel);
    }
    let msg = crate::store::get_message(&mut tx, message_id).await?;
    let parent = match msg.parent_id {
        Some(p) => crate::store::get_message(&mut tx, p).await.ok(),
        None => None,
    };
    let run: Option<(Uuid, String)> = sqlx::query_as(
        "SELECT id, status FROM runs WHERE assistant_message_id = $1 ORDER BY started_at DESC LIMIT 1",
    )
    .bind(message_id)
    .fetch_optional(&mut *tx)
    .await?;
    let used_today: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM advisor_reviews WHERE (created_at AT TIME ZONE 'UTC')::date = (now() AT TIME ZONE 'UTC')::date",
    )
    .fetch_one(&mut *tx)
    .await?;
    if used_today >= st.max_reviews_per_day as i64 {
        return Err(AdvisorError::DailyCap(st.max_reviews_per_day as u32));
    }
    tx.commit().await?;

    // ---- engine advisors must be listed right now. When none of the chosen
    // advisors can run at all, nothing is called and nothing is stored.
    let needs_engine = chain.iter().any(|m| needs_discovery(m));
    let available = if needs_engine { discover_models(&state.engine).await.map_err(AdvisorError::Engine)? } else { vec![] };
    let runnable = |m: &String| !needs_discovery(m) || available.contains(m);
    if !chain.iter().any(runnable) {
        return Err(AdvisorError::Unavailable(chain[0].clone()));
    }

    let mut context = String::new();
    if let Some(p) = parent.as_ref().filter(|p| p.role == "user") {
        context.push_str(&format!("## The user's request\n\n{}\n\n", clip(&p.content, QUESTION_CHARS)));
    }
    context.push_str(&format!(
        "## The reply under review (model: {})\n\n{}",
        msg.model.as_deref().unwrap_or("unknown"),
        clip(&msg.content, ANSWER_CHARS)
    ));
    let prompt = [ChatMessage::new("system", SYSTEM), ChatMessage::new("user", context)];

    let reviewed = json!({
        "message_id": msg.id,
        "message_created_at": msg.created_at,
        "message_status": msg.status,
        "message_model": msg.model,
        "conversation_id": msg.conversation_id,
        "run_id": run.as_ref().map(|(id, _)| *id),
        "run_status": run.as_ref().map(|(_, s)| s.clone()),
    });
    // ---- try each advisor in order; the first answer wins, every attempt is kept
    let mut attempts: Vec<Value> = vec![];
    let mut calls = 0;
    let mut answered: Option<(String, String)> = None;
    for configured in &chain {
        let m = if configured == "current" { msg.model.as_ref().unwrap_or(configured) } else { configured };
        let result = match crate::roles::classify(m) {
            Err(e) => Err(anyhow::anyhow!(e)),
            Ok(crate::roles::Entry::Cli(target, effort)) => {
                calls += 1;
                let one = format!("{SYSTEM}\n\n{}", prompt[1].content);
                crate::provider_bridge::consult_cli(state, owner, &target, effort.as_deref(), &one, 110_000).await
            }
            Ok(crate::roles::Entry::Api(_)) => {
                calls += 1;
                crate::roles::answer_direct(state, owner, m, SYSTEM, &prompt[1].content, st.max_tokens as u32).await
            }
            Ok(crate::roles::Entry::Current) => Err(anyhow::anyhow!("The reviewed reply has no model")),
            Ok(crate::roles::Entry::Local) => {
                calls += 1;
                match state.engine.default_model().await {
                    Ok(dm) => complete_preemptible(state, &dm, &prompt, st.max_tokens as u32).await,
                    Err(e) => Err(e),
                }
            }
            Ok(crate::roles::Entry::Engine(_)) if !available.contains(m) => Err(anyhow::anyhow!("not in the engine's discovered models right now")),
            Ok(crate::roles::Entry::Engine(_)) => {
                calls += 1;
                complete_preemptible(state, m, &prompt, st.max_tokens as u32).await
            }
        };
        match result {
            Ok(text) if !text.trim().is_empty() => {
                attempts.push(json!({ "model": m, "ok": true }));
                answered = Some((m.clone(), text.trim().to_string()));
                break;
            }
            Ok(_) => attempts.push(json!({ "model": m, "ok": false, "error": "returned no advice" })),
            Err(e) => attempts.push(json!({ "model": m, "ok": false, "error": clip(&format!("{e:#}"), 500) })),
        }
    }
    let bounds = json!({
        "max_output_tokens": st.max_tokens,
        "max_input_chars": QUESTION_CHARS + ANSWER_CHARS,
        "max_reviews_per_day": st.max_reviews_per_day,
        "engine_calls": calls,
    });
    let (model, status, advice, error) = match &answered {
        Some((m, text)) => (m.clone(), "done", text.clone(), None),
        None => {
            let why: Vec<String> = attempts
                .iter()
                .filter_map(|a| Some(format!("{}: {}", a["model"].as_str()?, a["error"].as_str()?)))
                .collect();
            let msg = if chain.len() == 1 { why.join("; ") } else { format!("Every advisor failed. {}", why.join("; ")) };
            (chain.last().cloned().unwrap_or_default(), "failed", String::new(), Some(msg))
        }
    };
    let outcome: anyhow::Result<()> = match &error {
        None => Ok(()),
        Some(e) => Err(anyhow::anyhow!(e.clone())),
    };
    let mut tx = db::tenant_tx(&state.db, owner).await?;
    let row: Review = sqlx::query_as(&format!(
        "INSERT INTO advisor_reviews (id, owner_id, conversation_id, message_id, run_id, model, status, advice, error, reviewed, bounds, attempts)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12) RETURNING {REVIEW_COLS}"
    ))
    .bind(db::new_id())
    .bind(owner)
    .bind(msg.conversation_id)
    .bind(message_id)
    .bind(run.as_ref().map(|(id, _)| *id))
    .bind(&model)
    .bind(status)
    .bind(&advice)
    .bind(&error)
    .bind(&reviewed)
    .bind(&bounds)
    .bind(Value::Array(attempts.clone()))
    .fetch_one(&mut *tx)
    .await?;
    tx.commit().await?;
    state.events.publish(
        owner,
        "advisor.reviewed",
        json!({ "review_id": row.id, "conversation_id": msg.conversation_id, "message_id": message_id, "status": status }),
    );
    match outcome {
        Ok(_) => Ok(row),
        Err(e) => Err(AdvisorError::Engine(e)),
    }
}

#[cfg(test)]
mod tests;
