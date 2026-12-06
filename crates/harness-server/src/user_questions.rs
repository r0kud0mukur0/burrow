//! Clarifications use the existing cancellable, account-scoped waiting channel.
use std::sync::Arc;
use anyhow::ensure;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use crate::{AppState, approvals, runs::{RunSpec, RunState}, tools::ToolOutput};

pub const TOOL: &str = "ask_user";
pub const MAX_ANSWER: usize = 4000;

#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct OptionChoice {
    pub label: String,
    #[serde(default)]
    pub description: String,
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Question {
    pub question: String,
    #[serde(default)]
    pub options: Vec<OptionChoice>,
}

impl Question {
    pub fn parse(value: &Value) -> anyhow::Result<Self> {
        let mut q: Self = serde_json::from_value(value.clone())?;
        q.question = q.question.trim().to_owned();
        ensure!(!q.question.is_empty() && q.question.chars().count() <= 1200, "question must contain 1–1200 characters");
        ensure!(q.options.is_empty() || (2..=6).contains(&q.options.len()), "offer 2–6 options, or omit options for a text answer");
        let mut labels = std::collections::HashSet::new();
        for option in &mut q.options {
            option.label = option.label.trim().to_owned();
            ensure!(!option.label.is_empty() && option.label.chars().count() <= 80, "option labels must contain 1–80 characters");
            ensure!(option.description.chars().count() <= 300, "option descriptions must be at most 300 characters");
            ensure!(labels.insert(option.label.to_lowercase()), "option labels must be distinct");
        }
        Ok(q)
    }
}

pub fn definition() -> Value {
    json!({"type":"function","function":{
        "name":TOOL,
        "description":"Ask the user a necessary clarification or preference and wait for their answer in this same chat. Ask one concise question at a time, with 2–6 choices when useful; the user can always write their own answer or skip. Use only when the answer changes what you should do and cannot be found in available context. Do not ask again for permission already given, request secrets, or use this instead of an action's approval gate. Call directly, never inside code_mode. After an answer, continue using it; after skip/expiry, do not invent an answer or imply consent.",
        "parameters":{"type":"object","properties":{
            "question":{"type":"string","maxLength":1200},
            "options":{"type":"array","minItems":2,"maxItems":6,"items":{"type":"object","properties":{
                "label":{"type":"string","maxLength":80},"description":{"type":"string","maxLength":300}
            },"required":["label"],"additionalProperties":false}}
        },"required":["question"],"additionalProperties":false}
    }})
}

pub async fn ask(st: &AppState, run: &Arc<RunState>, spec: &RunSpec, args: &Value) -> anyhow::Result<ToolOutput> {
    let question = Question::parse(args)?;
    let decision = approvals::request(st, run, spec.owner, spec.run_id, approvals::Request {
        conversation_id: spec.conversation_id, tool: TOOL.into(), summary: question.question.clone(),
        arguments: serde_json::to_value(question)?, source: "chat".into(), always: vec![],
    }).await;
    Ok(ToolOutput { text: json!({"status":decision.outcome,"answer":decision.answer}).to_string(), sources: vec![] })
}

pub fn notification(event: &Value) -> String {
    let mut text = event["summary"].as_str().unwrap_or("Burrow has a question.").to_owned();
    if let Some(options) = event["arguments"]["options"].as_array() {
        for (i, option) in options.iter().enumerate() {
            text.push_str(&format!("\n{}. {}", i + 1, option["label"].as_str().unwrap_or("")));
        }
    }
    text.push_str("\n\nReply to this message with an option number or your own answer. Reply ‘skip’ to skip. You can also answer in Burrow.");
    text
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{accounts, api, autonomy::tests as at, db, engine, runs, store};
    use futures::StreamExt;
    use axum::{Json, Router, routing::post};
    use std::{sync::Mutex, time::Duration};
    #[test]
    fn validates_questions_without_requiring_options() {
        assert!(Question::parse(&json!({"question":" Which environment? "})).is_ok());
        for args in [json!({"question":" "}), json!({"question":"x","options":[{"label":"one"}]}),
            json!({"question":"x","options":[{"label":"Same"},{"label":"same"}]}), json!({"question":"x","owner_id":"forged"})] {
            assert!(Question::parse(&args).is_err());
        }
    }

    #[tokio::test]
    async fn user_questions_resume_same_model_securely_in_build_and_plan() {
        let _fixtures = db::TEST_FIXTURES.read().await;
        let Some(pool) = at::pool().await else { return };
        let requests = Arc::new(Mutex::new(Vec::<Value>::new()));
        let log = requests.clone();
        let mock = Router::new().route("/v1/chat/completions", post(move |Json(body): Json<Value>| {
            let log = log.clone(); async move {
                log.lock().unwrap().push(body.clone());
                let answered = body["messages"].as_array().unwrap().iter().any(|m| m["role"] == "tool");
                let chunk = if answered {
                    json!({"choices":[{"delta":{"content":"Continuing with your answer."},"finish_reason":"stop"}]})
                } else {
                    json!({"choices":[{"delta":{"tool_calls":[{"index":0,"id":"question-call","type":"function","function":{"name":TOOL,"arguments":json!({"question":"Which environment?","options":[{"label":"Testing","description":"Try it safely"},{"label":"Production"}]}).to_string()}}]},"finish_reason":"tool_calls"}]})
                };
                ([(axum::http::header::CONTENT_TYPE,"text/event-stream")], format!("data: {chunk}\n\ndata: [DONE]\n\n"))
            }
        }));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}/v1", listener.local_addr().unwrap());
        let engine_server = tokio::spawn(async move { axum::serve(listener, mock).await.unwrap() });
        let st = crate::artifact_ai_tests::state(pool.clone(), base).await;
        let owner = at::user(&pool, "questions").await;
        let other = at::user(&pool, "questions-other").await;
        let (token, _) = accounts::create_session(&pool, owner, "Question QA", 1).await.unwrap();
        let (other_token, _) = accounts::create_session(&pool, other, "Other QA", 1).await.unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let app = api::router(st.clone());
        let api_server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let http = reqwest::Client::new();
        for action in ["answer", "skip", "cancel"] {
            requests.lock().unwrap().clear();
            let mut tx = db::tenant_tx(&pool, owner).await.unwrap();
            let conversation = store::create_conversation(&mut tx, owner, Some("Question QA"), "mock", None).await.unwrap();
            if action == "skip" {
                sqlx::query("INSERT INTO conversation_modes(conversation_id,owner_id,mode) VALUES($1,$2,'plan')")
                    .bind(conversation.id).bind(owner).execute(&mut *tx).await.unwrap();
            }
            let user = store::insert_user_message(&mut tx, owner, conversation.id, None, "Ask which environment before proceeding").await.unwrap();
            let run_id = db::new_id();
            let message = store::begin_assistant(&mut tx, owner, conversation.id, user.id, "mock", run_id, None).await.unwrap();
            tx.commit().await.unwrap();
            let spec = RunSpec { owner, run_id, conversation_id:conversation.id, assistant_message_id:message, model:"mock".into(),
                history:vec![engine::ChatMessage::new("user","Ask which environment before proceeding")], branch_ids:vec![user.id], needs_title:false,
                tools:true,sandbox:false,created:json!({}),remote:None,project:None,rag_scope:None,autonomy:Default::default() };
            let run = runs::spawn(st.clone(), spec);
            let stream = run.subscribe(0); tokio::pin!(stream);
            let mut asked = false;
            tokio::time::timeout(Duration::from_secs(15), async {
                while let Some(event) = stream.next().await {
                    if event.kind == "approval.requested" {
                        asked = true;
                        assert_eq!(event.data["tool"], TOOL);
                        assert_eq!(st.engine_slots.available_permits(), 1, "waiting must release inference capacity");
                        let url = format!("{base}/v1/runs/{run_id}/approvals/{}", event.data["approval_id"].as_str().unwrap());
                        let answer = json!({"decision":"answer","answer":"Testing\n\nKeep the existing data."});
                        assert_eq!(http.post(&url).bearer_auth(&other_token).json(&answer).send().await.unwrap().status(), 409);
                        assert_eq!(http.post(&url).bearer_auth(&token).json(&json!({"decision":"approve"})).send().await.unwrap().status(), 400);
                        assert_eq!(http.post(&url).bearer_auth(&token).json(&json!({"decision":"answer","answer":" "})).send().await.unwrap().status(), 400);
                        let pending: Value = http.get(format!("{base}/v1/approvals")).bearer_auth(&token).send().await.unwrap().json().await.unwrap();
                        assert_eq!(pending["data"][0]["approval_id"], event.data["approval_id"]);
                        if action == "cancel" { run.cancel_token().cancel(); }
                        else {
                            let body = if action == "answer" { answer } else { json!({"decision":"skip"}) };
                            assert_eq!(http.post(&url).bearer_auth(&token).json(&body).send().await.unwrap().status(), 204);
                            assert_eq!(http.post(&url).bearer_auth(&token).json(&body).send().await.unwrap().status(), 409);
                        }
                    }
                    assert_ne!(event.kind, "run.failed", "{event:?}");
                    if event.is_end() { break; }
                }
            }).await.unwrap();
            assert!(asked);
            assert!(st.approvals.pending_for(owner).is_empty());
            let mut tx = db::tenant_tx(&pool, owner).await.unwrap();
            let (outcome, answer): (String, Option<String>) = sqlx::query_as("SELECT decision,answer FROM approvals WHERE run_id=$1")
                .bind(run_id).fetch_one(&mut *tx).await.unwrap();
            tx.commit().await.unwrap();
            assert_eq!(outcome, match action { "answer" => "answered", "skip" => "skipped", _ => "cancelled" });
            let requests = requests.lock().unwrap();
            assert!(requests.iter().all(|r| r["model"] == "mock"));
            if action != "cancel" {
                assert_eq!(requests.len(), 2);
                let last = requests[1]["messages"].as_array().unwrap().iter().rev().find(|m| m["role"] == "tool").unwrap();
                let output: Value = serde_json::from_str(last["content"].as_str().unwrap()).unwrap();
                assert_eq!(output["status"], outcome);
                assert_eq!(output["answer"], json!(answer));
            }
            if action == "skip" { assert_eq!(requests[0]["tools"].as_array().unwrap().len(), 1); }
        }
        api_server.abort(); engine_server.abort();
        for id in [owner, other] { sqlx::query("DELETE FROM users WHERE id=$1").bind(id).execute(&pool).await.unwrap(); }
    }
}
