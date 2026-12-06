//! Real owner-RLS PostgreSQL and loopback HTTP; never a provider or VM.
use super::*;
use crate::{AppState, accounts, agent, api, autonomy::tests as at, store};
use std::{sync::Arc, time::Duration};
use axum::{Router, Json, routing::post};
use futures::StreamExt;

struct Server { url:String, task:tokio::task::JoinHandle<()> }
impl Drop for Server {fn drop(&mut self){self.task.abort();}}
async fn serve(app:Router)->Server {
    let listener=tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url=format!("http://{}",listener.local_addr().unwrap());
    let task=tokio::spawn(async move {axum::serve(listener,app.into_make_service_with_connect_info::<std::net::SocketAddr>()).await.unwrap()});
    Server {url,task}
}
async fn state(db:&PgPool)->AppState {at::test_state(db.clone(),"127.0.0.1:1".parse().unwrap()).await}
async fn client(db:&PgPool,owner:Uuid)->reqwest::Client {
    let (token,_)=accounts::create_session(db,owner,"project test",1).await.unwrap();
    let mut headers=reqwest::header::HeaderMap::new();headers.insert("authorization",format!("Bearer {token}").parse().unwrap());
    reqwest::Client::builder().default_headers(headers).timeout(Duration::from_secs(15)).build().unwrap()
}
async fn create_project(db:&PgPool,owner:Uuid)->Project {
    let mut tx=db::tenant_tx(db,owner).await.unwrap();let p=create(&mut tx,owner,Create{name:"Project".into(),kind:"sandbox".into(),agent_session_id:None}).await.unwrap();tx.commit().await.unwrap();p
}
async fn load(db:&PgPool,owner:Uuid,id:Uuid)->Map {let mut tx=db::tenant_tx(db,owner).await.unwrap();let m=map(&mut tx,id).await.unwrap();tx.commit().await.unwrap();m}
async fn edit(db:&PgPool,owner:Uuid,id:Uuid,input:Value)->ApiResult<Map> {
    let mut tx=db::tenant_tx(db,owner).await?;let m=edit_map(&mut tx,owner,id,serde_json::from_value(input).unwrap(),&Evidence::human()).await?;tx.commit().await?;Ok(m)
}
async fn rename(db:&PgPool,owner:Uuid,id:Uuid,rev:i64,archive:Option<bool>)->ApiResult<Project> {
    let mut tx=db::tenant_tx(db,owner).await?;let p=patch(&mut tx,id,Patch{instructions:None,document_set:None,expected_revision:rev,name:Some("Renamed".into()),archived:archive}).await?;tx.commit().await?;Ok(p)
}
fn node(id:Uuid,kind:&str)->Value {json!({"id":id,"kind":kind,"label":kind,"path":if kind=="file"{Some(format!("{id}.rs"))}else{None}})}
fn edge(from:Uuid,to:Uuid,kind:&str)->Value {json!({"id":Uuid::now_v7(),"from_id":from,"to_id":to,"kind":kind})}

#[tokio::test]
async fn queued_messages_are_durable_idempotent_and_read_before_the_current_run_finishes() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let owner=at::user(&db,"queue-owner").await;let foreign=at::user(&db,"queue-foreign").await;
    let arrived=Arc::new(tokio::sync::Notify::new());let release=Arc::new(tokio::sync::Notify::new());
    let requests=Arc::new(std::sync::Mutex::new(Vec::<Value>::new()));
    let (arrived2,release2,requests2)=(arrived.clone(),release.clone(),requests.clone());
    let engine=serve(Router::new().route("/v1/chat/completions",post(move |Json(request):Json<Value>| {
        let (arrived,release,requests)=(arrived2.clone(),release2.clone(),requests2.clone());async move {
            let n={let mut log=requests.lock().unwrap();log.push(request);log.len()};
            if n==1 {
                arrived.notify_one();release.notified().await;
                at::sse(vec![json!({"choices":[{"index":0,"delta":{"content":"Checking 🛠 the project map.","tool_calls":[{"index":0,"id":"map","type":"function","function":{"name":"project_map","arguments":"{\"action\":\"get\"}"}}]},"finish_reason":"tool_calls"}]})])
            } else {at::sse(at::content_chunks("Applied the follow-up instructions",12))}
        }
    }))).await;
    let st=at::test_state(db.clone(),engine.url.trim_start_matches("http://").parse().unwrap()).await;
    let p=create_project(&db,owner).await;let server=serve(api::router(st.clone())).await;
    let c=client(&db,owner).await;let other=client(&db,foreign).await;
    let conv:Value=c.post(format!("{}/v1/conversations",server.url)).json(&json!({"title":"Queue test","model":"mock","project_id":p.id,"tool_approval_mode":"auto"})).send().await.unwrap().json().await.unwrap();
    let id=conv["id"].as_str().unwrap();let url=format!("{}/v1/conversations/{id}/messages",server.url);
    let first:Value=c.post(&url).json(&json!({"content":"Inspect the project","stream":false})).send().await.unwrap().json().await.unwrap();
    tokio::time::timeout(Duration::from_secs(10),arrived.notified()).await.unwrap();
    let key=Uuid::now_v7().to_string();let body=json!({"content":"Save the feature map too","stream":false,"queue_if_busy":true});
    let queued:Value=c.post(&url).header("idempotency-key",&key).json(&body).send().await.unwrap().json().await.unwrap();assert_eq!(queued["queued"],true);
    let replay:Value=c.post(&url).header("idempotency-key",&key).json(&body).send().await.unwrap().json().await.unwrap();assert_eq!(queued["queued_message"]["id"],replay["queued_message"]["id"]);
    assert_eq!(other.post(&url).json(&body).send().await.unwrap().status(),404);
    c.post(&url).json(&json!({"content":"/goal Deliver the entire platform with web and mobile tests","stream":false,"queue_if_busy":true})).send().await.unwrap().error_for_status().unwrap();
    let removed:Value=c.post(&url).json(&json!({"content":"Discard this queued request","stream":false,"queue_if_busy":true})).send().await.unwrap().json().await.unwrap();
    let remove_url=format!("{}/v1/conversations/{id}/queue/{}",server.url,removed["queued_message"]["id"].as_str().unwrap());
    assert_eq!(other.delete(&remove_url).send().await.unwrap().status(),404);assert_eq!(c.delete(&remove_url).send().await.unwrap().status(),204);
    let detail_url=format!("{}/v1/conversations/{id}",server.url);
    let pending:Value=c.get(&detail_url).send().await.unwrap().json().await.unwrap();assert_eq!(pending["queued_messages"].as_array().unwrap().len(),2);
    assert_eq!(pending["active_run_id"],first["run_id"]);
    let run=st.runs.get(first["run_id"].as_str().unwrap().parse().unwrap(),owner).unwrap();release.notify_one();
    tokio::time::timeout(Duration::from_secs(15),async {let events=run.subscribe(0);futures::pin_mut!(events);let mut read=false;while let Some(e)=events.next().await {if e.kind=="messages.steered" {read=true;assert_eq!(e.data["queue_ids"].as_array().unwrap().len(),2);}if e.is_end(){assert!(read);assert_eq!(e.data["status"],"done");break;}}}).await.unwrap();
    let log=requests.lock().unwrap();assert_eq!(log.len(),2);let messages=log[1]["messages"].to_string();assert!(messages.contains("Save the feature map too"));assert!(messages.contains("/goal Deliver the entire platform with web and mobile tests"));assert!(!messages.contains("Discard this queued request"));drop(log);
    let saved:Value=c.get(detail_url).send().await.unwrap().json().await.unwrap();assert_eq!(saved["queued_messages"],json!([])); assert_eq!(saved["goal"],"Deliver the entire platform with web and mobile tests");
    let messages=saved["messages"].as_array().unwrap();assert_eq!(messages.iter().filter(|m|m["role"]=="assistant").count(),1);assert_eq!(messages.iter().filter(|m|m["role"]=="user").count(),3);assert_eq!(messages.last().unwrap()["id"],first["assistant_message_id"]);
    let answer=messages.last().unwrap();
    let progress="Checking 🛠 the project map.\n\n";
    assert_eq!(answer["content"],format!("{progress}Applied the follow-up instructions"));
    assert_eq!(answer["tool_calls"][0]["progress_end"],progress.encode_utf16().count());
}

#[tokio::test]
async fn stopped_chat_keeps_queued_input_until_explicit_resume() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let owner=at::user(&db,"queue-stop").await;
    let arrived=Arc::new(tokio::sync::Notify::new());let requests=Arc::new(std::sync::Mutex::new(Vec::<Value>::new()));
    let (arrived2,requests2)=(arrived.clone(),requests.clone());
    let engine=serve(Router::new().route("/v1/chat/completions",post(move |Json(request):Json<Value>| {
        let (arrived,requests)=(arrived2.clone(),requests2.clone());async move {
            let n={let mut log=requests.lock().unwrap();log.push(request);log.len()};
            if n==1 {arrived.notify_one();std::future::pending::<()>().await;}
            at::sse(at::content_chunks("Resumed and applied the saved instruction",12))
        }
    }))).await;
    let st=at::test_state(db.clone(),engine.url.trim_start_matches("http://").parse().unwrap()).await;
    let server=serve(api::router(st.clone())).await;let c=client(&db,owner).await;
    let conv:Value=c.post(format!("{}/v1/conversations",server.url)).json(&json!({"title":"Stop queue test","model":"mock"})).send().await.unwrap().json().await.unwrap();
    let id=conv["id"].as_str().unwrap();let url=format!("{}/v1/conversations/{id}",server.url);
    let started:Value=c.post(format!("{url}/messages")).json(&json!({"content":"Inspect the project","stream":false})).send().await.unwrap().json().await.unwrap();
    tokio::time::timeout(Duration::from_secs(10),arrived.notified()).await.unwrap();
    let pending:Value=c.post(format!("{url}/messages")).json(&json!({"content":"Save the requested feature map","stream":false,"queue_if_busy":true})).send().await.unwrap().json().await.unwrap();assert_eq!(pending["queued"],true);
    let rid=started["run_id"].as_str().unwrap();let run=st.runs.get(rid.parse().unwrap(),owner).unwrap();
    assert_eq!(c.post(format!("{}/v1/runs/{rid}/cancel",server.url)).send().await.unwrap().status(),202);
    tokio::time::timeout(Duration::from_secs(10),async {let events=run.subscribe(0);futures::pin_mut!(events);while let Some(e)=events.next().await {if e.is_end(){assert_eq!(e.data["status"],"cancelled");break;}}}).await.unwrap();
    let detail:Value=c.get(&url).send().await.unwrap().json().await.unwrap();assert!(detail["active_run_id"].is_null());assert_eq!(detail["queued_messages"].as_array().unwrap().len(),1);
    assert_eq!(requests.lock().unwrap().len(),1,"stop must not start queued work");
    let resumed:Value=c.post(format!("{url}/queue/resume")).send().await.unwrap().error_for_status().unwrap().json().await.unwrap();
    let run=st.runs.get(resumed["run_id"].as_str().unwrap().parse().unwrap(),owner).unwrap();
    tokio::time::timeout(Duration::from_secs(10),async {let events=run.subscribe(0);futures::pin_mut!(events);while let Some(e)=events.next().await {if e.is_end(){assert_eq!(e.data["status"],"done");break;}}}).await.unwrap();
    let detail:Value=c.get(&url).send().await.unwrap().json().await.unwrap();assert_eq!(detail["queued_messages"],json!([]));
    let log=requests.lock().unwrap();assert_eq!(log.len(),2);assert!(log[1]["messages"].to_string().contains("Save the requested feature map"));
}

#[tokio::test]
async fn model_edit_schema_saves_features_and_pages_compact_context() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let owner=at::user(&db,"map-model-edit").await;let p=create_project(&db,owner).await;
    let ctx=execution::Context::from(&p);let message=Uuid::now_v7();let run=Uuid::now_v7();
    let schema=tool_definition();let patch=&schema["function"]["parameters"]["properties"]["patch"];
    assert_eq!(patch["required"],json!(["expected_revision"]));
    assert_eq!(patch["properties"]["upsert_nodes"]["items"]["required"],json!(["id","kind","label"]));
    let bad=tool(&db,owner,&ctx,message,run,&json!({"action":"edit","expected_revision":1,"patch":{}})).await.unwrap_err();
    assert!(bad.to_string().contains("INSIDE patch"));
    let core=load(&db,owner,p.id).await.nodes[0].id;let feature=Uuid::now_v7();
    let saved=tool(&db,owner,&ctx,message,run,&json!({"action":"edit","patch":{"expected_revision":1,"upsert_nodes":[node(feature,"feature")],"upsert_edges":[edge(core,feature,"contains")]}})).await.unwrap();
    assert_eq!(saved["project"]["revision"],2);
    assert_eq!(load(&db,owner,p.id).await.nodes.len(),2);
    let stale=tool(&db,owner,&ctx,message,run,&json!({"action":"edit","patch":{"expected_revision":1,"upsert_nodes":[node(Uuid::now_v7(),"feature")]}})).await;
    assert!(stale.is_err());
    let first=tool(&db,owner,&ctx,message,run,&json!({"action":"get","limit":1})).await.unwrap();
    assert_eq!(first["nodes"][0]["kind"],"core");assert_eq!(first["next_offset"],1);
    assert!(first["project"].get("instructions").is_none());assert!(first["nodes"][0].get("evidence").is_none());
    let second=tool(&db,owner,&ctx,message,run,&json!({"action":"get","limit":1,"offset":1})).await.unwrap();
    assert_eq!(second["nodes"][0]["id"],json!(feature));assert!(second["next_offset"].is_null());
}

#[test]
fn project_paths_are_relative_and_bounded() {
    for path in ["../a","a/../b","/etc/passwd","C:/x","a\\b","a//b","a/./b","a\0b",""] {assert!(relative_path(path,false).is_err(),"{path:?}");}
    assert_eq!(relative_path("src/main.rs",false).unwrap(),"src/main.rs");assert_eq!(relative_path(".",true).unwrap(),"");
    assert!(relative_path(&"a/".repeat(33),false).is_err());assert!(relative_path(&"x".repeat(513),false).is_err());
}

#[tokio::test]
async fn http_owner_isolation_conversations_and_archive_matrix() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let a=at::user(&db,"projects-http").await;let b=at::user(&db,"projects-foreign").await;
    let server=serve(api::router(state(&db).await)).await;let ca=client(&db,a).await;let cb=client(&db,b).await;
    let base=format!("{}/v1/projects",server.url);
    let response=ca.post(&base).json(&json!({"name":"Fresh","kind":"sandbox"})).send().await.unwrap();assert_eq!(response.status(),201);
    let p:Value=response.json().await.unwrap();let id=p["id"].as_str().unwrap();let item=format!("{base}/{id}");
    assert_eq!(p["execution"]["state"],"unavailable");assert_eq!(p["workspace_root"],format!("/workspace/projects/{id}"));
    let list:Value=ca.get(&base).send().await.unwrap().json().await.unwrap();assert_eq!(list["capabilities"]["sandbox"]["available"],false);
    let m:Value=ca.get(format!("{item}/map")).send().await.unwrap().json().await.unwrap();assert_eq!(m["nodes"].as_array().unwrap().len(),1);assert_eq!(m["nodes"][0]["kind"],"core");
    for suffix in ["","/map","/conversations"] {assert_eq!(cb.get(format!("{item}{suffix}")).send().await.unwrap().status(),404);}
    assert_eq!(cb.get(format!("{item}/impact?node_id={}",m["nodes"][0]["id"].as_str().unwrap())).send().await.unwrap().status(),404);
    assert_eq!(cb.patch(&item).json(&json!({"expected_revision":1,"name":"foreign"})).send().await.unwrap().status(),404);
    assert_eq!(cb.patch(format!("{item}/map")).json(&json!({"expected_revision":1,"delete_node_ids":[Uuid::now_v7()]})).send().await.unwrap().status(),404);
    let chats=format!("{}/v1/conversations",server.url);let mut chat_ids=vec![];
    for _ in 0..2 {let response=ca.post(&chats).json(&json!({"model":"mock","title":"Project chat","project_id":id})).send().await.unwrap();assert!(response.status().is_success());let c:Value=response.json().await.unwrap();chat_ids.push(c["id"].as_str().unwrap().to_string());assert_eq!(c["project_id"],id);}
    let listed:Value=ca.get(format!("{chats}?project_id={id}")).send().await.unwrap().json().await.unwrap();assert_eq!(listed["data"].as_array().unwrap().len(),2);
    for suffix in ["files", "changes", "terminals"] {
        let endpoint=format!("{chats}/{}/workspace/{suffix}",chat_ids[0]);
        assert_eq!(cb.get(&endpoint).send().await.unwrap().status(),404);
        // A project without a configured VM must never execute on the API host.
        assert_eq!(ca.get(&endpoint).send().await.unwrap().status(),403);
    }
    for suffix in ["browser", "terminals"] {
        let endpoint=format!("{chats}/{}/workspace/{suffix}",chat_ids[0]);
        assert_eq!(cb.post(&endpoint).json(&json!({"action":"snapshot"})).send().await.unwrap().status(),404);
        assert_eq!(ca.post(&endpoint).json(&json!({"action":"snapshot"})).send().await.unwrap().status(),403);
    }
    assert_eq!(cb.post(&chats).json(&json!({"model":"mock","project_id":id})).send().await.unwrap().status(),404);
    let response=ca.patch(&item).json(&json!({"expected_revision":1,"archived":true})).send().await.unwrap();assert_eq!(response.status(),200);
    assert_eq!(ca.post(&chats).json(&json!({"model":"mock","project_id":id})).send().await.unwrap().status(),409);
    assert_eq!(ca.post(format!("{chats}/{}/messages",chat_ids[0])).json(&json!({"content":"blocked","stream":false})).send().await.unwrap().status(),409);
    assert_eq!(ca.patch(format!("{item}/map")).json(&json!({"expected_revision":2,"upsert_nodes":[node(Uuid::now_v7(),"feature")]})).send().await.unwrap().status(),409);
    for path in [format!("{item}/map"),format!("{item}/conversations"),format!("{chats}/{}",chat_ids[0])] {assert_eq!(ca.get(path).send().await.unwrap().status(),200);}
    let mut tx=db::tenant_tx(&db,a).await.unwrap();let session_conv=store::create_conversation(&mut tx,a,None,"mock",None).await.unwrap();let session=agent::upsert(&mut tx,a,session_conv.id,"qa","C:/repo","windows","cmd",Some("ask")).await.unwrap();tx.commit().await.unwrap();
    assert_eq!(cb.post(&base).json(&json!({"name":"stolen","kind":"agent","agent_session_id":session.id})).send().await.unwrap().status(),404);
    let bound:Value=ca.post(&base).json(&json!({"name":"Existing","kind":"agent","agent_session_id":session.id})).send().await.unwrap().json().await.unwrap();assert_eq!(bound["execution"]["state"],"offline");
}

#[tokio::test]
async fn map_shared_revision_atomic_rollback_scope_and_impact() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};let owner=at::user(&db,"projects-map").await;
    let p=create_project(&db,owner).await;let other=create_project(&db,owner).await;let core=load(&db,owner,p.id).await.nodes[0].id;
    let (a,b,file,test)=(Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7());
    let m=edit(&db,owner,p.id,json!({"expected_revision":1,"upsert_nodes":[node(a,"feature"),node(b,"feature"),node(file,"file"),node(test,"file")],"upsert_edges":[edge(core,a,"contains"),edge(a,b,"depends_on"),edge(b,a,"depends_on"),edge(file,a,"implements"),edge(test,file,"tests")]})).await.unwrap();
    assert_eq!(m.project.revision,2);let impact=impact(&m,b,3).unwrap();assert_eq!(impact["node_ids"].as_array().unwrap().len(),3);assert_eq!(impact["truncated"],true);assert_eq!(impact["incomplete"],true);
    let impact=super::impact(&m,b,200).unwrap();assert_eq!(impact["node_ids"].as_array().unwrap().len(),4);assert!(!impact["node_ids"].as_array().unwrap().contains(&json!(core)));assert_eq!(impact["truncated"],false);
    // A delete followed by an invalid edge must leave both data and revision intact.
    assert!(edit(&db,owner,p.id,json!({"expected_revision":2,"delete_node_ids":[file],"upsert_edges":[edge(a,Uuid::now_v7(),"depends_on")]})).await.is_err());
    let intact=load(&db,owner,p.id).await;assert_eq!(intact.project.revision,2);assert_eq!(intact.nodes.len(),5);assert_eq!(intact.edges.len(),5);
    let foreign=load(&db,owner,other.id).await.nodes[0].id;
    assert!(matches!(edit(&db,owner,p.id,json!({"expected_revision":2,"upsert_edges":[edge(a,foreign,"depends_on")]})).await,Err(ApiError::NotFound)));
    let mut fake=node(Uuid::now_v7(),"feature");fake["basis"]=json!("observed");assert!(matches!(edit(&db,owner,p.id,json!({"expected_revision":2,"upsert_nodes":[fake]})).await,Err(ApiError::BadRequest(_))));
    assert!(edit(&db,owner,p.id,json!({"expected_revision":2,"delete_node_ids":[core]})).await.is_err());
    let (rename,map)=tokio::join!(rename(&db,owner,p.id,2,None),edit(&db,owner,p.id,json!({"expected_revision":2,"upsert_nodes":[node(Uuid::now_v7(),"feature")]})));
    assert_ne!(rename.is_ok(),map.is_ok());assert_eq!(load(&db,owner,p.id).await.project.revision,3);
}

#[tokio::test]
async fn execution_lease_serializes_archive_and_observations_are_honest() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};let owner=at::user(&db,"projects-lease").await;let other=at::user(&db,"projects-lease-other").await;
    let p=create_project(&db,owner).await;let ctx=execution::Context::from(&p);assert!(execution::lease(&db,other,&ctx).await.is_err());
    let call=execution::Call{context:&ctx,pool:&db,message:Uuid::now_v7(),run:Uuid::now_v7()};let args=json!({"path":"src/main.rs"});
    let lease=call.begin(owner,"write_file",&args).await.unwrap();let before=load(&db,owner,p.id).await;assert_eq!(before.nodes.iter().find(|n|n.kind=="file").unwrap().freshness,"stale");
    let db2=db.clone();let archive=tokio::spawn(async move {rename(&db2,owner,p.id,2,Some(true)).await});
    // A separate connection observes the actual lock waiter, not a sleep-based assumption.
    tokio::time::timeout(Duration::from_secs(5),async {loop {let waiting:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM pg_stat_activity WHERE datname=current_database() AND wait_event='advisory' AND query LIKE '%hashtextextended%')").fetch_one(&db).await.unwrap();if waiting {break;}tokio::task::yield_now().await;}}).await.unwrap();
    assert!(!archive.is_finished());call.finish(owner,"write_file",&args,"written").await.unwrap();drop(lease);
    assert!(matches!(archive.await.unwrap(),Err(ApiError::Conflict(_))),"observation advanced shared revision");
    let m=load(&db,owner,p.id).await;let file=m.nodes.iter().find(|n|n.kind=="file").unwrap();assert_eq!(file.basis,"observed");assert_eq!(file.evidence["run_id"],json!(call.run));assert_eq!(file.evidence["hash_scope"],"tool_output");assert!(m.edges.is_empty(),"no invented feature ownership");
    let lease=call.begin(owner,"run_shell",&json!({"command":"arbitrary changes"})).await.unwrap();drop(lease);let m=load(&db,owner,p.id).await;assert_eq!(m.project.map_freshness,"unknown");assert_eq!(m.nodes.iter().find(|n|n.kind=="file").unwrap().freshness,"stale");
    rename(&db,owner,p.id,m.project.revision,Some(true)).await.unwrap();assert!(call.begin(owner,"read_file",&args).await.is_err());assert!(tool(&db,owner,&ctx,call.message,call.run,&json!({"action":"get"})).await.is_err());
    assert!(tool(&db,owner,&ctx,call.message,call.run,&json!({"action":"get","project_id":Uuid::now_v7()})).await.unwrap_err().to_string().contains("server-controlled"));
}

#[tokio::test]
async fn concurrent_clients_admit_once_and_replay_before_busy_for_all_chat_kinds() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};let owner=at::user(&db,"projects-admission").await;
    let engine=serve(Router::new().route("/v1/chat/completions",post(||async {std::future::pending::<Json<Value>>().await}))).await;
    let st=at::test_state(db.clone(),engine.url.trim_start_matches("http://").parse().unwrap()).await;
    let server=serve(api::router(st.clone())).await;let client=client(&db,owner).await;
    for kind in ["ordinary","sandbox","agent"] {
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();let conv=store::create_conversation(&mut tx,owner,Some(kind),"mock",None).await.unwrap();
        if kind=="agent" {agent::upsert(&mut tx,owner,conv.id,"qa","C:/repo","windows","cmd",Some("ask")).await.unwrap();}
        if kind=="sandbox" {let p=create(&mut tx,owner,Create{name:kind.into(),kind:kind.into(),agent_session_id:None}).await.unwrap();sqlx::query("UPDATE conversations SET project_id=$2 WHERE id=$1").bind(conv.id).bind(p.id).execute(&mut *tx).await.unwrap();}
        tx.commit().await.unwrap();let url=format!("{}/v1/conversations/{}/messages",server.url,conv.id);let key=Uuid::now_v7().to_string();
        let first=client.post(&url).header("idempotency-key",&key).json(&json!({"content":"first","stream":false}));
        let second=client.post(&url).header("idempotency-key",&key).json(&json!({"content":"first","stream":false}));
        let (a,b)=tokio::join!(first.send(),second.send());let a=a.unwrap();let b=b.unwrap();assert_eq!(a.status(),202,"{kind}");assert_eq!(b.status(),202,"{kind}");let a:Value=a.json().await.unwrap();let b:Value=b.json().await.unwrap();assert_eq!(a["run_id"],b["run_id"]);
        let id:Uuid=a["run_id"].as_str().unwrap().parse().unwrap();let asst=a["assistant_message_id"].as_str().unwrap();
        let response=client.post(&url).json(&json!({"content":"different","stream":false})).send().await.unwrap();assert_eq!(response.status(),409,"{kind}");
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();let msgs=store::all_messages(&mut tx,conv.id).await.unwrap();assert_eq!(msgs.len(),2);tx.commit().await.unwrap();let user=msgs.iter().find(|m|m.role=="user").unwrap();
        assert_eq!(client.post(format!("{}/v1/messages/{asst}/regenerate",server.url)).json(&json!({"stream":false})).send().await.unwrap().status(),409);
        assert_eq!(client.post(format!("{}/v1/messages/{}/edit",server.url,user.id)).json(&json!({"content":"changed","stream":false})).send().await.unwrap().status(),409);
        let replay:Value=client.post(&url).header("idempotency-key",&key).json(&json!({"content":"first","stream":false})).send().await.unwrap().json().await.unwrap();assert_eq!(replay["run_id"],a["run_id"]);assert_eq!(replay["replayed"],true);
        let run=st.runs.get(id,owner).unwrap();st.runs.cancel(id,owner);tokio::time::timeout(Duration::from_secs(5),async {let stream=run.subscribe(0);futures::pin_mut!(stream);while let Some(e)=stream.next().await {if e.is_end(){break;}}}).await.unwrap();
        let first=client.post(&url).header("idempotency-key",Uuid::now_v7().to_string()).json(&json!({"content":"one client","stream":false}));
        let second=client.post(&url).header("idempotency-key",Uuid::now_v7().to_string()).json(&json!({"content":"another client","stream":false}));
        let (a,b)=tokio::join!(first.send(),second.send());let (a,b)=(a.unwrap(),b.unwrap());let mut statuses=[a.status().as_u16(),b.status().as_u16()];statuses.sort();assert_eq!(statuses,[202,409],"{kind}");
        let admitted=if a.status()==202 {a}else{b};let admitted:Value=admitted.json().await.unwrap();let id=admitted["run_id"].as_str().unwrap().parse().unwrap();let run=st.runs.get(id,owner).unwrap();st.runs.cancel(id,owner);
        tokio::time::timeout(Duration::from_secs(5),async {let stream=run.subscribe(0);futures::pin_mut!(stream);while let Some(e)=stream.next().await {if e.is_end(){break;}}}).await.unwrap();
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();assert_eq!(store::all_messages(&mut tx,conv.id).await.unwrap().len(),4);tx.commit().await.unwrap();
    }
}

#[tokio::test]
async fn shared_agent_projects_use_actual_chat_approvals_and_durable_context() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};let owner=at::user(&db,"projects-agent").await;
    let requests=Arc::new(std::sync::Mutex::new(Vec::<Value>::new()));let log=requests.clone();
    let engine=serve(Router::new().route("/v1/chat/completions",post(move |Json(request):Json<Value>|{let log=log.clone();async move {
        log.lock().unwrap().push(request.clone());
        if request["messages"].as_array().unwrap().iter().any(|m|m["role"]=="tool") {return at::sse(at::content_chunks("Finished",20));}
        at::sse(vec![json!({"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"project_write","type":"function","function":{"name":"write_file","arguments":json!({"path":"src/main.rs","content":"fn main() {}"}).to_string()}}]},"finish_reason":"tool_calls"}]})])
    }}))).await;
    let st=at::test_state(db.clone(),engine.url.trim_start_matches("http://").parse().unwrap()).await;
    let mut tx=db::tenant_tx(&db,owner).await.unwrap();let anchor=store::create_conversation(&mut tx,owner,Some("Executor"),"mock",None).await.unwrap();let session=agent::upsert(&mut tx,owner,anchor.id,"qa","C:/repo","windows","cmd",Some("ask")).await.unwrap();
    let p=create(&mut tx,owner,Create{name:"Shared executor".into(),kind:"agent".into(),agent_session_id:Some(session.id)}).await.unwrap();tx.commit().await.unwrap();
    let mut feature=node(Uuid::now_v7(),"feature");feature["description"]=json!("User project <private>private project context</private>");edit(&db,owner,p.id,json!({"expected_revision":1,"upsert_nodes":[feature]})).await.unwrap();
    let stream=agent::connect(st.clone(),owner,session.clone());let st2=st.clone();let (ready_tx,ready_rx)=tokio::sync::oneshot::channel();
    let agent_task=tokio::spawn(async move {futures::pin_mut!(stream);let mut ready=Some(ready_tx);while let Some((kind,data))=stream.next().await {
        if kind=="hello" {if let Some(ready)=ready.take(){let _=ready.send(());}}
        if kind=="tool.request" {assert_eq!(data["arguments"]["path"],"src/main.rs");st2.agents.complete(owner,data["request_id"].as_str().unwrap().parse().unwrap(),true,"written".into());}
    }});ready_rx.await.unwrap();
    let server=serve(api::router(st.clone())).await;let client=client(&db,owner).await;
    for _ in 0..2 {
        let conv:Value=client.post(format!("{}/v1/conversations",server.url)).json(&json!({"title":"Feature work","model":"mock","project_id":p.id})).send().await.unwrap().json().await.unwrap();let conversation:Uuid=conv["id"].as_str().unwrap().parse().unwrap();
        let response=client.post(format!("{}/v1/conversations/{conversation}/messages",server.url)).json(&json!({"content":"Implement this feature","stream":false})).send().await.unwrap();assert_eq!(response.status(),202);let started:Value=response.json().await.unwrap();let run_id=started["run_id"].as_str().unwrap().parse().unwrap();let run=st.runs.get(run_id,owner).unwrap();
        tokio::time::timeout(Duration::from_secs(15),async {let events=run.subscribe(0);futures::pin_mut!(events);let mut approved=false;while let Some(event)=events.next().await {
            if event.kind=="approval.requested" {assert_eq!(event.data["conversation_id"],json!(conversation));assert_ne!(event.data["conversation_id"],json!(anchor.id));approved=true;let id=event.data["approval_id"].as_str().unwrap().parse().unwrap();st.approvals.answer(owner,run_id,id,crate::approvals::Decision{approved:true,always:None,outcome:"approved",by:Some("QA".into()),reason:None,answer:None}).unwrap();}
            if event.is_end(){assert_eq!(event.data["status"],"done","{event:?}");break;}
        }assert!(approved);}).await.unwrap();
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();assert!(crate::learning::private_context(&mut tx,conversation).await.unwrap());assert!(!crate::learning::conversation_taint(&mut tx,conversation).await.unwrap().is_empty());tx.commit().await.unwrap();
        let m=load(&db,owner,p.id).await;let file=m.nodes.iter().find(|n|n.path.as_deref()==Some("src/main.rs")).unwrap();assert_eq!(file.basis,"observed");assert_eq!(file.evidence["run_id"],json!(run_id));assert_eq!(file.evidence["message_id"],started["assistant_message_id"]);
        let detail:Value=client.get(format!("{}/v1/conversations/{conversation}",server.url)).send().await.unwrap().json().await.unwrap();assert_eq!(detail["remote"]["conversation_id"],json!(conversation));
    }
    assert!(requests.lock().unwrap()[0]["tools"].as_array().unwrap().iter().any(|d|d["function"]["name"]=="project_map"));
    assert!(requests.lock().unwrap()[0]["messages"].to_string().contains("map is incomplete"));agent_task.abort();
}

#[tokio::test]
async fn map_tool_cannot_select_project_or_run_without_one() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};let owner=at::user(&db,"projects-tool").await;let st=state(&db).await;
    let p=create_project(&db,owner).await;let mut tx=db::tenant_tx(&db,owner).await.unwrap();let conv=store::create_conversation(&mut tx,owner,Some("Tool scope"),"mock",None).await.unwrap();let user=store::insert_user_message(&mut tx,owner,conv.id,None,"scope").await.unwrap();let run_id=Uuid::now_v7();let asst=store::begin_assistant(&mut tx,owner,conv.id,user.id,"mock",run_id,None).await.unwrap();tx.commit().await.unwrap();
    for with_project in [false,true] {
        let spec=crate::runs::RunSpec{owner,run_id,conversation_id:conv.id,assistant_message_id:asst,model:"mock".into(),history:vec![],branch_ids:vec![],needs_title:false,tools:false,sandbox:false,created:json!({}),remote:None,project:with_project.then(||execution::Context::from(&p)),rag_scope:None,autonomy:Default::default()};
        let run=st.runs.insert_detached(run_id,owner,conv.id);let definitions=if with_project {json!([tool_definition()])}else{json!([])};
        let dispatch=crate::tool_dispatch::Dispatch::new(st.clone(),Arc::new(spec),run,Default::default(),Some(&definitions),None,Default::default());
        let args=if with_project {json!({"action":"get","project_id":Uuid::now_v7()})}else{json!({"action":"get"})};let record=dispatch.call("scope".into(),"project_map".into(),args,None,Default::default()).await;
        assert_eq!(record.status,"failed");assert!(record.text.contains(if with_project {"server-controlled"}else{"not advertised"}));
    }
    assert_eq!(load(&db,owner,p.id).await.project.revision,1);
}

#[tokio::test]
async fn connection_probe_requires_network_gate_but_no_account() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let direct=serve(api::router(state(&db).await)).await;let client=reqwest::Client::new();
    let probe:Value=client.get(format!("{}/v1/connection",direct.url)).send().await.unwrap().json().await.unwrap();assert_eq!(probe["connection_probe"],1);assert_eq!(probe["name"],"Burrow");assert_eq!(client.get(format!("{}/v1/me",direct.url)).send().await.unwrap().status(),401);
    let mut st=state(&db).await;Arc::get_mut(&mut st.0).unwrap().access=Some(crate::access::AccessVerifier::new(crate::config::AccessConfig{team_domain:"http://127.0.0.1:1".into(),audience:"fixture".into()},reqwest::Client::new()));
    let access=serve(api::router(st)).await;assert_eq!(client.get(format!("{}/v1/info",access.url)).send().await.unwrap().status(),200);assert_eq!(client.get(format!("{}/v1/connection",access.url)).send().await.unwrap().status(),401);
    let mut st=state(&db).await;Arc::get_mut(&mut st.0).unwrap().access=Some(crate::access::AccessVerifier::new(crate::config::AccessConfig{team_domain:"http://127.0.0.1:1".into(),audience:"fixture".into()},reqwest::Client::new()));
    Arc::get_mut(&mut st.0).unwrap().tailscale=Some(crate::tailscale::TailscaleConfig{users:vec!["qa@example.test".into()]});
    let tailscale=serve(api::router(st.clone())).await;assert_eq!(client.get(format!("{}/v1/connection",tailscale.url)).send().await.unwrap().status(),401);
    let probe:Value=client.get(format!("{}/v1/connection",tailscale.url)).header("tailscale-user-login","qa@example.test").send().await.unwrap().json().await.unwrap();assert_eq!(probe["connection_probe"],1);assert_eq!(probe["tailscale"],true);assert_eq!(client.get(format!("{}/v1/me",tailscale.url)).header("tailscale-user-login","qa@example.test").send().await.unwrap().status(),401);
    let lan=serve(api::lan_router(st.clone(),Arc::new(vec!["192.168.0.0/16".parse().unwrap()]))).await;assert_eq!(client.get(format!("{}/v1/connection",lan.url)).send().await.unwrap().status(),403);
    let lan=serve(api::lan_router(st,Arc::new(vec!["127.0.0.0/8".parse().unwrap()]))).await;let probe:Value=client.get(format!("{}/v1/connection",lan.url)).send().await.unwrap().json().await.unwrap();assert_eq!(probe["connection_probe"],1);assert_eq!(client.get(format!("{}/v1/me",lan.url)).send().await.unwrap().status(),401);
}

async fn sql_owner(db:&PgPool,owner:Uuid,query:&str,binds:&[Uuid]) {
    let mut tx=db::tenant_tx(db,owner).await.unwrap();let mut q=sqlx::query(query);for b in binds {q=q.bind(*b);}q.execute(&mut *tx).await.unwrap();tx.commit().await.unwrap();
}
async fn scalar_owner<T:for<'r> sqlx::Decode<'r,sqlx::Postgres>+sqlx::Type<sqlx::Postgres>+Send+Unpin>(db:&PgPool,owner:Uuid,query:&str,id:Uuid)->T {
    let mut tx=db::tenant_tx(db,owner).await.unwrap();let v=sqlx::query_scalar(query).bind(id).fetch_one(&mut *tx).await.unwrap();tx.commit().await.unwrap();v
}

#[tokio::test]
async fn delete_archived_project_moves_or_deletes_chats_and_cleans_up() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let a=at::user(&db,"projects-delete").await;let b=at::user(&db,"projects-delete-member").await;let c=at::user(&db,"projects-delete-stranger").await;
    let email:String=sqlx::query_scalar("SELECT email FROM users WHERE id=$1").bind(b).fetch_one(&db).await.unwrap();
    let server=serve(api::router(state(&db).await)).await;let (ca,cb,cc)=(client(&db,a).await,client(&db,b).await,client(&db,c).await);
    let base=format!("{}/v1/projects",server.url);let chats=format!("{}/v1/conversations",server.url);
    let new_project=|name:&'static str|{let ca=ca.clone();let base=base.clone();async move {let v:Value=ca.post(&base).json(&json!({"name":name,"kind":"sandbox"})).send().await.unwrap().json().await.unwrap();v["id"].as_str().unwrap().parse::<Uuid>().unwrap()}};
    let new_chat=|project:Uuid|{let ca=ca.clone();let chats=chats.clone();async move {let v:Value=ca.post(&chats).json(&json!({"model":"mock","title":"Project chat","project_id":project})).send().await.unwrap().json().await.unwrap();v["id"].as_str().unwrap().parse::<Uuid>().unwrap()}};
    let archive=|project:Uuid|{let ca=ca.clone();let item=format!("{base}/{project}");async move {let p:Value=ca.get(&item).send().await.unwrap().json().await.unwrap();assert_eq!(ca.patch(&item).json(&json!({"expected_revision":p["revision"],"archived":true})).send().await.unwrap().status(),200);}};

    let p=new_project("Doomed").await;let keep=new_project("Kept").await;let item=format!("{base}/{p}");
    let (c1,c2,gone)=(new_chat(p).await,new_chat(p).await,new_chat(p).await);
    assert_eq!(ca.delete(format!("{chats}/{gone}")).send().await.unwrap().status(),204);
    // Goals with a child, a criterion and a routed capture (RESTRICT) that must survive as evidence.
    let (goal,child,capture,file,artifact,import)=(Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7());
    sql_owner(&db,a,"INSERT INTO lifeos_items (id,owner_id,kind,title,project_id) VALUES ($1,$2,'goal','Ship it',$3)",&[goal,a,p]).await;
    sql_owner(&db,a,"INSERT INTO lifeos_items (id,owner_id,kind,title,project_id,parent_id) VALUES ($1,$2,'work_item','Step',$3,$4)",&[child,a,p,goal]).await;
    sql_owner(&db,a,"INSERT INTO lifeos_criteria (id,owner_id,item_id,text) VALUES ($1,$2,$3,'Done when shipped')",&[Uuid::now_v7(),a,goal]).await;
    sql_owner(&db,a,"INSERT INTO lifeos_captures (id,owner_id,source,content,dedupe_hash,state,routed_item_id) VALUES ($1,$2,'paste','routed note',encode(sha256($1::text::bytea),'hex'),'routed',$3)",&[capture,a,goal]).await;
    sql_owner(&db,a,"INSERT INTO files (id,owner_id,name,mime,size_bytes,sha256,kind,status) VALUES ($1,$2,'spec.md','text/markdown',1,'x','document','ready')",&[file,a]).await;
    sql_owner(&db,a,"INSERT INTO context_knowledge (id,owner_id,project_id,file_id) VALUES ($1,$2,$3,$4)",&[Uuid::now_v7(),a,p,file]).await;
    sql_owner(&db,a,"INSERT INTO artifacts (id,owner_id,kind,title,project_id) VALUES ($1,$2,'sheet','Budget',$3)",&[artifact,a,p]).await;
    sql_owner(&db,a,"INSERT INTO imports (id,owner_id,source_kind,url,status,project_hint) VALUES ($1,$2,'url','https://example.com/x','fetching',$3)",&[import,a,p]).await;
    let (only,both,other)=(Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7());
    let mut tx=db::tenant_tx(&db,a).await.unwrap();
    for (resource,all,ids) in [(only,false,vec![p]),(both,false,vec![p,keep]),(other,true,vec![])] {
        sqlx::query("INSERT INTO integration_scopes (owner_id,kind,resource_id,all_projects,project_ids) VALUES ($1,'skill',$2,$3,$4)").bind(a).bind(resource).bind(all).bind(&ids).execute(&mut *tx).await.unwrap();
    }
    tx.commit().await.unwrap();
    assert_eq!(ca.post(format!("{item}/members")).json(&json!({"email":email,"visibility":"all"})).send().await.unwrap().status(),200);
    assert_eq!(cb.get(&item).send().await.unwrap().status(),200);assert_eq!(cb.get(format!("{chats}/{c1}")).send().await.unwrap().status(),200);

    let preview:Value=ca.get(format!("{item}/delete-preview")).send().await.unwrap().json().await.unwrap();
    assert_eq!((preview["chats"].as_i64(),preview["artifacts"].as_i64(),preview["goals"].as_i64(),preview["knowledge"].as_i64(),preview["members"].as_i64(),preview["archived"].as_bool()),(Some(2),Some(1),Some(2),Some(1),Some(1),Some(false)));
    for client in [&cb,&cc] {
        assert_eq!(client.get(format!("{item}/delete-preview")).send().await.unwrap().status(),404);
        assert_eq!(client.delete(&item).send().await.unwrap().status(),404);
    }
    let refused=ca.delete(&item).send().await.unwrap();assert_eq!(refused.status(),409);assert!(refused.text().await.unwrap().contains("Archive the project before deleting it"));
    archive(p).await;
    assert_eq!(cb.delete(format!("{item}?chats=delete")).send().await.unwrap().status(),404,"a member cannot delete even an archived project");
    assert_eq!(ca.delete(format!("{item}?chats=purge")).send().await.unwrap().status(),400);
    // A reply in progress in any project chat blocks deletion.
    let (message,run)=(Uuid::now_v7(),Uuid::now_v7());
    sql_owner(&db,a,"INSERT INTO messages (id,owner_id,conversation_id,role,status) VALUES ($1,$2,$3,'assistant','streaming')",&[message,a,c2]).await;
    sql_owner(&db,a,"INSERT INTO runs (id,owner_id,conversation_id,assistant_message_id,status) VALUES ($1,$2,$3,$4,'running')",&[run,a,c2,message]).await;
    let busy=ca.delete(&item).send().await.unwrap();assert_eq!(busy.status(),409);assert!(busy.text().await.unwrap().contains("in progress"));
    sql_owner(&db,a,"UPDATE runs SET status='done',ended_at=now() WHERE id=$1",&[run]).await;
    assert!(ca.get(&item).send().await.unwrap().status().is_success(),"refusals changed nothing");

    let done=ca.delete(&item).send().await.unwrap();assert_eq!(done.status(),200);
    assert_eq!(done.json::<Value>().await.unwrap(),json!({"deleted":true,"chats_moved":2,"chats_deleted":0}));
    assert_eq!(ca.get(&item).send().await.unwrap().status(),404);
    for chat in [c1,c2] {
        let v:Value=ca.get(format!("{chats}/{chat}")).send().await.unwrap().json().await.unwrap();assert_eq!(v["conversation"]["project_id"],Value::Null,"moved chats are kept");
        assert_eq!(cb.get(format!("{chats}/{chat}")).send().await.unwrap().status(),404,"shared members lose access");
    }
    assert_eq!(cb.get(&item).send().await.unwrap().status(),404);
    assert_eq!(scalar_owner::<Option<Uuid>>(&db,a,"SELECT project_id FROM conversations WHERE id=$1",gone).await,None,"soft-deleted chats are detached too");
    assert_eq!(scalar_owner::<i64>(&db,a,"SELECT count(*) FROM lifeos_items WHERE id=$1 OR parent_id=$1",goal).await,0,"goals and their children are removed");
    assert_eq!(scalar_owner::<i64>(&db,a,"SELECT count(*) FROM lifeos_criteria WHERE item_id=$1",goal).await,0);
    assert_eq!(scalar_owner::<Option<Uuid>>(&db,a,"SELECT routed_item_id FROM lifeos_captures WHERE id=$1",capture).await,None,"the routed capture stays as evidence");
    assert_eq!(scalar_owner::<i64>(&db,a,"SELECT count(*) FROM context_knowledge WHERE file_id=$1",file).await,0);
    assert_eq!(scalar_owner::<i64>(&db,a,"SELECT count(*) FROM files WHERE id=$1",file).await,1,"unpinning keeps the file");
    assert_eq!(scalar_owner::<Option<Uuid>>(&db,a,"SELECT project_id FROM artifacts WHERE id=$1",artifact).await,None,"artifacts are kept without the project");
    assert_eq!(scalar_owner::<Option<Uuid>>(&db,a,"SELECT project_hint FROM imports WHERE id=$1",import).await,None);
    let mut tx=db::tenant_tx(&db,a).await.unwrap();
    let scopes:Vec<(Uuid,bool,Vec<Uuid>)>=sqlx::query_as("SELECT resource_id,all_projects,project_ids FROM integration_scopes WHERE resource_id=ANY($1) ORDER BY resource_id").bind(vec![only,both,other]).fetch_all(&mut *tx).await.unwrap();
    tx.commit().await.unwrap();
    assert_eq!(scopes,vec![(only,false,vec![]),(both,false,vec![keep]),(other,true,vec![])],"an assignment to only this project becomes no projects, never all projects");
    let listed:Value=ca.get(format!("{}/v1/integration-scopes",server.url)).send().await.unwrap().json().await.unwrap();
    assert!(listed["data"].as_array().unwrap().contains(&json!({"kind":"skill","resource_id":only,"all_projects":false,"project_ids":[]})));
    let audit:Value=sqlx::query_scalar("SELECT detail FROM admin_audit WHERE actor_id=$1 AND action='project.delete'").bind(a).fetch_one(&db).await.unwrap();
    assert_eq!((audit["project_id"].as_str(),audit["chats_moved"].as_i64(),audit["goals_deleted"].as_i64(),audit["members_removed"].as_i64()),(Some(p.to_string().as_str()),Some(2),Some(2),Some(1)));

    // chats=delete removes the chats through the ordinary chat delete path.
    let q=new_project("Doomed with chats").await;let (d1,d2)=(new_chat(q).await,new_chat(q).await);archive(q).await;
    let done:Value=ca.delete(format!("{base}/{q}?chats=delete")).send().await.unwrap().json().await.unwrap();
    assert_eq!(done,json!({"deleted":true,"chats_moved":0,"chats_deleted":2}));
    for chat in [d1,d2] {
        assert_eq!(ca.get(format!("{chats}/{chat}")).send().await.unwrap().status(),404);
        let mut tx=db::tenant_tx(&db,a).await.unwrap();
        let (deleted,project):(bool,Option<Uuid>)=sqlx::query_as("SELECT deleted_at IS NOT NULL,project_id FROM conversations WHERE id=$1").bind(chat).fetch_one(&mut *tx).await.unwrap();tx.commit().await.unwrap();
        assert!(deleted);assert_eq!(project,None);
    }
    assert_eq!(ca.delete(format!("{base}/{q}")).send().await.unwrap().status(),404,"a deleted project stays gone");
    assert!(ca.get(format!("{base}/{keep}")).send().await.unwrap().status().is_success(),"other projects are untouched");
}

#[tokio::test]
async fn document_sets_follow_the_account_default_and_stay_in_their_project() {
    let _guard=db::TEST_FIXTURES.read().await;let Some(db)=at::pool().await else{return};
    let owner=at::user(&db,"projects-docs").await;
    let server=serve(api::router(state(&db).await)).await;let c=client(&db,owner).await;
    // Off by default; the account can choose the standard set for new projects.
    let before=create_project(&db,owner).await;assert_eq!(before.document_set["mode"],"off");
    let me:Value=c.put(format!("{}/v1/me/instructions",server.url)).json(&json!({"new_project_documents":"standard"})).send().await.unwrap().json().await.unwrap();
    assert_eq!(me["new_project_documents"],"standard");assert_eq!(me["standard_documents"].as_array().unwrap().len(),6);assert_eq!(me["instructions"],"");
    assert_eq!(c.put(format!("{}/v1/me/instructions",server.url)).json(&json!({"new_project_documents":"custom"})).send().await.unwrap().status(),400);
    let std=create_project(&db,owner).await;assert_eq!(std.document_set["mode"],"standard");
    // A custom list is checked and saved through PATCH.
    let r=c.patch(format!("{}/v1/projects/{}",server.url,before.id)).json(&json!({"expected_revision":before.revision,"document_set":{"mode":"custom","documents":[{"path":"../x"}]}})).send().await.unwrap();
    assert_eq!(r.status(),400);
    let r:Value=c.patch(format!("{}/v1/projects/{}",server.url,before.id)).json(&json!({"expected_revision":before.revision,"document_set":{"mode":"custom","documents":[{"path":"docs/INDEX.md","purpose":"Map of docs"}]}})).send().await.unwrap().json().await.unwrap();
    assert_eq!(r["document_set"]["documents"][0]["path"],"docs/INDEX.md");
    // Each project's chats see only their own rule; chats outside projects see none.
    let mut tx=db::tenant_tx(&db,owner).await.unwrap();
    let custom=crate::context::instructions_for(&mut tx,owner,Some(before.id)).await.unwrap().unwrap();
    assert!(custom.contains("docs/INDEX.md: Map of docs")&&!custom.contains("docs/PRD.md"));
    let standard=crate::context::instructions_for(&mut tx,owner,Some(std.id)).await.unwrap().unwrap();
    assert!(standard.contains("docs/PRD.md")&&!standard.contains("INDEX"));
    assert!(crate::context::instructions_for(&mut tx,owner,None).await.unwrap().is_none());
    tx.commit().await.unwrap();
}

#[tokio::test] async fn infrastructure_connections_persist_are_scoped_and_affect_impact() {
    let Some(db)=at::pool().await else{return};let owner=at::user(&db,"infra-map").await;
    let p=create_project(&db,owner).await;let other=create_project(&db,owner).await;
    let (repo,server,service,database)=(Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7(),Uuid::now_v7());
    let m=edit(&db,owner,p.id,json!({"expected_revision":1,"upsert_nodes":[node(repo,"repository"),node(server,"server"),node(service,"service"),node(database,"database")],"upsert_edges":[edge(repo,server,"deploys_to"),edge(service,server,"runs_on"),edge(service,database,"stores_in")]})).await.unwrap();
    assert_eq!(m.edges.len(),3);assert_eq!(impact(&m,database,100).unwrap()["node_ids"].as_array().unwrap().len(),2);
    assert_eq!(impact(&m,server,100).unwrap()["node_ids"].as_array().unwrap().len(),2);
    assert!(edit(&db,owner,other.id,json!({"expected_revision":1,"upsert_edges":[edge(repo,server,"deploys_to")]})).await.is_err());
    assert!(edit(&db,owner,p.id,json!({"expected_revision":2,"upsert_edges":[edge(database,repo,"runs_on")]})).await.is_err());
    assert!(model_map(m).to_string().contains("stores_in"));
}
