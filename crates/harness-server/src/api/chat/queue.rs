//! Durable follow-up input, admitted under the same lock as a new chat run.
use super::*;
use serde::Serialize;

#[derive(Serialize,sqlx::FromRow)]
pub(crate) struct Item {pub id:Uuid,pub content:String,pub attachments:Value,pub status:String,pub user_message_id:Option<Uuid>}
const COLS:&str="id,content,attachments,status,user_message_id";
pub(crate) async fn list(tx:&mut Tx,conversation:Uuid)->sqlx::Result<Vec<Item>> {
    sqlx::query_as(&format!("SELECT {COLS} FROM chat_input_queue WHERE conversation_id=$1 AND status='pending' ORDER BY created_at,id"))
        .bind(conversation).fetch_all(&mut **tx).await
}
pub(crate) async fn enqueue(st:&AppState,u:&AuthUser,tx:&mut Tx,conversation:Uuid,b:&SendMessage,key:Option<&str>)->ApiResult<Option<Value>> {
    let conv=store::get_conversation(tx,conversation).await?;
    if conv.owner_id!=u.user.id {return Err(ApiError::Forbidden("Only the chat owner can queue instructions for their running task.".into()));}
    if let Some(id)=conv.project_id {crate::projects::active(&crate::projects::get(tx,id).await?)?;}
    if let Some(key)=key {
        let other:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM chat_input_queue WHERE idempotency_key=$1 AND conversation_id<>$2)").bind(key).bind(conversation).fetch_one(&mut **tx).await?;
        if other {return Err(ApiError::Conflict("This request key belongs to another conversation.".into()));}
        let prior:Option<Item>=sqlx::query_as(&format!("SELECT {COLS} FROM chat_input_queue WHERE idempotency_key=$1 AND conversation_id=$2"))
            .bind(key).bind(conversation).fetch_optional(&mut **tx).await?;
        if let Some(item)=prior {return Ok(Some(json!({"queued":true,"queued_message":item,"replayed":true})));}
    }
    let active:Option<(Uuid,Uuid)>=sqlx::query_as("SELECT id,assistant_message_id FROM runs WHERE conversation_id=$1 AND owner_id=$2 AND status IN ('queued','running') LIMIT 1")
        .bind(conversation).bind(u.user.id).fetch_optional(&mut **tx).await?;
    let Some((run,asst))=active else {return Ok(None)};
    if b.parent_id.is_some_and(|p|Some(p)!=conv.active_leaf) {return Err(ApiError::Conflict("Wait for the current task before starting another branch.".into()));}
    if b.content.chars().count()>200000 {return Err(ApiError::BadRequest("Queued messages are limited to 200000 characters.".into()));}
    if list(tx,conversation).await?.len()>=20 {return Err(ApiError::BadRequest("Up to 20 messages can wait in this chat. Remove one or wait for Burrow to read them.".into()));}
    if !b.attachments.is_empty() && st.rag.is_none() {return Err(ApiError::BadRequest("File attachments are turned off on this server.".into()));}
    let attachments=rag::resolve_attachments(tx,&b.attachments).await.map_err(ApiError::BadRequest)?;
    let item:Item=sqlx::query_as(&format!("INSERT INTO chat_input_queue(id,owner_id,conversation_id,content,attachments,idempotency_key) VALUES($1,$2,$3,$4,$5,$6) RETURNING {COLS}"))
        .bind(new_id()).bind(u.user.id).bind(conversation).bind(&b.content).bind(json!(attachments)).bind(key).fetch_one(&mut **tx).await?;
    Ok(Some(json!({"queued":true,"queued_message":item,"run_id":run,"assistant_message_id":asst})))
}

/// Append queued users before the assistant that will answer them. The current
/// branch stays on that assistant; future turns retain all follow-up instructions.
#[derive(Default)]
pub(crate) struct Batch {pub messages:Vec<Message>,pub queue_ids:Vec<Uuid>}
async fn take(tx:&mut Tx,owner:Uuid,conversation:Uuid,mut parent:Option<Uuid>)->ApiResult<Batch> {
    let items=list(tx,conversation).await?;let mut messages=vec![];let mut queue_ids=vec![];
    for item in items {
        if let Some(command) = crate::chat_goals::command(&item.content) {
            crate::chat_goals::apply(tx, owner, conversation, command).await?;
        }
        let mut message=store::insert_user_message(tx,owner,conversation,parent,&item.content).await?;
        sqlx::query("UPDATE messages SET attachments=$2 WHERE id=$1").bind(message.id).bind(&item.attachments).execute(&mut **tx).await?;
        message.attachments=Some(item.attachments);
        sqlx::query("UPDATE chat_input_queue SET status='read',user_message_id=$2 WHERE id=$1").bind(item.id).bind(message.id).execute(&mut **tx).await?;
        parent=Some(message.id);messages.push(message);queue_ids.push(item.id);
    }
    Ok(Batch{messages,queue_ids})
}
pub(crate) async fn consume(st:&AppState,spec:&RunSpec)->ApiResult<Batch> {
    if spec.autonomy.kind!=crate::autonomy::RunKind::Chat {return Ok(Batch::default())}
    let mut tx=db::tenant_tx(&st.db,spec.owner).await?;
    if sqlx::query("SELECT id FROM conversations WHERE id=$1 AND owner_id=$2 AND deleted_at IS NULL FOR UPDATE").bind(spec.conversation_id).bind(spec.owner).fetch_optional(&mut *tx).await?.is_none() {return Ok(Batch::default())}
    if let Some(ctx)=&spec.project {crate::projects::active(&crate::projects::get(&mut tx,ctx.id).await?)?;}
    let assistant=store::get_message(&mut tx,spec.assistant_message_id).await?;
    let messages=take(&mut tx,spec.owner,spec.conversation_id,assistant.parent_id).await?;
    if let Some(last)=messages.messages.last() {sqlx::query("UPDATE messages SET parent_id=$2 WHERE id=$1").bind(assistant.id).bind(last.id).execute(&mut *tx).await?;}
    tx.commit().await?;Ok(messages)
}

// Box the future to break the run -> next run -> spawn future type cycle.
pub(crate) fn start_next(st:AppState,owner:Uuid,conversation:Uuid)->futures::future::BoxFuture<'static,ApiResult<Option<std::sync::Arc<runs::RunState>>>> {
    Box::pin(async move {
        let mut tx=db::tenant_tx(&st.db,owner).await?;
        sqlx::query("SELECT id FROM conversations WHERE id=$1 AND owner_id=$2 AND deleted_at IS NULL FOR UPDATE").bind(conversation).bind(owner).fetch_optional(&mut *tx).await?.ok_or(ApiError::NotFound)?;
        let active:bool=sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM runs WHERE conversation_id=$1 AND status IN ('queued','running'))").bind(conversation).fetch_one(&mut *tx).await?;
        if active {return Ok(None)}
        let conv=store::get_conversation(&mut tx,conversation).await?;
        let messages=take(&mut tx,owner,conversation,conv.active_leaf).await?.messages;
        let Some(last)=messages.last() else {return Ok(None)};
        let user=crate::accounts::get_user(&st.db,owner).await?;
        let sandbox=sandbox_allowed(&st,&user).await;
        let created=json!({"user_message":last,"queued_messages":messages});
        Ok(Some(start_reply(&st,tx,owner,conversation,last,None,None,created,sandbox).await?))
    })
}
pub async fn remove(State(st):State<AppState>,u:AuthUser,Path((conversation,id)):Path<(Uuid,Uuid)>)->ApiResult<StatusCode> {
    let mut tx=db::tenant_tx(&st.db,u.user.id).await?;
    sqlx::query("SELECT id FROM conversations WHERE id=$1 AND owner_id=$2 FOR UPDATE").bind(conversation).bind(u.user.id).fetch_optional(&mut *tx).await?.ok_or(ApiError::NotFound)?;
    let changed=sqlx::query("UPDATE chat_input_queue SET status='cancelled' WHERE id=$1 AND conversation_id=$2 AND status='pending'").bind(id).bind(conversation).execute(&mut *tx).await?.rows_affected();
    if changed==0 {return Err(ApiError::Conflict("This message has already been read or removed.".into()));}
    tx.commit().await?;st.events.publish(u.user.id,"conversation.updated",json!({"conversation_id":conversation}));Ok(StatusCode::NO_CONTENT)
}
pub async fn resume(State(st):State<AppState>,u:AuthUser,Path(conversation):Path<Uuid>)->ApiResult<Json<Value>> {
    let run=start_next(st,u.user.id,conversation).await?;
    Ok(Json(run.as_deref().map(run_created).unwrap_or_else(||json!({}))))
}
