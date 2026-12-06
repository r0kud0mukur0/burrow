import { RunController } from '../../web/runs.js';
import test from 'node:test';
import assert from 'node:assert/strict';
import { MessageView, elapsedLabel, thinkingPreview, answerParts, renderAnswer } from '../../web/messages.js';
import { renderMarkdown } from '../../web/markdown.js';
import { copyWithFeedback } from '../../web/copy-feedback.js';

function environment(t, name, value) {
  const original = Object.getOwnPropertyDescriptor(globalThis, name);
  Object.defineProperty(globalThis, name, { configurable: true, writable: true, value });
  t.after(() => original ? Object.defineProperty(globalThis, name, original) : delete globalThis[name]);
}

test('long activity stays compact in every state and preserves all steps', t => {
  class Element {
    constructor(tag) { this.tagName = tag; this.children = []; }
    append(...nodes) { this.children.push(...nodes); }
    replaceChildren() { this.children = []; }
    setAttribute() {}
  }
  environment(t, 'Node', Element);
  environment(t, 'document', { createElement: tag => new Element(tag), createTextNode: text => text });
  const view = Object.create(MessageView.prototype);
  view.chat = { toolActivities: new Map() };
  let subagentLists = 0;
  view.subagentList = () => { subagentLists++; return new Element('div'); };
  const message = { id: 'answer', status: 'done', content: 'Answer', tool_calls: Array.from({ length: 6 }, (_, i) => ({ id: String(i), name: 'read_file', ok: true })) };
  const container = new Element('div');
  view.fillTools(container, message);
  assert.equal(container.children[0].tagName, 'details');
  assert.equal(container.children[0].children[1].children.length, 6);
  const delegated = structuredClone(message);
  delegated.tool_calls[0].name = 'delegate_agent';
  delegated.tool_calls[1].name = 'delegate_agent';
  view.fillTools(container, delegated);
  assert.equal(subagentLists, 1, 'workers render once even when multiple roles ran');
  for (const change of [m => { m.status = 'streaming'; }, m => { m.status = 'failed'; }, m => { m.content = ''; }, m => { m.tool_calls[1].ok = false; }, m => { m.tool_calls[1].status = 'cancelled'; }, m => { m.tool_calls[1].name = 'delegate_task'; }]) {
    const variant = structuredClone(message); change(variant); view.fillTools(container, variant);
    assert.equal(container.children[0].className, 'tool-history');
    assert.equal(container.children[0].children[1].children.length, 6);
  }
});

test('copy acknowledgement waits for clipboard success and resets without changing its markup', async t => {
  let copied, reset;
  t.mock.method(globalThis, 'setTimeout', callback => { reset = callback; return 1; });
  environment(t, 'navigator', { clipboard: { writeText: async text => { copied = text; } } });
  environment(t, 'document', { activeElement: 'button', body: {} });
  const announcement = { textContent: '' };
  const button = { dataset: { action: 'copy-code' }, setAttribute(key, value) { this[key] = value; }, querySelector() { return announcement; } };
  await copyWithFeedback(button, '<code>literal</code>');
  assert.equal(copied, '<code>literal</code>');
  assert.equal(button.dataset.copied, 'true');
  assert.equal(announcement.textContent, 'Copied to clipboard');
  reset();
  assert.equal(button.dataset.copied, undefined);
  assert.equal(button['aria-label'], 'Copy code');
  assert.equal(announcement.textContent, '');
});

test('code copy feedback keeps model-provided markup escaped', () => {
  const html = renderMarkdown('```html\n<script>alert(1)</script>\n```');
  assert(html.includes('aria-label="Copy code"'));
  assert(html.includes('&lt;script&gt;alert(1)&lt;/script&gt;'));
  assert(!html.includes('<script>'));
});

test('elapsed time uses minutes, survives replay timestamps and clamps clock skew', () => {
  assert.equal(elapsedLabel(1000, 1000), '0m 0s');
  assert.equal(elapsedLabel(1000, 125000), '2m 4s');
  assert.equal(elapsedLabel(1000, 2709000), '45m 8s');
  assert.equal(elapsedLabel(2000, 1000), '0m 0s');
});

test('sources collapse without losing distinct documents with the same title', t => {
  class Element {
    constructor(tag) { this.tagName = tag; this.children = []; }
    append(...nodes) { this.children.push(...nodes); }
    replaceChildren() { this.children = []; }
    setAttribute() {}
  }
  environment(t, 'Node', Element);
  environment(t, 'document', { createElement: tag => new Element(tag), createTextNode: text => text });
  const view = Object.create(MessageView.prototype);
  const container = new Element('div');
  view.fillSources(container, { sources: [{kind:'file',n:1,title:'Plan.md'},{kind:'file',n:2,title:'Plan.md'}] });
  const details = container.children[0];
  assert.equal(details.tagName, 'details');
  assert(!details.open);
  assert.equal(details.children[0].textContent, '2 sources');
  assert.equal(details.children[1].children.length, 2);
});

test('live thinking stays bounded and disappears in every terminal state', () => {
  const message = {status:'streaming', thinking:'Stored old thinking', liveThinking:'Checking available tools.'};
  assert.equal(thinkingPreview(message), 'Checking available tools.');
  assert.equal(thinkingPreview({...message, liveThinking:''}), 'Stored old thinking', 'an in-progress reply restores its latest saved thinking after reload');
  assert.equal(Array.from(thinkingPreview({...message,liveThinking:'🔎'.repeat(2500)})).length, 2001);
  for (const status of ['done','failed','cancelled']) assert.equal(thinkingPreview({...message,status}), '');
});

test('streamed decisions survive tool activity and completion while thinking is transient', () => {
  const message={id:'a',status:'streaming',content:'',thinking:''};
  const chat={assistantId:'a',currentAssistant:()=>message,toolActivities:new Map(),thinkingSeconds:new Map(),sources:new Map(),
    startThinkingTimer(){},stopThinkingTimer(){},scheduleUpdate(){},updateStreamingNode(){}};
  const controller=new RunController(chat);
  const emit=(event,data)=>controller.apply({event,data});
  emit('thinking.delta',{text:'Checking the available '});
  emit('thinking.delta',{text:'versions.'});
  assert.equal(thinkingPreview(message),'Checking the available versions.');
  emit('message.delta',{text:'I will install the required Node version in the sandbox user account.\n\n'});
  assert.equal(thinkingPreview(message),'Checking the available versions.');
  assert.equal(message.liveThinkingActive,false);
  emit('thinking.delta',{text:'Preparing the install.'});
  emit('tool.started',{id:'tool',name:'run_shell',arguments:{command:'install'}});
  assert.equal(thinkingPreview(message),'Preparing the install.');
  assert.equal(message.liveThinkingActive,false);
  emit('tool.completed',{id:'tool',ok:true});
  emit('thinking.delta',{text:'Checking the result.'});
  emit('message.delta',{text:'Node is installed and the version check passed.'});
  emit('message.completed',{});
  assert.equal(thinkingPreview(message),'');
  assert.equal(message.content,'I will install the required Node version in the sandbox user account.\n\nNode is installed and the version check passed.');
  assert.deepEqual(answerParts(message),{progress:'I will install the required Node version in the sandbox user account.\n\n',final:'Node is installed and the version check passed.'});
  message.status='streaming';emit('thinking.delta',{text:'Partial update'});
  emit('run.preempted',{content:'Saved update',thinking:'Saved thought'});
  assert.equal(thinkingPreview(message),'Saved thought');
});

test('saved progress boundaries survive reload, including Unicode and multiple tool rounds',()=>{
  const progress='Checking 🛠 the project.\n\nDependencies are ready.\n\n',final='## Finished\n\nAll checks passed.';
  const message={status:'done',content:progress+final,tool_calls:[{progress_end:25},{progress_end:progress.length}]};
  assert.deepEqual(answerParts(message),{progress,final});
  assert.deepEqual(answerParts({...message,tool_calls:{calls:message.tool_calls}}),{progress,final});
  const html=renderAnswer(message);
  assert(html.includes('answer-progress'));assert(html.includes('Final answer'));assert(html.includes('<h2>Finished</h2>'));
  assert.deepEqual(answerParts({...message,status:'cancelled'}),{progress:progress+final,final:''});
  assert.deepEqual(answerParts({status:'done',content:final,tool_calls:[{progress_end:-1},{progress_end:9999},{progress_end:'3'}]}),{progress:'',final});
});

test('live thinking uses plain text for provider output', t => {
  class Element { constructor(tag){this.tagName=tag;this.children=[];} append(...nodes){this.children.push(...nodes);} setAttribute(){} }
  environment(t,'Node',Element);
  environment(t,'document',{createElement:tag=>new Element(tag),createTextNode:text=>text});
  const view=Object.create(MessageView.prototype);
  const node=view.thinkingNode({status:'streaming',liveThinking:'<script>untrusted</script>'});
  assert.equal(node.children[1].textContent,'<script>untrusted</script>');
  assert.equal(node.children[1].innerHTML,undefined);
  assert.equal(view.thinkingNode({status:'done',liveThinking:'old'}),null);
});
