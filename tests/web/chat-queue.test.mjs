import test from 'node:test';
import assert from 'node:assert/strict';
import {ChatInputQueue} from '../../web/chat-queue.js';

function setup(t, respond) {
  class Element {
    constructor(tag){this.tagName=tag;this.children=[];}
    append(...nodes){this.children.push(...nodes);}
    replaceChildren(){this.children=[];}
    setAttribute(key,value){this[key]=value;}
    addEventListener(){}
  }
  const globals={Node:Element,document:{createElement:tag=>new Element(tag),createTextNode:text=>text,getElementById:()=>null},localStorage:{getItem:()=> 'test-account'},fetch:async(url,options)=>{
    const result=await respond(url,options);
    return new Response(JSON.stringify(result?.body??result??{}),{status:result?.status??200,headers:{'Content-Type':'application/json'}});
  }};
  for(const [key,value] of Object.entries(globals)){
    const original=Object.getOwnPropertyDescriptor(globalThis,key);
    Object.defineProperty(globalThis,key,{configurable:true,writable:true,value});
    t.after(()=>original?Object.defineProperty(globalThis,key,original):delete globalThis[key]);
  }
  const chat={conversationId:'chat',streaming:true,formEl:{before(node){this.previous=node;}},setStreamingUI(){},abortStream(){this.aborted=true;},async reloadConversation(){this.reloaded=true;}};
  const queue=new ChatInputQueue(chat);queue.load([{id:'one',content:'First'},{id:'two',content:'Second'}]);
  return {chat,queue};
}

test('queue lives above the form, with accessible × controls and Send now',t=>{
  const {chat,queue}=setup(t,()=>({}));
  assert.equal(chat.formEl.previous,queue.root);
  assert.equal(queue.root.children[0].children[1].textContent,'Send now');
  const remove=queue.root.children[1].children[1];
  assert.equal(remove.textContent,'×');assert.equal(remove['aria-label'],'Remove queued message');
});

test('Send now waits for cancellation then resumes the saved queue without reposting messages',async t=>{
  const calls=[];let cancelled=false,checks=0;
  t.mock.method(globalThis,'setTimeout',callback=>{callback();return 1;});
  const {chat,queue}=setup(t,(url,options)=>{
    calls.push([url,options.method]);
    if(url.endsWith('/cancel')){cancelled=true;return {};}
    if(url==='/v1/conversations/chat')return {active_run_id:cancelled&&++checks>1?null:'run',queued_messages:[{id:'one'},{id:'two'}]};
    return {};
  });
  await queue.sendNow();
  assert.deepEqual(calls.map(c=>c[0]),['/v1/conversations/chat','/v1/runs/run/cancel','/v1/conversations/chat','/v1/conversations/chat','/v1/conversations/chat/queue/resume']);
  assert(chat.aborted&&chat.reloaded);assert.equal(queue.busy,false);assert.equal(queue.items.length,2);
});

test('already-read queue never cancels the current response',async t=>{
  const calls=[];const {chat,queue}=setup(t,url=>{calls.push(url);return {active_run_id:'run',queued_messages:[]};});
  await queue.sendNow();assert.deepEqual(calls,['/v1/conversations/chat']);assert(chat.reloaded);
});

test('input consumed during cancellation is answered from saved history without duplication',async t=>{
  const calls=[];let cancelled=false;
  const {chat,queue}=setup(t,(url,options)=>{
    calls.push([url,options]);
    if(url.endsWith('/cancel')){cancelled=true;return {};}
    if(url==='/v1/conversations/chat')return {conversation:{active_leaf:'answer'},active_run_id:cancelled?null:'run',queued_messages:cancelled?[]:[{id:'one'}],messages:[{id:'answer',status:cancelled?'cancelled':'streaming'}]};
    return {};
  });
  await queue.sendNow();
  assert.equal(calls.at(-1)[0],'/v1/messages/answer/regenerate');
  assert.equal(calls.at(-1)[1].headers['Idempotency-Key'],'send-now-run');
  assert(chat.reloaded);assert(!calls.some(([url])=>url.endsWith('/messages')));
});

test('failed cancellation leaves queued messages intact and does not resume',async t=>{
  const calls=[];const {queue}=setup(t,url=>{calls.push(url);return url.endsWith('/cancel')?{status:503,body:{error:{message:'Unavailable'}}}:{active_run_id:'run',queued_messages:[{id:'one'}]};});
  await queue.sendNow();assert.equal(queue.items.length,2);assert.equal(queue.busy,false);assert(!calls.some(url=>url.endsWith('/resume')));
});

test('navigation while checking the queue prevents cancellation in another chat',async t=>{
  const calls=[];const {chat,queue}=setup(t,url=>{calls.push(url);chat.conversationId='other';return {active_run_id:'run',queued_messages:[{id:'one'}]};});
  await queue.sendNow();assert.equal(calls.length,1);assert.equal(queue.busy,false);
});
