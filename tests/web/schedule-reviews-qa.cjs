const assert = require('node:assert/strict'), http = require('node:http'), fs = require('node:fs'), path = require('node:path');
const { chromium } = require('playwright');
const root = path.resolve(__dirname, '../..');
const saves = [];
const server = http.createServer(async (req, res) => {
  if (req.url.startsWith('/v1/')) {
    let raw = ''; for await (const b of req) raw += b;
    if (req.method === 'PATCH' || req.url === '/v1/schedules' && req.method === 'POST') saves.push(JSON.parse(raw));
    res.setHeader('Content-Type','application/json');
    res.end(JSON.stringify(req.url.includes('preview') ? {next_local:['Sunday, 09:00']} : {defaults:{job:{max_steps:12,max_seconds:1800}}})); return;
  }
  if (req.url === '/') {
    res.setHeader('Content-Type','text/html');
    res.end('<meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="/app.css"><link rel="stylesheet" href="/shell.css"><div id="modal-root"></div><script type="module">import {openJobEditor} from "/automations.js";window.openEditor=read_only=>openJobEditor({job:{id:"fixture",name:"Weekly skill review",prompt:"Suggest changes only",kind:"cron",expr:"0 9 * * 0",tz:"UTC",read_only}});window.openNew=()=>openJobEditor();</script>'); return;
  }
  const file=path.join(root,'web',path.basename(req.url));
  if (!fs.existsSync(file)) { res.writeHead(404).end(); return; }
  res.setHeader('Content-Type',file.endsWith('.css')?'text/css':'text/javascript');res.end(fs.readFileSync(file));
});
(async()=>{
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  const browser=await chromium.launch({headless:true});
  try {
    const page=await browser.newPage(), errors=[];page.on('pageerror',e=>errors.push(e.message));
    for (const theme of ['light','dark']) for (const width of [1280,320]) {
      await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});
      await page.goto(`http://127.0.0.1:${server.address().port}`);await page.waitForFunction(()=>window.openEditor);
      await page.evaluate(()=>openEditor(true));
      const choice=page.getByRole('switch',{name:'Automatic read-only review'});
      assert(await choice.isChecked());await choice.focus();await page.keyboard.press('Space');assert(!await choice.isChecked());
      await page.getByRole('button',{name:'Save',exact:true}).click();await page.waitForFunction(()=>!document.querySelector('[role="dialog"]'));
      assert.equal(saves.at(-1).read_only,false);
      await page.evaluate(()=>openEditor(true));await page.getByRole('textbox',{name:'Name',exact:true}).fill('Review renamed');
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true);
      await page.getByRole('button',{name:'Save',exact:true}).click();await page.waitForFunction(()=>!document.querySelector('[role="dialog"]'));
      assert.equal(saves.at(-1).read_only,true);
      await page.evaluate(()=>openEditor(true));
      const chatReview=page.getByRole('switch',{name:'Review unarchived chats'});
      await chatReview.focus();await page.keyboard.press('Space');
      assert(await chatReview.isChecked());
      assert(await choice.isDisabled());
      assert(!await choice.isChecked());
      assert(await page.getByRole('textbox',{name:'What should Burrow do?'}).isDisabled());
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),true);
      await page.getByRole('button',{name:'Save',exact:true}).click();await page.waitForFunction(()=>!document.querySelector('[role="dialog"]'));
      assert.equal(saves.at(-1).chat_review,true);assert.equal(saves.at(-1).read_only,false);
    }
    await page.evaluate(()=>openNew());assert(!await page.getByRole('switch',{name:'Automatic read-only review'}).isChecked());
    if (process.env.REVIEW_SCREENSHOT) {
      await page.getByRole('switch',{name:'Automatic read-only review'}).scrollIntoViewIfNeeded();
      await page.screenshot({path:process.env.REVIEW_SCREENSHOT,fullPage:true});
    }
    assert.deepEqual(errors,[]);
    console.log('PASS: review opt-in defaults, edit preservation, keyboard switch, both themes, desktop and 320px.');
  } finally {await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
