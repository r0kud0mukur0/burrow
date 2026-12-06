//! In-app feedback: `POST /v1/feedback`, `GET /v1/feedback/mine` and the admin
//! list, detail, picture and status endpoints under `/v1/admin/feedback`.

use axum::{
    Json,
    extract::{Path, Query, State},
    http::StatusCode,
    response::Response,
};
use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::{
    AppState,
    auth::{AdminUser, AuthUser},
    error::{ApiError, ApiResult},
    feedback::{self, FeedbackIn, FeedbackPatch, STATUSES},
};

pub async fn create(State(st): State<AppState>, u: AuthUser, Json(body): Json<FeedbackIn>) -> ApiResult<(StatusCode, Json<Value>)> {
    let f = body.validate().map_err(ApiError::BadRequest)?;
    let v = feedback::create(&st.db, u.user.id, f).await?;
    Ok((StatusCode::CREATED, Json(v)))
}

#[derive(Deserialize)]
pub struct MineQuery {
    limit: Option<i64>,
}

pub async fn mine(State(st): State<AppState>, u: AuthUser, Query(q): Query<MineQuery>) -> ApiResult<Json<Value>> {
    let limit = q.limit.unwrap_or(100).clamp(1, 500);
    Ok(Json(json!({ "data": feedback::list_mine(&st.db, u.user.id, limit).await? })))
}

#[derive(Deserialize)]
pub struct AdminQuery {
    status: Option<String>,
    limit: Option<i64>,
    before: Option<DateTime<Utc>>,
}

pub async fn admin_list(State(st): State<AppState>, _a: AdminUser, Query(q): Query<AdminQuery>) -> ApiResult<Json<Value>> {
    let status = q.status.as_deref().map(str::trim).filter(|s| !s.is_empty() && *s != "all");
    if let Some(s) = status
        && !STATUSES.contains(&s)
    {
        return Err(ApiError::BadRequest("status must be new, seen, resolved or all".into()));
    }
    let limit = q.limit.unwrap_or(100).clamp(1, 500);
    let data = feedback::admin_list(&st.db, status, limit, q.before).await?;
    let next = (data.len() as i64 == limit).then(|| data.last().map(|f| f["created_at"].clone())).flatten();
    Ok(Json(json!({ "data": data, "counts": feedback::admin_counts(&st.db).await?, "next_before": next })))
}

pub async fn admin_get(State(st): State<AppState>, _a: AdminUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    Ok(Json(feedback::admin_get(&st.db, id).await?))
}

pub async fn admin_patch(
    State(st): State<AppState>,
    _a: AdminUser,
    Path(id): Path<Uuid>,
    Json(body): Json<FeedbackPatch>,
) -> ApiResult<Json<Value>> {
    body.validate().map_err(ApiError::BadRequest)?;
    Ok(Json(feedback::admin_update(&st.db, id, &body).await?))
}

/// One attached picture, read as its author (it must be listed on this feedback).
pub async fn admin_image(State(st): State<AppState>, _a: AdminUser, Path((id, file_id)): Path<(Uuid, Uuid)>) -> ApiResult<Response> {
    let (owner, images) = feedback::admin_owner_and_images(&st.db, id).await?;
    if !images.contains(&file_id) {
        return Err(ApiError::NotFound);
    }
    let rag = st.rag.as_ref().ok_or(ApiError::NotFound)?;
    let (info, bytes) = rag.read_blob(owner, file_id).await?.ok_or(ApiError::NotFound)?;
    if info.owner_id != owner {
        return Err(ApiError::NotFound);
    }
    Ok(super::files::file_response(&info, bytes))
}
