const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),http=require('node:http');
const {chromium}=require('playwright');
const root=path.resolve(__dirname,'../..');
const csp=fs.readFileSync(path.join(root,'crates/harness-server/src/api/mod.rs'),'utf8').match(/WEB_CSP: &str = "([^"]+)"/)[1];
const project={id:'p',name:'Boardsemble',kind:'sandbox',revision:1,archived:false,map_freshness:'partial',access:{role:'owner'}};
let credentials=[],allowed=[],requests=[],infra=false;
const map=()=>({project,nodes:[{id:'core',kind:'core',label:'Core',description:'',basis:'declared'},...(infra?[
 {id:'r',kind:'repository',label:'GitHub source',description:'Source repository',basis:'declared'},
 {id:'s',kind:'server',label:'Hetzner CI runner',description:'Runs CI builds; user-confirmed role.',basis:'declared'},
 {id:'d',kind:'database',label:'PostgreSQL',description:'Managed database',basis:'inferred'}]:[])],edges:infra?[{id:'e',from_id:'r',to_id:'s',kind:'deploys_to',note:'Build jobs',basis:'declared'}]:[]});
const server=http.createServer(async(req,res)=>{
 if(req.url.startsWith('/v1/')){
  const chunks=[];for await(const c of req)chunks.push(c);const body=chunks.length?JSON.parse(Buffer.concat(chunks)):null;
  requests.push({url:req.url,method:req.method,body});res.setHeader('Content-Type','application/json');
  if(req.url==='/v1/me/credentials'){
   if(req.method==='POST'){credentials.push({id:'key',name:body.name,kind:body.kind,config:body.config});return res.end(JSON.stringify(credentials.at(-1)));}
   return res.end(JSON.stringify({data:credentials}));
  }
  if(req.url==='/v1/projects/p/credentials')return res.end(JSON.stringify({data:credentials,allowed}));
  if(req.url==='/v1/projects/p/credentials/key'){allowed=body.allowed?['key']:[];res.writeHead(204);return res.end();}
  if(req.url==='/v1/projects/p/map')return res.end(JSON.stringify(map()));
  if(req.url==='/v1/projects/p')return res.end(JSON.stringify(project));
  return res.end(JSON.stringify({data:[]}));
 }
 if(req.url==='/'){
  res.setHeader('Content-Type','text/html');res.setHeader('Content-Security-Policy',csp);
  return res.end('<html><head><link rel="stylesheet" href="/app.css"><link rel="stylesheet" href="/shell.css"></head><body><main id="main"></main><div id="modal-root"></div><div id="toast-stack"></div><script type="module" src="/mount.js"></script></body></html>');
 }
 if(req.url==='/mount.js'){res.setHeader('Content-Type','text/javascript');return res.end("import {credentialsSection,projectCredentials} from '/credentials.js';import {renderProjectPage} from '/projects.js';window.show=(mode)=>{const m=document.querySelector('main');m.replaceChildren();if(mode==='secrets')m.append(credentialsSection());else if(mode==='grants')m.append(projectCredentials({id:'p'}));else renderProjectPage(m,{projectId:'p',tab:mode});};window.show('secrets');");}
 const file=path.join(root,'web',path.basename(req.url));res.setHeader('Content-Type',file.endsWith('.css')?'text/css':'text/javascript');
 if(fs.existsSync(file))return res.end(fs.readFileSync(file));res.writeHead(404).end();
});
(async()=>{
 await new Promise(r=>server.listen(0,'127.0.0.1',r));const browser=await chromium.launch({headless:true,executablePath:process.env.HARNESS_BROWSER_PATH});
 try{
  const page=await browser.newPage({viewport:{width:1400,height:950}}),errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto(`http://127.0.0.1:${server.address().port}`);
  await page.getByRole('button',{name:'Add secret',exact:true}).click();
  await page.getByLabel('Name',{exact:true}).fill('DEPLOY_KEY');await page.getByLabel('SSH private key',{exact:true}).fill('-----BEGIN OPENSSH PRIVATE KEY-----\nfixture\n-----END OPENSSH PRIVATE KEY-----');
  assert.equal(await page.getByLabel('Server hostname or public IP').count(),0);
  await page.getByRole('button',{name:'Save secret',exact:true}).click();await page.getByText('DEPLOY_KEY',{exact:true}).waitFor();
  assert.equal(requests.find(r=>r.method==='POST').body.value.split('\n').length,3);assert.deepEqual(allowed,[]);assert.deepEqual(requests.find(r=>r.method==='POST').body.config,{username:''});
  await page.evaluate(()=>show('grants'));const checkbox=page.getByRole('checkbox');await checkbox.waitFor();assert.equal(await checkbox.isChecked(),false);await checkbox.check();await page.waitForFunction(()=>!document.querySelector('input[type=checkbox]').disabled);assert.deepEqual(allowed,['key']);
  await checkbox.uncheck();await page.waitForFunction(()=>!document.querySelector('input[type=checkbox]').disabled);assert.deepEqual(allowed,[]);
  await page.evaluate(()=>show('secrets'));
  for(const kind of ['ssh_password','website','api']) {
   await page.getByRole('button',{name:'Add secret',exact:true}).click();
   await page.getByLabel('Name',{exact:true}).fill('FIXTURE_'+kind);
   await page.getByLabel('Type',{exact:true}).selectOption(kind);
   if(kind!=='api')await page.getByLabel('Username',{exact:true}).fill('fixture');
   await page.getByLabel('Secret value',{exact:true}).fill(' fixture password ');
   await page.getByRole('button',{name:'Save secret',exact:true}).click();
   await page.getByText('FIXTURE_'+kind,{exact:true}).waitFor();
   const body=requests.filter(r=>r.method==='POST').at(-1).body;
   assert.equal(body.kind,kind);assert.equal(body.value,' fixture password ');
   assert.deepEqual(body.config,kind==='api'?{}:{username:'fixture'});
  }
  await page.evaluate(()=>show('map'));await page.getByText('No features or files mapped yet',{exact:true}).waitFor();
  infra=true;await page.evaluate(()=>show('infrastructure'));await page.getByRole('group',{name:'Project infrastructure and directed connections'}).waitFor();
  await page.getByRole('button',{name:'Hetzner CI runner',exact:true}).click();await page.getByRole('status').filter({hasText:'Runs CI builds'}).waitFor();
  assert.match(await page.getByRole('status').filter({hasText:'Runs CI builds'}).textContent(),/GitHub source → Deploys to → Hetzner CI runner/);
  await page.screenshot({path:path.join(root,'.agent-briefs/infrastructure-qa.png'),fullPage:true});
  await page.setViewportSize({width:390,height:844});assert.equal(await page.locator('svg[aria-label="Project infrastructure and directed connections"]').count(),1);
  await page.getByLabel('Select infrastructure component').selectOption('d');await page.getByRole('status').filter({hasText:'Managed database'}).waitFor();
  assert.deepEqual(errors,[]);console.log('PASS: secrets add/multiline value, grants/revocation, empty code map, infrastructure selection/connection details and mobile selection under production CSP.');
 }finally{await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
