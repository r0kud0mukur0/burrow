// Roles: named helpers (like @advisor or @coder) the assistant can call. Each
// role has a one-line purpose, optional instructions, 1–4 models tried in
// order, and a mode: give advice, or work on the current project.
import { request } from './api.js';
import { h, toast, openModal, confirmDialog } from './ui.js';

export const MAX_MODELS = 4;
export const NAME_PATTERN = /^[a-z][a-z0-9_-]{0,31}$/;
const MODES = [
  { value: 'consult', label: 'Give advice', help: 'Answers with its view. It doesn’t change anything.' },
  { value: 'work', label: 'Work on the project', help: 'Can edit the current project. Uses the selected model and its backups, including cloud API models.' },
];
const ACCOUNT_NAMES = { claude: 'Claude', codex: 'Codex', kimi: 'Kimi' };

/**
 * Model choices for a role: current chat model, local default, then every id grouped like the chat picker, each effort variant its
 * own choice. Returns [{ group, options: [{ value, label }] }].
 */
export function roleModelChoices(models) {
  const groups = new Map([['This chat', [{ value: 'current', label: 'Current chat model' }]], ['This server', [{ value: 'local', label: 'Local model (default)' }]]]);
  const seen = new Set(['current', 'local']);
  for (const m of models || []) {
    if (!m?.id || seen.has(m.id)) continue;
    seen.add(m.id);
    const group = m.group || 'Other';
    if (!groups.has(group)) groups.set(group, []);
    groups.get(group).push({ value: m.id, label: modelChoiceLabel(m) });
  }
  return [...groups].map(([group, options]) => ({ group, options }));
}

function modelChoiceLabel(m) {
  const name = m.name || m.id;
  return m.efforts?.length > 1 && m.effort ? `${name} · ${m.effort}` : name;
}

/** A readable name for a role model entry, using /v1/models names when known. */
export function roleModelLabel(id, byId = new Map()) {
  if (!id) return 'Unknown model';
  if (id === 'current') return 'Current chat model';
  if (id === 'local' || id === 'deepseek') return 'Local model (default)';
  const known = byId.get(id);
  if (known) return modelChoiceLabel(known);
  const [base, effort] = String(id).split('@');
  if (base.startsWith('api:')) {
    const [slug, ...rest] = base.slice(4).split('/');
    return `${rest.join('/') || base} (${slug})${effort ? ` · ${effort}` : ''}`;
  }
  const [head, model] = base.split(':');
  const [provider, account] = head.split('.');
  if (ACCOUNT_NAMES[provider]) return `${ACCOUNT_NAMES[provider]}${account ? ` (${account})` : ''}${model ? ` ${model}` : ''}${effort ? ` · ${effort}` : ''}`;
  return id;
}

/** "A, then B, then C": the order a role tries its models. */
export function chainText(models, label = id => id) {
  return (models || []).map(label).join(', then ');
}

const errorText = error => error?.message || "Can't reach the server";

function modelSelect(choices, value, labelText) {
  const select = h('select', { class: 'input', 'aria-label': labelText });
  for (const { group, options } of choices) {
    select.append(h('optgroup', { label: group }, ...options.map(o => h('option', { value: o.value, text: o.label }))));
  }
  if (value && !choices.some(g => g.options.some(o => o.value === value))) {
    select.append(h('option', { value, text: `${roleModelLabel(value)} (not available now)` }));
  }
  select.value = value || 'local';
  return select;
}

/** The add/edit dialog. Resolves the server's { role, warnings } or null. */
function editRole(role, choices) {
  return new Promise(resolve => {
    let done = false;
    const finish = value => { if (done) return; done = true; modal.close(); resolve(value); };
    const uid = `role-${Math.random().toString(36).slice(2, 8)}`;
    const name = h('input', { type: 'text', id: `${uid}-name`, value: role?.name || '', maxlength: '32', autocomplete: 'off', spellcheck: 'false', required: true, placeholder: 'advisor', 'aria-describedby': `${uid}-name-hint` });
    name.addEventListener('input', () => { const lower = name.value.toLowerCase(); if (lower !== name.value) name.value = lower; });
    const description = h('input', { type: 'text', value: role?.description || '', maxlength: '200', autocomplete: 'off', placeholder: 'Checks plans before money decisions' });
    const instructions = h('textarea', { rows: '4', maxlength: '4000', placeholder: 'Be brief. Point out risks first.' });
    instructions.value = role?.instructions || '';
    let models = Array.isArray(role?.models) && role.models.length ? [...role.models] : ['local'];
    const modelList = h('ol', { class: 'role-model-list' });
    const addModel = h('button', { class: 'btn small', type: 'button', text: 'Add a backup model', onclick: () => { models.push('local'); renderModels(); modelList.querySelectorAll('select')[models.length - 1]?.focus(); } });
    let mode = role?.mode === 'work' ? 'work' : 'consult';
    const modeInputs = MODES.map(m => {
      const input = h('input', { type: 'radio', name: `${uid}-mode`, value: m.value, checked: m.value === mode, onchange: () => { mode = m.value; } });
      return h('label', { class: 'role-mode' }, input, h('span', {}, h('strong', { text: m.label }), h('span', { class: 'muted small', text: m.help })));
    });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const submit = h('button', { class: 'btn primary', type: 'submit', text: role ? 'Save role' : 'Add role' });

    function move(index, by) {
      const to = index + by;
      if (to < 0 || to >= models.length) return;
      [models[index], models[to]] = [models[to], models[index]];
      renderModels();
      modelList.querySelectorAll('.role-model-row')[to]?.querySelector(`[data-move="${by < 0 ? 'up' : 'down'}"]`)?.focus();
    }

    function renderModels() {
      modelList.replaceChildren(...models.map((id, index) => {
        const label = index === 0 ? 'First choice' : `Backup ${index}`;
        const select = modelSelect(choices, id, `Model: ${label.toLowerCase()}`);
        select.addEventListener('change', () => { models[index] = select.value; });
        return h('li', { class: 'role-model-row' },
          h('span', { class: 'muted small role-model-slot', text: label }),
          select,
          h('div', { class: 'role-model-actions' },
            h('button', { class: 'btn small', type: 'button', text: 'Up', 'aria-label': `Move ${label.toLowerCase()} up`, dataset: { move: 'up' }, disabled: index === 0, onclick: () => move(index, -1) }),
            h('button', { class: 'btn small', type: 'button', text: 'Down', 'aria-label': `Move ${label.toLowerCase()} down`, dataset: { move: 'down' }, disabled: index === models.length - 1, onclick: () => move(index, 1) }),
            h('button', { class: 'btn small danger', type: 'button', text: 'Remove', 'aria-label': `Remove ${label.toLowerCase()}`, disabled: models.length === 1, onclick: () => { models.splice(index, 1); renderModels(); addModel.focus(); } })));
      }));
      addModel.hidden = models.length >= MAX_MODELS;
    }
    renderModels();

    const form = h('form', { class: 'role-form' },
      h('label', { class: 'field' }, h('span', { text: 'Name' }), name,
        h('p', { class: 'field-hint', id: `${uid}-name-hint`, text: 'Lowercase letters, digits, - or _. You call it with @name.' })),
      h('label', { class: 'field' }, h('span', { text: 'What it’s for' }), description),
      h('label', { class: 'field' }, h('span', { text: 'Instructions (optional)' }), instructions),
      h('fieldset', { class: 'role-fieldset' }, h('legend', { text: 'Models' }),
        h('p', { class: 'muted small', text: 'The first model answers. If it fails, the next one is tried.' }),
        modelList, addModel),
      h('fieldset', { class: 'role-fieldset' }, h('legend', { text: 'What it does' }), ...modeInputs),
      error,
      h('div', { class: 'modal-actions pair' }, h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => finish(null) }), submit));

    form.addEventListener('submit', async event => {
      event.preventDefault();
      error.textContent = '';
      const n = name.value.trim();
      if (!NAME_PATTERN.test(n)) { error.textContent = 'Use a short lowercase name: letters, digits, - or _ (like advisor).'; name.focus(); return; }
      const list = models.filter(Boolean);
      if (new Set(list).size !== list.length) { error.textContent = 'Each model can be listed only once.'; return; }
      const body = { name: n, description: description.value.trim(), instructions: instructions.value.trim(), models: list, mode };
      submit.disabled = true;
      try {
        const result = role
          ? await request(`/v1/roles/${role.id}`, { method: 'PATCH', body })
          : await request('/v1/roles', { method: 'POST', body });
        finish(result || {});
      } catch (e) { error.textContent = errorText(e); }
      finally { submit.disabled = false; }
    });
    const modal = openModal({ title: role ? `Edit @${role.name}` : 'Add a role', content: form, wide: true, onClose: () => finish(null) });
  });
}

/** The Roles settings section. */
export function rolesSection() {
  const node = h('section', { class: 'settings-section' }, h('h3', { text: 'Roles' }));
  const warningsBox = h('div', { class: 'role-warnings', role: 'alert', hidden: true });
  const body = h('div', {}, h('p', { class: 'muted small', role: 'status', text: 'Loading…' }));
  node.append(
    h('p', { class: 'muted', text: 'Roles are helpers the assistant can ask. Each one has its own models and instructions.' }),
    h('details', { class: 'role-help' }, h('summary', { text: 'How to use a role' }),
      h('ul', {},
        h('li', {}, 'In a message: ', h('code', { text: '@advisor what do you think of this plan?' })),
        h('li', {}, 'In custom instructions: ', h('code', { text: 'Before any money advice, ask the advisor role and include its view.' })),
        h('li', { text: 'The answer says which model replied.' }))),
    warningsBox, body);
  let roles = [];
  let choices = roleModelChoices([]);
  let byId = new Map();
  let extraWarnings = [];

  function showWarnings(list) {
    const all = [...new Set([...(extraWarnings || []), ...(list || [])])];
    warningsBox.hidden = !all.length;
    warningsBox.replaceChildren(...(all.length ? [h('strong', { text: 'Check these' }), h('ul', {}, ...all.map(w => h('li', { text: w })))] : []));
  }

  async function load() {
    try {
      const [result, models] = await Promise.all([
        request('/v1/roles'),
        request('/v1/models').catch(() => null),
      ]);
      roles = Array.isArray(result?.roles) ? result.roles : [];
      const list = Array.isArray(models?.data) ? models.data : [];
      choices = roleModelChoices(list);
      byId = new Map(list.filter(m => m?.id).map(m => [m.id, m]));
      showWarnings(result?.warnings);
      render();
    } catch (e) {
      body.replaceChildren(h('p', { class: 'form-error', text: errorText(e) }),
        h('button', { class: 'btn', type: 'button', text: 'Try again', onclick: () => { body.replaceChildren(h('p', { class: 'muted small', text: 'Loading…' })); load(); } }));
    }
  }

  async function edit(role) {
    const result = await editRole(role, choices);
    if (!result) return;
    toast(role ? `@${result.role?.name || role.name} saved` : `@${result.role?.name || 'role'} added`, 'info');
    extraWarnings = result.warnings || [];
    load();
  }

  async function remove(role) {
    if (!await confirmDialog({ title: `Delete @${role.name}?`, message: 'Instructions or messages that mention it will stop working until you change them.', confirmLabel: 'Delete' })) return;
    try {
      const result = await request(`/v1/roles/${role.id}`, { method: 'DELETE' });
      toast(`@${role.name} deleted`, 'info');
      extraWarnings = result?.warnings || [];
      load();
    } catch (e) { toast(errorText(e)); }
  }

  function roleCard(role) {
    const label = id => roleModelLabel(id, byId);
    return h('div', { class: 'role-card' },
      h('div', { class: 'role-card-head' },
        h('strong', { class: 'role-name', text: `@${role.name}` }),
        h('span', { class: 'chip', text: role.mode === 'work' ? 'Works on the project' : 'Gives advice' })),
      role.description ? h('p', { class: 'role-description', text: role.description }) : null,
      h('p', { class: 'muted small', text: `Uses ${chainText(role.models, label) || 'no models'}` }),
      h('div', { class: 'role-card-actions' },
        h('button', { class: 'btn small', type: 'button', text: 'Edit', 'aria-label': `Edit @${role.name}`, onclick: () => edit(role) }),
        h('button', { class: 'btn small danger', type: 'button', text: 'Delete', 'aria-label': `Delete @${role.name}`, onclick: () => remove(role) })));
  }

  function render() {
    body.replaceChildren(
      roles.length ? h('div', { class: 'role-list' }, ...roles.map(roleCard)) : h('p', { class: 'muted small', text: 'No roles yet.' }),
      h('div', { class: 'settings-row' }, h('button', { class: 'btn primary', type: 'button', text: 'Add role', onclick: () => edit(null) })));
  }

  load();
  return node;
}
