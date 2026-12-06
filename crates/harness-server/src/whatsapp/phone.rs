//! Burrow phones: an Android phone per account, run by `burrow-phoned` on the
//! phones VM, holding the official WhatsApp app for the account's dedicated
//! number. The person registers the number on the phone's screen through
//! Burrow (screenshots, taps and typing, including the SMS code, which only
//! they enter); Burrow then links to the number as a linked device.
//!
//! WhatsApp drops a linked device whose phone stays offline for about 14
//! days, while the device itself works with the phone off. So phones sleep
//! after a while without use and are woken about once a week.
//!
//! Configured with `HARNESS_PHONES_URL` and `HARNESS_PHONES_TOKEN_FILE`;
//! without them the feature reports itself unavailable.
use std::{sync::OnceLock, time::Duration};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::{
    AppState, db,
    error::{ApiError, ApiResult},
};

/// Wake a sleeping phone when it hasn't been online for this long.
const WAKE_EVERY: Duration = Duration::from_secs(6 * 24 * 3600);
/// Let a phone sleep after this long without use once WhatsApp is linked...
const IDLE_LINKED: Duration = Duration::from_secs(30 * 60);
/// ...or this long while the person is still setting it up.
const IDLE_SETUP: Duration = Duration::from_secs(2 * 3600);
const CHECK_EVERY: Duration = Duration::from_secs(10 * 60);

pub struct PhoneClient {
    base: String,
    token: String,
    http: reqwest::Client,
}

static CLIENT: OnceLock<Option<PhoneClient>> = OnceLock::new();

/// The configured phone service, if any.
pub fn client() -> Option<&'static PhoneClient> {
    CLIENT
        .get_or_init(|| {
            let base = std::env::var("HARNESS_PHONES_URL").ok().filter(|v| !v.trim().is_empty())?;
            let file = std::env::var("HARNESS_PHONES_TOKEN_FILE").ok()?;
            match std::fs::read_to_string(&file) {
                Ok(token) if token.trim().len() >= 32 => Some(PhoneClient::new(&base, token.trim())),
                _ => {
                    tracing::warn!("HARNESS_PHONES_TOKEN_FILE is missing or too short; Burrow phones are off");
                    None
                }
            }
        })
        .as_ref()
}

fn need() -> ApiResult<&'static PhoneClient> {
    client().ok_or_else(|| ApiError::Unsupported("Burrow phones aren't set up on this server".into()))
}

/// What the person can do on the phone's screen. Mirrors burrow-phoned's
/// input; checked here too so nothing else is forwarded.
#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum PhoneInput {
    Tap { x: u32, y: u32 },
    Swipe { x1: u32, y1: u32, x2: u32, y2: u32, #[serde(default, skip_serializing_if = "Option::is_none")] ms: Option<u32> },
    Text { text: String },
    Key { key: String },
}

impl PhoneInput {
    fn check(&self) -> ApiResult<()> {
        let bad = |m: &str| Err(ApiError::BadRequest(m.into()));
        match self {
            PhoneInput::Tap { x, y } if *x > 4000 || *y > 4000 => bad("coordinates are off the screen"),
            PhoneInput::Swipe { x1, y1, x2, y2, .. } if [x1, y1, x2, y2].iter().any(|v| **v > 4000) => bad("coordinates are off the screen"),
            PhoneInput::Text { text } if text.is_empty() || text.chars().count() > 200 => bad("type 1 to 200 characters at a time"),
            PhoneInput::Key { key } if !["back", "home", "enter", "delete", "app_switch"].contains(&key.as_str()) => bad("unknown key"),
            _ => Ok(()),
        }
    }
}

impl PhoneClient {
    pub fn new(base: &str, token: &str) -> Self {
        let http = reqwest::Client::builder().timeout(Duration::from_secs(150)).build().expect("http client");
        Self { base: base.trim_end_matches('/').to_string(), token: token.to_string(), http }
    }

    async fn call(&self, method: reqwest::Method, path: &str, body: Option<Value>) -> ApiResult<reqwest::Response> {
        let mut req = self.http.request(method, format!("{}{path}", self.base)).bearer_auth(&self.token);
        if let Some(body) = body {
            req = req.json(&body);
        }
        let res = req.send().await.map_err(|e| {
            tracing::warn!(error = %e, "phone service unreachable");
            ApiError::Upstream("the phone service didn't respond".into())
        })?;
        let status = res.status();
        if status.is_success() {
            return Ok(res);
        }
        let message = res.json::<Value>().await.ok().and_then(|v| v["error"].as_str().map(str::to_string)).unwrap_or_default();
        Err(match status.as_u16() {
            404 => ApiError::NotFound,
            400 => ApiError::BadRequest(message),
            409 => ApiError::Conflict(message),
            _ => ApiError::Upstream(if message.is_empty() { "the phone didn't respond".into() } else { message }),
        })
    }

    fn path(owner: Uuid) -> String {
        format!("/v1/phones/{owner}")
    }

    pub async fn status(&self, owner: Uuid) -> ApiResult<Option<Value>> {
        match self.call(reqwest::Method::GET, &Self::path(owner), None).await {
            Ok(r) => Ok(Some(r.json().await.map_err(|_| ApiError::Upstream("the phone service sent a bad reply".into()))?)),
            Err(ApiError::NotFound) => Ok(None),
            Err(e) => Err(e),
        }
    }

    pub async fn ensure(&self, owner: Uuid) -> ApiResult<Value> {
        let r = self.call(reqwest::Method::PUT, &Self::path(owner), None).await?;
        r.json().await.map_err(|_| ApiError::Upstream("the phone service sent a bad reply".into()))
    }

    pub async fn stop(&self, owner: Uuid) -> ApiResult<()> {
        self.call(reqwest::Method::POST, &format!("{}/stop", Self::path(owner)), None).await.map(|_| ())
    }

    pub async fn remove(&self, owner: Uuid) -> ApiResult<()> {
        match self.call(reqwest::Method::DELETE, &Self::path(owner), None).await {
            Ok(_) | Err(ApiError::NotFound) => Ok(()),
            Err(e) => Err(e),
        }
    }

    pub async fn screen(&self, owner: Uuid) -> ApiResult<Vec<u8>> {
        let r = self.call(reqwest::Method::GET, &format!("{}/screen", Self::path(owner)), None).await?;
        let bytes = r.bytes().await.map_err(|_| ApiError::Upstream("the phone sent no screenshot".into()))?;
        if !bytes.starts_with(b"\x89PNG") || bytes.len() > 16 * 1024 * 1024 {
            return Err(ApiError::Upstream("the phone sent no screenshot".into()));
        }
        Ok(bytes.to_vec())
    }

    pub async fn input(&self, owner: Uuid, input: &PhoneInput) -> ApiResult<()> {
        input.check()?;
        let body = serde_json::to_value(input).map_err(|e| ApiError::Internal(e.into()))?;
        self.call(reqwest::Method::POST, &format!("{}/input", Self::path(owner)), Some(body)).await.map(|_| ())
    }
}

async fn has_row(st: &AppState, owner: Uuid) -> ApiResult<bool> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let found = sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM whatsapp_phones WHERE owner_id = $1)").bind(owner).fetch_one(&mut *tx).await?;
    tx.commit().await?;
    Ok(found)
}

async fn touch(st: &AppState, owner: Uuid) -> ApiResult<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("UPDATE whatsapp_phones SET last_used_at = now() WHERE owner_id = $1 AND last_used_at < now() - interval '60 seconds'")
        .bind(owner)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(())
}

/// `{available, phone}`: `phone` is null until the person sets one up.
pub async fn status(st: &AppState, owner: Uuid) -> ApiResult<Value> {
    let Some(c) = client() else { return Ok(json!({ "available": false, "phone": null })) };
    let phone = if has_row(st, owner).await? { c.status(owner).await? } else { None };
    Ok(json!({ "available": true, "phone": phone }))
}

/// Create the phone if needed and start it; it installs WhatsApp by itself.
pub async fn setup(st: &AppState, owner: Uuid) -> ApiResult<Value> {
    let c = need()?;
    let phone = c.ensure(owner).await?;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query(
        "INSERT INTO whatsapp_phones (owner_id) VALUES ($1)
         ON CONFLICT (owner_id) DO UPDATE SET last_used_at = now(), last_woken_at = now()",
    )
    .bind(owner)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(json!({ "available": true, "phone": phone }))
}

async fn owned(st: &AppState, owner: Uuid) -> ApiResult<&'static PhoneClient> {
    let c = need()?;
    if !has_row(st, owner).await? {
        return Err(ApiError::NotFound);
    }
    Ok(c)
}

pub async fn stop(st: &AppState, owner: Uuid) -> ApiResult<()> {
    owned(st, owner).await?.stop(owner).await
}

/// Delete the phone and its data (the WhatsApp registration on it).
pub async fn remove(st: &AppState, owner: Uuid) -> ApiResult<()> {
    owned(st, owner).await?.remove(owner).await?;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("DELETE FROM whatsapp_phones WHERE owner_id = $1").bind(owner).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(())
}

pub async fn screen(st: &AppState, owner: Uuid) -> ApiResult<Vec<u8>> {
    let c = owned(st, owner).await?;
    let png = c.screen(owner).await?;
    touch(st, owner).await?;
    Ok(png)
}

pub async fn input(st: &AppState, owner: Uuid, input: &PhoneInput) -> ApiResult<()> {
    input.check()?;
    let c = owned(st, owner).await?;
    c.input(owner, input).await?;
    touch(st, owner).await
}

#[derive(sqlx::FromRow)]
struct Row {
    owner_id: Uuid,
    idle_secs: f64,
    asleep_secs: f64,
    linked: bool,
}

/// Wake phones that have slept about a week and put idle ones to sleep.
pub fn spawn_maintenance(st: AppState) {
    if client().is_none() {
        return;
    }
    tokio::spawn(async move {
        loop {
            tokio::time::sleep(CHECK_EVERY).await;
            if let Err(e) = maintain(&st).await {
                tracing::warn!(error = %e, "phone maintenance failed");
            }
        }
    });
}

async fn maintain(st: &AppState) -> anyhow::Result<()> {
    let Some(c) = client() else { return Ok(()) };
    let mut tx = db::system_tx(&st.db).await?;
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT p.owner_id,
                extract(epoch FROM now() - p.last_used_at)::float8 AS idle_secs,
                extract(epoch FROM now() - p.last_woken_at)::float8 AS asleep_secs,
                coalesce(a.linked_number IS NOT NULL AND a.status IN ('connected', 'disconnected'), false) AS linked
           FROM whatsapp_phones p LEFT JOIN whatsapp_accounts a ON a.owner_id = p.owner_id",
    )
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    for row in rows {
        let owner = row.owner_id;
        if row.asleep_secs > WAKE_EVERY.as_secs_f64() {
            match c.ensure(owner).await {
                Ok(_) => {
                    let mut tx = db::system_tx(&st.db).await?;
                    sqlx::query("UPDATE whatsapp_phones SET last_woken_at = now(), last_used_at = now() WHERE owner_id = $1").bind(owner).execute(&mut *tx).await?;
                    tx.commit().await?;
                    tracing::info!(%owner, "woke WhatsApp phone");
                }
                Err(e) => tracing::warn!(%owner, error = %e, "could not wake WhatsApp phone"),
            }
            continue;
        }
        let idle = if row.linked { IDLE_LINKED } else { IDLE_SETUP };
        if row.idle_secs > idle.as_secs_f64()
            && let Ok(Some(s)) = c.status(owner).await
            && s["state"] == "running"
        {
            match c.stop(owner).await {
                Ok(()) => {
                    let mut tx = db::system_tx(&st.db).await?;
                    // Online until now: the next wake is due a week from here.
                    sqlx::query("UPDATE whatsapp_phones SET last_woken_at = now() WHERE owner_id = $1").bind(owner).execute(&mut *tx).await?;
                    tx.commit().await?;
                }
                Err(e) => tracing::warn!(%owner, error = %e, "could not put WhatsApp phone to sleep"),
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod unit {
    use super::*;

    #[test]
    fn input_is_checked_before_forwarding() {
        let ok: PhoneInput = serde_json::from_str(r#"{"kind":"text","text":"+965 1234"}"#).unwrap();
        assert!(ok.check().is_ok());
        assert!(serde_json::from_str::<PhoneInput>(r#"{"kind":"shell","cmd":"id"}"#).is_err());
        assert!(PhoneInput::Tap { x: 5000, y: 1 }.check().is_err());
        assert!(PhoneInput::Key { key: "power".into() }.check().is_err());
        assert!(PhoneInput::Text { text: String::new() }.check().is_err());
        let s = serde_json::to_value(PhoneInput::Swipe { x1: 1, y1: 2, x2: 3, y2: 4, ms: None }).unwrap();
        assert_eq!(s, json!({"kind":"swipe","x1":1,"y1":2,"x2":3,"y2":4}));
    }

    /// The client against a stand-in for burrow-phoned.
    #[tokio::test]
    async fn client_talks_to_the_phone_service() {
        use axum::{Router, extract::Path, http::{HeaderMap, StatusCode}, routing::{get, post}};
        use std::sync::{Arc, Mutex};
        let seen: Arc<Mutex<Vec<String>>> = Arc::default();
        let ok = |h: &HeaderMap| h.get("authorization").and_then(|v| v.to_str().ok()) == Some("Bearer t0ken-t0ken-t0ken-t0ken-t0ken-t0ken");
        let s1 = seen.clone();
        let app = Router::new()
            .route("/v1/phones/{id}", get(move |Path(id): Path<Uuid>, h: HeaderMap| async move {
                if !ok(&h) { return (StatusCode::UNAUTHORIZED, axum::Json(json!({"error":"unauthorized"}))); }
                if id.is_nil() { (StatusCode::NOT_FOUND, axum::Json(json!({"error":"no phone"}))) } else { (StatusCode::OK, axum::Json(json!({"id": id, "state": "running"}))) }
            }).put(|Path(id): Path<Uuid>| async move {
                if id.as_u128() == 7 { (StatusCode::CONFLICT, axum::Json(json!({"error":"all 3 phones are in use"}))) } else { (StatusCode::OK, axum::Json(json!({"id": id, "state": "running"}))) }
            }))
            .route("/v1/phones/{id}/screen", get(|| async { ([("content-type", "image/png")], b"\x89PNG....".to_vec()) }))
            .route("/v1/phones/{id}/input", post(move |axum::Json(v): axum::Json<Value>| { let s1 = s1.clone(); async move { s1.lock().unwrap().push(v.to_string()); StatusCode::NO_CONTENT } }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });

        let c = PhoneClient::new(&format!("http://{addr}/"), "t0ken-t0ken-t0ken-t0ken-t0ken-t0ken");
        let id = Uuid::from_u128(1);
        assert_eq!(c.status(id).await.unwrap().unwrap()["state"], "running");
        assert!(c.status(Uuid::nil()).await.unwrap().is_none());
        assert!(matches!(c.ensure(Uuid::from_u128(7)).await, Err(ApiError::Conflict(m)) if m.contains("in use")));
        assert!(c.screen(id).await.unwrap().starts_with(b"\x89PNG"));
        c.input(id, &PhoneInput::Key { key: "back".into() }).await.unwrap();
        assert!(c.input(id, &PhoneInput::Tap { x: 9999, y: 0 }).await.is_err());
        assert_eq!(seen.lock().unwrap().as_slice(), [r#"{"key":"back","kind":"key"}"#.to_string()]);

        let wrong = PhoneClient::new(&format!("http://{addr}"), "wrong-wrong-wrong-wrong-wrong-wrong");
        assert!(wrong.status(id).await.is_err());
    }
}
