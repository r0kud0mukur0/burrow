//! In-app feedback: what a person wrote about the app, the page or screen it was
//! about, an optional selected section and attached pictures.
//!
//! Authors write and read their own rows under RLS (`tenant_tx`). Admin reads
//! and status changes run in a system transaction, opened only by handlers that
//! took an [`crate::auth::AdminUser`]. Pictures are ids of the author's own image
//! files (`files`), so they live in the normal upload storage.

use std::sync::LazyLock;

use chrono::{DateTime, Utc};
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::{FromRow, PgPool};
use uuid::Uuid;

use crate::{
    db::{self, Tx},
    error::{ApiError, ApiResult},
};

pub const MAX_MESSAGE: usize = 8000;
pub const MAX_PAGE: usize = 2000;
pub const MAX_VERSION: usize = 100;
pub const MAX_SELECTOR: usize = 1000;
pub const MAX_SECTION_TEXT: usize = 2000;
pub const MAX_SECTION_HTML: usize = 4000;
pub const MAX_IMAGES: usize = 6;
pub const MAX_NOTE: usize = 4000;
pub const STATUSES: [&str; 3] = ["new", "seen", "resolved"];
const CLIENTS: [&str; 3] = ["web", "ios", "cli"];

/// The selected part of the page, as sent by a client.
#[derive(Debug, Clone, Default, Deserialize, Serialize, PartialEq)]
pub struct Section {
    #[serde(default)]
    pub selector: String,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub html: String,
    #[serde(default)]
    pub rect: Option<Value>,
}

/// `POST /v1/feedback` body.
#[derive(Debug, Default, Deserialize)]
pub struct FeedbackIn {
    #[serde(default)]
    pub message: String,
    #[serde(default)]
    pub page: String,
    #[serde(default)]
    pub client: Option<String>,
    #[serde(default)]
    pub app_version: String,
    #[serde(default)]
    pub viewport: Option<Value>,
    #[serde(default)]
    pub section: Option<Section>,
    #[serde(default)]
    pub image_ids: Vec<Uuid>,
}

/// A checked, trimmed and clipped [`FeedbackIn`].
#[derive(Debug, Clone, PartialEq)]
pub struct NewFeedback {
    pub message: String,
    pub page: String,
    pub client: String,
    pub app_version: String,
    pub viewport: Option<Value>,
    pub section: Option<Section>,
    pub image_ids: Vec<Uuid>,
}

/// The first `max` characters of `s` (never splits a character).
pub fn clip(s: &str, max: usize) -> String {
    match s.char_indices().nth(max) {
        Some((i, _)) => s[..i].to_string(),
        None => s.to_string(),
    }
}

/// Elements whose whole content goes, up to their closing tag (or the end of
/// the snippet when it was cut off). The regex crate has no backreferences, so
/// each tag gets its own alternative.
static SCRIPTISH: LazyLock<Regex> = LazyLock::new(|| {
    let alts: Vec<String> = ["script", "style", "iframe", "object", "embed", "noscript", "template"]
        .iter()
        .map(|t| format!(r"<{t}\b.*?(?:</\s*{t}\s*>|$)"))
        .collect();
    Regex::new(&format!("(?is){}", alts.join("|"))).unwrap()
});
static OPEN_SCRIPTISH: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)<\s*/?\s*(script|iframe|object|embed)\b[^>]*>?").unwrap());
static HANDLER: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"(?i)[\s/]+on[a-z0-9_:-]*\s*=\s*("[^"]*"|'[^']*'|[^\s>]*)"#).unwrap());
static JS_URL: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)(javascript|vbscript)\s*:").unwrap());
static WS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[ \t\r\n]+").unwrap());

/// An outerHTML snippet with scripts, embedded documents, inline handlers and
/// `javascript:` URLs removed, clipped to [`MAX_SECTION_HTML`]. Stored and shown
/// as text only; this is defence in depth, not an HTML sanitiser for rendering.
pub fn sanitize_html(html: &str) -> String {
    // Clip generously first so the regexes never run over huge input.
    let s = clip(html, MAX_SECTION_HTML * 4);
    let s = SCRIPTISH.replace_all(&s, "");
    let s = OPEN_SCRIPTISH.replace_all(&s, "");
    let s = HANDLER.replace_all(&s, "");
    let s = JS_URL.replace_all(&s, "blocked:");
    clip(WS.replace_all(s.trim(), " ").as_ref(), MAX_SECTION_HTML)
}

/// A JSON object of at most `max_keys` numbers (viewport size, bounding rect).
fn numeric_object(v: Option<Value>, what: &str, max_keys: usize) -> Result<Option<Value>, String> {
    match v {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Object(map)) => {
            if map.len() > max_keys {
                return Err(format!("{what} has too many fields (at most {max_keys})"));
            }
            for (k, v) in &map {
                if k.len() > 32 || !v.is_number() {
                    return Err(format!("{what} must hold only numbers"));
                }
            }
            Ok(Some(Value::Object(map)))
        }
        Some(_) => Err(format!("{what} must be an object")),
    }
}

impl FeedbackIn {
    /// Check sizes and shapes. Text fields are trimmed; the section's text and
    /// HTML are clipped (they are excerpts), everything else that is too long is
    /// refused.
    pub fn validate(self) -> Result<NewFeedback, String> {
        let message = self.message.trim().to_string();
        if message.is_empty() {
            return Err("write a message".into());
        }
        if message.chars().count() > MAX_MESSAGE {
            return Err(format!("the message is too long (at most {MAX_MESSAGE} characters)"));
        }
        let page = self.page.trim().to_string();
        if page.chars().count() > MAX_PAGE {
            return Err(format!("page is too long (at most {MAX_PAGE} characters)"));
        }
        let client = self.client.as_deref().map(str::trim).filter(|c| !c.is_empty()).unwrap_or("web").to_ascii_lowercase();
        if !CLIENTS.contains(&client.as_str()) {
            return Err("client must be web, ios or cli".into());
        }
        let app_version = self.app_version.trim().to_string();
        if app_version.chars().count() > MAX_VERSION {
            return Err(format!("app_version is too long (at most {MAX_VERSION} characters)"));
        }
        let viewport = numeric_object(self.viewport, "viewport", 8)?;
        let section = match self.section {
            None => None,
            Some(s) => {
                let selector = s.selector.trim().to_string();
                let text = clip(WS.replace_all(s.text.trim(), " ").as_ref(), MAX_SECTION_TEXT);
                let html = sanitize_html(&s.html);
                let rect = numeric_object(s.rect, "section.rect", 8)?;
                if selector.chars().count() > MAX_SELECTOR {
                    return Err(format!("section.selector is too long (at most {MAX_SELECTOR} characters)"));
                }
                if selector.is_empty() && text.is_empty() && html.is_empty() {
                    None
                } else {
                    Some(Section { selector, text, html, rect })
                }
            }
        };
        let mut image_ids = Vec::new();
        for id in self.image_ids {
            if !image_ids.contains(&id) {
                image_ids.push(id);
            }
        }
        if image_ids.len() > MAX_IMAGES {
            return Err(format!("attach at most {MAX_IMAGES} pictures"));
        }
        Ok(NewFeedback { message, page, client, app_version, viewport, section, image_ids })
    }
}

/// `PATCH /v1/admin/feedback/{id}` body.
#[derive(Debug, Default, Deserialize)]
pub struct FeedbackPatch {
    pub status: Option<String>,
    pub admin_note: Option<String>,
}

impl FeedbackPatch {
    pub fn validate(&self) -> Result<(), String> {
        if self.status.is_none() && self.admin_note.is_none() {
            return Err("nothing to change: send status or admin_note".into());
        }
        if let Some(s) = &self.status
            && !STATUSES.contains(&s.as_str())
        {
            return Err("status must be new, seen or resolved".into());
        }
        if let Some(n) = &self.admin_note
            && n.chars().count() > MAX_NOTE
        {
            return Err(format!("admin_note is too long (at most {MAX_NOTE} characters)"));
        }
        Ok(())
    }
}

#[derive(Debug, Clone, FromRow)]
pub struct Row {
    pub id: Uuid,
    pub owner_id: Uuid,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub message: String,
    pub page: String,
    pub client: String,
    pub app_version: String,
    pub viewport: Option<Value>,
    pub section_selector: Option<String>,
    pub section_text: Option<String>,
    pub section_html: Option<String>,
    pub section_rect: Option<Value>,
    pub image_ids: Vec<Uuid>,
    pub status: String,
    pub admin_note: String,
    pub author_email: Option<String>,
    pub author_name: Option<String>,
}

/// `users` carries no RLS, so the author's name and email come along in both
/// tenant and system transactions.
const SELECT: &str = "SELECT f.id, f.owner_id, f.created_at, f.updated_at, f.message, f.page, f.client, f.app_version,
       f.viewport, f.section_selector, f.section_text, f.section_html, f.section_rect, f.image_ids, f.status,
       f.admin_note, u.email AS author_email, u.name AS author_name
  FROM feedback f LEFT JOIN users u ON u.id = f.owner_id";

#[derive(Debug, Clone, FromRow)]
pub struct Image {
    pub id: Uuid,
    pub name: String,
    pub mime: String,
    pub size_bytes: i64,
}

/// Who is looking decides where picture links point.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum View {
    Author,
    Admin,
}

impl Row {
    pub fn to_json(&self, images: &[Image], view: View) -> Value {
        let section = (self.section_selector.is_some() || self.section_text.is_some() || self.section_html.is_some()).then(|| {
            json!({
                "selector": self.section_selector.clone().unwrap_or_default(),
                "text": self.section_text.clone().unwrap_or_default(),
                "html": self.section_html.clone().unwrap_or_default(),
                "rect": self.section_rect,
            })
        });
        let images: Vec<Value> = self
            .image_ids
            .iter()
            .map(|fid| {
                let info = images.iter().find(|i| i.id == *fid);
                let url = match view {
                    View::Author => format!("/v1/files/{fid}/content"),
                    View::Admin => format!("/v1/admin/feedback/{}/images/{fid}", self.id),
                };
                json!({
                    "id": fid,
                    "name": info.map(|i| i.name.as_str()),
                    "mime": info.map(|i| i.mime.as_str()),
                    "size_bytes": info.map(|i| i.size_bytes),
                    "missing": info.is_none(),
                    "url": url,
                })
            })
            .collect();
        let mut v = json!({
            "id": self.id,
            "created_at": self.created_at,
            "updated_at": self.updated_at,
            "message": self.message,
            "page": self.page,
            "client": self.client,
            "app_version": self.app_version,
            "viewport": self.viewport,
            "section": section,
            "image_ids": self.image_ids,
            "images": images,
            "status": self.status,
            "admin_note": self.admin_note,
        });
        if view == View::Admin {
            v["author"] = json!({ "id": self.owner_id, "email": self.author_email, "name": self.author_name });
        }
        v
    }
}

async fn images(tx: &mut Tx, rows: &[Row]) -> sqlx::Result<Vec<Image>> {
    let ids: Vec<Uuid> = rows.iter().flat_map(|r| r.image_ids.iter().copied()).collect();
    if ids.is_empty() {
        return Ok(vec![]);
    }
    sqlx::query_as("SELECT id, name, mime, size_bytes FROM files WHERE id = ANY($1)").bind(&ids).fetch_all(&mut **tx).await
}

fn render(rows: &[Row], imgs: &[Image], view: View) -> Vec<Value> {
    rows.iter().map(|r| r.to_json(imgs, view)).collect()
}

/// Save new feedback as `owner`. Every picture must be one of the author's own image files.
pub async fn create(db: &PgPool, owner: Uuid, f: NewFeedback) -> ApiResult<Value> {
    let mut tx = db::tenant_tx(db, owner).await?;
    if !f.image_ids.is_empty() {
        let ok: i64 = sqlx::query_scalar("SELECT count(*) FROM files WHERE id = ANY($1) AND owner_id = $2 AND kind = 'image'")
            .bind(&f.image_ids)
            .bind(owner)
            .fetch_one(&mut *tx)
            .await?;
        if ok as usize != f.image_ids.len() {
            return Err(ApiError::BadRequest("image_ids must be images you uploaded".into()));
        }
    }
    let s = f.section.unwrap_or_default();
    let has_section = !(s.selector.is_empty() && s.text.is_empty() && s.html.is_empty());
    let id = db::new_id();
    sqlx::query(
        "INSERT INTO feedback (id, owner_id, message, page, client, app_version, viewport,
                               section_selector, section_text, section_html, section_rect, image_ids)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)",
    )
    .bind(id)
    .bind(owner)
    .bind(&f.message)
    .bind(&f.page)
    .bind(&f.client)
    .bind(&f.app_version)
    .bind(&f.viewport)
    .bind(has_section.then_some(&s.selector))
    .bind(has_section.then_some(&s.text))
    .bind(has_section.then_some(&s.html))
    .bind(if has_section { s.rect.clone() } else { None })
    .bind(&f.image_ids)
    .execute(&mut *tx)
    .await?;
    let row: Row = sqlx::query_as(&format!("{SELECT} WHERE f.id = $1")).bind(id).fetch_one(&mut *tx).await?;
    let imgs = images(&mut tx, std::slice::from_ref(&row)).await?;
    tx.commit().await?;
    Ok(row.to_json(&imgs, View::Author))
}

/// The author's own feedback, newest first.
pub async fn list_mine(db: &PgPool, owner: Uuid, limit: i64) -> ApiResult<Vec<Value>> {
    let mut tx = db::tenant_tx(db, owner).await?;
    let rows: Vec<Row> = sqlx::query_as(&format!("{SELECT} WHERE f.owner_id = $1 ORDER BY f.created_at DESC, f.id DESC LIMIT $2"))
        .bind(owner)
        .bind(limit)
        .fetch_all(&mut *tx)
        .await?;
    let imgs = images(&mut tx, &rows).await?;
    tx.commit().await?;
    Ok(render(&rows, &imgs, View::Author))
}

/// Every person's feedback, newest first (admin handlers only).
pub async fn admin_list(db: &PgPool, status: Option<&str>, limit: i64, before: Option<DateTime<Utc>>) -> ApiResult<Vec<Value>> {
    let mut tx = db::system_tx(db).await?;
    let rows: Vec<Row> = sqlx::query_as(&format!(
        "{SELECT} WHERE ($1::text IS NULL OR f.status = $1) AND ($2::timestamptz IS NULL OR f.created_at < $2)
          ORDER BY f.created_at DESC, f.id DESC LIMIT $3"
    ))
    .bind(status)
    .bind(before)
    .bind(limit)
    .fetch_all(&mut *tx)
    .await?;
    let imgs = images(&mut tx, &rows).await?;
    tx.commit().await?;
    Ok(render(&rows, &imgs, View::Admin))
}

/// Counts by status, for the admin list header.
pub async fn admin_counts(db: &PgPool) -> ApiResult<Value> {
    let mut tx = db::system_tx(db).await?;
    let rows: Vec<(String, i64)> = sqlx::query_as("SELECT status, count(*) FROM feedback GROUP BY status").fetch_all(&mut *tx).await?;
    tx.commit().await?;
    let mut v = json!({ "new": 0, "seen": 0, "resolved": 0 });
    for (s, n) in rows {
        v[s] = json!(n);
    }
    Ok(v)
}

pub async fn admin_get(db: &PgPool, id: Uuid) -> ApiResult<Value> {
    let mut tx = db::system_tx(db).await?;
    let row: Row = sqlx::query_as(&format!("{SELECT} WHERE f.id = $1")).bind(id).fetch_one(&mut *tx).await?;
    let imgs = images(&mut tx, std::slice::from_ref(&row)).await?;
    tx.commit().await?;
    Ok(row.to_json(&imgs, View::Admin))
}

/// The author and picture ids of one feedback item (admin picture downloads).
pub async fn admin_owner_and_images(db: &PgPool, id: Uuid) -> ApiResult<(Uuid, Vec<Uuid>)> {
    let mut tx = db::system_tx(db).await?;
    let r: (Uuid, Vec<Uuid>) =
        sqlx::query_as("SELECT owner_id, image_ids FROM feedback WHERE id = $1").bind(id).fetch_one(&mut *tx).await?;
    tx.commit().await?;
    Ok(r)
}

pub async fn admin_update(db: &PgPool, id: Uuid, p: &FeedbackPatch) -> ApiResult<Value> {
    let mut tx = db::system_tx(db).await?;
    let n = sqlx::query(
        "UPDATE feedback SET status = COALESCE($2, status), admin_note = COALESCE($3, admin_note), updated_at = now()
          WHERE id = $1",
    )
    .bind(id)
    .bind(p.status.as_deref())
    .bind(p.admin_note.as_deref().map(str::trim))
    .execute(&mut *tx)
    .await?
    .rows_affected();
    if n == 0 {
        return Err(ApiError::NotFound);
    }
    let row: Row = sqlx::query_as(&format!("{SELECT} WHERE f.id = $1")).bind(id).fetch_one(&mut *tx).await?;
    let imgs = images(&mut tx, std::slice::from_ref(&row)).await?;
    tx.commit().await?;
    Ok(row.to_json(&imgs, View::Admin))
}

#[cfg(test)]
mod tests;
