//! The real WhatsApp connection: `whatsapp-rust`, a Rust implementation of the
//! WhatsApp Web multi-device protocol (a port of whatsmeow). Burrow links as a
//! companion device by QR code or 8-character pairing code, like WhatsApp Web.
//!
//! The library keeps its device and Signal state in SQLite. Burrow gives each
//! session a working file in a runtime directory (`HARNESS_WHATSAPP_DIR`,
//! default: a `burrow-whatsapp` folder in the system temp directory, which is
//! not a persistent volume in the container), restores it from the sealed copy
//! in PostgreSQL on start and seals a consistent snapshot (`VACUUM INTO`) back
//! after changes. The working file is deleted when the session stops. Library
//! logs go through the `log` crate, which this server does not print, so
//! message content and keys never reach the server log.

use std::{
    path::PathBuf,
    sync::{Arc, Mutex},
};

use anyhow::Context;
use futures::future::BoxFuture;
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;
use whatsapp_rust_sqlite_storage::SharedSqlite;
use whatsapp_rust::{
    pair_code::PairCodeOptions,
    prelude::*,

    wacore::store::{DevicePropsOverride, error::StoreError},
};

use super::transport::{Body, Connector, Inbound, Media, Session, StartRequest, WaEvent};

pub struct WaRsConnector {
    dir: PathBuf,
}

impl WaRsConnector {
    pub fn from_env() -> Self {
        let dir = std::env::var_os("HARNESS_WHATSAPP_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|| std::env::temp_dir().join("burrow-whatsapp"));
        Self { dir }
    }

    fn db_path(&self, owner: Uuid) -> PathBuf {
        self.dir.join(format!("{}.db", owner.simple()))
    }
}

fn remove_db_files(path: &std::path::Path) {
    for suffix in ["", "-wal", "-shm", "-journal"] {
        let mut p = path.as_os_str().to_owned();
        p.push(suffix);
        let _ = std::fs::remove_file(PathBuf::from(p));
    }
}

#[cfg(unix)]
fn private_dir(dir: &std::path::Path) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    std::fs::create_dir_all(dir)?;
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))
}

#[cfg(not(unix))]
fn private_dir(dir: &std::path::Path) -> std::io::Result<()> {
    std::fs::create_dir_all(dir)
}

#[cfg(unix)]
fn write_private(path: &std::path::Path, data: &[u8]) -> std::io::Result<()> {
    use std::{io::Write, os::unix::fs::OpenOptionsExt};
    let mut f = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(path)?;
    f.write_all(data)
}

#[cfg(not(unix))]
fn write_private(path: &std::path::Path, data: &[u8]) -> std::io::Result<()> {
    std::fs::write(path, data)
}

/// The phone number (digits) behind a sender: the JID itself when it is a phone
/// JID, its alternate identity, or the LID→phone mapping the client learned.
async fn sender_number(client: &Client, info: &MessageInfo) -> String {
    let src = &info.source;
    if src.sender.server.is_pn_family() {
        return src.sender.user.to_string();
    }
    if let Some(alt) = src.sender_alt.as_ref().filter(|j| j.server.is_pn_family()) {
        return alt.user.to_string();
    }
    if src.sender.server.is_lid_family()
        && let Ok(Some(entry)) = client.get_lid_pn_entry(&src.sender).await
    {
        return entry.phone_number.to_string();
    }
    String::new()
}

fn text_or_caption(message:&wa::Message)->Option<&str> {
    let base=message.get_base_message();
    message.text_content()
        .or_else(||base.image_message.as_option().and_then(|m|m.caption.as_deref()))
        .or_else(||base.video_message.as_option().and_then(|m|m.caption.as_deref()))
        .or_else(||base.document_message.as_option().and_then(|m|m.caption.as_deref()))
}

fn inbound(message: &wa::Message, info: &MessageInfo, sender: String) -> Inbound {
    let base = message.get_base_message();
    let body = if let Some(t) = text_or_caption(message) {
        Body::Text(t.to_string())
    } else if base.audio_message.is_set() {
        Body::Voice
    } else if base.image_message.is_set() {
        Body::Image
    } else {
        Body::Other
    };
    let quoted=message.context_info().and_then(|c|c.quoted_message.as_option());
    let has_media=|m:&wa::Message|m.image_message.is_set() || m.video_message.is_set() || m.document_message.is_set();
    let mut media=vec![];
    if has_media(base) {media.push(Media{message:base.clone(),quoted:false});}
    if let Some(q)=quoted {let q=q.get_base_message();if has_media(q) {media.push(Media{message:q.clone(),quoted:true});}}
    Inbound {
        id: info.id.to_string(),
        sender,
        from_me: info.source.is_from_me,
        // Only one-to-one chats count: groups, status updates, broadcast
        // lists and channels are all treated as "not a direct message".
        is_group: info.source.is_group
            || info.source.broadcast_list_owner.is_some()
            || !(info.source.chat.is_pn() || info.source.chat.is_lid()),
        body,
        quoted_id: message.context_info().and_then(|c| c.stanza_id.clone()),
        quoted_text: quoted.and_then(text_or_caption).map(|t|t.chars().take(16000).collect()),
        media,
    }
}

impl Connector for WaRsConnector {
    fn start(&self, req: StartRequest, events: mpsc::UnboundedSender<WaEvent>) -> BoxFuture<'_, anyhow::Result<Arc<dyn Session>>> {
        Box::pin(async move {
            private_dir(&self.dir).context("creating the WhatsApp runtime directory")?;
            let path = self.db_path(req.owner);
            remove_db_files(&path);
            if let Some(state) = &req.state {
                write_private(&path, state).context("restoring the WhatsApp session")?;
            }
            let url = path.to_string_lossy().to_string();
            let store = SqliteStore::open(&url).await.map_err(|e| anyhow::anyhow!("opening the WhatsApp session store: {e}"))?;
            let shared = store.shared();

            let ev = events.clone();
            let mut builder = Bot::builder()
                .with_backend(store)
                .skip_history_sync()
                .with_device_props(DevicePropsOverride::new().with_os("Burrow"))
                .on_qr_code({
                    let ev = ev.clone();
                    move |code, timeout| {
                        let _ = ev.send(WaEvent::Qr { code, valid_secs: timeout.as_secs() });
                        async {}
                    }
                })
                .on_pair_code({
                    let ev = ev.clone();
                    move |code, _timeout| {
                        let _ = ev.send(WaEvent::PairCode { code });
                        async {}
                    }
                })
                .on_message({
                    let ev = ev.clone();
                    move |ctx| {
                        let ev = ev.clone();
                        async move {
                            let sender = sender_number(&ctx.client, &ctx.info).await;
                            let _ = ev.send(WaEvent::Message(inbound(&ctx.message, &ctx.info, sender)));
                        }
                    }
                })
                .on_event_for(
                    &[
                        EventKind::PairSuccess,
                        EventKind::PairError,
                        EventKind::PairingCodeError,
                        EventKind::PairingQrCodesExhausted,
                        EventKind::Connected,
                        EventKind::Disconnected,
                        EventKind::LoggedOut,
                    ],
                    move |event, _client| {
                        let mapped = match &*event {
                            Event::PairSuccess(p) => Some(WaEvent::Paired { number: p.id.user.to_string() }),
                            Event::PairError(_) => Some(WaEvent::PairFailed("the phone refused the link".into())),
                            Event::PairingCodeError(e) => Some(WaEvent::PairFailed(match &e.rejection {
                                Some(r) if r.is_throttled() => "WhatsApp asked to wait before requesting another code".into(),
                                _ => "WhatsApp did not issue a pairing code; check the number".into(),
                            })),
                            Event::PairingQrCodesExhausted(_) => Some(WaEvent::PairFailed("the QR codes ran out; start linking again".into())),
                            Event::Connected(_) => Some(WaEvent::Connected),
                            Event::Disconnected(d) => Some(WaEvent::Disconnected(format!("{:?}", d.reason).chars().take(120).collect())),
                            Event::LoggedOut(_) => Some(WaEvent::LoggedOut),
                            _ => None,
                        };
                        if let Some(m) = mapped {
                            let _ = ev.send(m);
                        }
                        async {}
                    },
                );
            if let Some(phone) = req.pair_phone.clone() {
                builder = builder.with_pair_code(PairCodeOptions { phone_number: phone, ..Default::default() });
            }
            let bot = builder.build().await.map_err(|e| anyhow::anyhow!("starting the WhatsApp client: {e}"))?;
            let client = bot.client();
            let done = CancellationToken::new();
            let reason = Arc::new(Mutex::new(String::new()));
            {
                let (done, reason) = (done.clone(), reason.clone());
                tokio::spawn(async move {
                    let r = bot.run().await;
                    *reason.lock().unwrap() = format!("{r:?}").chars().take(200).collect();
                    done.cancel();
                });
            }
            Ok(Arc::new(WaRsSession { client, shared, path, done, reason }) as Arc<dyn Session>)
        })
    }
}

struct WaRsSession {
    client: Arc<Client>,
    shared: SharedSqlite,
    path: PathBuf,
    done: CancellationToken,
    reason: Arc<Mutex<String>>,
}

impl Drop for WaRsSession {
    fn drop(&mut self) {
        remove_db_files(&self.path);
    }
}

impl Session for WaRsSession {
    fn download<'a>(&'a self,media:&'a Media)->BoxFuture<'a,anyhow::Result<(String,String,Vec<u8>)>> {
        Box::pin(async move {
            use whatsapp_rust::download::DownloadLimits;
            let m=&media.message;
            let limit=32*1024*1024;
            let limits=DownloadLimits::new(limit+1024,limit);
            let (name,mime,bytes)=if let Some(v)=m.image_message.as_option() {
                ("whatsapp-image.jpg".into(),v.mimetype.clone().unwrap_or_else(||"image/jpeg".into()),self.client.download(v,limits).await?)
            }else if let Some(v)=m.video_message.as_option() {
                ("whatsapp-video.mp4".into(),v.mimetype.clone().unwrap_or_else(||"video/mp4".into()),self.client.download(v,limits).await?)
            }else if let Some(v)=m.document_message.as_option() {
                (v.file_name.clone().unwrap_or_else(||"whatsapp-document".into()),v.mimetype.clone().unwrap_or_else(||"application/octet-stream".into()),self.client.download(v,limits).await?)
            }else {anyhow::bail!("Unsupported attachment")};
            Ok((name,mime,bytes))
        })
    }
    fn send_text<'a>(&'a self, to: &'a str, text: &'a str) -> BoxFuture<'a, anyhow::Result<String>> {
        Box::pin(async move {
            let jid = Jid::pn(to);
            let r = self
                .client
                .send(SendRequest::new(&jid, wa::Message::text(text)))
                .await
                .map_err(|e| anyhow::anyhow!("WhatsApp send failed: {e}"))?;
            Ok(r.message_id.to_string())
        })
    }

    fn export_state(&self) -> BoxFuture<'_, anyhow::Result<Option<Vec<u8>>>> {
        Box::pin(async move {
            let mut snap = self.path.as_os_str().to_owned();
            snap.push(".snapshot");
            let snap = PathBuf::from(snap);
            let _ = std::fs::remove_file(&snap);
            let target = snap.to_string_lossy().replace('\'', "''");
            self.shared
                .run(move |conn| {
                    use diesel::RunQueryDsl;
                    diesel::sql_query(format!("VACUUM INTO '{target}'"))
                        .execute(conn)
                        .map(|_| ())
                        .map_err(|e| StoreError::Validation(format!("snapshot failed: {e}")))
                })
                .await
                .map_err(|e| anyhow::anyhow!("{e}"))?;
            let bytes = tokio::fs::read(&snap).await.context("reading the session snapshot");
            let _ = std::fs::remove_file(&snap);
            Ok(Some(bytes?))
        })
    }

    fn logout(&self) -> BoxFuture<'_, anyhow::Result<()>> {
        Box::pin(async move {
            let _ = self.client.logout().await;
            self.done.cancel();
            Ok(())
        })
    }

    fn stop(&self) -> BoxFuture<'_, ()> {
        Box::pin(async move {
            let _ = self.client.shutdown().await;
            self.done.cancel();
        })
    }

    fn ended(&self) -> BoxFuture<'_, String> {
        Box::pin(async move {
            self.done.cancelled().await;
            let r = self.reason.lock().unwrap().clone();
            if r.is_empty() { "stopped".into() } else { r }
        })
    }
}

#[cfg(test)] mod tests {
    use super::*;
    use whatsapp_rust::protobuf::MessageField;
    #[test] fn keeps_caption_quote_and_document_payload() {
        let mut doc=wa::message::DocumentMessage::default();doc.file_name=Some("plan.pdf".into());doc.caption=Some("Use this plan".into());
        let mut quoted=wa::Message::default();quoted.document_message=MessageField::some(doc);
        let mut context=wa::ContextInfo::default();context.stanza_id=Some("quoted-plan".into());context.quoted_message=MessageField::some(quoted);
        let mut image=wa::message::ImageMessage::default();image.caption=Some("Compare this with the plan".into());image.context_info=MessageField::some(context);
        let mut message=wa::Message::default();message.image_message=MessageField::some(image);
        let mut info=MessageInfo::default();info.source.chat=Jid::pn("96550000002");
        let m=inbound(&message,&info,"96550000002".into());
        assert_eq!(m.body,Body::Text("Compare this with the plan".into()));assert_eq!(m.quoted_text.as_deref(),Some("Use this plan"));
        assert_eq!(m.quoted_id.as_deref(),Some("quoted-plan"));assert_eq!(m.media.len(),2);assert!(!m.media[0].quoted);assert!(m.media[1].quoted);
        assert!(m.media[1].message.document_message.is_set());assert!(!m.is_group);
    }
    #[test] fn quoted_skill_notification_is_not_discarded() {
        let mut context=wa::ContextInfo::default();context.stanza_id=Some("skills".into());context.quoted_message=MessageField::some(wa::Message::text("Turn on Docker and Kubernetes skills for Boardsemble?"));
        let mut ext=wa::message::ExtendedTextMessage::default();ext.text=Some("Do this for me".into());ext.context_info=MessageField::some(context);
        let mut message=wa::Message::default();message.extended_text_message=MessageField::some(ext);
        let m=inbound(&message,&MessageInfo::default(),"96550000002".into());assert!(m.quoted_text.unwrap().contains("Docker and Kubernetes"));
    }
}
