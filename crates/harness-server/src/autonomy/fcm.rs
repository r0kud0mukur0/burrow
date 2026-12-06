//! Android push via FCM HTTP v1. The service-account key stays on the server.
use anyhow::{Context, bail};
use jsonwebtoken::{Algorithm, EncodingKey, Header};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::Mutex;
use super::apns::Delivery;

const TOKEN_URL: &str = "https://oauth2.googleapis.com/token";
#[derive(Deserialize)]
struct Account { project_id: String, client_email: String, private_key: String }
pub struct Fcm {
    project: String,
    email: String,
    key: EncodingKey,
    pub package: String,
    http: reqwest::Client,
    access: Mutex<Option<(String, Instant)>>,
}
impl Fcm {
    pub fn from_env() -> anyhow::Result<Option<Self>> {
        let Some(path) = std::env::var("HARNESS_FCM_SERVICE_ACCOUNT_FILE").ok().filter(|s| !s.trim().is_empty()) else { return Ok(None) };
        let account: Account = serde_json::from_slice(&std::fs::read(path).context("reading FCM service account")?)?;
        if account.project_id.is_empty() || !account.project_id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') { bail!("invalid Firebase project id"); }
        let key = EncodingKey::from_rsa_pem(account.private_key.as_bytes()).context("invalid FCM signing key")?;
        Ok(Some(Self {
            project: account.project_id, email: account.client_email, key,
            package: std::env::var("HARNESS_FCM_PACKAGE").unwrap_or_else(|_| "com.example.harness".into()),
            http: reqwest::Client::builder().timeout(Duration::from_secs(20)).redirect(reqwest::redirect::Policy::none()).build()?,
            access: Mutex::new(None),
        }))
    }
    async fn access_token(&self) -> anyhow::Result<String> {
        let mut cached = self.access.lock().await;
        if let Some((token, expiry)) = &*cached { if *expiry > Instant::now() { return Ok(token.clone()); } }
        #[derive(Serialize)] struct Claims<'a> { iss: &'a str, scope: &'a str, aud: &'a str, iat: u64, exp: u64 }
        let now = SystemTime::now().duration_since(UNIX_EPOCH)?.as_secs();
        let assertion = jsonwebtoken::encode(&Header::new(Algorithm::RS256), &Claims {
            iss: &self.email, scope: "https://www.googleapis.com/auth/firebase.messaging", aud: TOKEN_URL, iat: now, exp: now + 3600,
        }, &self.key)?;
        let response = self.http.post(TOKEN_URL).form(&[("grant_type", "urn:ietf:params:oauth:grant-type:jwt-bearer"), ("assertion", &assertion)]).send().await?;
        if !response.status().is_success() { bail!("FCM authorization returned {}", response.status()); }
        #[derive(Deserialize)] struct Token { access_token: String, expires_in: u64 }
        let token: Token = response.json().await?;
        *cached = Some((token.access_token.clone(), Instant::now() + Duration::from_secs(token.expires_in.saturating_sub(60).min(3540))));
        Ok(token.access_token)
    }
    pub async fn send(&self, token: &str, data: Value) -> Delivery {
        let access = match self.access_token().await { Ok(t) => t, Err(_) => return Delivery::Failed("FCM authorization failed; check server configuration".into()) };
        let response = match self.http.post(format!("https://fcm.googleapis.com/v1/projects/{}/messages:send", self.project))
            .bearer_auth(access).json(&json!({"message":{"token":token,"data":data,
                "android":{"priority":"high","ttl":"86400s","restricted_package_name":self.package}}})).send().await {
                Ok(r) => r, Err(_) => return Delivery::Failed("FCM request failed".into()),
            };
        let status = response.status();
        if status.is_success() { return Delivery::Sent; }
        if status == reqwest::StatusCode::UNAUTHORIZED { *self.access.lock().await = None; }
        let body: Value = response.json().await.unwrap_or_default();
        let unregistered = body["error"]["details"].as_array().is_some_and(|a| a.iter().any(|d| d["errorCode"] == "UNREGISTERED"));
        if unregistered { Delivery::BadToken("FCM token is no longer registered".into()) }
        else { Delivery::Failed(format!("FCM returned {status}")) }
    }
}

pub fn valid_token(token: &str) -> bool {
    (32..=4096).contains(&token.len()) && token.bytes().all(|b| b.is_ascii_alphanumeric() || b"_:-".contains(&b))
}

#[cfg(test)] mod tests {
    use super::*;
    #[test] fn tokens_are_case_sensitive_ascii_and_bounded() {
        assert!(valid_token(&format!("AbCd_09:-{}", "x".repeat(32))));
        for token in ["a".repeat(31), "a".repeat(4097), format!("{} ", "a".repeat(40)), "é".repeat(40), format!("{}\n", "a".repeat(40))] { assert!(!valid_token(&token)); }
    }
}
