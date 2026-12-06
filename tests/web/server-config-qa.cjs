const assert=require('node:assert/strict'),http=require('node:http'),fs=require('node:fs'),path=require('node:path');
const {chromium}=require('playwright'); const root=path.resolve(__dirname,'../..');
let writes=[];
const definition=(key,label,kind,editable=true)=>({key,label,kind,editable,group:'Local AI',choices:[],min:1,max:64});
const payload={revision:'r1',pending_restart:false,apply:'Restart Burrow after active work finishes to apply saved changes.',deployment_note:'Host settings require deployment changes.',fields:[
 {definition:definition('ENGINE_BASE_URL','Local AI API address','url'),effective:'http://127.0.0.1:8080/v1',value:'http://127.0.0.1:8080/v1',source:'deployment',override:false},
 {definition:definition('ENGINE_API_KEY','Local AI API key','secret'),effective:'',value:'',configured:true,source:'deployment',override:false},
 {definition:definition('HARNESS_MAX_CONCURRENT_RUNS','Concurrent local model requests','number'),effective:'2',value:'2',source:'default',override:false}
]};
const server=http.createServer(async(req,res)=>{
 if(req.url==='/v1/admin/settings/server'){
  res.setHeader('Content-Type','application/json');
  if(req.method==='PUT') {let raw='';for await(const b of req)raw+=b;writes.push(JSON.parse(raw)); payload.pending_restart=true;}
  res.end(JSON.stringify(payload));return;
 }
 if(req.url==='/') {res.setHeader('Content-Type','text/html');res.end('<meta name="viewport" content="width=device-width"><link rel="stylesheet" href="/app.css"><main style="max-width:680px;margin:20px auto;padding:16px"></main><div id="toast-stack"></div><div id="modal-root" hidden></div><script type="module" src="/mount.js"></script>');return;}
 if(req.url==='/mount.js'){res.setHeader('Content-Type','text/javascript');res.end("import {serverConfigurationSection} from '/server-config.js';document.querySelector('main').append(serverConfigurationSection());");return;}
 const file=path.join(root,'web',path.basename(req.url));if(!fs.existsSync(file)){res.writeHead(404).end();return;}res.setHeader('Content-Type',file.endsWith('.css')?'text/css':'text/javascript');res.end(fs.readFileSync(file));
});
(async()=>{await new Promise(r=>server.listen(0,'127.0.0.1',r));const browser=await chromium.launch({headless:true});
 try {const page=await browser.newPage(),errors=[];page.on('pageerror',e=>errors.push(e.message));
  await page.goto(`http://127.0.0.1:${server.address().port}`);
  await page.getByRole('button',{name:'Edit Local AI API address',exact:true}).click();
  await page.getByRole('textbox',{name:'Local AI API address',exact:true}).fill('http://127.0.0.1:9090/v1');
  await page.getByRole('button',{name:'Save for restart'}).click();
  await page.getByText(/Saved changes are waiting/).waitFor();
  assert.deepEqual(writes[0],{revision:'r1',changes:{ENGINE_BASE_URL:'http://127.0.0.1:9090/v1',ENGINE_API_KEY:''}});
  assert.equal(await page.getByText('Configured · hidden').count(),1);
  for(const theme of ['light','dark']) for(const width of [320,1200]) {
    await page.setViewportSize({width,height:850});await page.emulateMedia({colorScheme:theme});
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
    await page.getByRole('button',{name:'Edit Local AI API key',exact:true}).click();
    assert.equal(await page.locator('input[type=password]').inputValue(),'');
    assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
    await page.screenshot({path:path.join(root,'.agent-briefs',`server-settings-${theme}-${width}.png`)});
    await page.keyboard.press('Escape');
  }
  assert.deepEqual(errors,[]);console.log('PASS: endpoint edit explicitly clears credentials, secrets stay masked, pending restart and responsive editor in both themes.');
 } finally {await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
