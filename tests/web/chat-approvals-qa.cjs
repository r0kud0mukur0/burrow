const assert = require('node:assert/strict'), http = require('node:http'), fs = require('node:fs'), path = require('node:path');
const { chromium } = require('playwright');
const root = path.resolve(__dirname, '../..');
let enforcement = 'user_choice', fail = false, posts = [], modes = { c1: 'manual', c2: 'auto' };
const settings = id => ({mode:modes[id] || 'manual',effective_mode:enforcement === 'user_choice' ? modes[id] || 'manual' : enforcement,enforcement,can_change:enforcement === 'user_choice'});
const server = http.createServer(async (req,res) => {
  const url = new URL(req.url,'http://fixture');
  if (url.pathname.startsWith('/v1/')) {
    res.setHeader('Content-Type','application/json');
    const id = url.pathname.split('/')[3];
    if(req.method === 'PUT') {
      let raw=''; for await(const chunk of req) raw+=chunk;
      posts.push({id,body:JSON.parse(raw)});
      if(url.pathname.endsWith('/mode')) {res.end(raw);return;}
      if(fail) { fail=false; res.writeHead(503).end(JSON.stringify({error:{message:'Save failed'}}));return; }
      if(enforcement !== 'user_choice') {res.writeHead(403).end(JSON.stringify({error:{message:'Administrator controls approval mode'}}));return;}
      modes[id]=JSON.parse(raw).mode;
    }
    res.end(JSON.stringify(settings(id)));return;
  }
  if(url.pathname === '/') {
    let html = fs.readFileSync(path.join(root,'web/index.html'),'utf8').replaceAll('/ui-20261201c/','/').replace(/<script[^>]+src="\/app.js"[^>]*><\/script>/,'<script type="module" src="/mount.js"></script>');
    res.setHeader('Content-Type','text/html');res.end(html);return;
  }
  if(url.pathname === '/mount.js') {
    res.setHeader('Content-Type','text/javascript');res.end(`
      import {Chat} from '/chat.js'; import {Sidebar} from '/sidebar.js'; import {Remote} from '/remote.js';
      import {h,icon} from '/ui.js';
      document.querySelector('#auth-screen').hidden=true;document.querySelector('#shell').hidden=false;
      document.querySelector('#shell').dataset.dest='chats';document.querySelector('#shell').classList.add('chat-open');
      for(const node of document.querySelectorAll('[data-icon]')) node.replaceWith(icon(node.dataset.icon,20));
      const mode=h('select',{id:'chat-mode',class:'work-mode-select','aria-label':'Work mode'},h('option',{value:'build',text:'Build'}),h('option',{value:'plan',text:'Plan'}));document.querySelector('#chat-mode').replaceWith(mode);
      window.chat=new Chat({getUserId:()=> 'owner'});document.querySelector('.composer-left').append(mode,chat.approvals.element);
      chat.conversationId='c1';chat.approvals.setContext('c1');
      chat.model='google/gemini-4-neon';chat.setModels([{id:chat.model,name:'google/gemini-4-neon'}]);
      chat.messages=[{id:'a1',role:'assistant',status:'streaming',content:'I’m checking the project tests and the deployment configuration.',created_at:new Date(Date.now()-28000).toISOString()}];
      chat.streaming=true;chat.runId='r1';chat.assistantId='a1';chat.renderMessages();chat.setStreamingUI();
      document.querySelector('#chat-title').textContent='Platform Implementation';
      window.sidebar=new Sidebar();sidebar.conversations=['Platform Implementation','Confirming Access','Inspect this project and map its main features'].map((title,i)=>({id:i?'c'+(i+1):'c1',title,project_id:'p1',updated_at:new Date().toISOString()}));
      sidebar.projects=['Boardsemble','Drive Salem','EMS','Personal','Shareable'].map((name,i)=>({id:'p'+(i+1),name,title:name}));sidebar.expandedProjects.add('p1');sidebar.activeId='c1';sidebar.render();
      window.remote=new Remote({chat,sidebar,onOpen:()=>{}});remote.approvals=[{approval_id:'pending',run_id:'r1',conversation_id:'c1',tool:'read_file',summary:'Read project configuration',arguments:{path:'apps/staff/src/Management.browser.spec.ts'}}];remote.renderApprovals();
    `);return;
  }
  const file=path.resolve(root,'web','.'+url.pathname);
  if(!file.startsWith(path.join(root,'web')+path.sep)||!fs.existsSync(file)){res.writeHead(404).end();return;}
  res.setHeader('Content-Type',file.endsWith('.css')?'text/css':file.endsWith('.js')?'text/javascript':'image/svg+xml');res.end(fs.readFileSync(file));
});
(async()=>{
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  const browser=await chromium.launch({headless:true});
  try {
    const page=await browser.newPage(),errors=[];page.on('pageerror',e=>errors.push(e.message));
    const url='http://127.0.0.1:'+server.address().port;
    await page.goto(url);
    const select=page.getByRole('combobox',{name:'Tool approval mode for this chat'});
    await page.waitForFunction(()=>window.chat?.approvals.settings && !chat.approvals.loading);
    await page.evaluate(()=>{chat.streaming=false;chat.setStreamingUI();});
    await page.getByRole('combobox',{name:'Work mode',exact:true}).selectOption('plan');
    await page.waitForFunction(()=>!chat.modeBusy);assert.equal(await page.evaluate(()=>chat.mode),'plan');
    assert.deepEqual(posts.at(-1),{id:'c1',body:{mode:'plan'}});
    await page.getByRole('combobox',{name:'Work mode',exact:true}).selectOption('build');
    await page.waitForFunction(()=>!chat.modeBusy);
    await page.evaluate(()=>{chat.streaming=true;chat.setStreamingUI();});
    assert.equal(await select.inputValue(),'manual');await select.selectOption('auto');
    await page.waitForFunction(()=>!chat.approvals.busy && !chat.approvals.loading);
    assert.deepEqual(posts.at(-1),{id:'c1',body:{mode:'auto'}});
    assert.equal(await page.getByRole('button',{name:'Approve',exact:true}).count(),1);
    await page.reload();await page.waitForFunction(()=>window.chat?.approvals.settings && !chat.approvals.loading);assert.equal(await select.inputValue(),'auto');
    await page.evaluate(()=>chat.approvals.setContext('c2'));await page.waitForFunction(()=>!chat.approvals.loading);await select.selectOption('manual');await page.waitForFunction(()=>!chat.approvals.busy && !chat.approvals.loading);
    assert.equal(modes.c1,'auto');assert.equal(modes.c2,'manual');
    fail=true;await select.selectOption('auto');await page.getByRole('alert').filter({hasText:'Save failed'}).waitFor();await page.waitForFunction(()=>!chat.approvals.loading);assert.equal(await select.inputValue(),'manual');
    enforcement='manual';await page.evaluate(()=>remote.onEvent({event:'tool_policy.updated',data:{}}));await page.waitForFunction(()=>chat.approvals.settings.enforcement==='manual');assert(await select.isDisabled());
    enforcement='user_choice';await page.evaluate(()=>chat.approvals.setContext(null));await page.waitForFunction(()=>!chat.approvals.loading);const count=posts.length;await select.selectOption('auto');assert.equal(posts.length,count);assert.equal(await page.evaluate(()=>chat.approvals.newChatMode()),'auto');
    for(const theme of ['light','dark']) for(const width of [1280,800,640,320]) {
      await page.emulateMedia({colorScheme:theme,reducedMotion:'no-preference'});await page.setViewportSize({width,height:900});
      await page.evaluate(()=>document.querySelector('#toast-stack').replaceChildren());await page.waitForTimeout(250);
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
      const box=await select.boundingBox();assert(box.x>=0 && box.x+box.width<=width);
      const actions=await page.locator('.composer-actions').boundingBox();
      assert(box.x+box.width<=actions.x || box.y+box.height<=actions.y || actions.y+actions.height<=box.y,'Approval picker overlaps send controls');
      if(width>=800) {
        assert.equal(await page.locator('.sidebar').evaluate(el=>Math.round(el.getBoundingClientRect().width)),280);
        assert.equal(await page.locator('#send-btn').evaluate(el=>Math.round(el.getBoundingClientRect().height)),32);
      } else assert((await page.locator('#send-btn').boundingBox()).height>=44);
      await page.screenshot({path:path.join(root,'.agent-briefs', 'chat-density-'+theme+'-'+width+'.png')});
    }
    const spinner=page.locator('.typing .spinner');assert.match(await spinner.evaluate(el=>getComputedStyle(el).backgroundImage),/conic-gradient/);
    const first=await spinner.evaluate(el=>getComputedStyle(el).transform);await page.waitForTimeout(170);assert.notEqual(await spinner.evaluate(el=>getComputedStyle(el).transform),first);
    await page.emulateMedia({reducedMotion:'reduce'});assert.equal(await spinner.evaluate(el=>getComputedStyle(el).animationName),'none');
    assert.deepEqual(errors,[]);console.log('PASS: per-chat persistence, isolation, pending approval preserved, failed save, admin lock, new-chat choice, compact desktop, mobile wrapping, spinner motion/reduced motion.');
  } finally {await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
