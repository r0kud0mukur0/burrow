//! `/v1/models` (what the model pickers offer) and the admin "models offered" list.

use axum::{
    Json,
    extract::{Query, State},
};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    AppState,
    auth::{AdminUser, AuthUser},
    db,
    error::{ApiError, ApiResult},
    model_catalog,
    settings::{self, ModelsOffered},
};

#[derive(Deserialize)]
pub struct ModelsQuery {
    /// `1`/`true`: every model the engine lists ("More models…").
    all: Option<String>,
}

/// The offered models (or a short automatic list), each with `id`, `name`,
/// `provider`, `group` and `efforts`, plus the `default` model for new chats.
/// `data[].id` and `default` keep the shape older clients decode.
pub async fn models(State(st): State<AppState>, u: AuthUser, Query(q): Query<ModelsQuery>) -> ApiResult<Json<Value>> {
    let all = matches!(q.all.as_deref(), Some("1" | "true" | "yes"));
    let offered = settings::models_offered(&st.db).await?;
    // Claude and Codex run on the user's own sign-in in their workspace runtime,
    // so they stay on offer while the engine is down.
    let cli = st.cfg.tools_enabled && crate::sandbox_cfg::sandbox_allowed(&st, &u.user).await;
    // Cloud models from the user's own API connections answer without the engine too.
    let cloud = crate::cloud_api::picker_entries(&st, u.user.id).await;
    let subscriptions = if cli {
        crate::provider_auth::available_chat_entries(&st, &u).await.unwrap_or_else(|e| {
            tracing::warn!("checking subscription sign-ins: {e}");
            vec![]
        })
    } else { vec![] };
    let account = !subscriptions.is_empty() || !cloud.is_empty();
    // With a configured list (or the CLI models) the picker still works while the engine is unreachable.
    let mut engine_down = None;
    let provider = match st.engine.models().await {
        Ok(v) => v,
        Err(e) if !account && (all || offered.models.is_empty()) => return Err(ApiError::Upstream(e.to_string())),
        Err(e) => {
            tracing::warn!("listing engine models: {e}");
            engine_down = Some("Your local model isn't reachable right now.");
            json!({ "data": [] })
        }
    };
    let engine_default = st.engine.default_model().await.ok();
    let recent = if offered.models.is_empty() && !all { recent_models(&st, &u).await? } else { vec![] };
    let (mut data, source) = model_catalog::build(&provider, &offered, engine_default.as_deref(), &recent, all);
    if engine_down.is_some() {
        // Only offer what can answer now.
        data.clear();
    }
    let mut default = model_catalog::pick_default(&data, engine_default.as_deref(), source);
    if default.is_none() || engine_down.is_some() {
        default = subscriptions.first().and_then(|m| m["id"].as_str()).map(str::to_string);
    }
    data.extend(subscriptions);
    if default.is_none() && !cloud.is_empty() {
        default = cloud[0]["id"].as_str().map(str::to_string);
    }
    data.extend(cloud);
    Ok(Json(json!({ "object": "list", "data": data, "default": default, "source": source.as_str(), "engine_error": engine_down })))
}

/// Models this user's most recently updated chats use.
async fn recent_models(st: &AppState, u: &AuthUser) -> ApiResult<Vec<String>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let rows: Vec<String> = sqlx::query_scalar(
        "SELECT model FROM conversations WHERE owner_id = $1 AND deleted_at IS NULL AND model <> ''
         GROUP BY model ORDER BY max(updated_at) DESC LIMIT $2",
    )
    .bind(u.user.id)
    .bind(model_catalog::AUTO_LIMIT as i64)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(rows)
}

pub async fn admin_get_models(State(st): State<AppState>, _a: AdminUser) -> ApiResult<Json<Value>> {
    Ok(Json(json!(settings::models_offered(&st.db).await?)))
}

/// Replace the list; an empty list goes back to the automatic one.
pub async fn admin_put_models(State(st): State<AppState>, AdminUser(a): AdminUser, Json(b): Json<ModelsOffered>) -> ApiResult<Json<Value>> {
    let s = b.normalized().map_err(ApiError::BadRequest)?;
    settings::set_models_offered(&st.db, a.user.id, &s).await?;
    Ok(Json(json!(s)))
}
