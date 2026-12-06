// Real browser regression: authenticated phone screenshots must render under
// the production CSP, and capture errors must not leave a silent blank screen.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const http = require('node:http');
const { chromium } = require(process.env.HARNESS_PLAYWRIGHT_MODULE || 'playwright');
const root = path.resolve(__dirname, '../../');
const csp = fs.readFileSync(path.join(root,'crates/harness-server/src/api/mod.rs'),'utf8').match(/WEB_CSP: &str = "([^"]+)"/)[1];
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=', 'base64');
let fail = false, opened = 0, inputs=[];
const server = http.createServer(async(req,res) => {
  if (req.url === '/test.css') {res.setHeader('Content-Type','text/css');return res.end('.wa-phone-screen{display:block;width:240px;height:480px}');}
  if (req.url === '/v1/whatsapp/phone/input') {
    const chunks=[]; for await (const chunk of req) chunks.push(chunk);
    inputs.push(JSON.parse(Buffer.concat(chunks)));res.writeHead(204);return res.end();
  }
  if (req.url === '/v1/whatsapp/phone/screen') {
    res.writeHead(fail ? 503 : 200, {'Content-Type': fail ? 'application/json' : 'image/png'});
    return res.end(fail ? JSON.stringify({error:{message:'Phone temporarily unavailable'}}) : png);
  }
  if (req.url === '/v1/whatsapp/phone') {
    if (req.method === 'POST') opened++;
    res.setHeader('Content-Type','application/json');
    return res.end(JSON.stringify({available:true,phone:{state:'running',booted:true,whatsapp_installed:true,width:720,height:1440}}));
  }
  if (req.url === '/') {
    res.setHeader('Content-Security-Policy', csp);
    res.setHeader('Content-Type','text/html');
    return res.end('<html><head><link rel="stylesheet" href="/test.css"></head><body><script type="module" src="/mount.js"></script></body></html>');
  }
  res.setHeader('Content-Type','text/javascript');
  if (req.url === '/mount.js') return res.end("import {phonePanel} from '/whatsapp-phone.js'; document.body.append(phonePanel());");
  const file=path.join(root,'web',path.basename(req.url));
  if (fs.existsSync(file)) return res.end(fs.readFileSync(file));
  res.writeHead(404).end();
});
(async()=>{
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  const browser=await chromium.launch({headless:true,...(process.env.HARNESS_BROWSER_PATH?{executablePath:process.env.HARNESS_BROWSER_PATH}:{})});
  try {
    const page=await browser.newPage();
    await page.goto(`http://127.0.0.1:${server.address().port}`);
    await page.waitForFunction(()=>document.querySelector('.wa-phone-screen')?.naturalWidth > 0);
    assert.match(await page.locator('.wa-phone-screen').getAttribute('src'), /^data:image\/png;base64,/);
    await page.getByRole('button',{name:'Open WhatsApp',exact:true}).click();
    assert.equal(opened,1);
    await page.waitForFunction(()=>document.querySelector('.wa-phone-screen')?.naturalWidth > 0);
    await page.locator('.wa-phone-screen').click({position:{x:120,y:144}});
    await page.waitForTimeout(50);
    assert.equal(inputs[0].kind,'tap');
    assert.ok(Math.abs(inputs[0].x-360)<=3 && Math.abs(inputs[0].y-432)<=3,'tap maps within one CSS pixel');
    await page.getByRole('textbox',{name:'Text to type on the phone'}).fill('Kuwait');
    await page.getByRole('button',{name:'Type',exact:true}).click();
    await page.waitForTimeout(50);
    assert.deepEqual(inputs[1],{kind:'text',text:'Kuwait'});
    fail=true;
    await page.getByRole('status').filter({hasText:'Phone temporarily unavailable'}).waitFor();
    fail=false;
    await page.waitForFunction(()=>document.querySelector('.wa-phone-screen-error')?.textContent === '');
    console.log('PASS phone screenshot loads under production CSP; tap coordinates and typing are forwarded; Open WhatsApp works; capture failures recover visibly');
  } finally {await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
