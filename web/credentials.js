import {request} from './api.js';
import {h, icon, toast, openModal, confirmDialog} from './ui.js';

const kinds={ssh:'SSH private key',ssh_password:'SSH username & password',website:'Website login',api:'API key'};
const description=c=>`${kinds[c.kind]||c.kind}${c.config?.username?' · '+c.config.username:''}`;

export function credentialsSection() {
  const list=h('div');
  const root=h('section',{class:'settings-section'},h('div',{class:'page-toolbar'},h('h3',{text:'Project secrets & SSH keys'}),
    h('button',{class:'btn primary',type:'button',onclick:()=>editor(load)},icon('plus',18),h('span',{text:'Add secret'}))),
    h('p',{class:'muted small',text:'Store a key once, then allow individual projects to use it in Project settings. New secrets have no project access. Choose where to use them later in chat. Secret values stay out of chat; website logins are filled securely into the project browser.'}),list);
  async function load() {
    try {
      const {data=[]}=await request('/v1/me/credentials');
      list.replaceChildren(...(data.length?data.map(c=>h('div',{class:'device'},h('div',{class:'device-info'},h('strong',{text:c.name}),
        h('p',{class:'muted small',text:description(c)})),
        h('button',{class:'btn',type:'button',text:'Delete',onclick:async()=>{
          if(!await confirmDialog({title:'Delete secret?',message:`Delete ${c.name} and revoke its project access?`,confirmLabel:'Delete'}))return;
          try {await request(`/v1/me/credentials/${c.id}`,{method:'DELETE'});await load();}catch(e){toast(e.message);}
        }}))):[h('p',{class:'muted',text:'No secrets yet. Add a key or username and password.'})]));
    }catch(e){list.replaceChildren(h('p',{class:'form-error',role:'alert',text:e.message}));}
  }
  load();return root;
}
function editor(saved) {
  const field=(label,input)=>h('label',{class:'field'},h('span',{text:label}),input);
  const name=h('input',{required:true,pattern:'[A-Za-z0-9_]{1,64}',autocomplete:'off',placeholder:'DEPLOY_SSH'});
  const kind=h('select',{'aria-label':'Type'},...Object.entries(kinds).map(([value,text])=>h('option',{value,text})));
  const value=h('textarea',{rows:6,required:true,autocomplete:'off',spellcheck:'false','aria-label':'SSH private key'});
  const password=h('input',{type:'password',required:true,autocomplete:'new-password','aria-label':'Secret value'});
  const username=h('input',{autocomplete:'off',placeholder:'Optional for SSH keys'});
  const userField=field('Username',username),keyField=field('SSH private key',value),passwordField=field('Secret value',password);
  const toggle=()=>{
    const key=kind.value==='ssh',login=['ssh_password','website'].includes(kind.value);
    keyField.hidden=!key;value.required=key;value.disabled=!key;
    passwordField.hidden=key;password.required=!key;password.disabled=key;
    userField.hidden=kind.value==='api';username.required=login;username.disabled=kind.value==='api';
    passwordField.querySelector('span').textContent=login?'Password':'API key';
  };
  kind.onchange=toggle;toggle();
  const error=h('p',{class:'form-error',role:'alert'}),save=h('button',{class:'btn primary',type:'submit',text:'Save secret'});
  let busy=false;
  const form=h('form',{class:'settings-form'},field('Name',name),field('Type',kind),userField,keyField,passwordField,
    h('p',{class:'muted small',text:'No destination is required. Enable project access, then say “Use DEPLOY_SSH to connect to server.example.com as deploy” or “Use MY_LOGIN to sign into this website.” SSH keys use the project-authorized tool.'}),error,save);
  const modal=openModal({title:'Add secret',content:form,sheet:true,beforeClose:()=>!busy});
  form.onsubmit=async e=>{e.preventDefault();if(busy)return;busy=true;save.disabled=true;error.textContent='';
    try{
      const config=kind.value==='api'?{}:{username:username.value.trim()};
      await request('/v1/me/credentials',{method:'POST',body:{name:name.value.trim(),kind:kind.value,value:kind.value==='ssh'?value.value:password.value,config}});
      password.value='';
      value.value='';busy=false;modal.close();await saved();toast('Saved. Grant project access in Project settings.','info');
    }catch(e){error.textContent=e.message;}finally{busy=false;save.disabled=false;}
  };
}
export function projectCredentials(project,onManage) {
  const root=h('div',{},h('p',{class:'muted small',text:'Only checked credentials are available to this project’s assistant. Disabling access stops future calls; commands already running finish first.'}));
  const list=h('div');root.append(list,h('a',{href:'#/integrations/secrets',text:'Manage secrets & SSH keys',onclick:onManage}));
  request(`/v1/projects/${project.id}/credentials`).then(({data=[],allowed=[]})=>{
    list.replaceChildren(...(data.length?data.map(c=>{
      const checked=allowed.includes(c.id),input=h('input',{type:'checkbox',checked,disabled:project.archived});
      input.onchange=async()=>{const next=input.checked;input.disabled=true;try{await request(`/v1/projects/${project.id}/credentials/${c.id}`,{method:'PUT',body:{allowed:next}});}catch(e){input.checked=!next;toast(e.message);}finally{input.disabled=!!project.archived;}};
      return h('label',{class:'option-row'},input,h('span',{text:`${c.name} · ${description(c)}`}));
    }):[h('p',{class:'muted small',text:'No secrets saved yet.'})]));
  }).catch(e=>list.replaceChildren(h('p',{class:'form-error',text:e.message})));
  return root;
}
