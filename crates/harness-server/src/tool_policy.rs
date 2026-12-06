//! Account tool approval preferences constrained by the administrator's policy.
use std::sync::Arc;
use anyhow::bail;
use axum::{extract::{Path, State}, Json};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use uuid::Uuid;
use crate::{AppState, accounts, approvals, auth::{AdminUser, AuthUser}, db, error::{ApiError, ApiResult}, runs::RunState};

const KEY: &str = "tool_approvals";
// Exact commands only: no prefix, glob, shell-parser or model-based safety guesses.
pub const PRESETS: &[(&str, &str)] = &[
    ("Current directory", "pwd"),
    ("Current user", "whoami"),
    ("Host name", "hostname"),
    ("System information", "uname -a"),
    ("Git working tree", "git --no-pager -c core.fsmonitor=false status --short --branch"),
    ("Git change summary", "git --no-pager -c core.fsmonitor=false diff --no-ext-diff --no-textconv --stat"),
    ("Git recent commits", "git --no-pager -c core.fsmonitor=false -c log.showSignature=false log -5 --oneline --no-decorate"),
    ("Git current branch", "git --no-pager branch --show-current"),
];

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Policy {
    pub enforcement: String,
    pub safe_commands: Vec<String>,
    pub custom_commands: Vec<CommandRule>,
}
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct CommandRule {
    pub command: String,
    pub match_type: String,
}

// Literal words and quotes only. Expansion, redirection, chaining and escapes
// ask unless the administrator exact-listed the entire command.
fn literal_words(command: &str) -> Option<Vec<String>> {
    if command.chars().any(|c| (c.is_control() && c != '\t') || "$`;|&<>(){}[]*?~\\#".contains(c)) { return None; }
    let mut words = Vec::new(); let mut word = String::new(); let mut quote = None; let mut started = false;
    for c in command.chars() {
        if let Some(q) = quote {
            if c == q { quote = None; } else { word.push(c); }
        } else if c == '\'' || c == '"' { quote = Some(c); started = true; }
        else if c == ' ' || c == '\t' {
            if started { words.push(std::mem::take(&mut word)); started = false; }
        } else { word.push(c); started = true; }
    }
    if quote.is_some() { return None; }
    if started { words.push(word); }
    (!words.is_empty() && !words[0].is_empty() && !words[0].contains('=')).then_some(words)
}
impl CommandRule {
    fn matches(&self, command: &str) -> bool {
        if self.match_type == "exact" { return command.trim() == self.command; }
        if self.match_type != "arguments" { return false; }
        match (literal_words(&self.command), literal_words(command)) {
            (Some(prefix), Some(words)) => words.starts_with(&prefix),
            _ => false,
        }
    }
}
impl Default for Policy {
    fn default() -> Self { Self { enforcement: "user_choice".into(), safe_commands: vec![], custom_commands: vec![] } }
}
impl Policy {
    fn validate(mut self) -> Result<Self, String> {
        if !["user_choice", "manual", "auto"].contains(&self.enforcement.as_str()) {
            return Err("Choose user_choice, manual or auto".into());
        }
        if self.safe_commands.iter().any(|c| !PRESETS.iter().any(|(_, command)| c == command)) {
            return Err("Choose commands from the read-only presets; arbitrary scripts and command prefixes are not allowed".into());
        }
        self.safe_commands.sort(); self.safe_commands.dedup();
        if self.custom_commands.len() > 100 { return Err("At most 100 custom commands are allowed".into()); }
        for rule in &mut self.custom_commands {
            rule.command = rule.command.trim().to_owned();
            if rule.command.is_empty() || rule.command.len() > 2000 || rule.command.contains('\0') {
                return Err("Each command must contain 1–2000 bytes without null characters".into());
            }
            if !["exact", "arguments"].contains(&rule.match_type.as_str()) { return Err("Choose exact or arguments matching".into()); }
            if rule.match_type == "arguments" && literal_words(&rule.command).is_none() {
                return Err("Varying-argument rules require a literal command. Use Exact for shell expansions, chaining, redirects or scripts.".into());
            }
        }
        self.custom_commands.sort_by(|a,b| (&a.command,&a.match_type).cmp(&(&b.command,&b.match_type)));
        self.custom_commands.dedup();
        Ok(self)
    }
    fn effective<'a>(&'a self, preference: &'a str) -> &'a str {
        if self.enforcement == "user_choice" { preference } else { &self.enforcement }
    }
    fn permits(&self, preference: &str, name: &str, args: &Value) -> bool {
        if self.effective(preference) == "auto" { return true; }
        name == "run_shell" && args.as_object().is_some_and(|a| a.keys().all(|k| matches!(k.as_str(), "command" | "timeout_s")))
            && args["command"].as_str().is_some_and(|c| self.safe_commands.iter().any(|allowed| c.trim() == allowed) || self.custom_commands.iter().any(|rule| rule.matches(c)))
    }
}

pub async fn policy(st: &AppState) -> anyhow::Result<Policy> {
    let value: Option<Value> = sqlx::query_scalar("SELECT value FROM server_settings WHERE key=$1").bind(KEY).fetch_optional(&st.db).await?;
    let value = match value { Some(v) => serde_json::from_value(v)?, None => Policy::default() };
    value.validate().map_err(anyhow::Error::msg)
}
async fn preference(st: &AppState, owner: Uuid, conversation: Option<Uuid>) -> anyhow::Result<String> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let chat_mode: Option<String> = match conversation {
        Some(id) => sqlx::query_scalar("SELECT tool_approval_mode FROM conversations WHERE id=$1 AND owner_id=$2")
            .bind(id).bind(owner).fetch_optional(&mut *tx).await?.flatten(),
        None => None,
    };
    let mode: Option<String> = sqlx::query_scalar("SELECT mode FROM tool_approval_preferences WHERE owner_id=$1").bind(owner).fetch_optional(&mut *tx).await?;
    tx.commit().await?;
    Ok(chat_mode.or(mode).unwrap_or_else(|| "manual".into()))
}
async fn snapshot(st: &AppState, owner: Uuid) -> anyhow::Result<Value> {
    let policy = policy(st).await?;
    let preference = preference(st, owner, None).await?;
    Ok(json!({"mode": preference, "effective_mode": policy.effective(&preference), "enforcement":policy.enforcement,
        "safe_commands":policy.safe_commands, "custom_commands":policy.custom_commands, "presets":PRESETS.iter().map(|(label,command)|json!({"label":label,"command":command})).collect::<Vec<_>>() }))
}
pub async fn get(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    Ok(Json(snapshot(&st, u.user.id).await?))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Preference { mode: String }

pub async fn conversation_get(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    let chat = crate::store::get_conversation(&mut tx, id).await?;
    tx.commit().await?;
    let policy = policy(&st).await?;
    let mode = preference(&st, chat.owner_id, Some(id)).await?;
    Ok(Json(json!({"mode":mode,"effective_mode":policy.effective(&mode),"enforcement":policy.enforcement,
        "can_change":chat.owner_id == u.user.id && policy.enforcement == "user_choice"})))
}

/// Used by creation and the chat control; ownership and admin enforcement are checked together.
pub async fn set_conversation_mode(tx: &mut db::Tx, id: Uuid, owner: Uuid, mode: &str) -> ApiResult<()> {
    if !["manual", "auto"].contains(&mode) { return Err(ApiError::BadRequest("Choose manual or auto".into())); }
    crate::project_sharing::conversation_owner(tx, id, owner).await?;
    sqlx::query("SELECT pg_advisory_xact_lock(326326)").execute(&mut **tx).await?;
    let value: Option<Value> = sqlx::query_scalar("SELECT value FROM server_settings WHERE key=$1").bind(KEY).fetch_optional(&mut **tx).await?;
    let policy: Policy = value.map(serde_json::from_value).transpose().map_err(|e| ApiError::Internal(e.into()))?.unwrap_or_default();
    if policy.enforcement != "user_choice" { return Err(ApiError::Forbidden("Your administrator controls tool approval mode".into())); }
    sqlx::query("UPDATE conversations SET tool_approval_mode=$2 WHERE id=$1 AND owner_id=$3")
        .bind(id).bind(mode).bind(owner).execute(&mut **tx).await?;
    Ok(())
}

pub async fn conversation_put(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Json(body): Json<Preference>) -> ApiResult<Json<Value>> {
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    set_conversation_mode(&mut tx, id, u.user.id, &body.mode).await?;
    tx.commit().await?;
    // Pending approval requests remain unanswered. The next tool reads the saved choice.
    st.events.publish(u.user.id, "tool_policy.updated", json!({"conversation_id":id}));
    conversation_get(State(st), u, Path(id)).await
}
pub async fn put(State(st): State<AppState>, u: AuthUser, Json(body): Json<Preference>) -> ApiResult<Json<Value>> {
    if !["manual", "auto"].contains(&body.mode.as_str()) { return Err(ApiError::BadRequest("Choose manual or auto".into())); }
    let mut tx = db::tenant_tx(&st.db, u.user.id).await?;
    // Serialize preference changes with admin policy updates, including the absent setting.
    sqlx::query("SELECT pg_advisory_xact_lock(326326)").execute(&mut *tx).await?;
    let value: Option<Value> = sqlx::query_scalar("SELECT value FROM server_settings WHERE key=$1").bind(KEY).fetch_optional(&mut *tx).await?;
    let policy: Policy = value.map(serde_json::from_value).transpose().map_err(|e| ApiError::Internal(e.into()))?.unwrap_or_default();
    if policy.enforcement != "user_choice" { return Err(ApiError::Forbidden("Your administrator controls tool approval mode".into())); }
    sqlx::query("INSERT INTO tool_approval_preferences(owner_id,mode) VALUES($1,$2) ON CONFLICT(owner_id) DO UPDATE SET mode=EXCLUDED.mode")
        .bind(u.user.id).bind(&body.mode).execute(&mut *tx).await?;
    tx.commit().await?;
    st.events.publish(u.user.id, "tool_policy.updated", json!({}));
    get(State(st), u).await
}
pub async fn admin_get(State(st): State<AppState>, _a: AdminUser) -> ApiResult<Json<Value>> {
    let policy = policy(&st).await?;
    Ok(Json(json!({"enforcement":policy.enforcement,"safe_commands":policy.safe_commands,"custom_commands":policy.custom_commands,
        "presets":PRESETS.iter().map(|(label,command)|json!({"label":label,"command":command})).collect::<Vec<_>>() })))
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PolicyUpdate {
    enforcement: String,
    #[serde(default)] safe_commands: Vec<String>,
    custom_commands: Option<Vec<CommandRule>>,
}
pub async fn admin_put(State(st): State<AppState>, AdminUser(a): AdminUser, Json(body): Json<PolicyUpdate>) -> ApiResult<Json<Value>> {
    let mut tx = st.db.begin().await?;
    sqlx::query("SELECT pg_advisory_xact_lock(326326)").execute(&mut *tx).await?;
    // Older native clients omit the new field; their saves must preserve custom rules.
    let existing: Option<Value> = sqlx::query_scalar("SELECT value FROM server_settings WHERE key=$1").bind(KEY).fetch_optional(&mut *tx).await?;
    let existing: Policy = existing.map(serde_json::from_value).transpose().map_err(|e|ApiError::Internal(e.into()))?.unwrap_or_default();
    let policy = Policy { enforcement:body.enforcement, safe_commands:body.safe_commands,
        custom_commands:body.custom_commands.unwrap_or(existing.custom_commands) }.validate().map_err(ApiError::BadRequest)?;
    sqlx::query("INSERT INTO server_settings(key,value,updated_by) VALUES($1,$2,$3) ON CONFLICT(key) DO UPDATE SET value=EXCLUDED.value,updated_by=EXCLUDED.updated_by,updated_at=now()")
        .bind(KEY).bind(json!(policy)).bind(a.user.id).execute(&mut *tx).await?;
    accounts::audit(&mut *tx, a.user.id, "tool_policy.updated", None, None, json!(policy)).await?;
    tx.commit().await?;
    st.events.publish_all("tool_policy.updated", json!({}));
    admin_get(State(st), AdminUser(a)).await
}

pub async fn instruction(st: &AppState, owner: Uuid, conversation: Uuid) -> anyhow::Result<String> {
    let p = policy(st).await?;
    let mode = preference(st, owner, Some(conversation)).await?;
    Ok(format!("Tool approval mode: {}. Manual mode waits for the user before each tool action. ask_user is a question, not an approval. Never bypass a denied action. Admin-approved exact read-only shell commands: {}. Custom administrator command rules: {}. Varying-argument rules match literal command words; expansions, chaining, redirects and escapes require approval unless the whole command is exact-listed. The server checks every tool against the current policy.", p.effective(&mode), serde_json::to_string(&p.safe_commands)?, serde_json::to_string(&p.custom_commands)?))
}

/// Always reload at the execution boundary: stale UI/session modes cannot override admin policy.
pub async fn authorize_job(st: &AppState, run: &Arc<RunState>, owner: Uuid, review: bool, name: &str, args: &Value) -> anyhow::Result<()> {
    if name == crate::task_status::TOOL { return Ok(()); }
    // The wrapper grants no authority: each inner call returns through this boundary.
    if !review && name == "code_mode" { return Ok(()); }
    anyhow::ensure!(name != crate::user_questions::TOOL, "Scheduled jobs cannot wait for answers. Report the required decision with task_blocked.");
    let policy = policy(st).await?;
    let preferred = preference(st, owner, Some(run.conversation_id)).await?;
    if review {
        anyhow::ensure!(crate::autonomy::reviews::allows(name), "Tool is unavailable in a read-only review");
        anyhow::ensure!(policy.enforcement != "manual", "Administrator requires manual approval. Run this review interactively or ask the administrator to allow automatic reviews.");
    } else {
        anyhow::ensure!(policy.permits(&preferred, name, args), "Scheduled job needs approval for {name}. Run it in an interactive chat or update the approval policy; no action was executed.");
    }
    run.emit("tool.authorized", json!({"tool":name,"mode":"auto","by":if review {"read-only review"} else {"schedule policy"}}));
    Ok(())
}

pub async fn authorize(st: &AppState, run: &Arc<RunState>, owner: Uuid, run_id: Uuid, name: &str, args: &Value, source: &str) -> anyhow::Result<()> {
    if matches!(name, "ask_user" | "code_mode" | "task_blocked" | "chat_review_status") { return Ok(()); }
    let policy = policy(st).await?;
    let preferred = preference(st, owner, Some(run.conversation_id)).await?;
    if policy.permits(&preferred, name, args) {
        run.emit("tool.authorized", json!({"tool":name,"mode":policy.effective(&preferred),"by":if policy.effective(&preferred)=="auto" {"auto"} else {"admin command preset"}}));
        return Ok(());
    }
    let detail = args["command"].as_str().or(args["path"].as_str()).unwrap_or("");
    let summary = if detail.is_empty() { format!("Use {name}") } else { format!("Use {name}: {}", detail.chars().take(180).collect::<String>()) };
    let decision = approvals::request_required(st, run, owner, run_id, approvals::Request {
        conversation_id:run.conversation_id, tool:name.into(),summary,arguments:args.clone(),source:source.into(),always:vec![],
    }).await;
    if !decision.approved { bail!("Action {}{}", decision.outcome, decision.reason.map(|r|format!(": {r}")).unwrap_or_default()); }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{api, autonomy::tests as at, store};
    use futures::StreamExt;
    use std::time::Duration;

    #[tokio::test]
    async fn tool_policy_enforcement_is_admin_only_fresh_and_tenant_scoped() {
        let _fixtures = db::TEST_FIXTURES.write().await;
        let Some(pool) = at::pool().await else { return };
        let st = crate::artifact_ai_tests::state(pool.clone(), "http://127.0.0.1:1/v1".into()).await;
        let owner = at::user(&pool, "policy").await;
        let other = at::user(&pool, "policy-other").await;
        let admin = accounts::create_user(&pool, &format!("policy-admin-{}@example.test", db::new_id()), "Policy admin", "admin", None).await.unwrap();
        let (token, _) = accounts::create_session(&pool, owner, "Policy QA", 1).await.unwrap();
        let (admin_token, _) = accounts::create_session(&pool, admin.id, "Admin QA", 1).await.unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let app = api::router(st.clone());
        let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let http = reqwest::Client::new();
        let user_url = format!("{base}/v1/me/tool-approvals");
        let admin_url = format!("{base}/v1/admin/settings/tool-approvals");
        assert_eq!(snapshot(&st, owner).await.unwrap()["effective_mode"], "manual");
        assert_eq!(http.put(&admin_url).bearer_auth(&token).json(&json!({"enforcement":"auto"})).send().await.unwrap().status(), 403);
        assert_eq!(http.put(&user_url).bearer_auth(&token).json(&json!({"mode":"auto"})).send().await.unwrap().status(), 200);
        assert_eq!(snapshot(&st, other).await.unwrap()["effective_mode"], "manual");
        assert_eq!(snapshot(&st, owner).await.unwrap()["effective_mode"], "auto");
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","safe_commands":["pwd; touch bypass"]})).send().await.unwrap().status(), 400);
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","safe_commands":["pwd"]})).send().await.unwrap().status(), 200);
        assert_eq!(http.put(&user_url).bearer_auth(&token).json(&json!({"mode":"auto"})).send().await.unwrap().status(), 403);
        let current: Value = http.get(&user_url).bearer_auth(&token).send().await.unwrap().json().await.unwrap();
        assert_eq!(current["mode"], "auto"); assert_eq!(current["effective_mode"], "manual");
        let mut tx = db::tenant_tx(&pool, owner).await.unwrap();
        let conv = store::create_conversation(&mut tx, owner, Some("Policy QA"), "mock", None).await.unwrap();
        tx.commit().await.unwrap();
        let chat_url = format!("{base}/v1/conversations/{}/tool-approvals", conv.id);
        assert_eq!(http.put(&chat_url).bearer_auth(&token).json(&json!({"mode":"auto"})).send().await.unwrap().status(), 403);
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"user_choice"})).send().await.unwrap().status(), 200);
        assert_eq!(http.put(&chat_url).bearer_auth(&token).json(&json!({"mode":"auto"})).send().await.unwrap().status(), 200);
        assert_eq!(http.put(&chat_url).bearer_auth(&token).json(&json!({"mode":"invalid"})).send().await.unwrap().status(), 400);
        let (other_token, _) = accounts::create_session(&pool, other, "Other QA", 1).await.unwrap();
        assert!(!http.get(&chat_url).bearer_auth(&other_token).send().await.unwrap().status().is_success());
        assert!(!http.put(&chat_url).bearer_auth(&other_token).json(&json!({"mode":"auto"})).send().await.unwrap().status().is_success());
        // New-chat choices are stored before the first message; each chat keeps its own mode.
        let second: Value = http.post(format!("{base}/v1/conversations")).bearer_auth(&token)
            .json(&json!({"model":"mock","tool_approval_mode":"manual"})).send().await.unwrap().json().await.unwrap();
        let second_id: Uuid = second["id"].as_str().unwrap().parse().unwrap();
        assert_eq!(http.put(&user_url).bearer_auth(&token).json(&json!({"mode":"manual"})).send().await.unwrap().status(), 200);
        assert_eq!(preference(&st, owner, Some(conv.id)).await.unwrap(), "auto");
        assert_eq!(preference(&st, owner, Some(second_id)).await.unwrap(), "manual");
        let saved: Value = http.get(&chat_url).bearer_auth(&token).send().await.unwrap().json().await.unwrap();
        assert_eq!(saved["effective_mode"], "auto"); assert_eq!(saved["can_change"], true);
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","safe_commands":["pwd"]})).send().await.unwrap().status(), 200);
        let locked: Value = http.get(&chat_url).bearer_auth(&token).send().await.unwrap().json().await.unwrap();
        assert_eq!(locked["effective_mode"], "manual"); assert_eq!(locked["can_change"], false);
        let id = db::new_id();
        let run = st.runs.insert_test_run(id, owner, conv.id);
        // Preset executes without asking, but an inherited approval cannot authorize a new command.
        authorize(&st, &run, owner, id, "run_shell", &json!({"command":"pwd"}), "QA").await.unwrap();
        let state = st.clone(); let active = run.clone();
        let pending = tokio::spawn(async move {
            approvals::POLICY_AUTHORIZED.scope((owner,id), authorize(&state, &active, owner, id, "run_shell", &json!({"command":"pwd; touch bypass"}), "QA")).await
        });
        let stream = run.subscribe(0); tokio::pin!(stream);
        let event = tokio::time::timeout(Duration::from_secs(5), async {
            loop { let event = stream.next().await.unwrap(); if event.kind == "approval.requested" { break event; } }
        }).await.unwrap();
        assert_eq!(event.data["always_options"], json!([]));
        let approval = event.data["approval_id"].as_str().unwrap();
        // Switching the chat to Auto must not auto-answer an existing prompt.
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"user_choice"})).send().await.unwrap().status(), 200);
        assert_eq!(http.put(&chat_url).bearer_auth(&token).json(&json!({"mode":"auto"})).send().await.unwrap().status(), 200);
        assert!(!pending.is_finished());
        // An administrator policy change also leaves pending prompts untouched.
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"auto"})).send().await.unwrap().status(), 200);
        assert!(!pending.is_finished());
        let answer_url = format!("{base}/v1/runs/{id}/approvals/{approval}");
        assert_eq!(http.post(answer_url).bearer_auth(&token).json(&json!({"decision":"deny"})).send().await.unwrap().status(), 204);
        assert!(pending.await.unwrap().unwrap_err().to_string().contains("denied"));
        authorize(&st, &run, owner, id, "write_file", &json!({"path":"new.txt"}), "QA").await.unwrap();
        assert!(st.approvals.pending_for(owner).is_empty());
        // Auto never answers a question on the user's behalf.
        let state = st.clone(); let active = run.clone();
        let question = tokio::spawn(async move {
            approvals::POLICY_AUTHORIZED.scope((owner,id), approvals::request(&state,&active,owner,id,approvals::Request {
                conversation_id:conv.id,tool:"ask_user".into(),summary:"Which environment?".into(),arguments:json!({"question":"Which environment?"}),source:"QA".into(),always:vec![]
            })).await
        });
        tokio::time::timeout(Duration::from_secs(5), async {
            loop { let e=stream.next().await.unwrap(); if e.kind=="approval.requested" && e.data["tool"]=="ask_user" { break; } }
        }).await.unwrap();
        assert!(!question.is_finished()); run.cancel_token().cancel();
        assert!(!question.await.unwrap().approved);
        let custom = json!([{"command":"git status","match_type":"arguments"},{"command":"npm test -- --runInBand","match_type":"exact"}]);
        assert_eq!(http.put(&admin_url).bearer_auth(&token).json(&json!({"enforcement":"manual","custom_commands":custom})).send().await.unwrap().status(), 403);
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","custom_commands":custom})).send().await.unwrap().status(), 200);
        assert!(policy(&st).await.unwrap().permits("manual","run_shell",&json!({"command":"git status --short"})));
        // A settings save from an older client cannot erase the new list.
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","safe_commands":[]})).send().await.unwrap().status(), 200);
        assert_eq!(policy(&st).await.unwrap().custom_commands.len(),2);
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","custom_commands":[{"command":"git status; whoami","match_type":"arguments"}]})).send().await.unwrap().status(), 400);
        assert_eq!(http.put(&admin_url).bearer_auth(&admin_token).json(&json!({"enforcement":"manual","custom_commands":[]})).send().await.unwrap().status(), 200);
        assert!(!policy(&st).await.unwrap().permits("manual","run_shell",&json!({"command":"git status --short"})));
        server.abort();
        sqlx::query("DELETE FROM server_settings WHERE key=$1").bind(KEY).execute(&pool).await.unwrap();
        for user in [owner,other,admin.id] { sqlx::query("DELETE FROM users WHERE id=$1").bind(user).execute(&pool).await.unwrap(); }
    }
    #[test]
    fn custom_commands_match_words_without_shell_expansion() {
        let p = Policy { custom_commands:vec![
            CommandRule {command:"git status".into(),match_type:"arguments".into()},
            CommandRule {command:"npm test -- --runInBand".into(),match_type:"exact".into()},
        ],..Default::default() }.validate().unwrap();
        for command in ["git status", "git status --short", "git status -- 'folder name'", "git  status --short"] {
            assert!(p.permits("manual","run_shell",&json!({"command":command})),"{command}");
        }
        for command in ["git status-other", "git status; whoami", "git status && whoami", "git status | cat", "git status > out", "git status\nwhoami", "git status $(whoami)", "git status `whoami`", "git status $HOME", "git status *", "git status [ab]", "git status #comment", "git status \\;whoami", "git status 'unclosed", "git -c alias.status=evil status", "ENV=x git status", "npm test -- --runInBand --extra"] {
            assert!(!p.permits("manual","run_shell",&json!({"command":command})),"{command}");
        }
        assert!(p.permits("manual","run_shell",&json!({"command":"npm test -- --runInBand"})));
        assert!(!p.permits("manual","run_shell",&json!({"command":"git status","env":{"BASH_ENV":"evil"}})));
        assert!(!p.permits("manual","other_tool",&json!({"command":"git status"})));
        for rule in [CommandRule{command:"".into(),match_type:"exact".into()},CommandRule{command:"git status".into(),match_type:"glob".into()},CommandRule{command:"git status && whoami".into(),match_type:"arguments".into()}] {
            assert!(Policy{custom_commands:vec![rule],..Default::default()}.validate().is_err());
        }
    }
    #[test]
    fn enforced_modes_and_exact_read_only_commands() {
        let p = Policy { enforcement:"manual".into(),safe_commands:vec!["pwd".into()],..Default::default() };
        assert!(!p.permits("auto", "write_file", &json!({})));
        assert!(p.permits("auto", "run_shell", &json!({"command":"pwd"})));
        for command in ["pwd; rm -rf /", "pwd && whoami", "pwd\nwhoami", "pwd > file", "$(pwd)", "pwd --help"] {
            assert!(!p.permits("auto", "run_shell", &json!({"command":command})));
        }
        assert!(!p.permits("auto", "run_shell", &json!({"command":"pwd", "env":{"BASH_ENV":"evil"}})));
        assert!(!p.permits("auto", "project_secret", &json!({"command":"pwd"})));
        assert!(Policy { enforcement:"auto".into(),..Default::default() }.permits("manual", "write_file", &json!({})));
        assert!(Policy { safe_commands:vec!["rm -rf /".into()],..Default::default() }.validate().is_err());
    }
}
