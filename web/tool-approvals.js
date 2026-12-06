import { request } from './api.js';
import { h, toast } from './ui.js';

export function toolApprovalsSection(admin = false) {
  const root = h('section', { class: 'settings-section tool-policy' });
  const path = admin ? '/v1/admin/settings/tool-approvals' : '/v1/me/tool-approvals';
  async function load() {
    root.replaceChildren(h('p', { class: 'muted', text: 'Loading tool approvals…' }));
    try { render(await request(path)); }
    catch (error) { root.replaceChildren(h('p', { role: 'alert', text: error.message }), h('button', { class: 'btn', text: 'Retry', onclick: load })); }
  }
  function render(settings) {
    const locked = !admin && settings.enforcement !== 'user_choice';
    const select = h('select', { class: 'input', disabled: locked, 'aria-label': admin ? 'Approval policy for all users' : 'Tool approval mode' });
    const modes = admin ? [['user_choice', 'Let users choose'], ['manual', 'Enforce Manual'], ['auto', 'Enforce Auto']] : [['manual', 'Manual'], ['auto', 'Auto']];
    for (const [value, label] of modes) select.append(h('option', { value, text: label }));
    select.value = admin ? settings.enforcement : settings.effective_mode;
    const error = h('p', { class: 'form-error', role: 'alert', hidden: true });
    const save = h('button', { class: 'btn primary', type: 'submit', text: 'Save', disabled: locked });
    const choices = [];
    const customRules = (settings.custom_commands || []).map(rule => ({...rule}));
    const custom = h('div', { class: 'custom-command-list' });
    function renderRules() {
      custom.replaceChildren(...customRules.map((rule, index) => h('div', { class: 'custom-command-row' },
        h('div', {}, h('code', { text: rule.command }), h('span', { class: 'muted small', text: rule.match_type === 'arguments' ? 'Allow varying arguments' : 'Exact command' })),
        admin ? h('button', {type:'button',class:'icon-btn',text:'×','aria-label':`Remove ${rule.command}`,onclick:()=>{customRules.splice(index,1);renderRules();}}) : null)));
    }
    renderRules();
    const commands = h('fieldset', { class: 'tool-policy-presets' }, h('legend', { text: 'Automatic commands in Manual mode' }));
    if (admin) {
      commands.append(h('p', { class: 'muted small', text: 'Choose read-only presets. Only the exact command is allowed; added arguments, chained commands, scripts, and redirects still ask.' }));
      for (const preset of settings.presets || []) {
        const checkbox = h('input', { type: 'checkbox', checked: settings.safe_commands.includes(preset.command), value: preset.command });
        choices.push(checkbox);
        commands.append(h('label', { class: 'tool-policy-preset' }, checkbox, h('span', {}, h('span', { text: preset.label }), h('code', { text: preset.command }))));
      }
    } else {
      commands.append(settings.safe_commands.length ? h('ul', {}, ...settings.safe_commands.map(command => h('li', {}, h('code', { text: command })))) : !customRules.length ? h('p', { class: 'muted small', text: 'No automatic commands configured by your administrator.' }) : null);
    }
    if (!admin) commands.append(custom);
    let commandInput;
    if(admin) {
      commandInput=h('input',{class:'input',type:'text',maxlength:2000,'aria-label':'Custom automatic command',placeholder:'For example: git status'});
      const match=h('select',{class:'input','aria-label':'Command matching'},h('option',{value:'exact',text:'Exact command'}),h('option',{value:'arguments',text:'Allow varying arguments'}));
      const add=()=>{
        const command=commandInput.value.trim();
        if(!command){commandInput.focus();return;}
        if(customRules.length>=100){error.textContent='At most 100 custom commands are allowed.';error.hidden=false;return;}
        if(!customRules.some(rule=>rule.command===command && rule.match_type===match.value))customRules.push({command,match_type:match.value});
        commandInput.value='';renderRules();commandInput.focus();
      };
      commandInput.addEventListener('keydown',event=>{if(event.key==='Enter'){event.preventDefault();add();}});
      commands.append(h('h4',{text:'Custom commands'}),h('p',{class:'muted small',text:'Exact matches include arguments. Varying arguments matches the command words and allows additional literal arguments; shell chaining, redirects and expansions still ask. Only add commands you trust with those arguments.'}),
        custom,
        h('div',{class:'custom-command-add'},commandInput,match,h('button',{type:'button',class:'btn',text:'Add command',onclick:add})),
        h('button',{type:'button',class:'link-btn',text:'Clear automatic commands',onclick:()=>{customRules.splice(0);for(const c of choices)c.checked=false;renderRules();}}),
        h('p',{class:'muted small',text:'Add or remove entries, then Save to apply the list.'}));
    }
    const form = h('form', {},
      h('h3', { text: admin ? 'Tool approval policy' : 'Tool approvals' }),
      h('p', { class: 'muted', text: admin ? 'Enforce a mode for everyone, including administrators, or let users choose separately in each chat.' : 'Your default for chats and connected computers. Each chat can save its own Manual or Auto choice unless your administrator enforces a mode.' }),
      h('label', { class: 'field' }, h('span', { text: admin ? 'Who controls approval mode?' : 'Approval mode' }), select),
      h('p', { class: 'muted small', text: 'Manual asks before tool actions. Auto runs permitted tools without prompting, including commands and file changes. Project access controls still apply. Questions always wait for your answer.' }),
      locked ? h('p', { text: `Your administrator enforces ${settings.effective_mode === 'auto' ? 'Auto' : 'Manual'} mode.` }) : null,
      commands, h('p', { class: 'muted small', text: 'Changes apply at the next tool call. Requests already waiting still need an answer.' }), error, save);
    form.addEventListener('submit', async event => {
      event.preventDefault(); if (locked || save.disabled) return;
      if(admin && commandInput.value.trim()){error.textContent='Add the command to the list before saving, or clear the input.';error.hidden=false;commandInput.focus();return;}
      save.disabled = true; error.hidden = true;
      const body = admin ? { enforcement: select.value, safe_commands: choices.filter(c => c.checked).map(c => c.value), custom_commands:customRules } : { mode: select.value };
      try { const saved = await request(path, { method: 'PUT', body }); render(saved); toast('Tool approvals saved', 'info'); }
      catch (failure) { error.textContent = failure.message; error.hidden = false; save.disabled = false; }
    });
    root.replaceChildren(form);
  }
  void load();
  return root;
}
