const assert=require('node:assert/strict'),http=require('node:http'),fs=require('node:fs'),path=require('node:path');
const {chromium}=require('playwright');const root=path.resolve(__dirname,'../..');
let items=[],posts=[],loseResponse=false,nextId=0;
const server=http.createServer(async(req,res)=>{
 if(req.url.startsWith('/v1/')){
  let raw='';for await(const b of req)raw+=b;const body=raw?JSON.parse(raw):{};res.setHeader('Content-Type','application/json');
  if(req.method==='POST'&&req.url.endsWith('/messages')){
   posts.push({body,key:req.headers['idempotency-key']});let item=items.find(i=>i.key===req.headers['idempotency-key']);
   if(!item){item={id:'q'+(++nextId),content:body.content,attachments:body.attachments,status:'pending',key:req.headers['idempotency-key']};items.push(item);}
   if(loseResponse){loseResponse=false;res.writeHead(503);res.end(JSON.stringify({error:"Response interrupted after accepting the message"}));return;}
   res.writeHead(202);res.end(JSON.stringify({queued:true,queued_message:item,run_id:'r'}));return;
  }
  if(req.method==='DELETE'){items=items.filter(x=>!req.url.endsWith('/'+x.id));res.writeHead(204).end();return;}
  res.end(JSON.stringify({queued_messages:items}));return;
 }
 if(req.url==='/') {res.setHeader('Content-Type','text/html');res.end('<link rel="stylesheet" href="/app.css"><form id="f"><textarea id="input"></textarea><button id="send">Send</button></form><button id="stop">Stop</button><select id="mode"></select><div id="toast-stack"></div><script type="module" src="/mount.js"></script>');return;}
 if(req.url==='/mount.js'){res.setHeader('Content-Type','text/javascript');res.end(`import {ChatInputQueue} from '/chat-queue.js';import {Chat} from '/chat.js';
 window.chat={formEl:document.querySelector('#f'),inputEl:document.querySelector('#input'),sendEl:document.querySelector('#send'),stopEl:document.querySelector('#stop'),modeEl:document.querySelector('#mode'),callbacks:{},conversationId:'c',streaming:true,runId:'r',assistantId:'a',messages:[{id:'u',role:'user',content:'original'},{id:'a',role:'assistant',content:'working'}],attachments:{items:[],canSend:()=>true,render:()=>{}},autoGrow:()=>{},renderMessages:()=>{}};
 chat.setStreamingUI=()=>Chat.prototype.setStreamingUI.call(chat);chat.inputQueue=new ChatInputQueue(chat);chat.setStreamingUI();chat.formEl.onsubmit=e=>{e.preventDefault();Chat.prototype.send.call(chat)};`);return;}
 const file=path.join(root,'web',path.basename(req.url));if(!fs.existsSync(file)){res.writeHead(404).end();return;}res.setHeader('Content-Type',file.endsWith('.css')?'text/css':'text/javascript');res.end(fs.readFileSync(file));
});
(async()=>{await new Promise(r=>server.listen(0,'127.0.0.1',r));const browser=await chromium.launch({headless:true,executablePath:process.env.HARNESS_BROWSER_PATH});
 try{const page=await browser.newPage({viewport:{width:390,height:844}}),errors=[];page.on('pageerror',e=>errors.push(e.message));await page.goto(`http://127.0.0.1:${server.address().port}`);
  await page.getByRole('button',{name:'Queue message',exact:true}).waitFor();assert(await page.getByRole('button',{name:'Stop',exact:true}).isVisible());
  const send=async text=>{await page.locator('textarea').fill(text);await page.getByRole('button',{name:'Queue message',exact:true}).click();};
  await send('Also save the feature map');await page.getByText('1 queued · Burrow will read these between steps').waitFor();assert.equal(await page.locator('textarea').inputValue(),'');
  await send('Keep infrastructure');await page.getByText('2 queued · Burrow will read these between steps').waitFor();
  assert.equal(posts.length,2);assert(posts.every(p=>p.body.queue_if_busy&&p.body.stream===false));
  await page.getByRole('button',{name:'Remove queued message'}).last().click();await page.getByText('1 queued · Burrow will read these between steps').waitFor();
  await page.evaluate(()=>chat.inputQueue.steered({queue_ids:['q1'],messages:[{id:'followup',role:'user',content:'Also save the feature map'}]}));
  await page.getByText('Burrow has read your queued messages.').waitFor();assert.deepEqual(await page.evaluate(()=>chat.messages.map(m=>m.id)),['u','followup','a']);
  await page.evaluate(()=>chat.inputQueue.add({id:'q1',status:'pending',content:'stale response'}));assert.equal(await page.getByText('stale response').count(),0);
  items=[];loseResponse=true;await send('Retry safely');await page.waitForFunction(()=>!chat.inputQueue.busy);assert.equal(await page.locator('textarea').inputValue(),'Retry safely');
  await page.getByRole('button',{name:'Queue message',exact:true}).click();await page.waitForFunction(()=>!chat.inputQueue.busy);assert.equal(posts.at(-1).key,posts.at(-2).key);assert.equal(items.length,1);
  assert.deepEqual(errors,[]);console.log('PASS: queue during streaming, multiple inputs, remove/read state, mobile composer and idempotent retry after a lost response.');
 }finally{await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
