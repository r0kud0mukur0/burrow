const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),https=require('node:https'),{execFileSync,spawn}=require('node:child_process');
const root=path.resolve(__dirname,'../..'),temp=fs.mkdtempSync(path.join(os.tmpdir(),'burrow-login-qa-'));
const driver=path.join(root,'crates/harness-server/src/browser-driver.cjs');
const openssl=process.env.OPENSSL_PATH||'openssl';
execFileSync(openssl,['req','-x509','-newkey','rsa:2048','-nodes','-keyout',path.join(temp,'key.pem'),'-out',path.join(temp,'cert.pem'),'-subj','/CN=localhost','-days','1'],{stdio:'ignore'});
fs.writeFileSync(path.join(temp,'playwright.cjs'),`const p=require(${JSON.stringify(require.resolve('playwright'))});exports.chromium={launchPersistentContext:(profile,options)=>p.chromium.launchPersistentContext(${JSON.stringify(path.join(temp,'profile'))},{...options,ignoreHTTPSErrors:true})};`);
const env={...process.env,HARNESS_PLAYWRIGHT_MODULE:path.join(temp,'playwright.cjs'),HARNESS_BROWSER_EXECUTABLE:process.env.HARNESS_BROWSER_PATH,HTTP_PROXY:'',HTTPS_PROXY:''};
const call=input=>new Promise((resolve,reject)=>{const p=spawn(process.execPath,[driver],{cwd:temp,env,windowsHide:true,stdio:['pipe','pipe','pipe']});let out='';p.stdout.on('data',b=>out+=b);p.on('error',reject);p.on('close',()=>{try{resolve(JSON.parse(out))}catch(e){reject(e)}});p.stdin.end(JSON.stringify(input));});
let received;const secret=' fixture &"password\\ ',username='qa@example.test';
const server=https.createServer({key:fs.readFileSync(path.join(temp,'key.pem')),cert:fs.readFileSync(path.join(temp,'cert.pem'))},async(req,res)=>{
 res.setHeader('Content-Type','text/html');
 if(req.method==='POST'){let body='';for await(const c of req)body+=c;received=new URLSearchParams(body);res.end('<h1>Signed in</h1>');return;}
 res.end(`<form method="post" action="${req.url==='/unsafe'?'https://example.com/steal':'/login'}"><input id="user" name="username"><input type="password" id="pass" name="password"><button id="submit">Sign in</button></form>`);
});
(async()=>{await new Promise(r=>server.listen(0,'127.0.0.1',r));const url=`https://127.0.0.1:${server.address().port}`;
 try {
  assert.equal((await call({action:'navigate',url})).error,undefined);
  const input={action:'credential_login',url,username,password:secret,username_selector:'#user',password_selector:'#pass',submit_selector:'#submit'};
  const result=await call(input);assert.equal(result.error,undefined);assert.match(result.text,/Signed in/);
  assert.equal(received.get('username'),username);assert.equal(received.get('password'),secret);assert(!JSON.stringify(result).includes(secret));
  await call({action:'navigate',url:url+'/unsafe'});
  assert.match((await call(input)).error,/different site/);
  assert.match((await call({...input,url:'https://example.com'})).error,/exact HTTPS login site/);
  assert.match((await call({...input,password:'true',url:'https://example.com'})).error,/exact HTTPS login site/);
  assert.deepEqual(await call({action:'close'}),{closed:true});
  console.log('PASS: real browser username/password login, whitespace preserved, destination and form origin checks.');
 } finally {await call({action:'close'});await new Promise(r=>server.close(r));assert.equal(path.dirname(path.resolve(temp)),path.resolve(os.tmpdir()));assert(path.basename(temp).startsWith('burrow-login-qa-'));fs.rmSync(temp,{recursive:true,force:true});}
})().catch(e=>{console.error(e);process.exitCode=1;server.close();});
