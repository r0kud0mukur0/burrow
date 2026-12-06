const assert = require('node:assert/strict'), http = require('node:http'), fs = require('node:fs'), path = require('node:path');
const { chromium } = require('playwright');
const root = path.resolve(__dirname, '../..');
let posts = [], fail = false;
const server = http.createServer(async (req, res) => {
  if (req.url.startsWith('/v1/')) {
    let raw = ''; for await (const chunk of req) raw += chunk;
    posts.push(JSON.parse(raw));
    if (fail) { fail = false; res.writeHead(503, {'Content-Type':'application/json'}).end(JSON.stringify({error:{message:'Try again'}})); }
    else res.writeHead(204).end();
    return;
  }
  if (req.url === '/') {
    res.setHeader('Content-Type','text/html');
    res.end('<meta name="viewport" content="width=device-width, initial-scale=1"><link rel="stylesheet" href="/app.css"><style>body{padding:16px;display:block}#approval-area{max-width:650px;margin:auto;max-height:80dvh}</style><div id="approval-area" class="approval-area"></div><div id="toast-stack"></div><script type="module" src="/mount.js"></script>'); return;
  }
  if (req.url === '/mount.js') {
    res.setHeader('Content-Type','text/javascript');
    res.end(`import {Remote} from '/remote.js';
      window.remote=new Remote({chat:{conversationId:'chat'},sidebar:{}});
      window.question={approval_id:'question',run_id:'run',conversation_id:'chat',tool:'ask_user',summary:'Which environment should Burrow use?',arguments:{options:[{label:'Testing',description:'Verify the changes before release.'},{label:'Production',description:'Use the live environment.'}]}};
      window.mount=()=>{remote.approvals=[question];remote.renderApprovals()};mount();`); return;
  }
  const file = path.join(root, 'web', path.basename(req.url));
  if (!fs.existsSync(file)) { res.writeHead(404).end(); return; }
  res.setHeader('Content-Type', file.endsWith('.css') ? 'text/css' : 'text/javascript'); res.end(fs.readFileSync(file));
});
(async () => {
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const browser = await chromium.launch({headless:true, executablePath:process.env.HARNESS_BROWSER_PATH});
  try {
    const page = await browser.newPage(), errors = []; page.on('pageerror', e => errors.push(e.message));
    for (const theme of ['light','dark']) {
      await page.emulateMedia({colorScheme:theme, reducedMotion:'reduce'});
      for (const width of [1100,320]) {
        await page.setViewportSize({width,height:850}); await page.goto(`http://127.0.0.1:${server.address().port}`);
        await page.getByRole('button',{name:'Continue',exact:true}).click();
        await page.getByText('Choose an option or write your answer.').waitFor();
        assert.equal(posts.length,0);
        await page.getByRole('radio',{name:/Testing/}).check();
        await page.getByRole('textbox').fill('Keep existing data.');
        await page.getByRole('textbox').focus();
        await page.evaluate(()=>remote.renderApprovals());
        assert.equal(await page.getByRole('textbox').inputValue(),'Keep existing data.');
        assert(await page.getByRole('textbox').evaluate(el=>el===document.activeElement));
        assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
        await page.screenshot({path:path.join(root,`.agent-briefs/questions-${theme}-${width}.png`)});
      }
    }
    fail = true; await page.getByRole('button',{name:'Continue',exact:true}).click();
    await page.getByRole('alert').filter({hasText:'Try again'}).waitFor();
    assert.equal(await page.getByRole('textbox').inputValue(),'Keep existing data.');
    await page.getByRole('button',{name:'Continue',exact:true}).click();
    await page.locator('.question-card').waitFor({state:'detached'});
    assert.deepEqual(posts.at(-1),{decision:'answer',answer:'Testing\n\nKeep existing data.'});
    await page.evaluate(()=>mount()); await page.getByRole('button',{name:'Skip question'}).click();
    await page.locator('.question-card').waitFor({state:'detached'}); assert.deepEqual(posts.at(-1),{decision:'skip'});
    await page.evaluate(()=>mount()); await page.getByRole('textbox').fill('Another answer');
    await page.evaluate(()=>remote.onEvent({event:'approval.resolved',data:{approval_id:'question'}}));
    assert.equal(await page.locator('.question-card').count(),0);
    assert.deepEqual(errors,[]);
    console.log('PASS: question choices, custom text, validation, failure/retry, focus preserved on live refresh, skip, cross-device resolution, both themes and 320px.');
  } finally { await browser.close(); server.close(); }
})().catch(error=>{console.error(error);server.close();process.exitCode=1;});
