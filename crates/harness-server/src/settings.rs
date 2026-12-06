//! Admin-managed server settings, stored as JSON in `server_settings`.

use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use uuid::Uuid;

/// Who may sign in with Google, and what happens to someone new.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct AuthSettings {
    /// e.g. ["example.com"]; empty = any domain.
    pub google_allowed_domains: Vec<String>,
    /// Exact addresses that are always allowed (on top of the domains).
    pub google_allowed_emails: Vec<String>,
    /// New Google accounts: "invite" (an invite is required), "pending" or "user".
    pub google_signup: String,
}

impl Default for AuthSettings {
    fn default() -> Self {
        Self { google_allowed_domains: vec![], google_allowed_emails: vec![], google_signup: "invite".into() }
    }
}

impl AuthSettings {
    pub fn normalized(mut self) -> Result<Self, String> {
        let clean = |v: Vec<String>| -> Vec<String> {
            let mut out: Vec<String> = v
                .into_iter()
                .map(|s| s.trim().trim_start_matches('@').to_lowercase())
                .filter(|s| !s.is_empty())
                .collect();
            out.sort();
            out.dedup();
            out
        };
        self.google_allowed_domains = clean(self.google_allowed_domains);
        self.google_allowed_emails = clean(self.google_allowed_emails);
        if self.google_allowed_domains.iter().any(|d| d.contains('@') || !d.contains('.')) {
            return Err("domains look like example.com".into());
        }
        if self.google_allowed_emails.iter().any(|e| !e.contains('@')) {
            return Err("emails must contain @".into());
        }
        if !["invite", "pending", "user"].contains(&self.google_signup.as_str()) {
            return Err("google_signup must be invite, pending or user".into());
        }
        Ok(self)
    }

    /// Empty lists allow everyone (an invite is still needed for a new account).
    pub fn allows(&self, email: &str) -> bool {
        if self.google_allowed_domains.is_empty() && self.google_allowed_emails.is_empty() {
            return true;
        }
        let email = email.to_lowercase();
        let domain = email.rsplit_once('@').map(|(_, d)| d).unwrap_or("");
        self.google_allowed_emails.iter().any(|e| *e == email) || self.google_allowed_domains.iter().any(|d| d == domain)
    }
}

const AUTH_KEY: &str = "auth";

pub async fn auth(db: &PgPool) -> sqlx::Result<AuthSettings> {
    let v: Option<serde_json::Value> =
        sqlx::query_scalar("SELECT value FROM server_settings WHERE key = $1").bind(AUTH_KEY).fetch_optional(db).await?;
    Ok(v.and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default())
}

pub async fn set_auth(db: &PgPool, by: Uuid, s: &AuthSettings) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO server_settings (key, value, updated_by) VALUES ($1, $2, $3)
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = now()",
    )
    .bind(AUTH_KEY)
    .bind(serde_json::to_value(s).unwrap_or_default())
    .bind(by)
    .execute(db)
    .await?;
    Ok(())
}

/// One model the admin offers in the pickers.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Default)]
pub struct OfferedModel {
    pub id: String,
    /// Display name; empty = derived from the id.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// Heading the picker groups it under, e.g. "DeepSeek".
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group: Option<String>,
}

/// The admin-managed "models offered" list. Empty = not configured: the pickers
/// then show the default model, recently used models and local ones.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Default)]
#[serde(default)]
pub struct ModelsOffered {
    pub models: Vec<OfferedModel>,
}

pub const MAX_OFFERED_MODELS: usize = 200;

impl ModelsOffered {
    pub fn normalized(self) -> Result<Self, String> {
        let text = |v: Option<String>, what: &str| -> Result<Option<String>, String> {
            let v = v.map(|s| s.trim().to_string()).filter(|s| !s.is_empty());
            if v.as_ref().is_some_and(|s| s.chars().count() > 80) {
                return Err(format!("{what} must be at most 80 characters"));
            }
            Ok(v)
        };
        let mut out: Vec<OfferedModel> = Vec::new();
        for m in self.models {
            let id = m.id.trim().to_string();
            if id.is_empty() {
                continue;
            }
            if id.len() > 200 || id.chars().any(char::is_control) {
                return Err("model ids must be at most 200 characters, without control characters".into());
            }
            if out.iter().any(|o| o.id == id) {
                continue;
            }
            out.push(OfferedModel { id, name: text(m.name, "a display name")?, group: text(m.group, "a group")? });
        }
        if out.len() > MAX_OFFERED_MODELS {
            return Err(format!("offer at most {MAX_OFFERED_MODELS} models"));
        }
        Ok(Self { models: out })
    }
}

const MODELS_KEY: &str = "models_offered";

pub async fn models_offered(db: &PgPool) -> sqlx::Result<ModelsOffered> {
    let v: Option<serde_json::Value> =
        sqlx::query_scalar("SELECT value FROM server_settings WHERE key = $1").bind(MODELS_KEY).fetch_optional(db).await?;
    Ok(v.and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default())
}

pub async fn set_models_offered(db: &PgPool, by: Uuid, s: &ModelsOffered) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO server_settings (key, value, updated_by) VALUES ($1, $2, $3)
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = EXCLUDED.updated_by, updated_at = now()",
    )
    .bind(MODELS_KEY)
    .bind(serde_json::to_value(s).unwrap_or_default())
    .bind(by)
    .execute(db)
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allowlist() {
        let s = AuthSettings::default();
        assert!(s.allows("a@b.com"));
        let s = AuthSettings {
            google_allowed_domains: vec!["Example.com".into()],
            google_allowed_emails: vec![" Friend@gmail.com".into()],
            ..Default::default()
        }
        .normalized()
        .unwrap();
        assert!(s.allows("x@example.com"));
        assert!(s.allows("friend@gmail.com"));
        assert!(!s.allows("x@gmail.com"));
        assert!(!s.allows("x@notexample.com"));
        assert!(AuthSettings { google_signup: "yes".into(), ..Default::default() }.normalized().is_err());
    }

    #[test]
    fn models_offered_normalized() {
        let m = |id: &str, name: Option<&str>| OfferedModel { id: id.into(), name: name.map(Into::into), group: Some("  ".into()) };
        let s = ModelsOffered { models: vec![m(" a/b ", Some(" Nice ")), m("", None), m("a/b", Some("dup")), m("c", Some(""))] }
            .normalized()
            .unwrap();
        assert_eq!(s.models, vec![
            OfferedModel { id: "a/b".into(), name: Some("Nice".into()), group: None },
            OfferedModel { id: "c".into(), name: None, group: None },
        ]);
        assert!(ModelsOffered { models: vec![m("x", Some(&"n".repeat(81)))] }.normalized().is_err());
        assert!(ModelsOffered { models: vec![m("x\ny", None)] }.normalized().is_err());
        let many = (0..=MAX_OFFERED_MODELS).map(|i| m(&format!("m{i}"), None)).collect();
        assert!(ModelsOffered { models: many }.normalized().is_err());
        // Stored JSON without optional fields still reads.
        let v: ModelsOffered = serde_json::from_value(serde_json::json!({ "models": [{ "id": "x" }] })).unwrap();
        assert_eq!(v.models[0].name, None);
    }
}
