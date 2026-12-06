import { request } from './api.js';
import { h, openModal, toast, confirmUnsaved } from './ui.js';

// all_projects:false with no project_ids means "no projects": the server
// keeps that state when the only selected project is deleted. Never read it as "all".
export function scopeSummary(scope) {
  if (scope?.all_projects === true) return 'All projects and personal chats';
  const count = Array.isArray(scope?.project_ids) ? scope.project_ids.length : 0;
  if (!count) return 'No projects (its project was deleted)';
  return count === 1 ? '1 project' : `${count} projects`;
}

export async function openIntegrationScope(kind, id, name) {
  let closed = false, busy = false, dirty = false;
  const controller = new AbortController();
  const root = h('div', {}, h('p', {text:'Loading project access…'}));
  const modal = openModal({title:`Projects · ${name}`,content:root,
    beforeClose:()=>!dirty || confirmUnsaved(save),
    onClose:()=>{closed=true;controller.abort();}});
  let all, checks=[], selected = new Set();
  async function save() {
    if(busy)return false;
    if(!all.checked&&!selected.size){toast('Choose at least one project, or turn on All projects.');return false;}
    busy=true;
    try { await request(`/v1/integration-scopes/${kind}/${id}`, {method:'PUT',signal:controller.signal,body:{all_projects:all.checked,project_ids:all.checked?[]:[...selected]}});dirty=false;return true; }
    catch(e){if(!closed)toast(e.message);return false;}finally{busy=false;}
  }
  try {
    const scope=await request(`/v1/integration-scopes/${kind}/${id}`,{signal:controller.signal});
    const projects=[];let before;
    do {const page=await request('/v1/projects',{signal:controller.signal,query:{limit:200,...(before?{before}:{})}});projects.push(...page.data);before=page.next_before;}while(before&&!closed);
    if(closed)return;
    selected=new Set(scope.project_ids);
    all=h('input',{type:'checkbox'});all.checked=scope.all_projects;
    const list=h('div');
    const empty=!scope.all_projects&&!(scope.project_ids||[]).length;
    const notice=empty?h('p',{class:'notice tone-warn',role:'status',text:`${scopeSummary(scope)}. This integration is off everywhere until you choose projects or turn on All projects.`}):null;
    const update=()=>{list.hidden=all.checked;};
    all.onchange=()=>{dirty=true;update();};
    for(const p of projects) {
      const check=h('input',{type:'checkbox'});check.checked=selected.has(p.id);checks.push(check);
      check.onchange=()=>{dirty=true;if(check.checked)selected.add(p.id);else selected.delete(p.id);};
      list.append(h('label',{class:'life-checkbox'},check,h('span',{text:p.name})));
    }
    if(!projects.length)list.append(h('p',{text:'No projects yet.'}));
    root.replaceChildren(h('p',{class:'muted small',text:'Choose where your account can use this integration. Sharing a project does not share your credentials. All projects also includes personal chats; selected projects excludes personal chats.'}),notice,h('label',{class:'life-checkbox'},all,h('span',{text:'All projects and personal chats'})),list,h('button',{class:'btn primary',text:'Save',onclick:async()=>{if(await save())modal.close();}}));update();
  }catch(e){if(!closed)root.replaceChildren(h('p',{role:'alert',text:e.message}));}
}
