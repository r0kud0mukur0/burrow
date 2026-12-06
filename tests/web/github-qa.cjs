const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),http=require('node:http');
const {chromium}=require(process.env.HARNESS_PLAYWRIGHT_MODULE||'playwright');
const root=path.resolve(__dirname,'../../web');
const id='00000000-0000-4000-8000-000000000001';
let rows=[], saved, clones=0, project={id:'project-test',name:'Test project',kind:'sandbox',revision:1};
const server=http.createServer(async(req,res)=>{
  const chunks=[];for await(const c of req)chunks.push(c);
  const body=chunks.length?JSON.parse(Buffer.concat(chunks)):null;
  const json=v=>{res.setHeader('Content-Type','application/json');res.end(JSON.stringify(v));};
  if(req.url==='/v1/github/accounts'){
    if(req.method==='POST'){const a={id,label:body.label};rows.push(a);return json(a);}
    return json({data:rows});
  }
  if(req.url===`/v1/github/accounts/${id}/login`)return json({id,label:'Work',installed:true,pairing:{code:'ABCD-1234'}});
  if(req.url===`/v1/github/accounts/${id}`){rows=[{id,label:'Work',login:'octocat'}];return json({...rows[0],signed_in:true});}
  if(req.url===`/v1/github/accounts/${id}/repos?page=1`)return json({data:[{name:'octocat/hello-world',private:true}]});
  if(req.url==='/v1/projects/project-test/github'){saved=body;project={...project,revision:2,github_account_id:body.account_id,github_repository:body.repository};return json(project);}
  if(req.url==='/v1/projects/project-test/github/clone'){clones++;project.revision++;return json({cloned:true});}
  if(req.url==='/v1/projects/project-test')return json(project);
  if(req.url==='/'||req.url==='/project'){
    res.setHeader('Content-Type','text/html');return res.end(`<html><body><div id="modal-root" hidden></div><script type="module" src="${req.url==='/project'?'/project-mount.js':'/mount.js'}"></script></body></html>`);
  }
  res.setHeader('Content-Type','text/javascript');
  if(req.url==='/mount.js')return res.end("import{githubSection}from'/github.js';document.body.append(githubSection());");
  if(req.url==='/project-mount.js')return res.end(`import{projectGitHub}from'/github.js';let p=${JSON.stringify(project)};document.body.append(projectGitHub(()=>p,x=>{p=x}));`);
  const file=path.join(root,path.basename(req.url));if(fs.existsSync(file))return res.end(fs.readFileSync(file));
  res.writeHead(404).end();
});
(async()=>{
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  const browser=await chromium.launch({headless:true,...(process.env.HARNESS_BROWSER_PATH?{executablePath:process.env.HARNESS_BROWSER_PATH}:{})});
  try{
    const page=await browser.newPage(),base=`http://127.0.0.1:${server.address().port}`;
    await page.goto(base);
    await page.getByRole('textbox',{name:'GitHub account name'}).fill('Work');
    await page.getByRole('button',{name:'Add GitHub account'}).click();
    await page.getByRole('link',{name:'Open GitHub',exact:true}).waitFor();
    assert.equal(await page.getByRole('link',{name:'Open GitHub',exact:true}).getAttribute('href'),'https://github.com/login/device');
    await page.getByRole('heading',{name:'Work · @octocat'}).waitFor();
    await page.goto(base+'/project');
    await page.getByLabel('GitHub account',{exact:true}).selectOption(id);
    await page.getByRole('button',{name:'Browse repositories'}).click();
    await page.getByRole('status').filter({hasText:'1 repositories loaded'}).waitFor();
    await page.getByLabel('Repository',{exact:true}).fill('octocat/hello-world');
    assert.equal(await page.getByRole('button',{name:'Clone repository into this project'}).isDisabled(),true);
    await page.getByRole('button',{name:'Save GitHub selection'}).click();
    await page.getByRole('status').filter({hasText:'Saved.'}).waitFor();
    assert.deepEqual(saved,{expected_revision:1,account_id:id,repository:'octocat/hello-world'});
    await page.getByRole('button',{name:'Clone repository into this project'}).click();
    await page.getByRole('button',{name:'Clone',exact:true}).click();
    await page.getByRole('status').filter({hasText:'Repository cloned.'}).waitFor();
    assert.equal(clones,1);
    await page.getByLabel('GitHub account',{exact:true}).selectOption('');
    assert.equal(await page.getByLabel('Repository',{exact:true}).isDisabled(),true);
    assert.equal(await page.getByRole('button',{name:'Clone repository into this project'}).isDisabled(),true);
    console.log('PASS account setup, device sign-in polling, repository selection, save-before-clone and explicit clone');
  }finally{await browser.close();server.close();}
})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
