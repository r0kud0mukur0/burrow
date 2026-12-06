//! WhatsApp channel endpoints under `/v1/whatsapp` (see `crate::whatsapp`).
//! Responses never include the sealed device session.

use axum::{
    Json,
    extract::{Path, State},
    http::{StatusCode, header},
    response::IntoResponse,
};
use serde::Deserialize;
use serde_json::Value;
use uuid::Uuid;

use crate::{AppState, auth::AuthUser, error::ApiResult, whatsapp};

pub async fn status(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::status(&st, u.user.id).await?))
}

#[derive(Deserialize, Default)]
pub struct LinkIn {
    /// Link by pairing code: the WhatsApp number to link (with country code).
    #[serde(default)]
    phone: Option<String>,
}

pub async fn link(State(st): State<AppState>, u: AuthUser, body: Option<Json<LinkIn>>) -> ApiResult<Json<Value>> {
    let body = body.map(|Json(b)| b).unwrap_or_default();
    Ok(Json(whatsapp::link(&st, u.user.id, body.phone.as_deref()).await?))
}

pub async fn unlink(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::unlink(&st, u.user.id).await?))
}

pub async fn settings(State(st): State<AppState>, u: AuthUser, Json(body): Json<whatsapp::SettingsIn>) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::update_settings(&st, u.user.id, body).await?))
}

pub async fn test(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::send_test(&st, u.user.id).await?))
}

#[derive(Deserialize)]
pub struct OwnerIn {
    number: String,
}

pub async fn add_owner(State(st): State<AppState>, u: AuthUser, Json(body): Json<OwnerIn>) -> ApiResult<(StatusCode, Json<Value>)> {
    Ok((StatusCode::CREATED, Json(whatsapp::add_owner(&st, u.user.id, &body.number).await?)))
}

#[derive(Deserialize)]
pub struct VerifyIn {
    code: String,
}

pub async fn verify_owner(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Json(body): Json<VerifyIn>) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::verify_owner(&st, u.user.id, id, &body.code).await?))
}

pub async fn resend_code(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<StatusCode> {
    whatsapp::resend_code(&st, u.user.id, id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn remove_owner(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<StatusCode> {
    whatsapp::remove_owner(&st, u.user.id, id).await?;
    Ok(StatusCode::NO_CONTENT)
}

// Burrow phone: the Android phone that holds the account's WhatsApp number.

pub async fn phone_status(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::phone::status(&st, u.user.id).await?))
}

pub async fn phone_setup(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    Ok(Json(whatsapp::phone::setup(&st, u.user.id).await?))
}

pub async fn phone_stop(State(st): State<AppState>, u: AuthUser) -> ApiResult<StatusCode> {
    whatsapp::phone::stop(&st, u.user.id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn phone_remove(State(st): State<AppState>, u: AuthUser) -> ApiResult<StatusCode> {
    whatsapp::phone::remove(&st, u.user.id).await?;
    Ok(StatusCode::NO_CONTENT)
}

pub async fn phone_screen(State(st): State<AppState>, u: AuthUser) -> ApiResult<impl IntoResponse> {
    let png = whatsapp::phone::screen(&st, u.user.id).await?;
    Ok(([(header::CONTENT_TYPE, "image/png"), (header::CACHE_CONTROL, "no-store")], png))
}

pub async fn phone_input(State(st): State<AppState>, u: AuthUser, Json(body): Json<whatsapp::phone::PhoneInput>) -> ApiResult<StatusCode> {
    whatsapp::phone::input(&st, u.user.id, &body).await?;
    Ok(StatusCode::NO_CONTENT)
}
