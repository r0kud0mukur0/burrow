//! WhatsApp rows. Every function runs in the caller's tenant transaction
//! except [`linked_owners`], which needs a system transaction at boot.
//! The sealed session columns are read only by [`load_sealed`]; no other
//! query or struct here selects them.

use chrono::{DateTime, Utc};
use serde::Serialize;
use serde_json::Value;
use sqlx::FromRow;
use uuid::Uuid;

use crate::db::{Tx, new_id};

#[derive(Debug, Clone, FromRow)]
pub struct Account {
    pub status: String,
    pub linked_number: Option<String>,
    pub has_session: bool,
    pub notify: bool,
    pub notify_kinds: Value,
    pub send_replies: bool,
    pub current_conversation_id: Option<Uuid>,
    pub last_list: Vec<Uuid>,
    pub last_error: Option<String>,
    pub linked_at: Option<DateTime<Utc>>,
    pub last_connected_at: Option<DateTime<Utc>>,
}

const ACCOUNT_COLS: &str = "status, linked_number, session_ct IS NOT NULL AS has_session, notify, notify_kinds, \
     send_replies, current_conversation_id, last_list, last_error, linked_at, last_connected_at";

#[derive(Debug, Clone, Serialize, FromRow)]
pub struct OwnerNumber {
    pub id: Uuid,
    pub number: String,
    pub verified_at: Option<DateTime<Utc>>,
    #[serde(skip)]
    pub code_hash: Option<Vec<u8>>,
    pub code_expires_at: Option<DateTime<Utc>>,
    #[serde(skip)]
    pub attempts: i32,
    pub created_at: DateTime<Utc>,
}

const OWNER_COLS: &str = "id, number, verified_at, code_hash, code_expires_at, attempts, created_at";

pub async fn get(tx: &mut Tx) -> sqlx::Result<Option<Account>> {
    sqlx::query_as(&format!("SELECT {ACCOUNT_COLS} FROM whatsapp_accounts")).fetch_optional(&mut **tx).await
}

/// The account row, created (unlinked) when missing.
pub async fn ensure(tx: &mut Tx, owner: Uuid) -> sqlx::Result<Account> {
    sqlx::query("INSERT INTO whatsapp_accounts (owner_id) VALUES ($1) ON CONFLICT (owner_id) DO NOTHING")
        .bind(owner)
        .execute(&mut **tx)
        .await?;
    sqlx::query_as(&format!("SELECT {ACCOUNT_COLS} FROM whatsapp_accounts WHERE owner_id = $1")).bind(owner).fetch_one(&mut **tx).await
}

pub async fn set_status(tx: &mut Tx, status: &str, error: Option<&str>) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE whatsapp_accounts SET status = $1, last_error = $2, updated_at = now(),
             last_connected_at = CASE WHEN $1 = 'connected' THEN now() ELSE last_connected_at END",
    )
    .bind(status)
    .bind(error.map(|e| e.chars().take(500).collect::<String>()))
    .execute(&mut **tx)
    .await?;
    Ok(())
}

pub async fn set_linked(tx: &mut Tx, number: &str) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_accounts SET linked_number = $1, linked_at = now(), status = 'connected', last_error = NULL, updated_at = now()")
        .bind(number)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

pub async fn save_sealed(tx: &mut Tx, nonce: &[u8], ct: &[u8]) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_accounts SET session_nonce = $1, session_ct = $2, session_saved_at = now()")
        .bind(nonce)
        .bind(ct)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

/// The sealed session (nonce, ciphertext), if any.
pub async fn load_sealed(tx: &mut Tx) -> sqlx::Result<Option<(Vec<u8>, Vec<u8>)>> {
    let row: Option<(Option<Vec<u8>>, Option<Vec<u8>>)> =
        sqlx::query_as("SELECT session_nonce, session_ct FROM whatsapp_accounts").fetch_optional(&mut **tx).await?;
    Ok(row.and_then(|(n, c)| Some((n?, c?))))
}

/// Forget the device: no session, no linked number, back to `status`.
pub async fn clear_session(tx: &mut Tx, status: &str) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE whatsapp_accounts SET session_nonce = NULL, session_ct = NULL, session_saved_at = NULL,
             linked_number = NULL, linked_at = NULL, status = $1, updated_at = now()",
    )
    .bind(status)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

pub async fn update_settings(tx: &mut Tx, notify: Option<bool>, kinds: Option<&Value>, replies: Option<bool>) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE whatsapp_accounts SET notify = coalesce($1, notify), notify_kinds = coalesce($2, notify_kinds),
             send_replies = coalesce($3, send_replies), updated_at = now()",
    )
    .bind(notify)
    .bind(kinds)
    .bind(replies)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

pub async fn set_current(tx: &mut Tx, conversation: Option<Uuid>) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_accounts SET current_conversation_id = $1, updated_at = now()")
        .bind(conversation)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

pub async fn set_last_list(tx: &mut Tx, ids: &[Uuid]) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_accounts SET last_list = $1").bind(ids).execute(&mut **tx).await?;
    Ok(())
}

/// Accounts with a saved session that should be connected (boot).
pub async fn linked_owners(tx: &mut Tx) -> sqlx::Result<Vec<Uuid>> {
    sqlx::query_scalar(
        "SELECT owner_id FROM whatsapp_accounts WHERE session_ct IS NOT NULL AND status IN ('connected', 'disconnected', 'pairing')",
    )
    .fetch_all(&mut **tx)
    .await
}

// ---------- owner numbers ----------

pub async fn owners(tx: &mut Tx) -> sqlx::Result<Vec<OwnerNumber>> {
    sqlx::query_as(&format!("SELECT {OWNER_COLS} FROM whatsapp_owner_numbers ORDER BY created_at")).fetch_all(&mut **tx).await
}

pub async fn owner(tx: &mut Tx, id: Uuid) -> sqlx::Result<Option<OwnerNumber>> {
    sqlx::query_as(&format!("SELECT {OWNER_COLS} FROM whatsapp_owner_numbers WHERE id = $1")).bind(id).fetch_optional(&mut **tx).await
}

pub async fn owner_by_number(tx: &mut Tx, number: &str) -> sqlx::Result<Option<OwnerNumber>> {
    sqlx::query_as(&format!("SELECT {OWNER_COLS} FROM whatsapp_owner_numbers WHERE number = $1"))
        .bind(number)
        .fetch_optional(&mut **tx)
        .await
}

pub async fn verified_numbers(tx: &mut Tx) -> sqlx::Result<Vec<String>> {
    sqlx::query_scalar("SELECT number FROM whatsapp_owner_numbers WHERE verified_at IS NOT NULL ORDER BY created_at").fetch_all(&mut **tx).await
}

/// Add a number (or reset an unverified one) with a new code.
pub async fn add_owner(tx: &mut Tx, owner: Uuid, number: &str, code_hash: &[u8], expires: DateTime<Utc>) -> sqlx::Result<OwnerNumber> {
    sqlx::query_as(&format!(
        "INSERT INTO whatsapp_owner_numbers (id, owner_id, number, code_hash, code_expires_at)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (owner_id, number) DO UPDATE SET code_hash = $4, code_expires_at = $5, attempts = 0
         RETURNING {OWNER_COLS}"
    ))
    .bind(new_id())
    .bind(owner)
    .bind(number)
    .bind(code_hash)
    .bind(expires)
    .fetch_one(&mut **tx)
    .await
}

pub async fn set_code(tx: &mut Tx, id: Uuid, code_hash: &[u8], expires: DateTime<Utc>) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_owner_numbers SET code_hash = $2, code_expires_at = $3, attempts = 0 WHERE id = $1")
        .bind(id)
        .bind(code_hash)
        .bind(expires)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

pub async fn bump_attempts(tx: &mut Tx, id: Uuid) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_owner_numbers SET attempts = attempts + 1 WHERE id = $1").bind(id).execute(&mut **tx).await?;
    Ok(())
}

pub async fn mark_verified(tx: &mut Tx, id: Uuid) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE whatsapp_owner_numbers SET verified_at = now(), code_hash = NULL, code_expires_at = NULL, attempts = 0 WHERE id = $1",
    )
    .bind(id)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

pub async fn remove_owner(tx: &mut Tx, id: Uuid) -> sqlx::Result<bool> {
    Ok(sqlx::query("DELETE FROM whatsapp_owner_numbers WHERE id = $1").bind(id).execute(&mut **tx).await?.rows_affected() > 0)
}

// ---------- message id -> conversation ----------

#[cfg(test)]
pub async fn map_message(tx: &mut Tx, owner: Uuid, wa_id: &str, conversation: Uuid) -> sqlx::Result<()> {
    map_context(tx,owner,wa_id,Some(conversation),"").await
}
pub async fn map_context(tx: &mut Tx, owner: Uuid, wa_id: &str, conversation: Option<Uuid>, body:&str) -> sqlx::Result<()> {
    sqlx::query("INSERT INTO whatsapp_messages (owner_id,wa_message_id,conversation_id,body) VALUES($1,$2,$3,$4) ON CONFLICT(owner_id,wa_message_id) DO UPDATE SET conversation_id=$3,body=$4")
        .bind(owner).bind(wa_id).bind(conversation).bind(body.chars().take(16000).collect::<String>()).execute(&mut **tx).await?;
    sqlx::query("DELETE FROM whatsapp_messages WHERE created_at < now() - interval '90 days'").execute(&mut **tx).await?;
    Ok(())
}
pub async fn quoted_text(tx:&mut Tx,wa_id:&str)->sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT body FROM whatsapp_messages WHERE wa_message_id=$1 AND body<>''").bind(wa_id).fetch_optional(&mut **tx).await
}

pub async fn question_for(tx: &mut Tx, wa_id: &str) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("SELECT question_id FROM whatsapp_messages WHERE wa_message_id=$1 AND question_id IS NOT NULL")
        .bind(wa_id).fetch_optional(&mut **tx).await
}

pub async fn map_question(tx: &mut Tx, wa_id: &str, question: Uuid) -> sqlx::Result<()> {
    sqlx::query("UPDATE whatsapp_messages SET question_id=$2 WHERE wa_message_id=$1")
        .bind(wa_id).bind(question).execute(&mut **tx).await?;
    Ok(())
}

pub async fn conversation_for(tx: &mut Tx, wa_id: &str) -> sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar(
        "SELECT m.conversation_id FROM whatsapp_messages m JOIN conversations c ON c.id = m.conversation_id
         WHERE m.wa_message_id = $1 AND c.deleted_at IS NULL",
    )
    .bind(wa_id)
    .fetch_optional(&mut **tx)
    .await
}

// ---------- projects and chats (for commands) ----------

pub async fn projects(tx: &mut Tx, owner: Uuid) -> sqlx::Result<Vec<(Uuid, String)>> {
    sqlx::query_as("SELECT id, name FROM projects WHERE owner_id = $1 AND archived = false ORDER BY updated_at DESC LIMIT 50")
        .bind(owner)
        .fetch_all(&mut **tx)
        .await
}

/// Recent chats (own, not archived or deleted), optionally of one project.
pub async fn recent_chats(tx: &mut Tx, owner: Uuid, project: Option<Uuid>, limit: i64) -> sqlx::Result<Vec<(Uuid, String)>> {
    sqlx::query_as(
        "SELECT id, coalesce(title, 'Untitled') FROM conversations
         WHERE owner_id = $1 AND deleted_at IS NULL AND archived = false AND ($2::uuid IS NULL OR project_id = $2)
         ORDER BY updated_at DESC LIMIT $3",
    )
    .bind(owner)
    .bind(project)
    .bind(limit)
    .fetch_all(&mut **tx)
    .await
}

/// Title and project name of a chat the owner can still use.
pub async fn chat_label(tx: &mut Tx, owner: Uuid, id: Uuid) -> sqlx::Result<Option<(String, Option<String>)>> {
    sqlx::query_as(
        "SELECT coalesce(c.title, 'Untitled'), p.name FROM conversations c LEFT JOIN projects p ON p.id = c.project_id
         WHERE c.id = $1 AND c.owner_id = $2 AND c.deleted_at IS NULL",
    )
    .bind(id)
    .bind(owner)
    .fetch_optional(&mut **tx)
    .await
}
