//! Sign in to your subscriptions (the official Claude Code, Codex and Kimi Code
//! CLIs) from any client, with as many accounts per subscription as you like.
//!
//! The CLIs run in the account's own workspace runtime, exactly as in the
//! project terminal. Login runs inside a detached tmux session there; clients
//! read its screen (sign-in URL, device code, prompts) and can send a line of
//! input back (for example the code Claude shows after the browser step).
//! Credentials never leave the runtime and are never returned by this API.
//!
//! A subscription is addressed as `claude` (the main account, the CLI's usual
//! sign-in) or `claude.work` (a named account). A named account keeps its
//! sign-in in its own folder, `~/.local/state/harness/accounts/<provider>/<label>`,
//! through the CLI's own setting (CLAUDE_CONFIG_DIR, CODEX_HOME, KIMI_CODE_HOME).

use anyhow::{Context, ensure};
use axum::{
    Json,
    extract::{Path, State},
};
use harness_provisioner::proto::ExecRequest;
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    AppState,
    auth::AuthUser,
    error::{ApiError, ApiResult},
};

const PRELUDE: &str = r#"export PATH="$HOME/.local/harness-clis/node_modules/.bin:$HOME/.local/bin:$PATH"
[ ! -f /etc/harness-provider.env ] || . /etc/harness-provider.env
T="tmux -L harness-providers"
"#;

/// One subscription account: the provider and, for a named account, its label.
#[derive(Clone, Debug, PartialEq)]
struct Acct {
    p: &'static str,
    label: Option<String>,
}

impl Acct {
    /// `claude`, `claude.work`.
    fn id(&self) -> String {
        match &self.label { Some(l) => format!("{}.{l}", self.p), None => self.p.to_string() }
    }
    /// tmux session for its sign-in (labels are plain identifiers).
    fn session(&self) -> String {
        match &self.label { Some(l) => format!("harness-{}-{l}-login", self.p), None => format!("harness-{}-login", self.p) }
    }
    /// Shell lines pointing the CLI at this account's own folder.
    fn env(&self) -> String {
        let Some(l) = &self.label else { return String::new() };
        let var = match self.p { "codex" => "CODEX_HOME", "kimi" => "KIMI_CODE_HOME", _ => "CLAUDE_CONFIG_DIR" };
        format!("export {var}=\"$HOME/.local/state/harness/accounts/{}/{l}\"\nmkdir -p -m 700 \"${var}\"\n", self.p)
    }
}

fn provider(p: &str) -> ApiResult<&'static str> {
    match p {
        "claude" => Ok("claude"),
        "codex" => Ok("codex"),
        "kimi" => Ok("kimi"),
        _ => Err(ApiError::NotFound),
    }
}

/// `claude` or `claude.work` (a known named account of this user).
async fn account(st: &AppState, u: &AuthUser, raw: &str) -> ApiResult<Acct> {
    let (p, label) = match raw.split_once('.') { Some((p, l)) => (p, Some(l)), None => (raw, None) };
    let p = provider(p)?;
    let Some(label) = label.filter(|l| *l != "main") else { return Ok(Acct { p, label: None }) };
    if !crate::provider_bridge::valid_account(label) {
        return Err(ApiError::NotFound);
    }
    let known = crate::provider_bridge::account_labels(st, u.user.id, p).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    if !known.iter().any(|k| k == label) {
        return Err(ApiError::NotFound);
    }
    Ok(Acct { p, label: Some(label.to_string()) })
}

/// Kimi Code keeps its sign-in in this file; it has no status or logout command.
const KIMI_CREDENTIALS: &str = "${KIMI_CODE_HOME:-$HOME/.kimi-code}/credentials/managed:kimi-code.json";

/// Commands are fixed per provider; nothing from the request is interpolated.
fn commands(p: &str) -> (&'static str, String, String) {
    // (login, status, logout)
    match p {
        "codex" => ("codex login --device-auth", "codex login status".into(), "codex logout".into()),
        "kimi" => (
            "kimi login",
            format!("if [ -s \"{KIMI_CREDENTIALS}\" ]; then echo 'Logged in to Kimi Code'; else echo 'Not logged in'; false; fi"),
            format!("rm -f \"{KIMI_CREDENTIALS}\""),
        ),
        _ => ("claude auth login", "claude auth status".into(), "claude auth logout".into()),
    }
}

fn plan(p: &str) -> &'static str {
    match p { "codex" => "ChatGPT plan", "kimi" => "Kimi membership", _ => "Claude plan" }
}

async fn runtime(st: &AppState, u: &AuthUser) -> ApiResult<harness_provisioner::SandboxHandle> {
    let allowed = st.cfg.tools_enabled && crate::sandbox_cfg::sandbox_allowed(st, &u.user).await;
    if !allowed {
        return Err(ApiError::Forbidden("The workspace runtime is not enabled for this account.".into()));
    }
    let manager = st.sandboxes.as_ref().ok_or_else(|| ApiError::BadRequest("This server has no workspace runtime.".into()))?;
    manager.ensure(u.user.id).await.map_err(|e| ApiError::Upstream(format!("Could not start the workspace runtime: {e}")))
}

async fn sh(h: &harness_provisioner::SandboxHandle, script: String, stdin: Option<String>, timeout_ms: u64) -> anyhow::Result<(i32, String)> {
    let mut req = ExecRequest::shell(format!("{PRELUDE}{script}")).timeout_ms(timeout_ms);
    if let Some(input) = stdin {
        req = req.stdin(input.into_bytes());
    }
    req.max_output_bytes = Some(65536);
    let out = h.exec_collect(req).await.context("runtime command failed")?;
    let text = format!("{}{}", out.stdout_lossy(), out.stderr_lossy());
    Ok((out.status.code.unwrap_or(-1), text))
}

/// Remove terminal escape sequences and trailing blank lines.
pub fn clean(screen: &str) -> String {
    let mut out = String::with_capacity(screen.len());
    let mut chars = screen.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\u{1b}' {
            if chars.peek() == Some(&'[') {
                chars.next();
                while let Some(&n) = chars.peek() {
                    chars.next();
                    if n.is_ascii_alphabetic() || n == '~' {
                        break;
                    }
                }
            } else if chars.peek() == Some(&']') {
                // OSC: until BEL or ST.
                while let Some(n) = chars.next() {
                    if n == '\u{7}' {
                        break;
                    }
                    if n == '\u{1b}' {
                        chars.next();
                        break;
                    }
                }
            } else {
                chars.next();
            }
        } else if c == '\r' || (c.is_control() && c != '\n' && c != '\t') {
            continue;
        } else {
            out.push(c);
        }
    }
    out.trim_end().to_string()
}

/// URLs and device-style codes (ABCD-1234) found on the login screen.
pub fn extract(screen: &str) -> (Vec<String>, Option<String>) {
    let mut urls = Vec::new();
    // Long URLs may be wrapped by the terminal; join wrapped lines first.
    let joined = screen.replace("\n", " ");
    for word in joined.split_whitespace() {
        if let Some(start) = word.find("https://") {
            let url: String = word[start..]
                .trim_end_matches(|c: char| matches!(c, ')' | ']' | '.' | ',' | '"' | '\''))
                .to_string();
            if !urls.contains(&url) && url.len() > 10 {
                urls.push(url);
            }
        }
    }
    let code = screen
        .split(|c: char| c.is_whitespace())
        .map(|w| w.trim_matches(|c: char| !c.is_ascii_alphanumeric() && c != '-'))
        .find(|w| {
            let parts: Vec<&str> = w.split('-').collect();
            parts.len() == 2
                && parts.iter().all(|p| (4..=6).contains(&p.len()) && p.chars().all(|c| c.is_ascii_uppercase() || c.is_ascii_digit()))
        })
        .map(str::to_string);
    (urls, code)
}

/// Whether a login screen shows that the sign-in succeeded.
fn login_finished(screen: &str) -> bool {
    let s = screen.to_lowercase();
    ["login successful", "logged in successfully", "successfully logged in", "signed in successfully", "successfully signed in"].iter().any(|p| s.contains(p))
}

async fn provider_state(h: &harness_provisioner::SandboxHandle, a: &Acct) -> anyhow::Result<Value> {
    let p = a.p;
    let (_, status_cmd, _) = commands(p);
    let (env, session) = (a.env(), a.session());
    let script = format!(
        r#"if ! command -v {p} >/dev/null 2>&1; then echo '__NOT_INSTALLED__'; exit 0; fi
{env}echo "__VERSION__ $({p} --version 2>&1 | head -1)"
{status_cmd} 2>&1; echo "__STATUS__ $?"
if $T has-session -t {session} 2>/dev/null; then echo '__LOGIN_SCREEN__'; $T capture-pane -p -J -S -80 -t {session}; fi
"#
    );
    let (_, text) = sh(h, script, None, 30000).await?;
    let name = crate::provider_bridge::provider_name(p);
    let base = json!({
        "provider": p, "id": a.id(), "account": a.label.clone().unwrap_or_else(|| "main".into()),
        "name": match &a.label { Some(l) => format!("{name} · {l}"), None => name.to_string() },
        "plan": plan(p), "installable": p == "kimi",
    });
    if text.contains("__NOT_INSTALLED__") {
        let mut v = base;
        v["installed"] = json!(false);
        v["signed_in"] = json!(false);
        v["detail"] = json!(format!("{name} isn't installed in your workspace yet."));
        return Ok(v);
    }
    let version = text.lines().find_map(|l| l.strip_prefix("__VERSION__ ")).unwrap_or("").trim().to_string();
    let (before_screen, screen) = match text.split_once("__LOGIN_SCREEN__") {
        Some((a, b)) => (a.to_string(), Some(clean(b))),
        None => (text.clone(), None),
    };
    let code: i32 = before_screen
        .lines()
        .find_map(|l| l.strip_prefix("__STATUS__ "))
        .and_then(|c| c.trim().parse().ok())
        .unwrap_or(1);
    let detail: String = before_screen
        .lines()
        .filter(|l| !l.starts_with("__VERSION__") && !l.starts_with("__STATUS__"))
        .collect::<Vec<_>>()
        .join("\n");
    let detail = clean(&detail);
    let signed_in = signed_in_status(code, &detail);
    // A finished sign-in can leave its screen open ("Press Enter to continue").
    // Once the CLI reports signed in and the screen says so, close it, so clients
    // see the sign-in as done rather than still in progress.
    let mut screen = screen;
    if signed_in && screen.as_deref().is_some_and(login_finished) {
        sh(h, format!("$T kill-session -t {session} 2>/dev/null || true"), None, 10000).await?;
        screen = None;
    }
    let login = screen.map(|s| {
        let (urls, device_code) = extract(&s);
        json!({"active": true, "screen": s, "urls": urls, "code": device_code})
    });
    let mut v = base;
    v["installed"] = json!(true);
    v["version"] = json!(version);
    v["signed_in"] = json!(signed_in);
    v["detail"] = json!(detail.chars().take(2000).collect::<String>());
    v["login"] = json!(login);
    Ok(v)
}

async fn state(h: &harness_provisioner::SandboxHandle, a: &Acct) -> ApiResult<Json<Value>> {
    Ok(Json(provider_state(h, a).await.map_err(|e| ApiError::Upstream(e.to_string()))?))
}

/// Offer subscriptions with a verified sign-in, not merely an installed CLI.
/// Keep the last observed state while the workspace sleeps; opening the picker
/// must not provision or start a workspace. Credentials never leave it.
pub async fn available_chat_entries(st: &AppState, u: &AuthUser) -> anyhow::Result<Vec<Value>> {
    let named = crate::provider_bridge::all_accounts(st, u.user.id).await?;
    let key = format!("provider_picker:{}", u.user.id);
    let saved: Option<Value> = sqlx::query_scalar("SELECT value FROM server_settings WHERE key=$1")
        .bind(&key).fetch_optional(&st.db).await?;
    let mut signed: std::collections::HashSet<String> = saved.clone()
        .and_then(|v| serde_json::from_value(v).ok()).unwrap_or_default();
    if let Some(manager) = &st.sandboxes {
        if let Some(h) = manager.connected(u.user.id).await? {
            let mut accounts = Vec::new();
            for p in crate::provider_bridge::SUBSCRIPTIONS {
                accounts.push(Acct { p, label: None });
                accounts.extend(named.iter().filter(|(np, l)| np == p && crate::provider_bridge::valid_account(l))
                    .map(|(_, l)| Acct { p, label: Some(l.clone()) }));
            }
            let results = futures::future::join_all(accounts.iter().map(|a| async {
                let (_, command, _) = commands(a.p);
                let result = tokio::time::timeout(std::time::Duration::from_secs(8),
                    sh(&h, format!("{}{command}", a.env()), None, 6000)).await;
                (a.id(), result)
            })).await;
            for (id, result) in results {
                if let Ok(Ok((code, text))) = result {
                    if signed_in_status(code, &text) { signed.insert(id); } else { signed.remove(&id); }
                }
            }
            signed.retain(|id| accounts.iter().any(|a| a.id() == *id));
            let value = json!(signed);
            if saved.as_ref() != Some(&value) {
                sqlx::query("INSERT INTO server_settings(key,value) VALUES($1,$2) ON CONFLICT(key) DO UPDATE SET value=EXCLUDED.value")
                    .bind(&key).bind(value).execute(&st.db).await?;
            }
        }
    }
    let entries = crate::provider_bridge::chat_entries(std::env::var("HARNESS_ACCOUNT_MODELS").ok().as_deref(), &named);
    Ok(filter_signed_in(entries, &signed))
}

fn signed_in_status(code: i32, text: &str) -> bool {
    let lower = text.to_lowercase();
    code == 0 && !["not logged in", "not signed in", "\"loggedin\": false", "\"loggedin\":false"]
        .iter().any(|s| lower.contains(s))
}

fn filter_signed_in(entries: Vec<Value>, signed: &std::collections::HashSet<String>) -> Vec<Value> {
    entries.into_iter().filter(|e| {
        let p = e["provider"].as_str().unwrap_or("");
        match e["subscription_account"].as_str() {
            Some(a) => signed.contains(&format!("{p}.{a}")),
            None => signed.iter().any(|a| a == p || a.starts_with(&format!("{p}."))),
        }
    }).collect()
}

/// GET /v1/providers: every subscription account (main, then named ones) and its sign-in state.
pub async fn list(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    let h = runtime(&st, &u).await?;
    let named = crate::provider_bridge::all_accounts(&st, u.user.id).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    let mut data = Vec::new();
    for p in crate::provider_bridge::SUBSCRIPTIONS {
        let p = provider(p)?;
        data.push(provider_state(&h, &Acct { p, label: None }).await.map_err(|e| ApiError::Upstream(e.to_string()))?);
        for (_, label) in named.iter().filter(|(np, _)| np == p) {
            data.push(provider_state(&h, &Acct { p, label: Some(label.clone()) }).await.map_err(|e| ApiError::Upstream(e.to_string()))?);
        }
    }
    Ok(Json(json!({ "data": data })))
}

/// GET /v1/providers/{p}
pub async fn get(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let h = runtime(&st, &u).await?;
    state(&h, &a).await
}

#[derive(Deserialize)]
pub struct NewAccount {
    label: String,
}

/// Most named accounts per subscription.
const MAX_ACCOUNTS: usize = 5;

/// POST /v1/providers/{p}/accounts `{label}`: add a named account (then sign it in).
pub async fn add_account(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>, Json(body): Json<NewAccount>) -> ApiResult<Json<Value>> {
    let p = provider(&p)?;
    let label = body.label.trim().to_lowercase();
    if label == "main" || !crate::provider_bridge::valid_account(&label) {
        return Err(ApiError::BadRequest("Name the account with lowercase letters, digits and _, starting with a letter (up to 20), such as work".into()));
    }
    let known = crate::provider_bridge::account_labels(&st, u.user.id, p).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    if known.contains(&label) {
        return Err(ApiError::Conflict(format!("You already have a {} account called {label}", crate::provider_bridge::provider_name(p))));
    }
    if known.len() >= MAX_ACCOUNTS {
        return Err(ApiError::BadRequest(format!("You can add up to {MAX_ACCOUNTS} more accounts per subscription")));
    }
    let h = runtime(&st, &u).await?;
    let mut tx = crate::db::tenant_tx(&st.db, u.user.id).await?;
    sqlx::query("INSERT INTO provider_accounts (owner_id, provider, label) VALUES ($1, $2, $3)").bind(u.user.id).bind(p).bind(&label).execute(&mut *tx).await?;
    tx.commit().await?;
    state(&h, &Acct { p, label: Some(label) }).await
}

/// DELETE /v1/providers/{p.label}: sign a named account out and remove it.
pub async fn remove_account(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let Some(label) = a.label.clone() else { return Err(ApiError::BadRequest("The main account can be signed out, not removed".into())) };
    let h = runtime(&st, &u).await?;
    let (_, _, logout_cmd) = commands(a.p);
    // The label is a checked identifier; the folder is this account's own.
    let script = format!(
        "$T kill-session -t {} 2>/dev/null || true\n{}{logout_cmd} >/dev/null 2>&1 || true\nrm -rf \"$HOME/.local/state/harness/accounts/{}/{label}\"",
        a.session(), a.env(), a.p
    );
    sh(&h, script, None, 30000).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    let mut tx = crate::db::tenant_tx(&st.db, u.user.id).await?;
    sqlx::query("DELETE FROM provider_accounts WHERE owner_id=$1 AND provider=$2 AND label=$3").bind(u.user.id).bind(a.p).bind(&label).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(json!({ "deleted": true })))
}

/// The npm packages an Install installs into the account's private CLI folder.
/// Kimi Code needs Node 22.19 or later; the `node` package brings it along.
fn packages(p: &str) -> Option<&'static str> {
    match p { "kimi" => Some("node@22 @moonshot-ai/kimi-code"), _ => None }
}

/// POST /v1/providers/{p}/install: install the subscription's official CLI in the
/// account's own workspace (only when the person asks, from Settings).
pub async fn install(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let pkgs = packages(a.p).ok_or_else(|| ApiError::BadRequest("This subscription's CLI comes with the workspace".into()))?;
    let h = runtime(&st, &u).await?;
    let script = format!(
        r#"command -v npm >/dev/null 2>&1 || {{ echo "npm is not available in this workspace runtime." >&2; exit 3; }}
mkdir -p "$HOME/.local/harness-clis" && cd "$HOME/.local/harness-clis"
[ -f package.json ] || echo '{{}}' > package.json
npm install --no-fund --no-audit --loglevel=error {pkgs} 2>&1 | tail -20
"#
    );
    let (code, text) = sh(&h, script, None, 540_000).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    if code != 0 {
        return Err(ApiError::BadRequest(format!("Install failed: {}", clean(&text).chars().take(1500).collect::<String>())));
    }
    state(&h, &a).await
}

/// POST /v1/providers/{p}/login: start (or restart) the official login flow.
pub async fn login(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let h = runtime(&st, &u).await?;
    let (login_cmd, _, _) = commands(a.p);
    let (pp, env, session) = (a.p, a.env(), a.session());
    // The account's folder setting is exported before tmux starts, so the login inherits it.
    let script = format!(
        r#"command -v {pp} >/dev/null 2>&1 || {{ echo "{pp} is not installed in this workspace runtime." >&2; exit 3; }}
command -v tmux >/dev/null 2>&1 || {{ echo "tmux is not installed in this workspace runtime." >&2; exit 3; }}
{env}$T kill-session -t {session} 2>/dev/null || true
$T new-session -d -x 200 -y 50 -s {session} "{env_inline}{login_cmd}; echo; echo '[sign-in finished: you can close this]'; sleep 600"
for i in 1 2 3 4 5 6 7 8; do sleep 1; if $T capture-pane -p -t {session} | grep -q 'https://'; then break; fi; done
"#,
        env_inline = a.env().replace('\n', "; ").replace('"', "\\\""),
    );
    let (code, text) = sh(&h, script, None, 30000).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    if code != 0 {
        return Err(ApiError::BadRequest(clean(&text)));
    }
    state(&h, &a).await
}

#[derive(Deserialize)]
pub struct Input {
    /// A line of text to type (sent literally, then Enter), e.g. Claude's authentication code.
    #[serde(default)]
    text: Option<String>,
    /// Or one special key: enter, up, down, escape.
    #[serde(default)]
    key: Option<String>,
}

/// POST /v1/providers/{p}/login/input: type into the login screen.
pub async fn input(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>, Json(body): Json<Input>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let session = a.session();
    let h = runtime(&st, &u).await?;
    let (script, stdin) = match (body.text, body.key.as_deref()) {
        (Some(text), _) => {
            let text = text.trim().to_string();
            if text.is_empty() || text.chars().count() > 4000 || text.chars().any(|c| c.is_control()) {
                return Err(ApiError::BadRequest("enter one line of text (up to 4000 characters)".into()));
            }
            // The text arrives on stdin and is passed as one quoted argument.
            (format!(r#"$T has-session -t {session} 2>/dev/null || {{ echo 'No sign-in is in progress. Start it again.' >&2; exit 3; }}
$T send-keys -t {session} -l "$(cat)"; $T send-keys -t {session} Enter; sleep 3"#), Some(text))
        }
        (None, Some(key)) => {
            let key = match key {
                "enter" => "Enter",
                "up" => "Up",
                "down" => "Down",
                "escape" => "Escape",
                _ => return Err(ApiError::BadRequest("key must be enter, up, down or escape".into())),
            };
            (format!(r#"$T has-session -t {session} 2>/dev/null || {{ echo 'No sign-in is in progress. Start it again.' >&2; exit 3; }}
$T send-keys -t {session} {key}; sleep 2"#), None)
        }
        (None, None) => return Err(ApiError::BadRequest("send text or key".into())),
    };
    let (code, text) = sh(&h, script, stdin, 20000).await.map_err(|e| ApiError::Upstream(e.to_string()))?;
    if code != 0 {
        return Err(ApiError::BadRequest(clean(&text)));
    }
    state(&h, &a).await
}

/// DELETE /v1/providers/{p}/login: cancel a sign-in in progress.
pub async fn cancel(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let h = runtime(&st, &u).await?;
    sh(&h, format!("$T kill-session -t {} 2>/dev/null || true", a.session()), None, 10000)
        .await
        .map_err(|e| ApiError::Upstream(e.to_string()))?;
    state(&h, &a).await
}

/// POST /v1/providers/{p}/logout: sign the CLI out in the runtime.
pub async fn logout(State(st): State<AppState>, u: AuthUser, Path(p): Path<String>) -> ApiResult<Json<Value>> {
    let a = account(&st, &u, &p).await?;
    let h = runtime(&st, &u).await?;
    let (_, _, logout_cmd) = commands(a.p);
    let (code, text) = sh(&h, format!("$T kill-session -t {} 2>/dev/null || true\n{}{logout_cmd} 2>&1", a.session(), a.env()), None, 30000)
        .await
        .map_err(|e| ApiError::Upstream(e.to_string()))?;
    ensure_ok(code, &text)?;
    state(&h, &a).await
}

fn ensure_ok(code: i32, text: &str) -> ApiResult<()> {
    let r: anyhow::Result<()> = (|| {
        ensure!(code == 0, "{}", clean(text));
        Ok(())
    })();
    r.map_err(|e| ApiError::BadRequest(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picker_requires_sign_in_for_each_account() {
        let entries = || crate::provider_bridge::chat_entries(None, &[("codex".into(), "work".into()), ("codex".into(), "empty".into())]);
        assert!(filter_signed_in(entries(), &Default::default()).is_empty());
        let signed = ["codex.work".to_string()].into_iter().collect();
        let visible = filter_signed_in(entries(), &signed);
        assert!(!visible.is_empty());
        assert!(visible.iter().all(|e| e["provider"] == "codex"));
        assert!(visible.iter().any(|e| e["subscription_account"] == "work"));
        assert!(visible.iter().all(|e| e["subscription_account"] != "empty"));
        assert!(!signed_in_status(0, r#"{"loggedIn":false}"#));
        assert!(!signed_in_status(1, "Logged in"));
        assert!(signed_in_status(0, "Logged in using ChatGPT"));
    }

    #[test]
    fn finished_sign_in_screens_are_recognised() {
        assert!(login_finished("Login successful. Press Enter to continue…"));
        assert!(login_finished("Successfully logged in"));
        assert!(!login_finished("Browser didn't open? Use the url below to sign in:\nhttps://claude.ai/oauth/authorize?x\nPaste code here if prompted >"));
        assert!(!login_finished("Enter this one-time code ABCD-1234"));
    }

    #[test]
    fn cleans_escape_sequences() {
        assert_eq!(clean("\u{1b}[1mHello\u{1b}[0m\r\nworld\n\n"), "Hello\nworld");
        assert_eq!(clean("\u{1b}]8;;https://x\u{7}link\u{1b}]8;;\u{7}"), "link");
    }

    #[test]
    fn finds_urls_and_device_codes() {
        let screen = "Open https://auth.openai.com/codex/device\nEnter code: ABCD-1234 (expires in 15m)";
        let (urls, code) = extract(screen);
        assert_eq!(urls, vec!["https://auth.openai.com/codex/device".to_string()]);
        assert_eq!(code.as_deref(), Some("ABCD-1234"));
        let (_, none) = extract("version 2.1.333 build-2026");
        assert_eq!(none, None);
    }

    #[test]
    fn only_known_providers() {
        assert!(provider("claude").is_ok());
        assert!(provider("codex").is_ok());
        assert!(provider("kimi").is_ok());
        assert!(provider("claude;rm").is_err());
    }

    #[test]
    fn named_accounts_get_their_own_folder_and_session() {
        let main = Acct { p: "claude", label: None };
        assert_eq!((main.id(), main.session(), main.env()), ("claude".into(), "harness-claude-login".into(), String::new()));
        let work = Acct { p: "codex", label: Some("work".into()) };
        assert_eq!(work.id(), "codex.work");
        assert_eq!(work.session(), "harness-codex-work-login");
        assert!(work.env().starts_with("export CODEX_HOME=\"$HOME/.local/state/harness/accounts/codex/work\""));
        assert!(Acct { p: "kimi", label: Some("x".into()) }.env().contains("KIMI_CODE_HOME"));
        assert!(commands("kimi").1.contains("managed:kimi-code.json"));
        assert_eq!(packages("kimi"), Some("node@22 @moonshot-ai/kimi-code"));
        assert_eq!(packages("claude"), None);
    }
}
