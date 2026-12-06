//! Scoped local-model access for official CLI sessions, and model-to-CLI delegation.
use std::time::Duration;
use anyhow::{Context, ensure};
use axum::{Json, extract::State, http::{HeaderMap, header}};
use harness_provisioner::{SandboxHandle, proto::ExecRequest};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;
use crate::{AppState, accounts, engine::ChatMessage, engine_sched::Priority, error::{ApiError, ApiResult}};

const SCRIPT: &str = include_str!("provider_delegate.py");
const INSTALL: &str = r#"import json,os,pathlib,sys,tempfile
d=json.load(sys.stdin)
home=pathlib.Path.home()
def write(path,content,mode):
 path.parent.mkdir(parents=True,exist_ok=True,mode=0o700)
 fd,tmp=tempfile.mkstemp(dir=path.parent)
 try:
  with os.fdopen(fd,'w') as f:f.write(content)
  os.chmod(tmp,mode);os.replace(tmp,path)
 finally:
  if os.path.exists(tmp):os.unlink(tmp)
write(home/'.local/lib/harness/delegate.py',d['script'],0o700)
write(home/'.local/bin/harness-delegate','#!/bin/sh\nexec python3 "$HOME/.local/lib/harness/delegate.py" "$@"\n',0o700)
if 'token' in d:write(home/'.local/state/harness/bridge.json',json.dumps({'url':d['url'],'token':d['token']}),0o600)
"#;

pub const ROLES: [&str; 5] = ["consultant","planner","coder","reviewer","qa"];

/// The delegation tool, listing the user's own roles. `cli`: the workspace is
/// available, so Claude and Codex (and `provider`) can be used.
pub fn definition(roles: &[crate::roles::Role], cli: bool) -> Value {
    let names: Vec<&str> = roles.iter().map(|r| r.name.as_str()).collect();
    let list = roles.iter().map(|r| if r.description.is_empty() { format!("- {}", r.name) } else { format!("- {}: {}", r.name, r.description) }).collect::<Vec<_>>().join("\n");
    let mut props = json!({
        "role": { "type": "string", "enum": names },
        "mode": { "type": "string", "enum": ["consult", "work"] },
        "prompt": { "type": "string", "maxLength": 48000 },
    });
    let direct = if cli {
        props["provider"] = json!({ "type": "string", "enum": ["claude", "codex", "deepseek"] });
        " Or name a `provider` (claude, codex, deepseek) directly."
    } else {
        ""
    };
    let description = format!(
        "Ask one of the user's roles for an answer, second opinion, plan, review, code or QA. Each role has its own models (the first answers, the rest are backups) and may have its own instructions. When the user's instructions or message name a role (\"the advisor role\", @advisor), use that role. Roles:\n{list}\n{direct} Supply a self-contained task and context; it can't see this chat. In a project, consult mode can read and list files but cannot run shell commands or edit; supply command output when needed. Work mode uses Burrow's project tools to edit and test with the role's selected model, including subscription and API models. Use work only for an authorized coding task; review the returned results. One worker at a time, no recursive delegation."
    );
    json!({"type":"function","function":{"name":"delegate_agent","description":description,"parameters":{"type":"object","properties":props,"required":["prompt"],"additionalProperties":false}}})
}

/// One delegation target: a provider, for Claude/Codex/Kimi an optional model
/// name, and optionally which of the user's accounts (`claude.work:...`).
/// Without an account, the user's accounts are tried in order (see [`accounts_for`]).
#[derive(Debug, Clone, PartialEq, Default)]
pub struct Target { pub provider: String, pub model: Option<String>, pub account: Option<String> }

/// Subscription CLIs that run on the user's own sign-in.
pub const SUBSCRIPTIONS: [&str; 3] = ["claude", "codex", "kimi"];

/// An account label: lowercase, starts with a letter, up to 20 characters.
pub fn valid_account(a: &str) -> bool {
    !a.is_empty() && a.len() <= 20 && a.as_bytes()[0].is_ascii_lowercase() && a.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
}

fn parse_target(raw: &str) -> anyhow::Result<Target> {
    let (head, model) = match raw.split_once(':') { Some((p, m)) => (p, Some(m)), None => (raw, None) };
    let (provider, account) = match head.split_once('.') { Some((p, a)) => (p, Some(a)), None => (head, None) };
    ensure!(matches!(provider,"claude"|"codex"|"kimi"|"deepseek"), "Unknown provider {provider:?} in delegation roles");
    if let Some(a) = account {
        ensure!(provider != "deepseek" && valid_account(a), "Invalid account name {a:?}: lowercase letters, digits and _");
    }
    if let Some(m) = model {
        ensure!(!m.is_empty() && m.len() <= 64 && !m.starts_with('-') && m.chars().all(|c| c.is_ascii_alphanumeric() || "._-".contains(c)), "Invalid model name {m:?} in delegation roles");
    }
    // "main" is the usual sign-in, the same as naming no account.
    let account = account.filter(|a| *a != "main").map(str::to_owned);
    Ok(Target{provider:provider.to_owned(), model:model.filter(|_| provider!="deepseek").map(str::to_owned), account})
}

/// Reads HARNESS_DELEGATE_ROLES, e.g. {"reviewer":["claude:claude-opus-5-5","codex:gpt-5.6-sol"]}.
/// Every chain ends with the local model, so a role still answers when both cloud models fail.
pub fn role_chain(config: Option<&str>, role: &str) -> anyhow::Result<Vec<Target>> {
    ensure!(ROLES.contains(&role), "Choose a role: consultant, planner, coder, reviewer or qa");
    let mut chain = Vec::new();
    if let Some(raw) = config.filter(|c| !c.trim().is_empty()) {
        let map: std::collections::HashMap<String, Vec<String>> = serde_json::from_str(raw).context("HARNESS_DELEGATE_ROLES must map each role to a list of provider:model entries")?;
        for t in map.get(role).into_iter().flatten() { chain.push(parse_target(t)?); }
    }
    let local = Target{provider:"deepseek".into(), ..Default::default()};
    if !chain.contains(&local) { chain.push(local); }
    chain.truncate(4);
    Ok(chain)
}

pub fn validate(provider: &str, prompt: &str) -> anyhow::Result<()> {
    ensure!(matches!(provider,"claude"|"codex"|"kimi"|"deepseek"), "Choose claude, codex, kimi or deepseek");
    ensure!(!prompt.trim().is_empty() && prompt.len() <= 48000, "Provide a task and context, up to 48 KB");
    Ok(())
}

async fn install(h: &SandboxHandle, payload: Value) -> anyhow::Result<()> {
    let output=h.exec_collect(ExecRequest::new(["python3","-c",INSTALL]).stdin(payload.to_string().into_bytes()).timeout_ms(10000)).await?;
    ensure!(output.status.code==Some(0), "Could not install the account's provider bridge");
    Ok(())
}

/// Called only after owner/runtime authorization. The capability inherits device-session revocation.
pub async fn configure(st: &AppState, owner: Uuid, session: Uuid, h: &SandboxHandle) -> anyhow::Result<()> {
    let Ok(url)=std::env::var("HARNESS_PROVIDER_BRIDGE_URL") else { return Ok(()) };
    let parsed=reqwest::Url::parse(&url)?;
    ensure!(parsed.scheme()=="https" && parsed.username().is_empty() && parsed.password().is_none(), "Provider bridge needs an HTTPS URL without credentials");
    let token=accounts::random_token("hpb_");
    let mut tx=st.db.begin().await?;
    sqlx::query("SELECT id FROM users WHERE id=$1 FOR UPDATE").bind(owner).execute(&mut *tx).await?;
    sqlx::query("DELETE FROM provider_bridge_tokens WHERE owner_id=$1 OR expires_at<now()").bind(owner).execute(&mut *tx).await?;
    sqlx::query("INSERT INTO provider_bridge_tokens(token_hash,owner_id,session_id,expires_at) VALUES($1,$2,$3,now()+interval '7 days')")
        .bind(accounts::hash_token(&token)).bind(owner).bind(session).execute(&mut *tx).await?;
    let endpoint=if std::env::var("HARNESS_PROVIDER_BRIDGE_UPSTREAM").is_ok() {"http://harness-provider.internal/v1/provider-bridge/completions".to_owned()} else {url};
    install(h,json!({"script":SCRIPT,"url":endpoint,"token":token})).await?;
    tx.commit().await?;
    Ok(())
}

async fn local_answer(st: &AppState, prompt: &str) -> anyhow::Result<String> {
    tokio::time::timeout(Duration::from_secs(230), async {
        let _permit=st.engine_slots.acquire(Priority::Interactive).await;
        let model=st.engine.default_model().await?;
        st.engine.complete(&model,&[
            ChatMessage::new("system","You are a bounded consultant to another agent. Answer only the supplied task and context. Return advice, analysis or code as text; do not claim to have executed tests or changed files. You have no tools or access to account history."),
            ChatMessage::new("user",prompt),
        ],4096).await
    }).await.context("Local model delegation timed out")?
}

async fn resolve(pool:&sqlx::PgPool,hash:&[u8])->sqlx::Result<Option<Uuid>> {
    sqlx::query_scalar("SELECT b.owner_id FROM provider_bridge_tokens b JOIN sessions s ON s.id=b.session_id AND s.user_id=b.owner_id JOIN users u ON u.id=b.owner_id WHERE b.token_hash=$1 AND b.expires_at>now() AND s.revoked_at IS NULL AND s.expires_at>now() AND NOT u.disabled AND NOT u.must_change_password AND u.role<>'pending'")
        .bind(hash).fetch_optional(pool).await
}

#[derive(Deserialize)] pub struct Request { prompt: String }
pub async fn complete(State(st): State<AppState>, headers: HeaderMap, Json(input): Json<Request>) -> ApiResult<Json<Value>> {
    validate("deepseek",&input.prompt).map_err(|e|ApiError::BadRequest(e.to_string()))?;
    let token=headers.get(header::AUTHORIZATION).and_then(|h|h.to_str().ok()).and_then(|h|h.strip_prefix("Bearer hpb_")).ok_or(ApiError::Unauthorized)?;
    let hash=accounts::hash_token(&format!("hpb_{token}"));
    let owner=resolve(&st.db,&hash).await?;
    let owner=owner.ok_or(ApiError::Unauthorized)?;
    let user=accounts::get_user(&st.db,owner).await?;
    if !st.cfg.tools_enabled || !crate::sandbox_cfg::sandbox_allowed(&st,&user).await {return Err(ApiError::Forbidden("Workspace access is disabled".into()));}
    let accepted=sqlx::query("UPDATE provider_bridge_tokens SET last_call_at=now() WHERE token_hash=$1 AND (last_call_at IS NULL OR last_call_at<now()-interval '240 seconds')")
        .bind(hash).execute(&st.db).await?.rows_affected();
    if accepted==0 {return Err(ApiError::TooManyRequests);}
    let answer=local_answer(&st,&input.prompt).await;
    sqlx::query("UPDATE provider_bridge_tokens SET last_call_at=NULL WHERE token_hash=$1").bind(accounts::hash_token(&format!("hpb_{token}"))).execute(&st.db).await?;
    let text=answer.map_err(|e|ApiError::Upstream(e.to_string()))?;
    Ok(Json(json!({"text":text})))
}

pub async fn delegate(st: &AppState, spec: &crate::runs::RunSpec, args: &Value, run: &std::sync::Arc<crate::runs::RunState>, call_id: &str, cancel: tokio_util::sync::CancellationToken) -> anyhow::Result<crate::tools::ToolOutput> {
    ensure!(spec.autonomy.may_delegate() && spec.remote.is_none(), "Delegation needs an owner-controlled chat");
    let prompt=args["prompt"].as_str().unwrap_or("");
    let Some(role_name)=args["role"].as_str() else {
        ensure!(spec.sandbox, "Claude and Codex need your workspace, which this chat doesn't have");
        let provider=args["provider"].as_str().unwrap_or("");
        let mode=args["mode"].as_str().unwrap_or("consult");
        validate(provider,prompt)?;
        ensure!(matches!(mode,"consult"|"work"),"Choose consult or work mode");
        ensure!(mode!="work" || spec.project.is_some(),"Work mode requires a project chat");
        let model=if provider=="deepseek" {st.engine.default_model().await?} else {provider.to_owned()};
        let task=json!({"goal":prompt,"context":"Inspect current work before editing; preserve existing changes."});
        let text=crate::autonomy::tools::delegate_scoped(st,spec,run,call_id,&task,cancel,Some((&model,"Use only Burrow tools; report actual verification and blockers.")),mode=="consult").await?;
        return Ok(crate::tools::ToolOutput{text,sources:vec![]});
    };
    validate("deepseek",prompt)?;
    let role={
        let mut tx=crate::db::tenant_tx(&st.db,spec.owner).await?;
        let r=crate::roles::by_name(&mut tx,spec.owner,role_name).await?;
        tx.commit().await?;
        r.with_context(|| format!("There's no role called {role_name}; the user's roles are listed in this tool's description"))?
    };
    let default_mode=if role.mode=="work" && spec.project.is_some() {"work"} else {"consult"};
    let mode=args["mode"].as_str().unwrap_or(default_mode);
    ensure!(matches!(mode,"consult"|"work"),"Choose consult or work mode");
    let system=crate::roles::system_for(Some(&role));
    let mut failures=Vec::new();
    for configured in &role.models {
        ensure!(!cancel.is_cancelled(), "Delegation stopped");
        let entry = if configured == "current" { &spec.model } else { configured };
        let label=crate::roles::label(entry);
        let result=match crate::roles::classify(entry) {
            Err(e)=>Err(anyhow::anyhow!(e)),
            Ok(crate::roles::Entry::Cli(target,effort)) if mode=="consult" && spec.project.is_none() => {
                consult_cli(st,spec.owner,&target,effort.as_deref(),&format!("{system}\n\n{prompt}"),250000).await
            },
            Ok(_) if mode=="work" || spec.project.is_some() => {
                ensure!(spec.sandbox && spec.project.is_some(), "Project delegation requires a project workspace");
                let model = if matches!(crate::roles::classify(entry), Ok(crate::roles::Entry::Local)) { st.engine.default_model().await? } else { entry.clone() };
                let task = json!({"goal":format!("{}: {}",role.name,prompt),"context":"A previous fallback attempt may have changed files. Inspect current work before editing; preserve it and report verification."});
                crate::autonomy::tools::delegate_scoped(st,spec,run,call_id,&task,cancel.clone(),Some((&model,&format!("Role: {}. {}\n{}",role.name,role.description,role.instructions))),mode=="consult").await
            },
            Ok(_)=>crate::roles::answer_direct(st,spec.owner,entry,&system,prompt,4096).await,
        };
        match result {
            Ok(text) if !text.trim().is_empty() => {
                let note=if failures.is_empty() {String::new()} else {format!(" after fallback; failed: {}",failures.join("; "))};
                return Ok(crate::tools::ToolOutput{text:format!("[{} answered by {label}{note}]\n{}",role.name,text.trim()),sources:vec![]});
            }
            Ok(_)=>failures.push(format!("{label}: returned no answer")),
            Err(e)=>failures.push(format!("{label}: {}",e.to_string().chars().take(300).collect::<String>())),
        }
    }
    anyhow::bail!("Every model for the {} role failed: {}",role.name,failures.join("; "))
}

/// The user's named accounts for a subscription, oldest first.
pub async fn account_labels(st: &AppState, owner: Uuid, provider: &str) -> anyhow::Result<Vec<String>> {
    let mut tx=crate::db::tenant_tx(&st.db,owner).await?;
    let rows:Vec<String>=sqlx::query_scalar("SELECT label FROM provider_accounts WHERE owner_id=$1 AND provider=$2 ORDER BY created_at, label")
        .bind(owner).bind(provider).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(rows)
}

/// Every named account of every subscription: `(provider, label)`.
pub async fn all_accounts(st: &AppState, owner: Uuid) -> anyhow::Result<Vec<(String, String)>> {
    let mut tx=crate::db::tenant_tx(&st.db,owner).await?;
    let rows:Vec<(String,String)>=sqlx::query_as("SELECT provider, label FROM provider_accounts WHERE owner_id=$1 ORDER BY provider, created_at, label")
        .bind(owner).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(rows)
}

/// The accounts to try for a target: the named one only, or main then every
/// named account when none is named ("this model from any of my accounts").
pub async fn accounts_for(st: &AppState, owner: Uuid, target: &Target) -> Vec<Target> {
    if target.account.is_some() || !SUBSCRIPTIONS.contains(&target.provider.as_str()) {
        return vec![target.clone()];
    }
    let mut out=vec![target.clone()];
    for label in account_labels(st,owner,&target.provider).await.unwrap_or_default() {
        out.push(Target{account:Some(label),..target.clone()});
    }
    out
}

/// Whether another account might succeed where this one failed: signed out,
/// out of usage or rate limited. Other failures (a bad request, a tool error)
/// are not retried, so a reply that already acted isn't run twice.
pub fn worth_another_account(error: &str) -> bool {
    let e=error.to_lowercase();
    ["limit","quota","rate","429","401","403","not logged","not signed","log in","login","sign in","signed out","auth","credit","usage","exhausted","expired","didn't answer"]
        .iter().any(|k| e.contains(k))
}

/// Run `f` on each account [`accounts_for`] gives, until one answers.
pub async fn across_accounts<F, Fut>(st: &AppState, owner: Uuid, target: &Target, mut f: F) -> anyhow::Result<String>
where F: FnMut(Target) -> Fut, Fut: std::future::Future<Output = anyhow::Result<String>> {
    let tries=accounts_for(st,owner,target).await;
    let several=tries.len()>1;
    let mut failures=Vec::new();
    for t in tries {
        let name=t.account.clone().unwrap_or_else(||"main".into());
        match f(t).await {
            Ok(text) => return Ok(text),
            Err(e) => {
                let msg=e.to_string();
                let again=worth_another_account(&msg);
                failures.push(format!("{name} account: {}",msg.chars().take(300).collect::<String>()));
                if !again { break; }
            }
        }
    }
    if several { anyhow::bail!("{}",failures.join("; ")) }
    anyhow::bail!("{}",failures.pop().unwrap_or_default().split_once(": ").map(|(_,m)|m.to_string()).unwrap_or_default())
}

#[allow(clippy::too_many_arguments)]
async fn run_cli(st: &AppState, owner: Uuid, h: &SandboxHandle, target: &Target, effort: Option<&str>, mode: &str, prompt: &str, timeout_ms: u64, cwd: Option<String>, github_env: Vec<(String,String)>) -> anyhow::Result<String> {
    let provider=target.provider.as_str();
    install(h,json!({"script":SCRIPT})).await?;
    // No prompt interpolated into a shell command; arguments and stdin remain data.
    // provider, mode and model are validated by the callers to plain identifiers.
    let model=target.model.as_deref().map(|m|format!(" --model {m}")).unwrap_or_default();
    // Only levels from `efforts()` reach the shell.
    let effort=effort.filter(|e|efforts(provider).contains(e)).map(|e|format!(" --effort {e}")).unwrap_or_default();
    // Account labels are checked by `parse_target` to plain identifiers.
    let account=target.account.as_deref().filter(|a|valid_account(a)).map(|a|format!(" --account {a}")).unwrap_or_default();
    let mut req=ExecRequest::shell(format!("[ ! -f /etc/harness-provider.env ] || . /etc/harness-provider.env; exec python3 \"$HOME/.local/lib/harness/delegate.py\" {provider} --mode {mode}{model}{effort}{account}"))
        .stdin(prompt).timeout_ms(timeout_ms);
    req.max_output_bytes=Some(32768);
    req.env.extend(st.sbx.exec_env(owner));
    req.cwd=cwd;
    req.env.extend(github_env);
    let out=h.exec_collect(req).await?;
    ensure!(out.status.code==Some(0), "{provider} delegation failed: {}",out.stderr_lossy().chars().take(2000).collect::<String>());
    Ok(out.stdout_lossy())
}

/// Display name of a subscription CLI.
pub fn provider_name(provider: &str) -> &'static str {
    match provider { "codex" => "Codex", "kimi" => "Kimi", _ => "Claude" }
}

/// Chat models that run on the user's own Claude, Codex or Kimi sign-in, one per model before
/// efforts are expanded (see [`chat_entries`]): `(id, name, group)`. `HARNESS_ACCOUNT_MODELS` replaces the list with a JSON array of
/// `{id, name}` whose ids are `claude`, `codex`, `kimi` or `<provider>:<model>`.
pub fn chat_models(config: Option<&str>) -> Vec<(String, String, String)> {
    let group = |id: &str| format!("{} (your account)", provider_name(id.split([':', '.']).next().unwrap_or(id)));
    if let Some(list) = config.and_then(|c| serde_json::from_str::<Vec<Value>>(c).ok()) {
        let out: Vec<_> = list
            .iter()
            .filter_map(|m| {
                let id = m["id"].as_str()?;
                let ok = matches!(chat_target(id), Some(Ok(t)) if t.account.is_none());
                ok.then(|| (id.to_string(), m["name"].as_str().unwrap_or(id).to_string(), group(id)))
            })
            .collect();
        if !out.is_empty() {
            return out;
        }
    }
    [
        ("claude", "Claude (default)"),
        ("claude:claude-fable-5-2", "Claude Fable 5.2"),
        ("claude:claude-opus-5-5", "Claude Opus 5.5"),
        ("claude:claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude:claude-haiku-5-5", "Claude Haiku 5.5"),
        ("codex", "Codex (default)"),
        ("codex:gpt-6-astra", "GPT-6 Astra"),
        ("codex:gpt-5.6-sol", "GPT-5.6 Sol"),
        ("kimi", "Kimi (default)"),
    ]
    .into_iter()
    .map(|(id, name)| (id.to_string(), name.to_string(), group(id)))
    .collect()
}

/// `claude:opus` for account `work` → `claude.work:opus`.
pub fn with_account(id: &str, account: &str) -> String {
    match id.split_once(':') { Some((p, m)) => format!("{p}.{account}:{m}"), None => format!("{id}.{account}") }
}

/// The picker entries: every model with its effort variants (`id`, `id@low`, …), shaped like
/// engine effort families so clients show one row with an effort choice. With named
/// accounts (`(provider, label)`), the plain ids mean "any of your accounts" and each
/// account gets its own group of ids (`claude.work:...`).
pub fn chat_entries(config: Option<&str>, accounts: &[(String, String)]) -> Vec<Value> {
    let mut out = Vec::new();
    let mut push = |id: String, name: &str, group: String, provider: &str, account: Option<&str>| {
        let mut variants = vec![(id.clone(), "Default")];
        variants.extend(efforts(provider).iter().map(|e| (format!("{id}@{e}"), effort_label(e))));
        let ids: Vec<&str> = variants.iter().map(|(v, _)| v.as_str()).collect();
        for (vid, label) in &variants {
            out.push(json!({ "id": vid, "object": "model", "name": name, "provider": provider, "group": group, "efforts": ids, "effort": label, "account": true, "subscription_account": account }));
        }
    };
    let models = chat_models(config);
    for (id, name, group) in &models {
        let provider = id.split([':', '.']).next().unwrap_or(id);
        let several = accounts.iter().any(|(p, _)| p == provider);
        let group = if several { format!("{} (any of your accounts)", provider_name(provider)) } else { group.clone() };
        push(id.clone(), name, group, provider, None);
    }
    for (provider, label) in accounts {
        for (id, name, _) in models.iter().filter(|(id, _, _)| id.split([':', '.']).next() == Some(provider.as_str())) {
            push(with_account(id, label), name, format!("{} · {label}", provider_name(provider)), provider, Some(label));
        }
    }
    out
}

/// Where the workspace sends tool calls, or `None` when no bridge route is configured.
pub fn tools_url() -> Option<String> {
    if std::env::var("HARNESS_PROVIDER_BRIDGE_UPSTREAM").is_ok() {
        return Some("http://harness-provider.internal/v1/provider-bridge/tools".into());
    }
    let url = std::env::var("HARNESS_PROVIDER_BRIDGE_URL").ok()?;
    Some(url.strip_suffix("/completions").map(|b| format!("{b}/tools")).unwrap_or(url))
}

/// The CLI a chat model id names (`claude`, `codex`, `codex:gpt-5.6-sol`), if any.
pub fn chat_target(model: &str) -> Option<anyhow::Result<Target>> {
    cli_target(model)
}

/// Effort levels each CLI accepts, lowest first.
pub fn efforts(provider: &str) -> &'static [&'static str] {
    match provider {
        "codex" => &["low", "medium", "high", "xhigh"],
        // Kimi's thinking level has no documented command-line switch yet.
        "kimi" => &[],
        _ => &["low", "medium", "high", "xhigh", "max"],
    }
}

fn effort_label(e: &str) -> &'static str {
    match e { "low" => "Low", "medium" => "Medium", "high" => "High", "xhigh" => "Extra high", "max" => "Max", _ => "Default" }
}

/// A chat model id with an optional effort (`codex:gpt-6-astra@high`): the CLI and the effort.
pub fn chat_choice(model: &str) -> Option<anyhow::Result<(Target, Option<String>)>> {
    let (base, effort) = match model.split_once('@') { Some((b, e)) => (b, Some(e)), None => (model, None) };
    let target = chat_target(base)?;
    Some(target.and_then(|t| {
        if let Some(e) = effort {
            ensure!(efforts(&t.provider).contains(&e), "{} doesn't have an effort called {e:?}", t.provider);
        }
        Ok((t, effort.map(str::to_owned)))
    }))
}

/// The conversation as one prompt for a CLI chat: instructions first, then
/// the turns, oldest dropped when it is too long. Tool traffic is left out.
pub fn transcript(history: &[ChatMessage], max_chars: usize) -> String {
    let mut system = Vec::new();
    let mut turns: Vec<String> = Vec::new();
    for m in history {
        let text = m.content.trim();
        if text.is_empty() {
            continue;
        }
        match m.role.as_str() {
            "system" => system.push(text.to_string()),
            "user" => turns.push(format!("### User\n{text}")),
            "assistant" => turns.push(format!("### Assistant\n{text}")),
            _ => {}
        }
    }
    let head = if system.is_empty() { String::new() } else { format!("## Instructions\n{}\n\n", system.join("\n\n")) };
    let mut budget = max_chars.saturating_sub(head.chars().count() + 40);
    let mut kept: Vec<&String> = Vec::new();
    for t in turns.iter().rev() {
        let n = t.chars().count() + 2;
        if n > budget && !kept.is_empty() {
            break;
        }
        budget = budget.saturating_sub(n);
        kept.push(t);
    }
    kept.reverse();
    let body: Vec<String> = kept.iter().map(|t| t.chars().take(max_chars).collect()).collect();
    let dropped = if kept.len() < turns.len() { "(Earlier messages were left out to fit.)\n\n" } else { "" };
    format!("{head}## Conversation\n{dropped}{}", body.join("\n\n"))
}

/// One chat reply from the user's own Claude, Codex or Kimi CLI in their workspace runtime.
/// With `tools` (a bridge capability), the CLI can call Burrow's tools for this reply
/// (Claude and Codex; Kimi answers without them). Without a named account, the user's
/// accounts are tried in turn when one is signed out or out of usage.
pub async fn chat(st: &AppState, owner: Uuid, target: &Target, effort: Option<&str>, transcript: &str, tools: Option<&str>) -> anyhow::Result<String> {
    ensure!(SUBSCRIPTIONS.contains(&target.provider.as_str()), "Only Claude, Codex or Kimi can run a chat");
    let manager = st.sandboxes.as_ref().context("Subscription chats need your workspace runtime, which isn't available")?;
    let h = manager.ensure(owner).await?;
    install(&h, json!({"script":SCRIPT})).await?;
    across_accounts(st, owner, target, |t| {
        let h = h.clone();
        async move { chat_once(st, owner, &h, &t, effort, transcript, tools).await }
    }).await
}

async fn chat_once(st: &AppState, owner: Uuid, h: &SandboxHandle, target: &Target, effort: Option<&str>, transcript: &str, tools: Option<&str>) -> anyhow::Result<String> {
    let provider = target.provider.as_str();
    // provider, model and account are validated identifiers; the transcript goes in as stdin data.
    let model = target.model.as_deref().map(|m| format!(" --model {m}")).unwrap_or_default();
    // Only levels from `efforts()` reach here (checked by `chat_choice`).
    let effort = effort.filter(|e| efforts(provider).contains(e)).map(|e| format!(" --effort {e}")).unwrap_or_default();
    let account = target.account.as_deref().filter(|a| valid_account(a)).map(|a| format!(" --account {a}")).unwrap_or_default();
    let tools = tools.filter(|_| provider != "kimi");
    let mut req = ExecRequest::shell(format!("[ ! -f /etc/harness-provider.env ] || . /etc/harness-provider.env; exec python3 \"$HOME/.local/lib/harness/delegate.py\" {provider} --mode chat{model}{effort}{account}"))
        .stdin(transcript)
        .timeout_ms(if tools.is_some() { 1_200_000 } else { 300_000 });
    req.max_output_bytes = Some(262144);
    req.env.extend(st.sbx.exec_env(owner));
    if let (Some(token), Some(url)) = (tools, tools_url()) {
        req.env.insert("HARNESS_TOOL_BRIDGE_URL".into(), url);
        req.env.insert("HARNESS_TOOL_BRIDGE_TOKEN".into(), token.to_string());
    }
    let out = h.exec_collect(req).await?;
    ensure!(out.status.code == Some(0), "{}", out.stderr_lossy().lines().rev().find(|l| !l.trim().is_empty()).unwrap_or("The reply failed").chars().take(600).collect::<String>());
    let text = out.stdout_lossy().trim_end().to_string();
    ensure!(!text.is_empty(), "{provider} returned an empty reply");
    Ok(text)
}

/// A chain entry naming the user's own Claude, Codex or Kimi CLI (`claude`,
/// `codex:gpt-5.6-sol`, `claude.work:claude-opus-5-5`); `None` for anything else,
/// such as an engine model id.
pub fn cli_target(entry: &str) -> Option<anyhow::Result<Target>> {
    let head = entry.split_once(':').map_or(entry, |(p, _)| p);
    let provider = head.split_once('.').map_or(head, |(p, _)| p);
    SUBSCRIPTIONS.contains(&provider).then(|| parse_target(entry))
}

/// Backup readers for Share to Burrow, from HARNESS_IMPORT_CLOUD_FALLBACK
/// ("claude,codex" by default; "off" or empty disables). Cloud CLIs only.
pub fn import_fallback(config: Option<&str>) -> anyhow::Result<Vec<Target>> {
    let raw=config.unwrap_or("claude,codex").trim();
    if raw.is_empty() || raw.eq_ignore_ascii_case("off") {return Ok(vec![]);}
    let mut out=Vec::new();
    for t in raw.split(',').map(str::trim).filter(|t|!t.is_empty()) {
        let t=parse_target(t)?;
        ensure!(t.provider!="deepseek","The import fallback is for Claude or Codex; the local model is always tried first");
        out.push(t);
    }
    out.truncate(2);
    Ok(out)
}

/// Whether this account has a workspace where its Claude or Codex sign-in can run.
pub async fn cli_available(st: &AppState, owner: Uuid) -> bool {
    if st.sandboxes.is_none() || !st.cfg.tools_enabled { return false; }
    match accounts::get_user(&st.db, owner).await {
        Ok(user) => crate::sandbox_cfg::sandbox_allowed(st, &user).await,
        Err(_) => false,
    }
}

/// One answer from Claude or Codex in consult mode (no tools, one turn), run with
/// the owner's own sign-in inside their sandbox.
pub async fn consult_cli(st: &AppState, owner: Uuid, target: &Target, effort: Option<&str>, prompt: &str, timeout_ms: u64) -> anyhow::Result<String> {
    ensure!(SUBSCRIPTIONS.contains(&target.provider.as_str()),"Only Claude, Codex or Kimi can be asked here");
    validate(&target.provider,prompt)?;
    let manager=st.sandboxes.as_ref().context("Workspace runtime is unavailable")?;
    let user=accounts::get_user(&st.db,owner).await?;
    ensure!(st.cfg.tools_enabled && crate::sandbox_cfg::sandbox_allowed(st,&user).await,"Workspace access is disabled");
    let h=manager.ensure(owner).await?;
    across_accounts(st,owner,target,|t| { let h=h.clone(); async move { run_cli(st,owner,&h,&t,effort,"consult",prompt,timeout_ms,None,Vec::new()).await } }).await
}

#[cfg(test)] mod tests {
    use super::*;
    #[test] fn role_chains_end_with_the_local_model() {
        let cfg=r#"{"reviewer":["claude:claude-opus-5-5","codex:gpt-5.6-sol"],"coder":["deepseek"]}"#;
        let chain=role_chain(Some(cfg),"reviewer").unwrap();
        assert_eq!(chain.iter().map(|t|(t.provider.as_str(),t.model.as_deref())).collect::<Vec<_>>(),
            vec![("claude",Some("claude-opus-5-5")),("codex",Some("gpt-5.6-sol")),("deepseek",None)]);
        assert_eq!(role_chain(Some(cfg),"coder").unwrap().len(),1);
        assert_eq!(role_chain(None,"qa").unwrap(),vec![Target{provider:"deepseek".into(),..Default::default()}]);
        assert!(role_chain(Some(cfg),"boss").is_err());
        assert!(role_chain(Some(r#"{"qa":["claude:x; rm -rf /"]}"#),"qa").is_err());
        assert!(role_chain(Some(r#"{"qa":["claude:--dangerous"]}"#),"qa").is_err());
        assert!(role_chain(Some(r#"{"qa":["shell:x"]}"#),"qa").is_err());
    }
    #[test] fn chat_transcript_keeps_instructions_and_latest_turns() {
        let h = vec![
            ChatMessage::new("system", "Be brief."),
            ChatMessage::new("user", "first question"),
            ChatMessage::new("assistant", "first answer"),
            ChatMessage::new("tool", "tool noise"),
            ChatMessage::new("user", "latest question"),
        ];
        let t = transcript(&h, 10_000);
        assert!(t.starts_with("## Instructions\nBe brief."));
        assert!(t.contains("### User\nfirst question") && t.ends_with("### User\nlatest question"));
        assert!(!t.contains("tool noise"));
        let short = transcript(&h, 60);
        assert!(short.ends_with("latest question") && !short.contains("first question"), "{short}");
        assert!(short.contains("left out"));
        assert!(chat_target("codex:gpt-5.6-sol").is_some() && chat_target("deepseek-v4").is_none());
        let d = chat_models(None);
        assert_eq!(d[0].0, "claude");
        assert!(d.iter().any(|m| m.0 == "codex:gpt-6-astra" && m.2 == "Codex (your account)"));
        let c = chat_models(Some(r#"[{"id":"codex:gpt-7","name":"GPT-7"},{"id":"evil; rm","name":"x"},{"id":"deepseek"}]"#));
        assert_eq!(c, vec![("codex:gpt-7".to_string(), "GPT-7".to_string(), "Codex (your account)".to_string())]);
        assert_eq!(chat_models(Some("not json")).len(), d.len());
        let (t, e) = chat_choice("codex:gpt-6-astra@high").unwrap().unwrap();
        assert_eq!((t.provider.as_str(), t.model.as_deref(), e.as_deref()), ("codex", Some("gpt-6-astra"), Some("high")));
        assert!(chat_choice("codex@max").unwrap().is_err(), "codex has no max");
        assert!(chat_choice("claude@max").unwrap().is_ok());
        assert!(chat_choice("claude@x; rm").unwrap().is_err());
        assert!(chat_choice("deepseek-v4@high").is_none());
        let entries = chat_entries(None, &[]);
        let astra: Vec<&Value> = entries.iter().filter(|v| v["id"].as_str().unwrap().starts_with("codex:gpt-6-astra")).collect();
        assert_eq!(astra.len(), 5);
        assert_eq!(astra[0]["efforts"][4], "codex:gpt-6-astra@xhigh");
        assert_eq!(astra[3]["effort"], "High");
    }
    #[test] fn accounts_and_kimi_in_model_ids() {
        let t=cli_target("claude.work:claude-opus-5-5").unwrap().unwrap();
        assert_eq!((t.provider.as_str(),t.account.as_deref(),t.model.as_deref()),("claude",Some("work"),Some("claude-opus-5-5")));
        assert_eq!(cli_target("claude.main:x").unwrap().unwrap().account,None,"main is the usual sign-in");
        assert_eq!(cli_target("kimi").unwrap().unwrap().provider,"kimi");
        assert!(cli_target("claude.Work:x").unwrap().is_err() && cli_target("claude.w;rm:x").unwrap().is_err());
        assert!(cli_target("deepseek.work").is_none());
        let (t,e)=chat_choice("codex.personal:gpt-6-astra@high").unwrap().unwrap();
        assert_eq!((t.account.as_deref(),e.as_deref()),(Some("personal"),Some("high")));
        assert!(chat_choice("kimi@high").unwrap().is_err(),"kimi has no effort switch");
        assert_eq!(with_account("claude:claude-opus-5-5","work"),"claude.work:claude-opus-5-5");
        assert_eq!(with_account("codex","home"),"codex.home");
        let e=chat_entries(None,&[("claude".into(),"work".into())]);
        assert!(e.iter().any(|m| m["id"]=="claude.work:claude-opus-5-5@high" && m["group"]=="Claude · work" && m["subscription_account"]=="work"));
        assert!(e.iter().any(|m| m["id"]=="claude:claude-opus-5-5" && m["group"]=="Claude (any of your accounts)"));
        assert!(e.iter().any(|m| m["id"]=="codex" && m["group"]=="Codex (your account)"));
        assert!(e.iter().any(|m| m["id"]=="kimi" && m["efforts"]==json!(["kimi"])));
        assert!(worth_another_account("Claude usage limit reached") && worth_another_account("Not logged in"));
        assert!(!worth_another_account("tool call failed: file not found"));
    }
    #[test] fn import_fallback_is_claude_then_codex_and_can_be_turned_off() {
        let names=|c:Option<&str>|import_fallback(c).unwrap().into_iter().map(|t|(t.provider,t.model)).collect::<Vec<_>>();
        assert_eq!(names(None),vec![("claude".to_owned(),None),("codex".to_owned(),None)]);
        assert_eq!(names(Some("codex:gpt-5.6-sol")),vec![("codex".to_owned(),Some("gpt-5.6-sol".to_owned()))]);
        assert!(names(Some("off")).is_empty() && names(Some(" ")).is_empty());
        assert!(import_fallback(Some("deepseek")).is_err(), "the local model is already tried first");
        assert!(import_fallback(Some("claude:--x")).is_err());
    }
    #[test] fn rejects_invalid_and_oversized_requests() {
        assert!(validate("claude","review this code").is_ok());
        assert!(validate("claude; rm -rf /","task").is_err());
        assert!(validate("codex"," ").is_err());
        assert!(validate("deepseek",&"é".repeat(24001)).is_err());
    }
    #[tokio::test] async fn capability_requires_live_matching_device_session() {
        let Ok(url)=std::env::var("HARNESS_TEST_DATABASE_URL") else {return;};
        let pool=crate::db::connect(&url).await.unwrap();
        let user=accounts::create_user(&pool,&format!("bridge-{}@test.invalid",Uuid::now_v7()),"Bridge test","user",None).await.unwrap();
        let (_,session)=accounts::create_session(&pool,user.id,"bridge test",1).await.unwrap();
        let hash=accounts::hash_token(&accounts::random_token("hpb_"));
        sqlx::query("INSERT INTO provider_bridge_tokens(token_hash,owner_id,session_id,expires_at) VALUES($1,$2,$3,now()+interval '1 day')").bind(&hash).bind(user.id).bind(session).execute(&pool).await.unwrap();
        assert_eq!(resolve(&pool,&hash).await.unwrap(),Some(user.id));
        assert_eq!(resolve(&pool,b"wrong").await.unwrap(),None);
        accounts::revoke_session(&pool,user.id,session).await.unwrap();
        assert_eq!(resolve(&pool,&hash).await.unwrap(),None);
        sqlx::query("DELETE FROM users WHERE id=$1").bind(user.id).execute(&pool).await.unwrap();
        assert_eq!(resolve(&pool,&hash).await.unwrap(),None);
    }

}
