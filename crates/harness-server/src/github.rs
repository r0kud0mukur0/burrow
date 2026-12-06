//! GitHub coding accounts. Credentials stay in the user's sandbox; project
//! commands select a configuration without switching another project's login.
use axum::{Json, extract::{Path, Query, State}, http::StatusCode};
use harness_provisioner::proto::ExecRequest;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sqlx::PgPool;
use uuid::Uuid;
use crate::{AppState, auth::AuthUser, db, error::{ApiError, ApiResult}};

const SCRIPT: &str = include_str!("github_runtime.py");
const COLS: &str = "id,label,login,github_id";
#[derive(Serialize, sqlx::FromRow)]
pub struct Account { pub id: Uuid, pub label: String, pub login: Option<String>, pub github_id: Option<i64> }

async fn allowed(st: &AppState, u: &AuthUser) -> ApiResult<()> {
    if !st.cfg.tools_enabled || !crate::sandbox_cfg::sandbox_allowed(st, &u.user).await || st.sandboxes.is_none() {
        return Err(ApiError::Forbidden("GitHub coding accounts need your private workspace enabled.".into()));
    }
    Ok(())
}
async fn account(tx: &mut db::Tx, id: Uuid) -> ApiResult<Account> {
    Ok(sqlx::query_as(&format!("SELECT {COLS} FROM github_accounts WHERE id=$1")).bind(id).fetch_one(&mut **tx).await?)
}
async fn lock(tx: &mut db::Tx, owner: Uuid) -> ApiResult<()> {
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,319))").bind(owner.to_string()).execute(&mut **tx).await?;
    Ok(())
}
async fn runtime(st: &AppState, u: &AuthUser, id: Uuid, action: &str) -> ApiResult<Value> {
    runtime_input(st,u,json!({"id":id,"action":action})).await
}
async fn runtime_input(st: &AppState, u: &AuthUser, input: Value) -> ApiResult<Value> {
    allowed(st,u).await?;
    let h = st.sandboxes.as_ref().unwrap().ensure(u.user.id).await?;
    let mut req = ExecRequest::new(["python3", "-c", SCRIPT]).stdin(input.to_string().into_bytes()).timeout_ms(if input["action"]=="clone" {180000} else {30000});
    req.env.extend(st.sbx.exec_env(u.user.id));
    req.max_output_bytes = Some(65536);
    let out = h.exec_collect(req).await.map_err(anyhow::Error::from)?;
    if out.status.code != Some(0) {
        return Err(ApiError::Upstream("GitHub setup could not finish. Check workspace connectivity and try again.".into()));
    }
    let result: Value = serde_json::from_str(&out.stdout_lossy()).map_err(|_|ApiError::Upstream("The workspace returned an invalid GitHub status.".into()))?;
    Ok(result)
}

pub async fn list(State(st): State<AppState>, u: AuthUser) -> ApiResult<Json<Value>> {
    allowed(&st,&u).await?;
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;
    let rows: Vec<Account>=sqlx::query_as(&format!("SELECT {COLS} FROM github_accounts ORDER BY created_at,id")).fetch_all(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(json!({"data":rows})))
}
#[derive(Deserialize)] #[serde(deny_unknown_fields)] pub struct New { label: String }
pub async fn create(State(st): State<AppState>, u: AuthUser, Json(body): Json<New>) -> ApiResult<(StatusCode,Json<Account>)> {
    allowed(&st,&u).await?;
    let label=body.label.trim();
    if label.is_empty() || label.chars().count()>60 || label.chars().any(char::is_control) { return Err(ApiError::BadRequest("Use a name of 1–60 characters, such as Personal or Work.".into())); }
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?; lock(&mut tx,u.user.id).await?;
    let count:i64=sqlx::query_scalar("SELECT count(*) FROM github_accounts").fetch_one(&mut *tx).await?;
    if count>=10 { return Err(ApiError::Conflict("You can connect up to ten GitHub accounts.".into())); }
    let row:Option<Account>=sqlx::query_as(&format!("INSERT INTO github_accounts(id,owner_id,label) VALUES($1,$2,$3) ON CONFLICT(owner_id,label) DO NOTHING RETURNING {COLS}"))
        .bind(db::new_id()).bind(u.user.id).bind(label).fetch_optional(&mut *tx).await?;
    let row=row.ok_or_else(||ApiError::Conflict("An account already has that name.".into()))?;
    tx.commit().await?;
    Ok((StatusCode::CREATED,Json(row)))
}
async fn state(st: &AppState, u: &AuthUser, id: Uuid, action: &str) -> ApiResult<Json<Value>> {
    allowed(st,u).await?;
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;lock(&mut tx,u.user.id).await?;
    let a=account(&mut tx,id).await?;
    let mut value=runtime(st,u,id,action).await?;
    if value["signed_in"]==true {
        sqlx::query("UPDATE github_accounts SET login=$2,github_id=$3 WHERE id=$1")
            .bind(id).bind(value["login"].as_str()).bind(value["github_id"].as_i64()).execute(&mut *tx).await?;
    }
    value["id"]=json!(id);value["label"]=json!(a.label);
    tx.commit().await?;
    Ok(Json(value))
}
pub async fn status(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {state(&st,&u,id,"status").await}
pub async fn login(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {state(&st,&u,id,"login").await}
pub async fn cancel(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {state(&st,&u,id,"cancel").await}
pub async fn remove(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<StatusCode> {
    allowed(&st,&u).await?;
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;lock(&mut tx,u.user.id).await?;
    account(&mut tx,id).await?;
    let used:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM projects WHERE github_account_id=$1)").bind(id).fetch_one(&mut *tx).await?;
    if used {return Err(ApiError::Conflict("Remove this account from its projects first, including archived projects.".into()));}
    runtime(&st,&u,id,"remove").await?;
    sqlx::query("DELETE FROM github_accounts WHERE id=$1").bind(id).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)] #[serde(deny_unknown_fields)]
pub struct Assignment { account_id: Option<Uuid>, repository: Option<String>, expected_revision: i64 }
pub async fn assign(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Json(body): Json<Assignment>) -> ApiResult<Json<Value>> {
    allowed(&st,&u).await?;
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;
    crate::project_sharing::owner(&mut tx,id,u.user.id).await?;
    lock(&mut tx,u.user.id).await?;
    crate::projects::execution::lock(&mut tx,id,false).await?;
    let p=crate::projects::get(&mut tx,id).await?;
    crate::projects::active(&p)?;
    if p.kind!="sandbox" {return Err(ApiError::BadRequest("Manage this connected computer's GitHub login on that computer.".into()));}
    if p.revision!=body.expected_revision {return Err(ApiError::Conflict("The project changed. Reopen settings and try again.".into()));}
    let repository=body.repository.as_deref().map(str::trim).filter(|r|!r.is_empty());
    if repository.is_some() && body.account_id.is_none() {return Err(ApiError::BadRequest("Choose a GitHub account for this repository.".into()));}
    if let Some(account_id)=body.account_id {
        let a=account(&mut tx,account_id).await?;
        if a.login.is_none() {return Err(ApiError::Conflict("Connect this GitHub account before selecting it.".into()));}
        if let Some(repo)=repository {
            if !valid_repository(repo) {return Err(ApiError::BadRequest("Use a repository name like owner/repository.".into()));}
            let check=runtime_input(&st,&u,json!({"id":account_id,"action":"repo","repository":repo})).await?;
            if let Some(error)=check["error"].as_str() {return Err(ApiError::BadRequest(error.into()));}
            if check["name"].as_str().is_none() {return Err(ApiError::Conflict("Connect GitHub in this workspace first.".into()));}
        }
    }
    sqlx::query("UPDATE projects SET github_account_id=$2,github_repository=$3,revision=revision+1,updated_at=now() WHERE id=$1")
        .bind(id).bind(body.account_id).bind(repository).execute(&mut *tx).await?;
    let p=crate::projects::get(&mut tx,id).await?;tx.commit().await?;
    st.events.publish(u.user.id,"project.updated",json!({"project_id":id,"revision":p.revision}));
    Ok(Json(json!(p)))
}

fn valid_repository(repo: &str) -> bool {
    let Some((owner,name))=repo.split_once('/') else {return false};
    owner.as_bytes().first().is_some_and(u8::is_ascii_alphanumeric) && owner.len()<=39 && owner.bytes().all(|b|b.is_ascii_alphanumeric()||b==b'-')
        && !name.is_empty() && name.len()<=100 && !matches!(name,"."|"..")
        && name.bytes().all(|b|b.is_ascii_alphanumeric()||b"_.-".contains(&b))
}
#[derive(Deserialize)] pub struct ReposQuery { #[serde(default="first_page")] page: u32 }
fn first_page()->u32 {1}
pub async fn repos(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>, Query(q): Query<ReposQuery>) -> ApiResult<Json<Value>> {
    if !(1..=100).contains(&q.page) {return Err(ApiError::BadRequest("Invalid repository page.".into()));}
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;account(&mut tx,id).await?;tx.commit().await?;
    let result=runtime_input(&st,&u,json!({"id":id,"action":"repos","page":q.page})).await?;
    if let Some(error)=result["error"].as_str() {return Err(ApiError::BadRequest(error.into()));}
    Ok(Json(result))
}
pub async fn clone_repo(State(st): State<AppState>, u: AuthUser, Path(id): Path<Uuid>) -> ApiResult<Json<Value>> {
    allowed(&st,&u).await?;
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;
    crate::project_sharing::owner(&mut tx,id,u.user.id).await?;
    // Exclusive lease prevents agents from writing into the folder during clone.
    crate::projects::execution::lock(&mut tx,id,false).await?;
    let p=crate::projects::get(&mut tx,id).await?;crate::projects::active(&p)?;
    if p.kind!="sandbox" {return Err(ApiError::BadRequest("Cloning here requires a private sandbox project.".into()));}
    let account_id=p.github_account_id.ok_or_else(||ApiError::BadRequest("Choose a GitHub account first.".into()))?;
    let repo=p.github_repository.as_deref().ok_or_else(||ApiError::BadRequest("Choose a repository first.".into()))?;
    let result=runtime_input(&st,&u,json!({"id":account_id,"action":"clone","repository":repo,"root":p.workspace_root})).await?;
    if let Some(error)=result["error"].as_str() {return Err(ApiError::Conflict(error.into()));}
    if result["cloned"]!=true {return Err(ApiError::Conflict("GitHub CLI is not ready in this workspace.".into()));}
    sqlx::query("UPDATE projects SET map_freshness='unknown',revision=revision+1,updated_at=now() WHERE id=$1").bind(id).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(Json(result))
}

/// Per-process credentials and commit identity, including clone before a repo
/// exists. No global gh switch, Git configuration edit, or token in tool output.
pub async fn environment(pool: &PgPool, owner: Uuid, id: Option<Uuid>) -> anyhow::Result<Vec<(String,String)>> {
    let Some(id)=id else {return Ok(Vec::new())};
    let mut tx=db::tenant_tx(pool,owner).await?;
    let a=account(&mut tx,id).await?;tx.commit().await?;
    account_env(&a)
}
fn account_env(a: &Account) -> anyhow::Result<Vec<(String,String)>> {
    let login=a.login.as_deref().ok_or_else(||anyhow::anyhow!("Connect this project's GitHub account in Settings → GitHub."))?;
    let github_id=a.github_id.ok_or_else(||anyhow::anyhow!("Reconnect this project's GitHub account."))?;
    let config=[
        ("credential.https://github.com.helper",String::new()),
        ("credential.https://github.com.helper","!gh auth git-credential".into()),
        ("user.name",login.into()),
        ("user.email",format!("{github_id}+{login}@users.noreply.github.com")),
        ("url.https://github.com/.insteadOf","git@github.com:".into()),
        ("url.https://github.com/.insteadOf","ssh://git@github.com/".into()),
    ];
    let mut env=vec![
        ("GH_CONFIG_DIR".into(),format!("/workspace/.burrow/github/{}",a.id)),
        ("GH_HOST".into(),"github.com".into()),("GH_TOKEN".into(),String::new()),("GITHUB_TOKEN".into(),String::new()),
        ("GIT_TERMINAL_PROMPT".into(),"0".into()),("GIT_CONFIG_COUNT".into(),config.len().to_string()),
    ];
    for (i,(key,value)) in config.into_iter().enumerate() {env.push((format!("GIT_CONFIG_KEY_{i}"),key.into()));env.push((format!("GIT_CONFIG_VALUE_{i}"),value));}
    Ok(env)
}

#[cfg(test)] mod tests {
    use super::*;
    #[test] fn accounts_select_independent_cli_credentials_and_commit_identity() {
        let a=Account{id:Uuid::now_v7(),label:"Work".into(),login:Some("octocat".into()),github_id:Some(42)};
        let env:std::collections::HashMap<_,_>=account_env(&a).unwrap().into_iter().collect();
        assert!(env["GH_CONFIG_DIR"].ends_with(&a.id.to_string()));
        assert_eq!(env["GIT_CONFIG_VALUE_0"],"");
        assert_eq!(env["GIT_CONFIG_VALUE_1"],"!gh auth git-credential");
        assert_eq!(env["GIT_CONFIG_VALUE_3"],"42+octocat@users.noreply.github.com");
        let b=Account{id:Uuid::now_v7(),..a};
        assert_ne!(account_env(&b).unwrap()[0].1,env["GH_CONFIG_DIR"]);
        assert!(account_env(&Account{login:None,..b}).is_err());
    }
    #[test] fn repository_names_cannot_supply_paths_options_or_commands() {
        assert!(valid_repository("owner/repo.name-1"));
        for name in ["../repo","owner/..","owner/repo/extra","owner/repo;id","owner/repo\n","https://github.com/owner/repo"] {assert!(!valid_repository(name),"{name}");}
    }
    #[tokio::test] async fn accounts_and_project_assignments_remain_owner_scoped() {
        use crate::{autonomy::tests as at, projects};
        let _guard=db::TEST_FIXTURES.read().await;
        let Some(pool)=at::pool().await else {return};
        let a=at::user(&pool,"github-owner").await;
        let b=at::user(&pool,"github-other").await;
        let sb=crate::sandboxes::Sandboxes::test(pool.clone()).await;
        let st=at::test_state_with(pool.clone(),"127.0.0.1:1".parse().unwrap(),2,Some(sb),"all",false).await;
        let user=|id| {let pool=pool.clone(); async move {AuthUser{user:crate::accounts::get_user(&pool,id).await.unwrap(),session_id:Uuid::now_v7()}}};
        let (_,Json(own))=create(State(st.clone()),user(a).await,Json(New{label:"Work".into()})).await.unwrap();
        let (_,Json(other))=create(State(st.clone()),user(b).await,Json(New{label:"Work".into()})).await.unwrap();
        assert!(matches!(status(State(st.clone()),user(b).await,Path(own.id)).await,Err(ApiError::NotFound)));
        assert!(matches!(login(State(st.clone()),user(b).await,Path(own.id)).await,Err(ApiError::NotFound)));
        let Json(rows)=list(State(st.clone()),user(a).await).await.unwrap();
        assert_eq!(rows["data"].as_array().unwrap().len(),1);
        let mut tx=db::tenant_tx(&pool,a).await.unwrap();
        sqlx::query("UPDATE github_accounts SET login='octocat',github_id=42 WHERE id=$1").bind(own.id).execute(&mut *tx).await.unwrap();
        let p=projects::create(&mut tx,a,projects::Create{name:"GitHub project".into(),kind:"sandbox".into(),agent_session_id:None}).await.unwrap();
        tx.commit().await.unwrap();
        let binding=projects::execution::Context::from(&p);
        let assignment=|id|Json(Assignment{account_id:Some(id),repository:None,expected_revision:p.revision});
        assert!(assign(State(st.clone()),user(a).await,Path(p.id),assignment(other.id)).await.is_err());
        assert!(assign(State(st.clone()),user(b).await,Path(p.id),assignment(other.id)).await.is_err());
        let Json(updated)=assign(State(st.clone()),user(a).await,Path(p.id),assignment(own.id)).await.unwrap();
        assert_eq!(updated["github_account_id"],json!(own.id));
        assert!(assign(State(st.clone()),user(a).await,Path(p.id),assignment(own.id)).await.is_err(),"stale revision");
        assert!(projects::execution::lease(&pool,a,&binding).await.is_err(),"old runs must not silently change identity");
        assert!(environment(&pool,b,Some(own.id)).await.is_err());
        assert!(matches!(remove(State(st),user(a).await,Path(own.id)).await,Err(ApiError::Conflict(_))));
        let mut tx=db::tenant_tx(&pool,a).await.unwrap();
        assert!(sqlx::query("UPDATE projects SET github_account_id=$2 WHERE id=$1").bind(p.id).bind(other.id).execute(&mut *tx).await.is_err(),"database rejects another owner's account");
        tx.rollback().await.unwrap();
    }
}
