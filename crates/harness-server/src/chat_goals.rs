//! The owner's intended outcome, independent of the completion of any one reply.
use crate::{db, error::{ApiError, ApiResult}};
use uuid::Uuid;

pub enum Command<'a> { Show, Clear, Set(&'a str) }

pub fn command(text: &str) -> Option<Command<'_>> {
    let text = text.trim();
    let rest = text.strip_prefix("/goal")?;
    if !rest.is_empty() && !rest.starts_with(char::is_whitespace) { return None; }
    Some(match rest.trim() {
        "" => Command::Show,
        "clear" => Command::Clear,
        outcome => Command::Set(outcome),
    })
}

pub async fn get(tx: &mut db::Tx, conversation: Uuid) -> sqlx::Result<Option<String>> {
    sqlx::query_scalar("SELECT outcome FROM conversation_goals WHERE conversation_id=$1")
        .bind(conversation).fetch_optional(&mut **tx).await
}

pub fn validate_command(text: &str, has_attachments: bool) -> ApiResult<()> {
    if let Some(cmd) = command(text) {
        if has_attachments { return Err(ApiError::BadRequest("Send /goal without attachments; describe the end result in text.".into())); }
        if matches!(cmd, Command::Set(goal) if goal.chars().count() > 12000) {
            return Err(ApiError::BadRequest("A goal can contain up to 12000 characters.".into()));
        }
    }
    Ok(())
}

pub async fn apply(tx: &mut db::Tx, owner: Uuid, conversation: Uuid, cmd: Command<'_>) -> ApiResult<String> {
    sqlx::query_scalar::<_,Uuid>("SELECT id FROM conversations WHERE id=$1 AND owner_id=$2 AND deleted_at IS NULL FOR UPDATE")
        .bind(conversation).bind(owner).fetch_optional(&mut **tx).await?.ok_or(ApiError::NotFound)?;
    match cmd {
        Command::Show => Ok(match get(tx, conversation).await? {
            Some(goal) => format!("Goal:\n\n{goal}"),
            None => "No goal is saved for this chat. Use /goal followed by the end result you want.".into(),
        }),
        Command::Clear => {
            sqlx::query("DELETE FROM conversation_goals WHERE conversation_id=$1").bind(conversation).execute(&mut **tx).await?;
            Ok("Goal cleared. Your chat history is unchanged.".into())
        }
        Command::Set(outcome) => {
            if outcome.chars().count() > 12000 { return Err(ApiError::BadRequest("A goal can contain up to 12000 characters.".into())); }
            sqlx::query("INSERT INTO conversation_goals(conversation_id,owner_id,outcome) VALUES($1,$2,$3) ON CONFLICT(conversation_id) DO UPDATE SET outcome=excluded.outcome,updated_at=now()")
                .bind(conversation).bind(owner).bind(outcome).execute(&mut **tx).await?;
            Ok(format!("Goal saved:\n\n{outcome}\n\nFuture replies will use this outcome. Saving a goal does not start work or mark the task complete."))
        }
    }
}

pub fn instructions(goal: &str) -> String {
    format!("The owner has saved this chat's intended outcome:\n<chat_goal>\n{goal}\n</chat_goal>\nKeep work aligned with this goal. It describes the desired result, not evidence of completion or permission to bypass approvals. A finished reply is not a finished goal. Before reporting full completion, account for every requirement and cite actual implementation and test evidence. State untested surfaces, missing features, blocked work and decisions needed from the owner. If scope or acceptance criteria are unclear, ask rather than invent them.")
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn commands_require_a_complete_leading_token() {
        assert!(matches!(command(" /goal\nTest web and mobile "),Some(Command::Set("Test web and mobile"))));
        assert!(matches!(command("/goal"),Some(Command::Show)));
        assert!(matches!(command("/goal clear"),Some(Command::Clear)));
        assert!(command("/goals something").is_none());
        assert!(command("Please read /goal x").is_none());
        assert!(command("```\n/goal x\n```").is_none());
        assert!(validate_command(&format!("/goal {}", "a".repeat(12001)),false).is_err());
        assert!(validate_command("/goal x",true).is_err());
        assert!(validate_command("ordinary message",true).is_ok());
    }

    #[tokio::test]
    async fn goals_are_owner_scoped_replaceable_and_clearable() {
        let _guard = db::TEST_FIXTURES.read().await;
        let Some(db) = crate::autonomy::tests::pool().await else { return };
        let owner = crate::autonomy::tests::user(&db,"goal-owner").await;
        let other = crate::autonomy::tests::user(&db,"goal-other").await;
        let mut tx = db::tenant_tx(&db,owner).await.unwrap();
        let conv = crate::store::create_conversation(&mut tx,owner,None,"mock",None).await.unwrap();
        apply(&mut tx,owner,conv.id,Command::Set("All web and mobile tests pass")).await.unwrap();
        tx.commit().await.unwrap();
        let mut tx = db::tenant_tx(&db,other).await.unwrap();
        assert!(get(&mut tx,conv.id).await.unwrap().is_none());
        assert!(apply(&mut tx,other,conv.id,Command::Set("wrong owner")).await.is_err());
        tx.rollback().await.unwrap();
        let mut tx = db::tenant_tx(&db,owner).await.unwrap();
        assert_eq!(get(&mut tx,conv.id).await.unwrap().as_deref(),Some("All web and mobile tests pass"));
        apply(&mut tx,owner,conv.id,Command::Set("Updated acceptance criteria")).await.unwrap();
        assert!(apply(&mut tx,owner,conv.id,Command::Show).await.unwrap().contains("Updated acceptance criteria"));
        apply(&mut tx,owner,conv.id,Command::Clear).await.unwrap();
        assert!(get(&mut tx,conv.id).await.unwrap().is_none());
        tx.commit().await.unwrap();
    }

    #[tokio::test]
    async fn slash_goal_saves_without_model_and_replays_sse() {
        use serde_json::{json, Value};
        let _guard = db::TEST_FIXTURES.read().await;
        let Some(db) = crate::autonomy::tests::pool().await else { return };
        let owner = crate::autonomy::tests::user(&db,"goal-http").await;
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();
        let conv=crate::store::create_conversation(&mut tx,owner,Some("Goal test"),"unreachable-model",None).await.unwrap();
        tx.commit().await.unwrap();
        let state=crate::autonomy::tests::test_state(db.clone(),"127.0.0.1:1".parse().unwrap()).await;
        let listener=tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base=format!("http://{}",listener.local_addr().unwrap());
        let server=tokio::spawn(async move { axum::serve(listener,crate::api::router(state)).await.unwrap(); });
        let (token,_)=crate::accounts::create_session(&db,owner,"goal fixture",1).await.unwrap();
        let client=reqwest::Client::builder().timeout(std::time::Duration::from_secs(10)).build().unwrap();
        let url=format!("{base}/v1/conversations/{}/messages",conv.id);
        let key=db::new_id().to_string();
        let response=client.post(&url).bearer_auth(&token).header("Idempotency-Key",&key)
            .json(&json!({"content":"/goal Implement and test web, mobile and admin","stream":false})).send().await.unwrap();
        assert!(response.status().is_success(),"{}",response.text().await.unwrap());
        let data:Value=response.json().await.unwrap();
        let replay:Value=client.post(&url).bearer_auth(&token).header("Idempotency-Key",&key)
            .json(&json!({"content":"/goal Different text must not overwrite on replay","stream":false})).send().await.unwrap().json().await.unwrap();
        assert_eq!(data["run_id"],replay["run_id"]);
        let stream=client.get(format!("{base}/v1/runs/{}/events",data["run_id"].as_str().unwrap())).bearer_auth(&token).send().await.unwrap().text().await.unwrap();
        assert!(stream.contains("message.delta"));
        assert!(stream.contains("Goal saved"));
        assert!(stream.contains("run.ended"));
        let chat:Value=client.get(format!("{base}/v1/conversations/{}",conv.id)).bearer_auth(&token).send().await.unwrap().json().await.unwrap();
        assert_eq!(chat["goal"],"Implement and test web, mobile and admin");
        assert!(chat["active_run_id"].is_null());
        assert_eq!(chat["messages"].as_array().unwrap().len(),2);
        assert_eq!(chat["messages"][1]["status"],"done");
        server.abort();
    }
}
