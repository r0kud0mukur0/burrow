//! The per-user inbox: job results and notices. Each new item is also pushed
//! to the user's iPhones when APNs is configured.

use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::json;
use sqlx::FromRow;
use uuid::Uuid;

use super::apns::{self, Delivery};
use crate::{
    AppState,
    db::{self, Tx, new_id},
};

#[derive(Debug, Clone, Serialize, FromRow)]
pub struct InboxItem {
    pub id: Uuid,
    pub kind: String,
    pub title: String,
    pub body: String,
    pub conversation_id: Option<Uuid>,
    pub run_id: Option<Uuid>,
    pub schedule_id: Option<Uuid>,
    pub import_id: Option<Uuid>,
    pub read_at: Option<DateTime<Utc>>,
    pub created_at: DateTime<Utc>,
}

const COLS: &str = "id, kind, title, body, conversation_id, run_id, schedule_id, import_id, read_at, created_at";

pub struct NewItem<'a> {
    pub kind: &'a str,
    pub title: &'a str,
    pub body: &'a str,
    pub conversation_id: Option<Uuid>,
    pub run_id: Option<Uuid>,
    pub schedule_id: Option<Uuid>,
    pub import_id: Option<Uuid>,
}

pub async fn insert(tx: &mut Tx, owner: Uuid, n: &NewItem<'_>) -> sqlx::Result<InboxItem> {
    sqlx::query_as(&format!(
        "INSERT INTO inbox_items (id, owner_id, kind, title, body, conversation_id, run_id, schedule_id, import_id)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9) RETURNING {COLS}"
    ))
    .bind(new_id())
    .bind(owner)
    .bind(n.kind)
    .bind(n.title)
    .bind(n.body)
    .bind(n.conversation_id)
    .bind(n.run_id)
    .bind(n.schedule_id)
    .bind(n.import_id)
    .fetch_one(&mut **tx)
    .await
}

pub async fn list(tx: &mut Tx, unread_only: bool, before: Option<DateTime<Utc>>, limit: i64) -> sqlx::Result<Vec<InboxItem>> {
    sqlx::query_as(&format!(
        "SELECT {COLS} FROM inbox_items
         WHERE ($1 = false OR read_at IS NULL) AND ($2::timestamptz IS NULL OR created_at < $2)
         ORDER BY created_at DESC LIMIT $3"
    ))
    .bind(unread_only)
    .bind(before)
    .bind(limit)
    .fetch_all(&mut **tx)
    .await
}

pub async fn get(tx: &mut Tx, id: Uuid) -> sqlx::Result<InboxItem> {
    sqlx::query_as(&format!("SELECT {COLS} FROM inbox_items WHERE id = $1")).bind(id).fetch_one(&mut **tx).await
}

pub async fn unread_count(tx: &mut Tx) -> sqlx::Result<i64> {
    sqlx::query_scalar("SELECT count(*) FROM inbox_items WHERE read_at IS NULL").fetch_one(&mut **tx).await
}

pub async fn mark_read(tx: &mut Tx, id: Uuid, read: bool) -> sqlx::Result<bool> {
    let r = sqlx::query("UPDATE inbox_items SET read_at = CASE WHEN $2 THEN coalesce(read_at, now()) END WHERE id = $1")
        .bind(id)
        .bind(read)
        .execute(&mut **tx)
        .await?;
    Ok(r.rows_affected() > 0)
}

pub async fn mark_all_read(tx: &mut Tx) -> sqlx::Result<u64> {
    Ok(sqlx::query("UPDATE inbox_items SET read_at = now() WHERE read_at IS NULL").execute(&mut **tx).await?.rows_affected())
}

pub async fn delete(tx: &mut Tx, id: Uuid) -> sqlx::Result<bool> {
    Ok(sqlx::query("DELETE FROM inbox_items WHERE id = $1").bind(id).execute(&mut **tx).await?.rows_affected() > 0)
}

/// Store an item and push it to the user's devices (when `push`).
pub async fn deliver(state: &AppState, owner: Uuid, n: NewItem<'_>, push: bool) -> anyhow::Result<InboxItem> {
    let mut tx = db::tenant_tx(&state.db, owner).await?;
    let item = insert(&mut tx, owner, &n).await?;
    let unread = unread_count(&mut tx).await?;
    tx.commit().await?;
    forward(state, owner, &item, unread, push);
    Ok(item)
}

fn forward(state: &AppState, owner: Uuid, item: &InboxItem, unread: i64, push: bool) {
    crate::whatsapp::on_inbox(state, owner, item);
    if push {
        let st = state.clone();
        let it = item.clone();
        tokio::spawn(async move {
            let r = push_item(&st, owner, &it, Some(unread)).await;
            if let Err(e) = r {
                tracing::warn!(error = format!("{e:#}"), "inbox push failed");
            }
        });
    }
}

pub const MODEL_CHANGED: &str = "Chat switched models";

pub const CHAT_FAILED: &str = "Chat needs your attention";

/// Serialize on the run so reconnects/finalization retries cannot send duplicate alerts.
pub async fn chat_failed(state: &AppState, owner: Uuid, conversation: Uuid, run: Uuid, budget: bool) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&state.db, owner).await?;
    let (status,error): (String,Option<String>) = sqlx::query_as("SELECT status,error FROM runs WHERE id=$1 FOR UPDATE")
        .bind(run).fetch_one(&mut *tx).await?;
    let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM inbox_items WHERE run_id=$1 AND title=$2)")
        .bind(run).bind(CHAT_FAILED).fetch_one(&mut *tx).await?;
    if status != "failed" || exists { return Ok(()); }
    let title: Option<String> = sqlx::query_scalar("SELECT title FROM conversations WHERE id=$1")
        .bind(conversation).fetch_one(&mut *tx).await?;
    let title: String = title.as_deref().unwrap_or("Your chat").chars().take(120).collect();
    let reason = if budget { "reached its run limit" } else { "stopped after an error" };
    let detail=error.as_deref().filter(|e|e.starts_with(crate::task_status::PREFIX))
        .map(|e|format!("\n{}",e.chars().take(1200).collect::<String>())).unwrap_or_default();
    let body = format!("{title} {reason}. Progress is saved, but the task is unfinished.{detail}\nOpen the chat to review it and continue.");
    let item = insert(&mut tx, owner, &NewItem { kind: "notice", title: CHAT_FAILED, body: &body,
        conversation_id: Some(conversation), run_id: Some(run), schedule_id: None, import_id: None }).await?;
    let unread = unread_count(&mut tx).await?;
    tx.commit().await?;
    forward(state, owner, &item, unread, true);
    Ok(())
}

#[cfg(test)]
mod recovery_tests {
    use super::*;
    use crate::{autonomy::tests as at, store};

    #[tokio::test]
    async fn recovery_failure_alert_is_once_private_and_linked_to_saved_progress() {
        let _fixtures = db::TEST_FIXTURES.read().await;
        let Some(pool) = at::pool().await else { return };
        let st = crate::artifact_ai_tests::state(pool.clone(), "http://127.0.0.1:1/v1".into()).await;
        let owner = at::user(&pool, "recovery-alert").await;
        let other = at::user(&pool, "recovery-alert-other").await;
        let mut tx = db::tenant_tx(&pool, owner).await.unwrap();
        let conv = store::create_conversation(&mut tx, owner, Some("Synthetic recovery task"), "mock", None).await.unwrap();
        let user = store::insert_user_message(&mut tx, owner, conv.id, None, "Synthetic task").await.unwrap();
        let run = db::new_id();
        let message = store::begin_assistant(&mut tx, owner, conv.id, user.id, "mock", run, None).await.unwrap();
        tx.commit().await.unwrap();
        chat_failed(&st, owner, conv.id, run, false).await.unwrap();
        let mut tx = db::tenant_tx(&pool, owner).await.unwrap();
        assert_eq!(unread_count(&mut tx).await.unwrap(), 0, "running chats must not alert");
        store::finish_run(&mut tx, run, message, "Saved progress", "", None, "failed", Some("upstream secret-key=must-not-leak")).await.unwrap();
        tx.commit().await.unwrap();
        let (a,b) = tokio::join!(chat_failed(&st, owner, conv.id, run, false), chat_failed(&st, owner, conv.id, run, false));
        a.unwrap(); b.unwrap();
        let mut tx = db::tenant_tx(&pool, owner).await.unwrap();
        let items = list(&mut tx, true, None, 20).await.unwrap();
        assert_eq!(items.len(), 1);
        assert_eq!(items[0].conversation_id, Some(conv.id));
        assert_eq!(items[0].run_id, Some(run));
        assert!(items[0].body.contains("Synthetic recovery task"));
        assert!(!items[0].body.contains("secret-key"));
        tx.commit().await.unwrap();
        let mut tx = db::tenant_tx(&pool, other).await.unwrap();
        assert_eq!(unread_count(&mut tx).await.unwrap(), 0);
        tx.commit().await.unwrap();
        for id in [owner, other] { sqlx::query("DELETE FROM users WHERE id=$1").bind(id).execute(&pool).await.unwrap(); }
    }
}

/// Push one item to every active device of `owner`. Returns (sent, failed).
pub async fn push_item(state: &AppState, owner: Uuid, item: &InboxItem, badge: Option<i64>) -> anyhow::Result<(usize, Vec<String>)> {
    if state.autonomy.apns.is_none() && state.autonomy.fcm.is_none() { return Ok((0, vec!["push is not configured on this server".into()])); }
    let mut tx = db::tenant_tx(&state.db, owner).await?;
    let devices = super::store::active_devices(&mut tx).await?;
    tx.commit().await?;
    let payload = apns::alert(
        &item.title,
        &item.body,
        badge,
        json!({ "inbox_id": item.id, "conversation_id": item.conversation_id, "import_id": item.import_id, "kind": item.kind }),
    );
    let (mut sent, mut failed) = (0, Vec::new());
    for d in devices {
        let res = if d.platform == "android" {
            let Some(fcm) = state.autonomy.fcm.as_ref().filter(|f| f.package == d.bundle_id) else { continue };
            fcm.send(&d.token, json!({"title":"Burrow","body":"Open Burrow to view an update or action that needs your attention.",
                "inbox_id":item.id.to_string(),"owner_id":owner.to_string(),"conversation_id":item.conversation_id.map(|id|id.to_string()).unwrap_or_default()})).await
        } else {
            let Some(apns) = state.autonomy.apns.as_ref().filter(|a| a.topic() == d.bundle_id) else { continue };
            apns.send(&d.token, d.environment == "sandbox", &payload, Some(&item.id.simple().to_string()[..32])).await
        };
        let mut tx = db::tenant_tx(&state.db, owner).await?;
        match &res {
            Delivery::Sent => {
                sent += 1;
                super::store::device_error(&mut tx, d.id, None).await?;
            }
            Delivery::BadToken(r) => {
                failed.push(format!("{}: {r} (device disabled)", d.label));
                super::store::disable_device(&mut tx, d.id, r).await?;
            }
            Delivery::Failed(r) => {
                failed.push(format!("{}: {r}", d.label));
                super::store::device_error(&mut tx, d.id, Some(r)).await?;
            }
        }
        tx.commit().await?;
    }
    Ok((sent, failed))
}
