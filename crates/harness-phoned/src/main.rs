//! burrow-phoned: runs on the phones VM and keeps one Android phone (a
//! redroid container) per Burrow account. Burrow is its only client: every
//! request carries the shared bearer token, and the VM's firewall only lets
//! the Burrow server reach the port.
//!
//! A phone holds the official WhatsApp app for the account's dedicated
//! number. The person registers the number on the phone's screen through
//! Burrow (screenshots plus taps and typing); Burrow then links to it as a
//! WhatsApp linked device. Phones can sleep: linked devices keep working while
//! the phone is off, as long as it comes online about once every two weeks.

mod phones;

use std::{net::SocketAddr, sync::Arc};

use axum::{
    Json, Router,
    body::Body,
    extract::{Path, Request, State},
    http::{StatusCode, header},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use phones::{Config, Input, Phones};
use uuid::Uuid;

struct App {
    token: String,
    phones: Phones,
}

type Shared = Arc<App>;

#[derive(Debug)]
struct Error(StatusCode, String);

impl IntoResponse for Error {
    fn into_response(self) -> Response {
        (self.0, Json(serde_json::json!({ "error": self.1 }))).into_response()
    }
}

impl From<phones::PhoneError> for Error {
    fn from(e: phones::PhoneError) -> Self {
        use phones::PhoneError::*;
        match e {
            NotFound => Error(StatusCode::NOT_FOUND, "no phone for this account".into()),
            Limit(n) => Error(StatusCode::CONFLICT, format!("all {n} phones are in use")),
            BadInput(m) => Error(StatusCode::BAD_REQUEST, m),
            NotReady => Error(StatusCode::CONFLICT, "the phone is still starting".into()),
            Failed(e) => {
                tracing::warn!("phone operation failed: {e:#}");
                Error(StatusCode::BAD_GATEWAY, "the phone did not respond".into())
            }
        }
    }
}

fn same(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

async fn auth(State(app): State<Shared>, req: Request, next: Next) -> Response {
    let ok = req
        .headers()
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .is_some_and(|t| same(t.as_bytes(), app.token.as_bytes()));
    if ok { next.run(req).await } else { Error(StatusCode::UNAUTHORIZED, "unauthorized".into()).into_response() }
}

async fn list(State(app): State<Shared>) -> Result<impl IntoResponse, Error> {
    Ok(Json(serde_json::json!({ "data": app.phones.list().await?, "max": app.phones.max() })))
}
async fn status(State(app): State<Shared>, Path(id): Path<Uuid>) -> Result<impl IntoResponse, Error> {
    Ok(Json(app.phones.status(id).await?))
}
async fn ensure(State(app): State<Shared>, Path(id): Path<Uuid>) -> Result<impl IntoResponse, Error> {
    Ok(Json(app.phones.ensure(id).await?))
}
async fn stop(State(app): State<Shared>, Path(id): Path<Uuid>) -> Result<impl IntoResponse, Error> {
    app.phones.stop(id).await?;
    Ok(StatusCode::NO_CONTENT)
}
async fn remove(State(app): State<Shared>, Path(id): Path<Uuid>) -> Result<impl IntoResponse, Error> {
    app.phones.remove(id).await?;
    Ok(StatusCode::NO_CONTENT)
}
async fn screen(State(app): State<Shared>, Path(id): Path<Uuid>) -> Result<Response, Error> {
    let png = app.phones.screen(id).await?;
    Ok(([(header::CONTENT_TYPE, "image/png"), (header::CACHE_CONTROL, "no-store")], Body::from(png)).into_response())
}
async fn input(State(app): State<Shared>, Path(id): Path<Uuid>, Json(input): Json<Input>) -> Result<impl IntoResponse, Error> {
    app.phones.input(id, input).await?;
    Ok(StatusCode::NO_CONTENT)
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt().with_env_filter(tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into())).init();
    let env = |k: &str, d: &str| std::env::var(k).unwrap_or_else(|_| d.to_string());
    let token_file = env("PHONED_TOKEN_FILE", "/etc/burrow-phoned/token");
    let token = std::fs::read_to_string(&token_file)?.trim().to_string();
    anyhow::ensure!(token.len() >= 32, "the token in {token_file} is too short");
    let config = Config {
        image: env("PHONED_IMAGE", "redroid/redroid:13.0.0-latest"),
        apk: env("PHONED_APK", "/var/lib/burrow-phoned/WhatsApp.apk").into(),
        max: env("PHONED_MAX", "3").parse()?,
        memory: env("PHONED_MEMORY", "2g"),
    };
    let app = Arc::new(App { token, phones: Phones::new(config) });
    let api = Router::new()
        .route("/v1/phones", get(list))
        .route("/v1/phones/{id}", get(status).put(ensure).delete(remove))
        .route("/v1/phones/{id}/stop", post(stop))
        .route("/v1/phones/{id}/screen", get(screen))
        .route("/v1/phones/{id}/input", post(input))
        .layer(middleware::from_fn_with_state(app.clone(), auth))
        .with_state(app);
    let router = Router::new().route("/healthz", get(|| async { "ok" })).merge(api);
    let addr: SocketAddr = env("PHONED_LISTEN", "0.0.0.0:8790").parse()?;
    tracing::info!("burrow-phoned listening on {addr}");
    axum::serve(tokio::net::TcpListener::bind(addr).await?, router).await?;
    Ok(())
}
