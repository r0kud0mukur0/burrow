//! Share to Burrow (see `## Imports` in docs/API.md).

use axum::{
    Json,
    body::Bytes,
    extract::{Path, State},
    http::{HeaderMap, StatusCode},
};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::{
    AppState,
    auth::AuthUser,
    db,
    error::{ApiError, ApiResult},
    imports::{self, NewImport, job, media, stage},
};

fn user_err(e: anyhow::Error) -> ApiError {
    if let Some(sqlx::Error::RowNotFound) = e.downcast_ref::<sqlx::Error>() {
        return ApiError::NotFound;
    }
    ApiError::BadRequest(format!("{e:#}"))
}

pub async fn create(State(st): State<AppState>, u: AuthUser, Json(b): Json<NewImport>) -> ApiResult<(StatusCode, Json<Value>)> {
    let (imp, started) = imports::create(&st, u.user.id, b).await.map_err(user_err)?;
    let v = imports::full(&st, u.user.id, imp.id).await.map_err(ApiError::Internal)?;
    Ok((if started { StatusCode::ACCEPTED } else { StatusCode::OK }, Json(v)))
}

pub async fn list(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let rows: Vec<Value> = sqlx::query_scalar(
        "SELECT jsonb_build_object('id', i.id, 'url', i.url, 'status', i.status, 'stage_note', i.stage_note, 'needs', i.needs,
                'error', i.error, 'title', i.decoded->>'title', 'created_at', i.created_at, 'updated_at', i.updated_at,
                'candidates', (SELECT count(*) FROM import_candidates c WHERE c.import_id = i.id AND c.state NOT IN ('unresolved','dismissed')),
                'waiting', (SELECT count(*) FROM import_candidates c WHERE c.import_id = i.id AND c.state = 'staged'))
         FROM imports i ORDER BY i.created_at DESC LIMIT 50",
    )
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(Json(json!({ "data": rows })))
}

pub async fn get(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    imports::get(&mut tx, id).await?;
    stage::sync_states(&mut tx, id).await?;
    tx.commit().await?;
    Ok(Json(imports::full(&st, u.user.id, id).await.map_err(user_err)?))
}

pub async fn delete(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<StatusCode> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let n = sqlx::query("DELETE FROM imports WHERE id = $1").bind(id).execute(&mut *tx).await?.rows_affected();
    tx.commit().await?;
    if n == 0 { Err(ApiError::NotFound) } else { Ok(StatusCode::NO_CONTENT) }
}

#[derive(Deserialize)]
pub struct InputBody {
    text: Option<String>,
    #[serde(default)]
    media_ids: Vec<Uuid>,
}

pub async fn input(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Json(b): Json<InputBody>) -> ApiResult<(StatusCode, Json<Value>)> {
    job::resume(&st, u.user.id, id, b.text, b.media_ids).await.map_err(user_err)?;
    Ok((StatusCode::ACCEPTED, Json(imports::full(&st, u.user.id, id).await.map_err(user_err)?)))
}

pub async fn retry(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<(StatusCode, Json<Value>)> {
    job::retry(&st, u.user.id, id).await.map_err(user_err)?;
    Ok((StatusCode::ACCEPTED, Json(imports::full(&st, u.user.id, id).await.map_err(user_err)?)))
}

/// Raw upload of one screenshot, video or audio file (`Content-Type` says which).
pub async fn upload_media(State(st): State<AppState>, u: AuthUser, headers: HeaderMap, body: Bytes) -> ApiResult<(StatusCode, Json<Value>)> {
    let mime = headers.get(axum::http::header::CONTENT_TYPE).and_then(|v| v.to_str().ok()).unwrap_or("");
    let id = media::save_upload(&st, u.user.id, mime, &body).await.map_err(user_err)?;
    Ok((StatusCode::CREATED, Json(json!({ "media_id": id }))))
}

async fn candidate_action(st: &AppState, u: &AuthUser, id: Uuid, cid: Uuid, what: &str, req: Option<stage::StageRequest>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let imp = imports::get(&mut tx, id).await?;
    let c = imports::candidate(&mut tx, id, cid).await?;
    let source_url = imp.url.clone().unwrap_or_else(|| "text you shared".into());
    let card = match what {
        "dismiss" => {
            if matches!(c.state.as_str(), "staged" | "approved" | "saved") {
                return Err(ApiError::Conflict("This one is already added or waiting for approval.".into()));
            }
            sqlx::query("UPDATE import_candidates SET state = 'dismissed' WHERE id = $1").bind(cid).execute(&mut *tx).await?;
            None
        }
        "restore" => {
            if c.state != "dismissed" {
                return Err(ApiError::Conflict("Only a dismissed item can be brought back.".into()));
            }
            sqlx::query("UPDATE import_candidates SET state = 'found' WHERE id = $1").bind(cid).execute(&mut *tx).await?;
            None
        }
        "later" | "use" => {
            // An added skill set aside (archived), or a saved one put back to work.
            let (from, to, flag) = if what == "later" { ("approved", "saved", "archive") } else { ("saved", "approved", "restore") };
            if c.kind != "skill" || c.state != from {
                return Err(ApiError::Conflict(if what == "later" { "Only an added skill can be saved for later.".into() } else { "Only a skill saved for later can be put to use.".into() }));
            }
            let name: Option<String> = match c.card_id {
                Some(card) => sqlx::query_scalar("SELECT skill_name FROM learning_events WHERE id = $1").bind(card).fetch_optional(&mut *tx).await?.flatten(),
                None => None,
            };
            let name = name.unwrap_or_else(|| crate::learning::skills::slugify(&c.name));
            let skill = crate::learning::skills::get_by_name(&mut tx, &name)
                .await?
                .ok_or_else(|| ApiError::Conflict("That skill is no longer in your Library.".into()))?;
            crate::learning::skills::set_flag(&mut tx, u.user.id, &skill, &crate::learning::skills::Actor::user(), flag).await.map_err(user_err)?;
            sqlx::query("UPDATE import_candidates SET state = $2, target = $3 WHERE id = $1")
                .bind(cid)
                .bind(to)
                .bind(if what == "later" { "later" } else { "library" })
                .execute(&mut *tx)
                .await?;
            None
        }
        "accept" => {
            let req = req.ok_or_else(|| ApiError::BadRequest("target is required".into()))?;
            if c.report().verdict() != imports::repo_scan::Verdict::Clean {
                return Err(ApiError::Conflict("The scan flagged this one. Review the details and approve it from its card.".into()));
            }
            Some(stage::accept(&mut tx, u.user.id, &source_url, &c, &req).await.map_err(user_err)?)
        }
        _ => {
            let req = req.ok_or_else(|| ApiError::BadRequest("target is required".into()))?;
            Some(stage::stage(&mut tx, u.user.id, &source_url, &c, &req).await.map_err(user_err)?)
        }
    };
    tx.commit().await?;
    if let Some(card) = &card {
        st.learning.publish(u.user.id, if card.status == "pending" { "learning.learned" } else { "learning.updated" }, json!(card));
    }
    imports::publish(st, u.user.id, id).await;
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let c = imports::candidate(&mut tx, id, cid).await?;
    tx.commit().await?;
    Ok(Json(json!({ "candidate": c.view(), "card": card })))
}

pub async fn stage_candidate(State(st): State<AppState>, u: AuthUser, Path((id, cid)): Path<(Uuid, Uuid)>, Json(b): Json<stage::StageRequest>) -> ApiResult<Json<Value>> {
    candidate_action(&st, &u, id, cid, "stage", Some(b)).await
}

pub async fn accept_candidate(State(st): State<AppState>, u: AuthUser, headers: axum::http::HeaderMap, Path((id, cid)): Path<(Uuid, Uuid)>, Json(b): Json<stage::StageRequest>) -> ApiResult<Json<Value>> {
    if imports::from_cli(&headers) {
        return Err(ApiError::Forbidden("Add imports in the Burrow app; the CLI can only stage them.".into()));
    }
    candidate_action(&st, &u, id, cid, "accept", Some(b)).await
}

pub async fn restore_candidate(State(st): State<AppState>, u: AuthUser, Path((id, cid)): Path<(Uuid, Uuid)>) -> ApiResult<Json<Value>> {
    candidate_action(&st, &u, id, cid, "restore", None).await
}

/// Set an added skill aside: archived, so no chat uses it.
pub async fn later_candidate(State(st): State<AppState>, u: AuthUser, Path((id, cid)): Path<(Uuid, Uuid)>) -> ApiResult<Json<Value>> {
    candidate_action(&st, &u, id, cid, "later", None).await
}

/// Put a skill saved for later back to work in every chat. App only, like approving.
pub async fn use_candidate(State(st): State<AppState>, u: AuthUser, headers: axum::http::HeaderMap, Path((id, cid)): Path<(Uuid, Uuid)>) -> ApiResult<Json<Value>> {
    if imports::from_cli(&headers) {
        return Err(ApiError::Forbidden("Turn skills on in the Burrow app; the CLI can't.".into()));
    }
    candidate_action(&st, &u, id, cid, "use", None).await
}

pub async fn dismiss_candidate(State(st): State<AppState>, u: AuthUser, Path((id, cid)): Path<(Uuid, Uuid)>) -> ApiResult<Json<Value>> {
    candidate_action(&st, &u, id, cid, "dismiss", None).await
}
