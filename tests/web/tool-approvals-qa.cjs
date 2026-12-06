const assert = require('node:assert/strict'), http = require('node:http'), fs = require('node:fs'), path = require('node:path');
const { chromium } = require('playwright');
const root = path.resolve(__dirname, '../..');
let admin = true, fail = false, posts = [], settings = {mode:'auto',effective_mode:'manual',enforcement:'manual',safe_commands:['pwd'],presets:[{label:'Current directory',command:'pwd'},{label:'Git working tree',command:'git --no-pager -c core.fsmonitor=false status --short --branch'}]};
const server = http.createServer(async (req,res) => {
  if (req.url.startsWith('/v1/')) {
    let raw=''; for await(const chunk of req) raw+=chunk;
    res.setHeader('Content-Type','application/json');
    if(req.method==='PUT') {
      const body=JSON.parse(raw); posts.push(body);
      if(fail) {fail=false;res.writeHead(503).end(JSON.stringify({error:{message:'Try again'}}));return;}
      Object.assign(settings,body);settings.effective_mode=settings.enforcement==='user_choice'?settings.mode:settings.enforcement;
    }
    res.end(JSON.stringify(settings));return;
  }
  if(req.url==='/') {res.setHeader('Content-Type','text/html');res.end('<meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="/app.css"><link rel="stylesheet" href="/shell.css"><style>body{display:block;padding:16px}.tool-policy{max-width:650px;margin:auto}</style><div id="root"></div><div id="toast-stack"></div><script type="module" src="/mount.js"></script>');return;}
  if(req.url==='/mount.js') {res.setHeader('Content-Type','text/javascript');res.end(`import {toolApprovalsSection} from '/tool-approvals.js';document.querySelector('#root').append(toolApprovalsSection(${admin}));`);return;}
  const file=path.join(root,'web',path.basename(req.url));if(!fs.existsSync(file)){res.writeHead(404).end();return;}
  res.setHeader('Content-Type',file.endsWith('.css')?'text/css':'text/javascript');res.end(fs.readFileSync(file));
});
(async()=>{
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  const browser=await chromium.launch({headless:true,executablePath:process.env.HARNESS_BROWSER_PATH});
  try {
    const page=await browser.newPage(),errors=[];page.on('pageerror',e=>errors.push(e.message));
    const url=`http://127.0.0.1:${server.address().port}`;
    for(const theme of ['light','dark']) for(const width of [1100,320]) {
      await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});await page.setViewportSize({width,height:1000});await page.goto(url);
      await page.getByRole('combobox',{name:'Approval policy for all users'}).waitFor();assert(await page.getByRole('checkbox').first().isChecked());
      assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
      await page.screenshot({path:path.join(root,`.agent-briefs/tool-policy-${theme}-${width}.png`)});
    }
    const policy=page.getByRole('combobox',{name:'Approval policy for all users'});
    await policy.selectOption('user_choice');await page.getByRole('checkbox').nth(1).check();
    const command=page.getByRole('textbox',{name:'Custom automatic command'});
    await command.fill('npm test -- --run');await page.getByRole('button',{name:'Add command',exact:true}).click();
    await command.fill('git status');await page.getByRole('combobox',{name:'Command matching'}).selectOption('arguments');await command.press('Enter');
    await command.fill('temporary');await page.getByRole('button',{name:'Add command',exact:true}).click();
    await page.getByRole('button',{name:'Remove temporary',exact:true}).click();
    fail=true;
    await page.getByRole('button',{name:'Save',exact:true}).click();await page.getByRole('alert').filter({hasText:'Try again'}).waitFor();
    assert.equal(await policy.inputValue(),'user_choice');assert(await page.getByRole('checkbox').nth(1).isChecked());
    assert.equal(await page.locator('.custom-command-row').count(),2);
    await page.getByRole('button',{name:'Save',exact:true}).click();await page.getByRole('status').waitFor();
    assert.deepEqual(posts.at(-1),{enforcement:'user_choice',safe_commands:settings.presets.map(p=>p.command),custom_commands:[{command:'npm test -- --run',match_type:'exact'},{command:'git status',match_type:'arguments'}]});
    await page.reload();await page.getByRole('button',{name:'Remove git status',exact:true}).waitFor();
    await page.getByRole('button',{name:'Clear automatic commands',exact:true}).click();
    assert.equal(await page.locator('.custom-command-row').count(),0);assert(!await page.getByRole('checkbox').first().isChecked());
    await command.fill('unadded draft');await page.getByRole('button',{name:'Save',exact:true}).click();
    await page.getByRole('alert').filter({hasText:'Add the command'}).waitFor();await command.fill('');
    await page.getByRole('button',{name:'Save',exact:true}).click();await page.getByRole('status').waitFor();
    assert.deepEqual(posts.at(-1),{enforcement:'user_choice',safe_commands:[],custom_commands:[]});
    admin=false;await page.goto(url);await page.getByRole('combobox').selectOption('manual');await page.getByRole('button',{name:'Save',exact:true}).click();await page.getByRole('status').waitFor();assert.deepEqual(posts.at(-1),{mode:'manual'});
    settings.enforcement='auto';settings.effective_mode='auto';await page.goto(url);await page.getByText('Your administrator enforces Auto mode.').waitFor();
    assert(await page.getByRole('combobox').isDisabled());assert(await page.getByRole('button',{name:'Save',exact:true}).isDisabled());assert.deepEqual(errors,[]);
    console.log('PASS: admin presets, custom exact/argument rules, remove/clear/reload, user mode, enforced mode, failed-save draft/retry, both themes, 320px.');
  } finally {await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
