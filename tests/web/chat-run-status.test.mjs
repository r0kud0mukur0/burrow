import test from 'node:test';
import assert from 'node:assert/strict';
import { applyChatRunEvent, replaceActiveRuns, chatIsRunning, subscribeRunStatus, chatRunBadge, updateRunBadges } from '../../web/chat-run-status.js';
import { Remote } from '../../web/remote.js';

function environment(t, name, value) {
  const original = Object.getOwnPropertyDescriptor(globalThis, name);
  Object.defineProperty(globalThis, name, { configurable: true, writable: true, value });
  t.after(() => original ? Object.defineProperty(globalThis, name, original) : delete globalThis[name]);
}
const emit = (event, run_id, conversation_id = 'chat') => applyChatRunEvent({ event, data: {run_id, conversation_id} });

test('run identity handles duplicate starts, overlapping runs and late completion', () => {
  replaceActiveRuns();
  emit('run.started', 'old'); emit('run.started', 'old'); emit('run.started', 'new');
  emit('run.ended', 'old');
  assert.equal(chatIsRunning('chat'), true);
  emit('run.ended', 'old');
  assert.equal(chatIsRunning('chat'), true);
  emit('run.ended', 'new');
  assert.equal(chatIsRunning('chat'), false);
});

test('reconnect snapshot removes missed completions and account reset clears status', () => {
  replaceActiveRuns([{run_id:'old',conversation_id:'old-chat'}]);
  replaceActiveRuns([{run_id:'new',conversation_id:'new-chat'}]);
  assert.equal(chatIsRunning('old-chat'), false);
  assert.equal(chatIsRunning('new-chat'), true);
  replaceActiveRuns();
  assert.equal(chatIsRunning('new-chat'), false);
});

test('both list badges update in place and stopped pages unsubscribe', t => {
  class Element {
    constructor(tag){this.tagName=tag;this.children=[];this.dataset={};this.hidden=false;}
    append(...nodes){this.children.push(...nodes);}
    setAttribute(key,value){if(key==='hidden')this.hidden=true;else this[key]=value;}
  }
  environment(t,'Node',Element);
  environment(t,'document',{createElement:tag=>new Element(tag),createTextNode:text=>text});
  replaceActiveRuns();
  const sidebar=chatRunBadge('chat'), project=chatRunBadge('chat'), other=chatRunBadge('other');
  const container={querySelectorAll:()=>[sidebar,project,other]};
  const unsubscribe=subscribeRunStatus(()=>updateRunBadges(container));
  t.after(unsubscribe);
  assert.equal(sidebar.hidden,true);
  emit('run.started','run');
  assert.equal(sidebar.hidden,false); assert.equal(project.hidden,false); assert.equal(other.hidden,true);
  assert.equal(sidebar.children[1].textContent,'Running');
  assert.equal(sidebar.children[0]['aria-hidden'],'true');
  emit('run.ended','run');
  assert.equal(sidebar.hidden,true); assert.equal(project.hidden,true);
  unsubscribe(); emit('run.started','run');
  assert.equal(sidebar.hidden,true);
  replaceActiveRuns();
});

test('account event channel feeds list status before opening any chat', t => {
  const win={};win.parent=win;
  environment(t,'window',win); environment(t,'document',{querySelectorAll:()=>[]});
  const remote=Object.create(Remote.prototype);
  Object.assign(remote,{refreshSessions(){},renderApprovals(){},refreshSoon(){},maybeAttach(){}});
  remote.onEvent({event:'hello',data:{active_runs:[{run_id:'resume',conversation_id:'chat'}]}});
  assert.equal(chatIsRunning('chat'),true);
  remote.onEvent({event:'run.ended',data:{run_id:'resume',conversation_id:'chat',status:'failed'}});
  assert.equal(chatIsRunning('chat'),false);
  remote.onEvent({event:'run.started',data:{run_id:'next',conversation_id:'chat'}});
  assert.equal(chatIsRunning('chat'),true);
  remote.onEvent({event:'run.ended',data:{run_id:'next',conversation_id:'chat',status:'cancelled'}});
  assert.equal(chatIsRunning('chat'),false);
});
