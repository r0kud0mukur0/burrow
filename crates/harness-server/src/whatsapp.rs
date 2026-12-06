//! WhatsApp channel: each Burrow account links its own WhatsApp number as a
//! companion device (WhatsApp's linked-device feature, like WhatsApp Web). Burrow
//! forwards notifications to the owner's verified personal number and takes
//! instructions back from it.
//!
//! - One live connection per linked account ([`Hub`]), started at boot for
//!   linked accounts and reconnected with backoff. Status: unlinked, pairing,
//!   connected, disconnected, logged_out (the phone removed the device).
//! - The device and Signal state is a credential: sealed with the server's
//!   secrets key ([`crate::secrets::Sealer`]), never returned or logged.
//! - Only verified owner numbers are ever treated as instructions. A pending
//!   number may only answer its confirmation code; every other sender is
//!   ignored and never reaches a model prompt.
//! - Sends are spaced and capped per hour ([`logic::Throttle`]) and only ever go
//!   to the account's own owner numbers.

pub mod logic;
pub mod phone;
pub mod store;
pub mod transport;

mod client;
mod media;
mod handoff;
#[cfg(test)]
mod tests;

use std::{
    collections::HashMap,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use chrono::{DateTime, Utc};
use futures::StreamExt;
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use self::{
    logic::{Command, NOTIFY_KINDS},
    transport::{Body, Connector, Inbound, Session, StartRequest, WaEvent},
};
use crate::{
    AppState,
    autonomy::inbox::InboxItem,
    db,
    error::{ApiError, ApiResult},
};

/// Name the session is sealed under (bound with the owner id).
const SEAL_NAME: &str = "whatsapp-session";
/// How long a link attempt may wait for the phone.
const PAIR_TIMEOUT: Duration = Duration::from_secs(5 * 60);
const MAX_OWNER_NUMBERS: usize = 3;
const MAX_BACKOFF: Duration = Duration::from_secs(5 * 60);

/// What a client shows while linking.
#[derive(Debug, Clone, Default, Serialize)]
pub struct Pairing {
    pub qr: Option<String>,
    pub qr_expires_at: Option<DateTime<Utc>>,
    pub code: Option<String>,
    pub phone: Option<String>,
    pub error: Option<String>,
    pub started_at: Option<DateTime<Utc>>,
}

struct Conn {
    generation: u64,
    stop: CancellationToken,
    session: Option<Arc<dyn Session>>,
    pairing: Option<Pairing>,
    dirty: bool,
}

struct Tuning {
    min_gap: Duration,
    per_hour: usize,
    backoff: Duration,
}

pub struct Hub {
    connector: std::sync::RwLock<Arc<dyn Connector>>,
    conns: Mutex<HashMap<Uuid, Conn>>,
    throttles: Mutex<HashMap<Uuid, Arc<tokio::sync::Mutex<logic::Throttle>>>>,
    generation: std::sync::atomic::AtomicU64,
    tuning: Mutex<Tuning>,
    /// Tests seal with their own key instead of the server's key file.
    #[cfg(test)]
    test_sealer: std::sync::OnceLock<Arc<crate::secrets::Sealer>>,
}

impl Default for Hub {
    fn default() -> Self {
        Self::new(Arc::new(client::WaRsConnector::from_env()))
    }
}

fn env_num(name: &str, default: u64) -> u64 {
    crate::server_config::var(name).ok().and_then(|v| v.trim().parse().ok()).unwrap_or(default)
}

impl Hub {
    pub fn new(connector: Arc<dyn Connector>) -> Self {
        Self {
            connector: std::sync::RwLock::new(connector),
            conns: Mutex::default(),
            throttles: Mutex::default(),
            generation: Default::default(),
            tuning: Mutex::new(Tuning {
                min_gap: Duration::from_millis(env_num("HARNESS_WHATSAPP_MIN_GAP_MS", 1500)),
                per_hour: env_num("HARNESS_WHATSAPP_MAX_PER_HOUR", 120) as usize,
                backoff: Duration::from_secs(5),
            }),
            #[cfg(test)]
            test_sealer: Default::default(),
        }
    }

    /// Swap in a fake connection, no send spacing, quick retries and a test key.
    #[cfg(test)]
    pub fn use_fake(&self, connector: Arc<dyn Connector>, sealer: Arc<crate::secrets::Sealer>, per_hour: usize) {
        *self.connector.write().unwrap() = connector;
        *self.tuning.lock().unwrap() = Tuning { min_gap: Duration::ZERO, per_hour, backoff: Duration::from_millis(20) };
        let _ = self.test_sealer.set(sealer);
    }

    fn connector(&self) -> Arc<dyn Connector> {
        self.connector.read().unwrap().clone()
    }

    fn backoff(&self) -> Duration {
        self.tuning.lock().unwrap().backoff
    }

    fn session(&self, owner: Uuid) -> Option<Arc<dyn Session>> {
        self.conns.lock().unwrap().get(&owner).and_then(|c| c.session.clone())
    }

    fn pairing(&self, owner: Uuid) -> Option<Pairing> {
        self.conns.lock().unwrap().get(&owner).and_then(|c| c.pairing.clone())
    }

    fn with_conn(&self, owner: Uuid, generation: u64, f: impl FnOnce(&mut Conn)) {
        if let Some(c) = self.conns.lock().unwrap().get_mut(&owner).filter(|c| c.generation == generation) {
            f(c)
        }
    }

    fn throttle(&self, owner: Uuid) -> Arc<tokio::sync::Mutex<logic::Throttle>> {
        self.throttles
            .lock()
            .unwrap()
            .entry(owner)
            .or_insert_with(|| {
                let t = self.tuning.lock().unwrap();
                Arc::new(tokio::sync::Mutex::new(logic::Throttle::new(t.min_gap, t.per_hour)))
            })
            .clone()
    }

    /// Stop an account's connection (the device stays linked unless `logout`).
    async fn stop(&self, owner: Uuid, logout: bool) {
        let conn = self.conns.lock().unwrap().remove(&owner);
        if let Some(c) = conn {
            if let Some(s) = &c.session {
                if logout {
                    let _ = s.logout().await;
                } else {
                    s.stop().await;
                }
            }
            c.stop.cancel();
        }
    }
}

// ---------- sealing ----------

fn sealer(st: &AppState) -> ApiResult<&crate::secrets::Sealer> {
    #[cfg(test)]
    if let Some(s) = st.whatsapp.test_sealer.get() {
        return Ok(s);
    }
    st.sbx
        .sealer
        .as_deref()
        .ok_or_else(|| ApiError::BadRequest("WhatsApp needs the server's secrets key (HARNESS_SECRETS_KEY_FILE)".into()))
}

async fn load_state(st: &AppState, owner: Uuid) -> anyhow::Result<Option<Vec<u8>>> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let sealed = store::load_sealed(&mut tx).await?;
    tx.commit().await?;
    let Some((nonce, ct)) = sealed else { return Ok(None) };
    let sealer = sealer(st).map_err(|e| anyhow::anyhow!("{e}"))?;
    Ok(Some(sealer.open_bytes(owner, SEAL_NAME, &nonce, &ct)?))
}

async fn save_state(st: &AppState, owner: Uuid, session: &Arc<dyn Session>) -> anyhow::Result<()> {
    let Some(bytes) = session.export_state().await? else { return Ok(()) };
    let (nonce, ct) = sealer(st).map_err(|e| anyhow::anyhow!("{e}"))?.seal_bytes(owner, SEAL_NAME, &bytes)?;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    store::save_sealed(&mut tx, &nonce, &ct).await?;
    tx.commit().await?;
    Ok(())
}

async fn set_status(st: &AppState, owner: Uuid, status: &str, error: Option<&str>) {
    let r = async {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        store::set_status(&mut tx, status, error).await?;
        tx.commit().await
    }
    .await;
    if let Err(e) = r {
        tracing::warn!(error = %e, "whatsapp status update failed");
    }
    st.events.publish(owner, "whatsapp.updated", json!({ "status": status }));
}

// ---------- connection supervisor ----------

/// Connect every account that has a saved session (server start).
pub async fn start_all(st: &AppState) {
    let owners = async {
        let mut tx = db::system_tx(&st.db).await?;
        let o = store::linked_owners(&mut tx).await?;
        tx.commit().await?;
        Ok::<_, sqlx::Error>(o)
    }
    .await;
    match owners {
        Ok(owners) => {
            if !owners.is_empty() {
                tracing::info!(accounts = owners.len(), "connecting linked WhatsApp accounts");
            }
            for owner in owners {
                spawn_supervisor(st, owner, None, false);
            }
        }
        Err(e) => tracing::warn!(error = %e, "could not list linked WhatsApp accounts"),
    }
}

fn spawn_supervisor(st: &AppState, owner: Uuid, pair_phone: Option<String>, pairing: bool) -> u64 {
    let hub = &st.whatsapp;
    let generation = hub.generation.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1;
    let stop = CancellationToken::new();
    let pairing_state = pairing.then(|| Pairing { phone: pair_phone.clone(), started_at: Some(Utc::now()), ..Default::default() });
    let old = hub.conns.lock().unwrap().insert(
        owner,
        Conn { generation, stop: stop.clone(), session: None, pairing: pairing_state, dirty: false },
    );
    if let Some(old) = old {
        old.stop.cancel();
        if let Some(s) = old.session {
            tokio::spawn(async move { s.stop().await });
        }
    }
    let st = st.clone();
    tokio::spawn(async move {
        supervise(&st, owner, pair_phone, stop, generation).await;
        let mut conns = st.whatsapp.conns.lock().unwrap();
        if conns.get(&owner).is_some_and(|c| c.generation == generation && c.pairing.as_ref().is_none_or(|p| p.error.is_none())) {
            conns.remove(&owner);
        }
    });
    generation
}

enum Flow {
    Continue,
    Connected,
    LoggedOut,
    PairFailed(String),
}

enum Outcome {
    Stopped,
    Ended(String),
    LoggedOut,
    PairFailed(String),
}

async fn supervise(st: &AppState, owner: Uuid, pair_phone: Option<String>, stop: CancellationToken, generation: u64) {
    let hub = &st.whatsapp;
    let mut backoff = hub.backoff();
    loop {
        if stop.is_cancelled() {
            return;
        }
        let state = match load_state(st, owner).await {
            Ok(s) => s,
            Err(e) => {
                tracing::warn!(owner = %owner, error = format!("{e:#}"), "whatsapp session could not be restored");
                set_status(st, owner, "disconnected", Some("the saved WhatsApp session could not be read; unlink and link again")).await;
                return;
            }
        };
        let pairing = state.is_none();
        let (tx, mut rx) = mpsc::unbounded_channel();
        let req = StartRequest { owner, state, pair_phone: if pairing { pair_phone.clone() } else { None } };
        let session = match hub.connector().start(req, tx).await {
            Ok(s) => s,
            Err(e) => {
                let msg = format!("{e:#}");
                tracing::warn!(owner = %owner, error = %msg, "whatsapp connect failed");
                if pairing {
                    pair_failed(st, owner, generation, &msg).await;
                    return;
                }
                set_status(st, owner, "disconnected", Some(&msg)).await;
                tokio::select! {
                    _ = stop.cancelled() => return,
                    _ = tokio::time::sleep(backoff) => {}
                }
                backoff = (backoff * 2).min(MAX_BACKOFF);
                continue;
            }
        };
        hub.with_conn(owner, generation, |c| c.session = Some(session.clone()));
        let deadline = tokio::time::Instant::now() + PAIR_TIMEOUT;
        let mut linked = !pairing;
        let mut saver = tokio::time::interval(Duration::from_secs(5));
        saver.tick().await;
        let outcome = loop {
            tokio::select! {
                _ = stop.cancelled() => {
                    if linked { let _ = save_state(st, owner, &session).await; }
                    session.stop().await;
                    break Outcome::Stopped;
                }
                reason = session.ended() => break Outcome::Ended(reason),
                _ = tokio::time::sleep_until(deadline), if !linked => {
                    session.stop().await;
                    break Outcome::PairFailed("linking timed out; start again".into());
                }
                ev = rx.recv() => {
                    let Some(ev) = ev else { continue };
                    if matches!(ev, WaEvent::Paired { .. }) { linked = true; }
                    match on_event(st, owner, generation, &session, ev).await {
                        Flow::Continue => {}
                        Flow::Connected => backoff = hub.backoff(),
                        Flow::LoggedOut => { session.stop().await; break Outcome::LoggedOut; }
                        Flow::PairFailed(m) if !linked => { session.stop().await; break Outcome::PairFailed(m); }
                        Flow::PairFailed(_) => {}
                    }
                }
                _ = saver.tick() => {
                    let dirty = { let mut d = false; hub.with_conn(owner, generation, |c| { d = c.dirty; c.dirty = false; }); d };
                    if dirty && linked && let Err(e) = save_state(st, owner, &session).await {
                        tracing::warn!(owner = %owner, error = format!("{e:#}"), "whatsapp session save failed");
                    }
                }
            }
        };
        hub.with_conn(owner, generation, |c| c.session = None);
        match outcome {
            Outcome::Stopped => return,
            Outcome::LoggedOut => {
                let r = async {
                    let mut tx = db::tenant_tx(&st.db, owner).await?;
                    store::clear_session(&mut tx, "logged_out").await?;
                    tx.commit().await
                }
                .await;
                if let Err(e) = r {
                    tracing::warn!(error = %e, "whatsapp logout cleanup failed");
                }
                st.events.publish(owner, "whatsapp.updated", json!({ "status": "logged_out" }));
                return;
            }
            Outcome::PairFailed(m) => {
                pair_failed(st, owner, generation, &m).await;
                return;
            }
            Outcome::Ended(reason) => {
                if !linked {
                    pair_failed(st, owner, generation, "the connection closed before linking finished").await;
                    return;
                }
                set_status(st, owner, "disconnected", Some(&reason)).await;
                tokio::select! {
                    _ = stop.cancelled() => return,
                    _ = tokio::time::sleep(backoff) => {}
                }
                backoff = (backoff * 2).min(MAX_BACKOFF);
            }
        }
    }
}

async fn pair_failed(st: &AppState, owner: Uuid, generation: u64, msg: &str) {
    st.whatsapp.with_conn(owner, generation, |c| {
        let p = c.pairing.get_or_insert_with(Pairing::default);
        p.error = Some(msg.to_string());
        p.qr = None;
        p.code = None;
    });
    let r = async {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        store::clear_session(&mut tx, "unlinked").await?;
        store::set_status(&mut tx, "unlinked", Some(msg)).await?;
        tx.commit().await
    }
    .await;
    if let Err(e) = r {
        tracing::warn!(error = %e, "whatsapp pairing cleanup failed");
    }
    st.events.publish(owner, "whatsapp.updated", json!({ "status": "unlinked" }));
}

async fn on_event(st: &AppState, owner: Uuid, generation: u64, session: &Arc<dyn Session>, ev: WaEvent) -> Flow {
    let hub = &st.whatsapp;
    match ev {
        WaEvent::Qr { code, valid_secs } => {
            hub.with_conn(owner, generation, |c| {
                let p = c.pairing.get_or_insert_with(Pairing::default);
                p.qr = Some(code);
                p.qr_expires_at = Some(Utc::now() + chrono::Duration::seconds(valid_secs.min(600) as i64));
            });
            st.events.publish(owner, "whatsapp.updated", json!({ "status": "pairing" }));
            Flow::Continue
        }
        WaEvent::PairCode { code } => {
            hub.with_conn(owner, generation, |c| c.pairing.get_or_insert_with(Pairing::default).code = Some(code));
            st.events.publish(owner, "whatsapp.updated", json!({ "status": "pairing" }));
            Flow::Continue
        }
        WaEvent::PairFailed(m) => Flow::PairFailed(m),
        WaEvent::Paired { number } => {
            hub.with_conn(owner, generation, |c| c.pairing = None);
            let r = async {
                let mut tx = db::tenant_tx(&st.db, owner).await?;
                if logic::normalize_number(&number).is_ok() {
                    store::set_linked(&mut tx, &number).await?;
                } else {
                    store::set_status(&mut tx, "connected", None).await?;
                }
                tx.commit().await
            }
            .await;
            if let Err(e) = r {
                tracing::warn!(error = %e, "whatsapp link record failed");
            }
            if let Err(e) = save_state(st, owner, session).await {
                tracing::warn!(owner = %owner, error = format!("{e:#}"), "whatsapp session save failed");
            }
            st.events.publish(owner, "whatsapp.updated", json!({ "status": "connected" }));
            Flow::Connected
        }
        WaEvent::Connected => {
            set_status(st, owner, "connected", None).await;
            hub.with_conn(owner, generation, |c| c.dirty = true);
            Flow::Connected
        }
        WaEvent::Disconnected(reason) => {
            set_status(st, owner, "disconnected", Some(&reason)).await;
            Flow::Continue
        }
        WaEvent::LoggedOut => Flow::LoggedOut,
        WaEvent::Message(m) => {
            hub.with_conn(owner, generation, |c| c.dirty = true);
            let st = st.clone();
            tokio::spawn(async move {
                if let Err(e) = handle_inbound(&st, owner, m).await {
                    tracing::warn!(owner = %owner, error = format!("{e:#}"), "whatsapp message handling failed");
                }
            });
            Flow::Continue
        }
    }
}

// ---------- sending ----------

/// Send to `to`, spaced and capped by the throttle. Callers decide who may be
/// messaged: verified owner numbers, or a pending one for its code only.
async fn send_raw(st: &AppState, owner: Uuid, to: &str, text: &str, conversation: Option<Uuid>) -> anyhow::Result<String> {
    let hub = &st.whatsapp;
    let session = hub.session(owner).ok_or_else(|| anyhow::anyhow!("WhatsApp is not connected"))?;
    let throttle = hub.throttle(owner);
    let mut t = throttle.lock().await;
    match t.reserve(Instant::now()) {
        Ok(wait) => tokio::time::sleep(wait).await,
        Err(retry) => anyhow::bail!("WhatsApp hourly send limit reached; try again in {} min", retry.as_secs().div_ceil(60)),
    }
    let text=logic::concise(text);
    let id = session.send_text(to, &text).await?;
    drop(t);
    if let Some(c) = hub.conns.lock().unwrap().get_mut(&owner) {
        c.dirty = true;
    }
    if !text.starts_with("Burrow confirmation code:") {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        store::map_context(&mut tx, owner, &id, conversation, &text).await?;
        tx.commit().await?;
    }
    Ok(id)
}

/// Send a (possibly long) text to one verified owner number, in pieces.
async fn reply(st: &AppState, owner: Uuid, to: &str, text: &str, conversation: Option<Uuid>) -> anyhow::Result<()> {
    for part in logic::whatsapp_chunks(text) {
        send_raw(st, owner, to, &part, conversation).await?;
    }
    Ok(())
}

async fn verified(st: &AppState, owner: Uuid) -> anyhow::Result<Vec<String>> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let v = store::verified_numbers(&mut tx).await?;
    tx.commit().await?;
    Ok(v)
}

/// Forward a new inbox item when the owner wants that kind on WhatsApp.
pub fn on_inbox(st: &AppState, owner: Uuid, item: &InboxItem) {
    // Questions have their own exact reply binding, independent of the current chat.
    if item.title == "Question for you" { return; }
    if st.whatsapp.session(owner).is_none() {
        return;
    }
    let (st, item) = (st.clone(), item.clone());
    tokio::spawn(async move {
        let r = async {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let Some(acct) = store::get(&mut tx).await? else { return Ok(()) };
            tx.commit().await?;
            if !wants(&acct, &item.kind) {
                return Ok(());
            }
            let text = format!("*{}*\n{}", item.title.trim(), logic::to_whatsapp(item.body.trim()));
            let mut text: String = text.chars().take(logic::CHUNK).collect();
            if item.title == crate::autonomy::inbox::CHAT_FAILED || item.title == crate::autonomy::inbox::MODEL_CHANGED {
                if let Some(link) = item.conversation_id.and_then(chat_link) { text.push_str(&format!("\n{link}")); }
            }
            for number in verified(&st, owner).await? {
                send_raw(&st, owner, &number, &text, item.conversation_id).await?;
            }
            anyhow::Ok(())
        }
        .await;
        if let Err(e) = r {
            tracing::warn!(owner = %owner, error = format!("{e:#}"), "whatsapp notification not sent");
        }
    });
}

pub fn on_question(st: &AppState, owner: Uuid, event: &Value) {
    if st.whatsapp.session(owner).is_none() { return; }
    let (st, event) = (st.clone(), event.clone());
    tokio::spawn(async move {
        let result = async {
            let id: Uuid = event["approval_id"].as_str().unwrap_or("").parse()?;
            let conversation: Uuid = event["conversation_id"].as_str().unwrap_or("").parse()?;
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let acct = store::get(&mut tx).await?;
            tx.commit().await?;
            if !acct.as_ref().is_some_and(|a| wants(a, "notice")) { return Ok(()); }
            let text = format!("*Question for you*\n{}", crate::user_questions::notification(&event));
            for number in verified(&st, owner).await? {
                if !st.approvals.pending_for(owner).iter().any(|a| a["approval_id"] == event["approval_id"]) { break; }
                let message = send_raw(&st, owner, &number, &text, Some(conversation)).await?;
                let mut tx = db::tenant_tx(&st.db, owner).await?;
                store::map_question(&mut tx, &message, id).await?;
                tx.commit().await?;
            }
            anyhow::Ok(())
        }.await;
        if let Err(error) = result { tracing::warn!(%owner, %error, "WhatsApp question delivery failed"); }
    });
}

async fn answer_question(st: &AppState, owner: Uuid, to: &str, question: Uuid, text: &str) -> anyhow::Result<()> {
    let pending = st.approvals.pending_for(owner).into_iter().find(|a| a["approval_id"].as_str() == Some(&question.to_string()));
    let Some(pending) = pending else {
        return reply(st, owner, to, "That question was already answered or is no longer waiting. Open the chat in Burrow to continue.", None).await;
    };
    let run = pending["run_id"].as_str().unwrap_or("").parse()?;
    let conversation = pending["conversation_id"].as_str().and_then(|s| s.parse().ok());
    let skipped = text.eq_ignore_ascii_case("skip");
    let answer = text.parse::<usize>().ok().and_then(|i| i.checked_sub(1))
        .and_then(|i| pending["arguments"]["options"].as_array()?.get(i)?["label"].as_str()).unwrap_or(text);
    let decision = crate::approvals::Decision {
        approved: false, always: None, outcome: if skipped { "skipped" } else { "answered" },
        by: Some("WhatsApp".into()), reason: None, answer: (!skipped).then(|| answer.to_owned()),
    };
    let message = match st.approvals.answer(owner, run, question, decision) {
        Ok(()) => if skipped { "Question skipped. Burrow will continue from there." } else { "Answer received. Burrow is continuing in the same chat." },
        Err(crate::approvals::AnswerError::NotFound) => "That question is no longer waiting. Open Burrow to check the chat.",
        Err(_) => "Please reply with an option number or an answer under 4,000 characters.",
    };
    reply(st, owner, to, message, conversation).await
}

fn kind_on(kinds: &Value, kind: &str) -> bool {
    kinds.get(kind).and_then(Value::as_bool).unwrap_or(true)
}

pub fn wants(acct: &store::Account, kind: &str) -> bool {
    acct.notify && kind_on(&acct.notify_kinds, kind)
}

// ---------- inbound ----------

/// One incoming message. Only verified owner numbers get further than this;
/// a pending owner number may only send its code.
pub async fn handle_inbound(st: &AppState, owner: Uuid, m: Inbound) -> anyhow::Result<()> {
    if m.from_me || m.is_group || m.sender.is_empty() {
        return Ok(());
    }
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let entry = store::owner_by_number(&mut tx, &m.sender).await?;
    tx.commit().await?;
    let Some(entry) = entry else { return Ok(()) };
    if entry.verified_at.is_none() {
        if let Body::Text(t) = &m.body
            && let Some(code) = logic::code_in(t)
        {
            match check_code(st, owner, &entry, &code).await? {
                true => {
                    let text = "This number is verified. You can now give Burrow instructions from here. Send /help to see how.";
                    reply(st, owner, &entry.number, text, None).await?;
                }
                false => {}
            }
        }
        return Ok(());
    }
    let user = crate::accounts::get_user(&st.db, owner).await?;
    if user.disabled || user.role == "pending" {
        return Ok(());
    }
    let to = entry.number.as_str();
    let text = match &m.body {
        Body::Text(t) if !t.trim().is_empty() => t.trim().to_string(),
        _ if !m.media.is_empty() => "Please help with this attachment.".to_string(),
        Body::Text(_) => return Ok(()),
        Body::Voice => return reply(st, owner, to, "Voice notes aren't supported yet. Please type your message.", None).await,
        Body::Image => return reply(st, owner, to, "I could not access the picture. Please send it again as an attachment.", None).await,
        Body::Other => return reply(st, owner, to, "That attachment type is not supported. Send a photo, video, PDF, DOCX or text document.", None).await,
    };
    let mut tx=db::tenant_tx(&st.db,owner).await?;
    let acct=store::ensure(&mut tx,owner).await?;
    let stored=match m.quoted_id.as_deref() {Some(q)=>store::quoted_text(&mut tx,q).await?,None=>None};
    let question=match m.quoted_id.as_deref() {Some(q)=>store::question_for(&mut tx,q).await?,None=>None};
    tx.commit().await?;
    if let Some(question) = question {
        if !m.media.is_empty() { return reply(st, owner, to, "Please answer this question with text or an option number.", None).await; }
        return answer_question(st, owner, to, question, &text).await;
    }
    let quoted_text=stored.as_deref().or(m.quoted_text.as_deref());
    let mut attachments=vec![];
    if !m.media.is_empty() {
        if acct.send_replies {reply(st,owner,to,"Got your attachment. I'm reading it with your message and reply context.",None).await?;}
        let prepare=media::prepare(st,owner,&m.media);tokio::pin!(prepare);
        let progress=tokio::time::sleep(Duration::from_secs(45));tokio::pin!(progress);
        let mut notified=false;
        let result=loop {tokio::select! {
            result=&mut prepare=>break result,
            _=&mut progress,if !notified && acct.send_replies=>{
                notified=true;let _=reply(st,owner,to,"Still reading the attachment. Video analysis can take a few minutes.",None).await;
            }
        }};
        match result {
            Ok(a)=>attachments=a,
            Err(e)=>return reply(st,owner,to,&format!("I couldn't read the attachment: {e}. Please resend it or describe the relevant part."),None).await,
        }
    }
    let mut cmd=logic::parse(&text);
    let goal_command=matches!(&cmd,Command::Text(t) if crate::chat_goals::command(t).is_some());
    if m.media.is_empty() && matches!(&cmd, Command::Text(_)) && !goal_command {
        match handoff::handle(st, &user, to, &text, m.quoted_id.as_deref()).await {
            Ok(true) => return Ok(()),
            Ok(false) => {},
            Err(e) => {
                tracing::warn!(%owner, error=%e, "whatsapp chat handoff failed");
                return reply(st, owner, to, "I couldn't complete the chat handoff. Open Burrow to check whether the new chat was created before retrying.", acct.current_conversation_id).await;
            }
        }
    }
    // A quote selects the target chat, but its content must not become part of a saved goal.
    if !goal_command && let Command::Text(ref mut t)=cmd {*t=logic::with_quote(t,quoted_text,m.quoted_id.is_some());}
    run_command(st, &user, to, cmd, m.quoted_id.as_deref(), &attachments).await
}

/// Check a code for a pending owner number; marks it verified when right.
async fn check_code(st: &AppState, owner: Uuid, entry: &store::OwnerNumber, code: &str) -> anyhow::Result<bool> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let ok = entry.attempts < logic::MAX_CODE_ATTEMPTS
        && entry.code_expires_at.is_some_and(|t| t > Utc::now())
        && entry.code_hash.as_deref().is_some_and(|h| logic::same_hash(h, &logic::code_hash(owner, &entry.number, code)));
    if ok {
        store::mark_verified(&mut tx, entry.id).await?;
    } else {
        store::bump_attempts(&mut tx, entry.id).await?;
    }
    tx.commit().await?;
    if ok {
        st.events.publish(owner, "whatsapp.updated", json!({ "owner_verified": entry.id }));
    }
    Ok(ok)
}

fn chat_link(conversation: Uuid) -> Option<String> {
    let base = crate::server_config::var("HARNESS_PUBLIC_URL").ok()?;
    let base = base.trim().trim_end_matches('/');
    (!base.is_empty()).then(|| format!("{base}/#/chats/{conversation}"))
}

async fn run_command(st: &AppState, user: &crate::accounts::User, to: &str, cmd: Command, quoted: Option<&str>, attachments:&[crate::rag::Attachment]) -> anyhow::Result<()> {
    let owner = user.id;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let acct = store::ensure(&mut tx, owner).await?;
    tx.commit().await?;
    match cmd {
        Command::Help => reply(st, owner, to, logic::HELP, None).await,
        Command::Unknown(name) => reply(st, owner, to, &format!("I don't know /{name}. Send /help for the commands."), None).await,
        Command::Status => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let current = match acct.current_conversation_id {
                Some(id) => store::chat_label(&mut tx, owner, id).await?,
                None => None,
            };
            let running: i64 = sqlx::query_scalar("SELECT count(*) FROM runs WHERE status IN ('queued','running')").fetch_one(&mut *tx).await?;
            tx.commit().await?;
            let chat = match current {
                Some((title, Some(p))) => format!("{title} (project {p})"),
                Some((title, None)) => title,
                None => "none yet; your next message starts one".into(),
            };
            let linked = acct.linked_number.as_deref().map(logic::display_number).unwrap_or_else(|| "unknown".into());
            let text = format!("Burrow account: {}\nLinked WhatsApp: {linked}\nCurrent chat: {chat}\nReplies working now: {running}", user.name);
            reply(st, owner, to, &text, acct.current_conversation_id).await
        }
        Command::Projects => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let ps = store::projects(&mut tx, owner).await?;
            tx.commit().await?;
            let text = if ps.is_empty() {
                "You have no projects yet. Create one in Burrow.".to_string()
            } else {
                let lines: Vec<String> = ps.iter().take(30).map(|(_, n)| format!("• {n}")).collect();
                format!("Your projects:\n{}\n\n/chats <project> lists a project's chats; /new <project> <text> starts one.", lines.join("\n"))
            };
            reply(st, owner, to, &text, None).await
        }
        Command::Chats(filter) => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let project = match &filter {
                Some(name) => {
                    let ps = store::projects(&mut tx, owner).await?;
                    match logic::find_by_name(name, &ps) {
                        Ok(id) => Some(id),
                        Err(e) => {
                            tx.commit().await?;
                            return reply(st, owner, to, &format!("No such project: {e}. Send /projects to see them."), None).await;
                        }
                    }
                }
                None => None,
            };
            let chats = store::recent_chats(&mut tx, owner, project, 10).await?;
            let ids: Vec<Uuid> = chats.iter().map(|(id, _)| *id).collect();
            store::set_last_list(&mut tx, &ids).await?;
            tx.commit().await?;
            let text = if chats.is_empty() {
                "No chats yet.".to_string()
            } else {
                let lines: Vec<String> = chats
                    .iter()
                    .enumerate()
                    .map(|(i, (id, t))| format!("{}. {}{}", i + 1, t, if Some(*id) == acct.current_conversation_id { " (current)" } else { "" }))
                    .collect();
                format!("Recent chats:\n{}\n\nSend /use <number> to continue one.", lines.join("\n"))
            };
            reply(st, owner, to, &text, None).await
        }
        Command::Use(arg) => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let chats = store::recent_chats(&mut tx, owner, None, 50).await?;
            let r = logic::resolve_use(&arg, &acct.last_list, &chats);
            let label = match &r {
                Ok(id) => store::chat_label(&mut tx, owner, *id).await?,
                Err(_) => None,
            };
            match (r, label) {
                (Ok(id), Some((title, _))) => {
                    store::set_current(&mut tx, Some(id)).await?;
                    tx.commit().await?;
                    reply(st, owner, to, &format!("Now in \"{title}\". Your next message continues it."), Some(id)).await
                }
                (Ok(_), None) => {
                    tx.commit().await?;
                    reply(st, owner, to, "That chat is gone. Send /chats for the current list.", None).await
                }
                (Err(e), _) => {
                    tx.commit().await?;
                    reply(st, owner, to, &e, None).await
                }
            }
        }
        Command::New(rest) => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let ps = store::projects(&mut tx, owner).await?;
            tx.commit().await?;
            let (project, text) = logic::split_project(&rest, &ps);
            if text.is_empty() {
                return reply(st, owner, to, "Write what the new chat is about: /new [project] <message>", None).await;
            }
            let conv = match new_chat(st, owner, project).await {
                Ok(c) => c,
                Err(e) => return reply(st, owner, to, &format!("Couldn't start a chat: {e}"), None).await,
            };
            start_run(st, user, to, conv, text, attachments).await
        }
        Command::Text(text) => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            let from_quote = match quoted {
                Some(q) => store::conversation_for(&mut tx, q).await?,
                None => None,
            };
            let current = match acct.current_conversation_id {
                Some(id) => store::chat_label(&mut tx, owner, id).await?.map(|_| id),
                None => None,
            };
            tx.commit().await?;
            let conv = match from_quote.or(current) {
                Some(c) => c,
                None => match new_chat(st, owner, None).await {
                    Ok(c) => c,
                    Err(e) => return reply(st, owner, to, &format!("Couldn't start a chat: {e}"), None).await,
                },
            };
            start_run(st, user, to, conv, &text, attachments).await
        }
    }
}

/// A new chat titled "WhatsApp" (optionally in one of the owner's projects),
/// Keep the project's recent reply model (or current chat model) before using a default.
async fn new_chat(st: &AppState, owner: Uuid, project: Option<Uuid>) -> ApiResult<Uuid> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    if let Some(id) = project {
        crate::projects::execution::lock(&mut tx, id, true).await?;
        crate::projects::active(&crate::projects::get(&mut tx, id).await?)?;
    }
    let inherited: Option<String> = if let Some(id) = project {
        sqlx::query_scalar("SELECT coalesce(m.model,c.model) FROM messages m JOIN conversations c ON c.id=m.conversation_id WHERE c.owner_id=$1 AND c.project_id=$2 AND c.deleted_at IS NULL AND NOT c.archived AND m.role='assistant' AND m.status='done' ORDER BY m.created_at DESC LIMIT 1")
            .bind(owner).bind(id).fetch_optional(&mut *tx).await?
    } else {
        sqlx::query_scalar("SELECT c.model FROM whatsapp_accounts w JOIN conversations c ON c.id=w.current_conversation_id WHERE w.owner_id=$1 AND c.owner_id=$1 AND c.deleted_at IS NULL AND NOT c.archived")
            .bind(owner).fetch_optional(&mut *tx).await?
    };
    let model = match inherited { Some(m) => m, None => st.engine.default_model().await.map_err(|e| ApiError::Upstream(e.to_string()))? };
    let c = crate::store::create_conversation(&mut tx, owner, Some("WhatsApp"), &model, None).await?;
    if let Some(id) = project {
        sqlx::query("UPDATE conversations SET project_id = $2 WHERE id = $1").bind(c.id).bind(id).execute(&mut *tx).await?;
    }
    tx.commit().await?;
    st.events.publish(owner, "conversation.updated", json!({ "conversation_id": c.id }));
    Ok(c.id)
}

/// Post the message and, when the reply is done, send it back on WhatsApp.
async fn start_run(st: &AppState, user: &crate::accounts::User, to: &str, conv: Uuid, text: &str, attachments:&[crate::rag::Attachment]) -> anyhow::Result<()> {
    let owner = user.id;
    match crate::api::chat::post_from_channel(st, user, conv, text, attachments).await {
        Ok((run, asst)) => {
            let mut tx = db::tenant_tx(&st.db, owner).await?;
            store::set_current(&mut tx, Some(conv)).await?;
            let send_replies=store::ensure(&mut tx,owner).await?.send_replies;
            tx.commit().await?;
            let (st, to) = (st.clone(), to.to_string());
            tokio::spawn(async move {
                if send_replies && let Err(e)=reply(&st,owner,&to,"Got it — I'm working on your request. I'll send the result here.",Some(conv)).await {
                    tracing::warn!(%owner,error=%e,"whatsapp acknowledgment not sent");
                }
                let mut events = std::pin::pin!(run.subscribe(0));
                let progress=tokio::time::sleep(Duration::from_secs(45));
                tokio::pin!(progress);
                let mut notified=false;
                loop {
                    tokio::select! {
                        ev=events.next()=>{if ev.is_none_or(|ev|ev.is_end()) {break;}}
                        _=&mut progress, if !notified && send_replies=>{
                            notified=true;
                            let _=reply(&st,owner,&to,"Still working on your request. I'll send the result when it's ready; you can also follow the chat in Burrow.",Some(conv)).await;
                        }
                    }
                }
                if let Err(e) = send_answer(&st, owner, &to, conv, asst).await {
                    tracing::warn!(owner = %owner, error = format!("{e:#}"), "whatsapp reply not sent");
                }
            });
            Ok(())
        }
        Err(ApiError::Conflict(_)) => {
            let text = "Still working on your previous message in this chat. Wait for that reply, or start another chat with /new.";
            reply(st, owner, to, text, Some(conv)).await
        }
        Err(e) => reply(st, owner, to, &format!("Burrow couldn't start a reply: {e}"), Some(conv)).await,
    }
}

async fn send_answer(st: &AppState, owner: Uuid, to: &str, conv: Uuid, asst: Uuid) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let acct = store::ensure(&mut tx, owner).await?;
    let msg = crate::store::get_message(&mut tx, asst).await?;
    let error: Option<String> = sqlx::query_scalar("SELECT error FROM runs WHERE assistant_message_id=$1 ORDER BY started_at DESC LIMIT 1")
        .bind(asst).fetch_optional(&mut *tx).await?.flatten();
    let failure_alert: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM inbox_items i JOIN runs r ON r.id=i.run_id WHERE r.assistant_message_id=$1 AND i.title=$2)")
        .bind(asst).bind(crate::autonomy::inbox::CHAT_FAILED).fetch_one(&mut *tx).await?;
    tx.commit().await?;
    // Artifacts and files are made by tools; WhatsApp gets a pointer to Burrow.
    let made_something = msg.tool_calls.as_ref().is_some_and(|v| {
        let s = v.to_string();
        s.contains("artifact") || s.contains("write_file") || s.contains("create_file")
    });
    if !acct.send_replies {
        return Ok(());
    }
    // The inbox already forwards this failure to verified numbers when notices are enabled.
    if msg.status == "failed" && failure_alert && wants(&acct, "notice") { return Ok(()); }
    let mut text = logic::answer_text(&msg.status, &msg.content, msg.model.as_deref(), error.as_deref(), msg.tool_calls.as_ref().is_some_and(|v| v.as_array().is_some_and(|a| !a.is_empty())));
    if made_something {
        text.push_str("\n\n(This reply made files or artifacts; open the chat in Burrow to see them.)");
    }
    if let Some(link) = chat_link(conv)
        && (made_something || msg.status != "done" || msg.content.trim().is_empty() || text.chars().count() > logic::CHUNK * logic::MAX_CHUNKS)
    {
        text.push_str(&format!("\n{link}"));
    }
    reply(st, owner, to, &text, Some(conv)).await
}

// ---------- API operations ----------

fn pending_code_expiry() -> DateTime<Utc> {
    Utc::now() + chrono::Duration::from_std(logic::CODE_TTL).unwrap()
}

/// `GET /v1/whatsapp`.
pub async fn status(st: &AppState, owner: Uuid) -> ApiResult<Value> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let acct = store::get(&mut tx).await?;
    let owners = store::owners(&mut tx).await?;
    let current = match acct.as_ref().and_then(|a| a.current_conversation_id) {
        Some(id) => store::chat_label(&mut tx, owner, id).await?.map(|(t, _)| json!({ "id": id, "title": t })),
        None => None,
    };
    tx.commit().await?;
    let pairing = st.whatsapp.pairing(owner);
    let live = st.whatsapp.session(owner).is_some();
    let status = match (&acct, &pairing) {
        (_, Some(p)) if p.error.is_none() => "pairing".to_string(),
        (Some(a), _) => a.status.clone(),
        (None, _) => "unlinked".to_string(),
    };
    let kinds = acct.as_ref().map(|a| a.notify_kinds.clone()).unwrap_or_else(|| json!({}));
    let kinds: serde_json::Map<String, Value> = NOTIFY_KINDS.iter().map(|k| (k.to_string(), json!(kind_on(&kinds, k)))).collect();
    let owners: Vec<Value> = owners
        .iter()
        .map(|o| {
            json!({
                "id": o.id,
                "number": logic::display_number(&o.number),
                "verified": o.verified_at.is_some(),
                "verified_at": o.verified_at,
                "code_expires_at": o.code_expires_at.filter(|_| o.verified_at.is_none()),
                "created_at": o.created_at,
            })
        })
        .collect();
    Ok(json!({
        "available": sealer(st).is_ok(),
        "phone_available": phone::client().is_some(),
        "status": status,
        "live": live,
        "linked_number": acct.as_ref().and_then(|a| a.linked_number.as_deref()).map(logic::display_number),
        "linked_at": acct.as_ref().and_then(|a| a.linked_at),
        "last_connected_at": acct.as_ref().and_then(|a| a.last_connected_at),
        "last_error": pairing.as_ref().and_then(|p| p.error.clone()).or_else(|| acct.as_ref().and_then(|a| a.last_error.clone())),
        "pairing": pairing.filter(|p| p.error.is_none()),
        "owners": owners,
        "settings": {
            "notify": acct.as_ref().is_none_or(|a| a.notify),
            "kinds": kinds,
            "replies": acct.as_ref().is_none_or(|a| a.send_replies),
        },
        "current_chat": current,
    }))
}

/// `POST /v1/whatsapp/link`: start linking. With `phone`, WhatsApp issues an
/// 8-character code to type on that phone; a QR code is offered either way.
pub async fn link(st: &AppState, owner: Uuid, phone: Option<&str>) -> ApiResult<Value> {
    sealer(st)?;
    let phone = match phone.map(str::trim).filter(|p| !p.is_empty()) {
        Some(p) => Some(logic::normalize_number(p).map_err(ApiError::BadRequest)?),
        None => None,
    };
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let acct = store::ensure(&mut tx, owner).await?;
    if acct.has_session && matches!(acct.status.as_str(), "connected" | "disconnected") {
        return Err(ApiError::Conflict("a WhatsApp number is already linked; unlink it first".into()));
    }
    store::clear_session(&mut tx, "pairing").await?;
    store::set_status(&mut tx, "pairing", None).await?;
    tx.commit().await?;
    st.whatsapp.stop(owner, false).await;
    let generation = spawn_supervisor(st, owner, phone, true);
    // Give the connection a moment to produce the first QR or code.
    for _ in 0..30 {
        let p = st.whatsapp.conns.lock().unwrap().get(&owner).filter(|c| c.generation == generation).and_then(|c| c.pairing.clone());
        if p.as_ref().is_none_or(|p| p.qr.is_some() || p.code.is_some() || p.error.is_some()) {
            break;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    st.events.publish(owner, "whatsapp.updated", json!({ "status": "pairing" }));
    status(st, owner).await
}

/// `POST /v1/whatsapp/unlink`: remove the linked device and forget the session.
pub async fn unlink(st: &AppState, owner: Uuid) -> ApiResult<Value> {
    st.whatsapp.stop(owner, true).await;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    store::ensure(&mut tx, owner).await?;
    store::clear_session(&mut tx, "unlinked").await?;
    store::set_status(&mut tx, "unlinked", None).await?;
    store::set_current(&mut tx, None).await?;
    tx.commit().await?;
    st.events.publish(owner, "whatsapp.updated", json!({ "status": "unlinked" }));
    status(st, owner).await
}

fn require_live(st: &AppState, owner: Uuid) -> ApiResult<()> {
    if st.whatsapp.session(owner).is_none() {
        return Err(ApiError::Conflict("WhatsApp is not connected; link a number first".into()));
    }
    Ok(())
}

fn code_message(code: &str) -> String {
    format!(
        "Burrow confirmation code: {code}\n\nReply with this code here, or enter it in Burrow, to let this number give your Burrow \
         account instructions. If you didn't ask for this, ignore it."
    )
}

/// `POST /v1/whatsapp/owners`: add a personal number and send it a code.
pub async fn add_owner(st: &AppState, owner: Uuid, number: &str) -> ApiResult<Value> {
    let number = logic::normalize_number(number).map_err(ApiError::BadRequest)?;
    require_live(st, owner)?;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let acct = store::ensure(&mut tx, owner).await?;
    if acct.linked_number.as_deref() == Some(number.as_str()) {
        return Err(ApiError::BadRequest("that is the linked Burrow number; add your personal number".into()));
    }
    let existing = store::owners(&mut tx).await?;
    if let Some(e) = existing.iter().find(|o| o.number == number)
        && e.verified_at.is_some()
    {
        return Err(ApiError::Conflict("that number is already verified".into()));
    }
    if !existing.iter().any(|o| o.number == number) && existing.len() >= MAX_OWNER_NUMBERS {
        return Err(ApiError::BadRequest(format!("at most {MAX_OWNER_NUMBERS} owner numbers")));
    }
    let code = logic::new_code();
    let row = store::add_owner(&mut tx, owner, &number, &logic::code_hash(owner, &number, &code), pending_code_expiry()).await?;
    tx.commit().await?;
    send_raw(st, owner, &number, &code_message(&code), None).await.map_err(|e| ApiError::Upstream(format!("{e:#}")))?;
    Ok(json!({ "id": row.id, "number": logic::display_number(&row.number), "verified": false, "code_expires_at": row.code_expires_at }))
}

/// `POST /v1/whatsapp/owners/{id}/resend`.
pub async fn resend_code(st: &AppState, owner: Uuid, id: Uuid) -> ApiResult<()> {
    require_live(st, owner)?;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let o = store::owner(&mut tx, id).await?.ok_or(ApiError::NotFound)?;
    if o.verified_at.is_some() {
        return Err(ApiError::Conflict("that number is already verified".into()));
    }
    let code = logic::new_code();
    store::set_code(&mut tx, id, &logic::code_hash(owner, &o.number, &code), pending_code_expiry()).await?;
    tx.commit().await?;
    send_raw(st, owner, &o.number, &code_message(&code), None).await.map_err(|e| ApiError::Upstream(format!("{e:#}")))?;
    Ok(())
}

/// `POST /v1/whatsapp/owners/{id}/verify`: confirm in the app with the code.
pub async fn verify_owner(st: &AppState, owner: Uuid, id: Uuid, code: &str) -> ApiResult<Value> {
    let code = logic::code_in(code).ok_or_else(|| ApiError::BadRequest("the code is six digits".into()))?;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let o = store::owner(&mut tx, id).await?.ok_or(ApiError::NotFound)?;
    tx.commit().await?;
    if o.verified_at.is_some() {
        return status(st, owner).await;
    }
    if o.attempts >= logic::MAX_CODE_ATTEMPTS {
        return Err(ApiError::TooManyRequests);
    }
    if o.code_expires_at.is_none_or(|t| t <= Utc::now()) {
        return Err(ApiError::BadRequest("the code has expired; send a new one".into()));
    }
    if !check_code(st, owner, &o, &code).await? {
        return Err(ApiError::BadRequest("that code is not right".into()));
    }
    if st.whatsapp.session(owner).is_some() {
        let _ = reply(st, owner, &o.number, "This number is verified. Send /help to see what you can do from here.", None).await;
    }
    status(st, owner).await
}

pub async fn remove_owner(st: &AppState, owner: Uuid, id: Uuid) -> ApiResult<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let gone = store::remove_owner(&mut tx, id).await?;
    tx.commit().await?;
    if gone { Ok(()) } else { Err(ApiError::NotFound) }
}

/// `PATCH /v1/whatsapp/settings` body.
#[derive(Debug, Default, serde::Deserialize)]
pub struct SettingsIn {
    pub notify: Option<bool>,
    /// `{kind: bool}` for any of [`NOTIFY_KINDS`]; others are refused.
    pub kinds: Option<serde_json::Map<String, Value>>,
    pub replies: Option<bool>,
}

pub async fn update_settings(st: &AppState, owner: Uuid, s: SettingsIn) -> ApiResult<Value> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let acct = store::ensure(&mut tx, owner).await?;
    let kinds = match s.kinds {
        Some(k) => {
            let mut merged = acct.notify_kinds.as_object().cloned().unwrap_or_default();
            for (name, v) in k {
                if !NOTIFY_KINDS.contains(&name.as_str()) {
                    return Err(ApiError::BadRequest(format!("unknown notification kind {name:?}")));
                }
                let on = v.as_bool().ok_or_else(|| ApiError::BadRequest(format!("{name} must be true or false")))?;
                merged.insert(name, json!(on));
            }
            Some(Value::Object(merged))
        }
        None => None,
    };
    store::update_settings(&mut tx, s.notify, kinds.as_ref(), s.replies).await?;
    tx.commit().await?;
    status(st, owner).await
}

/// `POST /v1/whatsapp/test`: one message to each verified owner number.
pub async fn send_test(st: &AppState, owner: Uuid) -> ApiResult<Value> {
    require_live(st, owner)?;
    let numbers = verified(st, owner).await?;
    if numbers.is_empty() {
        return Err(ApiError::BadRequest("verify your personal number first".into()));
    }
    let text = "Test message from Burrow. Notifications will arrive here, and you can write back to give instructions. Send /help to see how.";
    let mut sent = 0;
    for n in &numbers {
        send_raw(st, owner, n, text, None).await.map_err(|e| ApiError::Upstream(format!("{e:#}")))?;
        sent += 1;
    }
    Ok(json!({ "sent": sent }))
}
