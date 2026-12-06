//! The WhatsApp connection behind a trait, so the channel logic can be tested
//! with [`fake::FakeConnector`] and the real linked-device client
//! ([`super::client::WaRsConnector`]) stays in one place.

use std::sync::Arc;

use futures::future::BoxFuture;
use tokio::sync::mpsc;
use uuid::Uuid;

/// What a session reports. Message content is untrusted input.
#[derive(Debug, Clone)]
pub enum WaEvent {
    /// A QR payload to render; it is replaced after `valid_secs`.
    Qr { code: String, valid_secs: u64 },
    /// The 8-character code to type on the phone (phone-number linking).
    PairCode { code: String },
    /// Linking failed or ran out of codes.
    PairFailed(String),
    /// The phone accepted this device; `number` is the linked number (digits).
    Paired { number: String },
    Connected,
    Disconnected(String),
    /// The phone removed this linked device (or the session became invalid).
    LoggedOut,
    Message(Inbound),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Body {
    Text(String),
    Voice,
    Image,
    Other,
}

/// An incoming message. `sender` is the sender's phone number as digits, or
/// empty when it could not be resolved (such messages are ignored).
#[derive(Debug, Clone)]
pub struct Inbound {
    pub id: String,
    pub sender: String,
    pub from_me: bool,
    pub is_group: bool,
    pub body: Body,
    /// The id of the message this one quotes (a WhatsApp "reply").
    pub quoted_id: Option<String>,
    pub quoted_text: Option<String>,
    pub media: Vec<Media>,
}

#[derive(Debug,Clone)]
pub struct Media { pub message:whatsapp_rust::waproto::whatsapp::Message, pub quoted:bool }

pub struct StartRequest {
    pub owner: Uuid,
    /// Previously saved device and Signal state (unsealed); None to link anew.
    pub state: Option<Vec<u8>>,
    /// Phone-number linking: the number to link, digits only.
    pub pair_phone: Option<String>,
}

pub trait Connector: Send + Sync {
    /// Start a session. Its events go to `events` until it ends.
    fn start(&self, req: StartRequest, events: mpsc::UnboundedSender<WaEvent>) -> BoxFuture<'_, anyhow::Result<Arc<dyn Session>>>;
}

pub trait Session: Send + Sync {
    fn download<'a>(&'a self, media:&'a Media) -> BoxFuture<'a, anyhow::Result<(String,String,Vec<u8>)>>;
    /// Send a text to a phone number (digits). Returns the WhatsApp message id.
    fn send_text<'a>(&'a self, to: &'a str, text: &'a str) -> BoxFuture<'a, anyhow::Result<String>>;
    /// The device and Signal state to keep (sealed) for the next start; None
    /// before linking finished.
    fn export_state(&self) -> BoxFuture<'_, anyhow::Result<Option<Vec<u8>>>>;
    /// Remove this linked device from the account, then stop.
    fn logout(&self) -> BoxFuture<'_, anyhow::Result<()>>;
    /// Stop the connection (the device stays linked).
    fn stop(&self) -> BoxFuture<'_, ()>;
    /// Resolves when the connection loop has ended for good, with a reason.
    fn ended(&self) -> BoxFuture<'_, String>;
}

#[cfg(test)]
pub mod fake {
    //! An in-memory WhatsApp for tests: records sends, lets a test inject events.

    use std::sync::Mutex;

    use tokio_util::sync::CancellationToken;

    use super::*;

    #[derive(Default)]
    pub struct FakeConnector {
        pub sessions: Mutex<Vec<Arc<FakeSession>>>,
        /// Fail `start` with this message.
        pub fail_start: Mutex<Option<String>>,
    }

    pub struct FakeSession {
        pub owner: Uuid,
        pub state: Option<Vec<u8>>,
        pub pair_phone: Option<String>,
        pub events: mpsc::UnboundedSender<WaEvent>,
        pub sent: Mutex<Vec<(String, String)>>,
        pub logged_out: Mutex<bool>,
        pub done: CancellationToken,
        next_id: Mutex<u64>,
        pub media:Mutex<Option<(String,String,Vec<u8>)>>,
        pub downloads:std::sync::atomic::AtomicUsize,
    }

    impl FakeConnector {
        pub fn last(&self) -> Option<Arc<FakeSession>> {
            self.sessions.lock().unwrap().last().cloned()
        }
    }

    impl Connector for FakeConnector {
        fn start(&self, req: StartRequest, events: mpsc::UnboundedSender<WaEvent>) -> BoxFuture<'_, anyhow::Result<Arc<dyn Session>>> {
            Box::pin(async move {
                if let Some(e) = self.fail_start.lock().unwrap().clone() {
                    anyhow::bail!(e);
                }
                let s = Arc::new(FakeSession {
                    owner: req.owner,
                    state: req.state,
                    pair_phone: req.pair_phone,
                    events,
                    sent: Mutex::new(Vec::new()),
                    logged_out: Mutex::new(false),
                    done: CancellationToken::new(),
                    next_id: Mutex::new(0),
                    media:Mutex::new(None), downloads:Default::default(),
                });
                self.sessions.lock().unwrap().push(s.clone());
                Ok(s as Arc<dyn Session>)
            })
        }
    }

    impl FakeSession {
        pub fn emit(&self, e: WaEvent) {
            let _ = self.events.send(e);
        }
        pub fn sent(&self) -> Vec<(String, String)> {
            self.sent.lock().unwrap().clone()
        }
    }

    impl Session for FakeSession {
        fn download<'a>(&'a self, _media:&'a Media)->BoxFuture<'a,anyhow::Result<(String,String,Vec<u8>)>> {Box::pin(async move {self.downloads.fetch_add(1,std::sync::atomic::Ordering::SeqCst);self.media.lock().unwrap().clone().ok_or_else(||anyhow::anyhow!("No fake media configured"))})}
        fn send_text<'a>(&'a self, to: &'a str, text: &'a str) -> BoxFuture<'a, anyhow::Result<String>> {
            Box::pin(async move {
                let mut n = self.next_id.lock().unwrap();
                *n += 1;
                self.sent.lock().unwrap().push((to.to_string(), text.to_string()));
                Ok(format!("FAKE{n}"))
            })
        }
        fn export_state(&self) -> BoxFuture<'_, anyhow::Result<Option<Vec<u8>>>> {
            Box::pin(async move { Ok(Some(b"fake-device-state".to_vec())) })
        }
        fn logout(&self) -> BoxFuture<'_, anyhow::Result<()>> {
            Box::pin(async move {
                *self.logged_out.lock().unwrap() = true;
                self.done.cancel();
                Ok(())
            })
        }
        fn stop(&self) -> BoxFuture<'_, ()> {
            Box::pin(async move { self.done.cancel() })
        }
        fn ended(&self) -> BoxFuture<'_, String> {
            Box::pin(async move {
                self.done.cancelled().await;
                "stopped".to_string()
            })
        }
    }
}
