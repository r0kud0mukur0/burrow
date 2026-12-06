import {request,getToken} from './api.js';
import {h,toast} from './ui.js';

export class ChatInputQueue {
  constructor(chat){this.chat=chat;this.items=[];this.read=new Set();this.busy=false;this.root=h('div',{class:'chat-input-queue','aria-live':'polite'});chat.formEl.before(this.root);this.render();}
  reset(){this.items=[];this.read.clear();this.retry=null;this.lastRead=false;this.render();}
  load(items){this.items=(items||[]).filter(item=>!this.read.has(item.id));this.render();}
  add(item){if(!item||item.status!=='pending'||this.read.has(item.id))return;if(!this.items.some(x=>x.id===item.id))this.items.push(item);this.render();}
  steered(data){for(const id of data.queue_ids||[])this.read.add(id);this.items=this.items.filter(x=>!this.read.has(x.id));this.lastRead=true;
    for(const message of data.messages||[]){if(this.chat.messages.some(m=>m.id===message.id))continue;const at=this.chat.messages.findIndex(m=>m.id===this.chat.assistantId);this.chat.messages.splice(at<0?this.chat.messages.length:at,0,message);}
    this.render();this.chat.renderMessages();
  }
  async send(content){
    if(this.busy)return;const chat=this.chat,id=chat.conversationId;
    const attached=chat.attachments.items.filter(x=>x.id&&x.status!=='failed'),attachments=attached.map(x=>({type:x.kind,id:x.id}));
    const signature=JSON.stringify({id,content,attachments});if(this.retry?.signature!==signature)this.retry={signature,key:crypto.randomUUID()};
    this.busy=true;chat.setStreamingUI();
    try {
      const result=await request(`/v1/conversations/${id}/messages`,{method:'POST',headers:{'Idempotency-Key':this.retry.key},body:{content,attachments,stream:false,queue_if_busy:true}});
      if(chat.conversationId!==id)return;this.retry=null;
      if(chat.inputEl.value.trim()===content)chat.inputEl.value='';chat.autoGrow();
      const keys=new Set(attached.map(x=>x.key));chat.attachments.items=chat.attachments.items.filter(x=>!keys.has(x.key));chat.attachments.render();
      if(result.queued)this.add(result.queued_message);
      else {chat.abortStream();await chat.reloadConversation();}
    } catch(error){if(chat.conversationId===id)toast(error.message||'Message not confirmed. Retry to check the same request.');}
    finally{this.busy=false;chat.setStreamingUI();}
  }
  async remove(id){const conversation=this.chat.conversationId;try{await request(`/v1/conversations/${conversation}/queue/${id}`,{method:'DELETE'});if(this.chat.conversationId===conversation){this.items=this.items.filter(x=>x.id!==id);this.render();}}catch(e){toast(e.message);}}
  async sendNow(){
    if(this.busy||!this.items.length)return;
    const chat=this.chat,id=chat.conversationId,account=getToken();
    const current=()=>chat.conversationId===id&&getToken()===account;
    this.busy=true;this.dispatching=true;this.render();chat.setStreamingUI();
    try{
      const detail=await request(`/v1/conversations/${id}`);
      if(!current())return;
      const run=detail.active_run_id;
      let latest=detail;
      // The queue may have been consumed while the button was being clicked.
      if(!detail.queued_messages?.length){await chat.reloadConversation();return;}
      if(run){
        try{await request(`/v1/runs/${run}/cancel`,{method:'POST'});}catch(e){if(e.status!==409)throw e;}
        for(let attempt=0;;attempt++){
          if(!current())return;
          latest=await request(`/v1/conversations/${id}`);
          if(!current())return;
          if(latest.active_run_id!==run)break;
          if(attempt===19)throw new Error('The current step is still stopping. Your messages are saved; try Send now again shortly.');
          await new Promise(resolve=>setTimeout(resolve,500));
        }
      }
      if(!current())return;
      const interrupted=latest.messages?.find(message=>message.id===detail.conversation?.active_leaf&&message.status==='cancelled');
      if(!latest.active_run_id&&!latest.queued_messages?.length&&interrupted){
        // Input read just before Stop is already in this assistant's history.
        await request(`/v1/messages/${interrupted.id}/regenerate`,{method:'POST',headers:{'Idempotency-Key':`send-now-${run}`},body:{stream:false}});
      }else await request(`/v1/conversations/${id}/queue/resume`,{method:'POST'});
      if(current()){chat.abortStream();await chat.reloadConversation();}
    }catch(e){if(current())toast(e.message||'Your queued messages are saved. Try Send now again.');}
    finally{this.busy=false;this.dispatching=false;this.render();chat.setStreamingUI();}
  }
  render(){this.root.hidden=!this.items.length&&!this.lastRead;this.root.replaceChildren();
    if(this.items.length){this.root.append(h('div',{class:'chat-queue-header'},h('p',{class:'muted small',text:`${this.items.length} queued · Read between steps`}),h('button',{type:'button',class:'btn small',text:this.dispatching?'Sending…':'Send now',disabled:this.busy,title:'Stop the current response and send all queued messages in order',onclick:()=>this.sendNow()})));
      for(const item of this.items)this.root.append(h('div',{class:'chat-queue-item'},h('span',{text:item.content}),h('button',{type:'button',class:'icon-btn','aria-label':'Remove queued message',title:'Remove queued message',text:'×',disabled:this.dispatching,onclick:()=>this.remove(item.id)})));
    }else if(this.lastRead)this.root.append(h('p',{class:'muted small',text:'Burrow has read your queued messages.'}));
  }
}
