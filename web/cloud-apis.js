// Cloud APIs: the person's own keys for OpenRouter, OpenAI and other
// OpenAI-compatible services. Each connection keeps a chosen list of models,
// which then show up in the model picker and in roles.
import { request } from './api.js';
import { h, toast, openModal, confirmDialog, promptDialog, debounce } from './ui.js';

const SHOWN = 200;

/**
 * The "Choose models" checklist: kept models first (in kept order, including
 * ones the service no longer lists), then the rest, filtered by every search
 * term. Returns { items: [{ id, checked, listed }], total }.
 */
export function filterModelChoices(all, checked, query = '', limit = SHOWN) {
  const terms = String(query).toLowerCase().split(/\s+/).filter(Boolean);
  const keep = [...checked];
  const listed = new Set(all || []);
  const kept = new Set(keep);
  const order = [...keep, ...(all || []).filter(id => !kept.has(id))];
  const match = order.filter(id => terms.every(t => id.toLowerCase().includes(t)));
  return { items: match.slice(0, limit).map(id => ({ id, checked: kept.has(id), listed: listed.has(id) })), total: match.length };
}

/** Tell the chat's model picker that the list of models changed. */
export function modelsChanged() {
  window.dispatchEvent(new CustomEvent('burrow-models-changed'));
}

const errorText = error => error?.message || "Can't reach the server";
const plural = (n, one, many) => `${n} ${n === 1 ? one : many}`;

/** Show warnings from the server in a toast that stays until dismissed. */
function showWarnings(warnings) {
  for (const w of warnings || []) toast(w, 'error');
}

/** Pick which models to keep for a connection; resolves the saved connection or null. */
export function chooseModels(conn) {
  return new Promise(resolve => {
    let done = false;
    const finish = value => { if (done) return; done = true; modal.close(); resolve(value); };
    const status = h('p', { class: 'muted small', role: 'status', text: `Asking ${conn.name} which models it has…` });
    const search = h('input', { class: 'input', type: 'search', placeholder: 'Search models', 'aria-label': 'Search models', autocomplete: 'off', spellcheck: 'false' });
    const count = h('p', { class: 'muted small', role: 'status' });
    const list = h('div', { class: 'cloud-model-list', role: 'group', 'aria-label': 'Models' });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const save = h('button', { class: 'btn primary', type: 'button', text: 'Save models' });
    const cancel = h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => finish(null) });
    const picker = h('div', { hidden: true },
      h('label', { class: 'field' }, h('span', { text: 'Search' }), search), count, list);
    const content = h('div', { class: 'cloud-models' },
      h('p', { class: 'muted small', text: 'Tick the models you want to use. They appear in the model picker and can be used in roles. You can change this any time.' }),
      status, picker, error, h('div', { class: 'modal-actions pair' }, cancel, save));
    const modal = openModal({ title: `Choose models for ${conn.name}`, content, wide: true, onClose: () => finish(null) });
    let all = [];
    const checked = new Set(conn.models || []);

    function render() {
      const { items, total } = filterModelChoices(all, checked, search.value);
      count.textContent = `${plural(checked.size, 'model', 'models')} kept`;
      const rows = items.map(item => h('label', { class: 'cloud-model-pick' },
        h('input', { type: 'checkbox', checked: item.checked, onchange: event => { if (event.target.checked) checked.add(item.id); else checked.delete(item.id); count.textContent = `${plural(checked.size, 'model', 'models')} kept`; } }),
        h('span', { class: 'mono', text: item.id }),
        item.listed || !all.length ? null : h('span', { class: 'chip chip-warn', text: 'Not listed now' })));
      const typed = search.value.trim();
      if (typed && !/\s/.test(typed) && !all.includes(typed) && !checked.has(typed)) {
        rows.push(h('button', { class: 'btn small', type: 'button', text: `Add “${typed}” by name`, onclick: () => { checked.add(typed); search.value = ''; render(); search.focus(); } }));
      }
      if (!items.length && !typed) rows.push(h('p', { class: 'muted small', text: all.length ? 'No models match.' : 'Type a model name to add it.' }));
      else if (!items.length) rows.push(h('p', { class: 'muted small', text: 'No models match.' }));
      if (total > items.length) rows.push(h('p', { class: 'muted small', text: `Showing ${items.length} of ${total}. Keep typing to narrow the list.` }));
      list.replaceChildren(...rows);
    }

    search.addEventListener('input', debounce(render, 100));
    search.addEventListener('keydown', event => { if (event.key === 'Enter') event.preventDefault(); });
    save.addEventListener('click', async () => {
      error.textContent = '';
      save.disabled = true; save.textContent = 'Saving…';
      try {
        const kept = [...checked];
        const updated = await request(`/v1/api-connections/${conn.id}`, { method: 'PATCH', body: { models: kept } });
        modelsChanged();
        toast(`${plural(kept.length, 'model', 'models')} kept for ${conn.name}`, 'info');
        finish(updated);
      } catch (e) { error.textContent = errorText(e); }
      finally { save.disabled = false; save.textContent = 'Save models'; }
    });

    (async () => {
      try {
        const result = await request(`/v1/api-connections/${conn.id}/models`, { method: 'POST' });
        all = Array.isArray(result?.models) ? result.models : [];
        if (Array.isArray(result?.kept)) { checked.clear(); for (const id of result.kept) checked.add(id); }
        status.textContent = all.length ? `${conn.name} lists ${plural(all.length, 'model', 'models')}.` : `${conn.name} didn't list any models. You can add one by name.`;
      } catch (e) {
        status.textContent = `${errorText(e)} You can still add models by name.`;
      }
      if (done) return;
      picker.hidden = false;
      render();
      search.focus();
    })();
  });
}

/** The "Add API" dialog; resolves the new connection or null. */
function addConnection(presets) {
  return new Promise(resolve => {
    let done = false;
    const finish = value => { if (done) return; done = true; modal.close(); resolve(value); };
    const service = h('select', { id: 'cloud-service' }, ...presets.map(p => h('option', { value: p.id, text: p.name })));
    const address = h('input', { type: 'url', id: 'cloud-address', placeholder: 'https://api.example.com/v1', autocomplete: 'off', spellcheck: 'false', 'aria-describedby': 'cloud-address-hint' });
    const addressField = h('label', { class: 'field' }, h('span', { text: 'Address' }), address,
      h('p', { class: 'field-hint', id: 'cloud-address-hint', text: 'The service’s OpenAI-compatible address, usually ending in /v1.' }));
    const name = h('input', { type: 'text', maxlength: '60', autocomplete: 'off' });
    const key = h('input', { type: 'password', autocomplete: 'new-password', spellcheck: 'false', required: true, 'aria-describedby': 'cloud-key-hint' });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const submit = h('button', { class: 'btn primary', type: 'submit', text: 'Next: choose models' });
    const form = h('form', {},
      h('label', { class: 'field' }, h('span', { text: 'Service' }), service),
      addressField,
      h('label', { class: 'field' }, h('span', { text: 'Name' }), name),
      h('label', { class: 'field' }, h('span', { text: 'API key' }), key,
        h('p', { class: 'field-hint', id: 'cloud-key-hint', text: 'Kept encrypted on your server. It won’t be shown again.' })),
      error,
      h('div', { class: 'modal-actions pair' }, h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => finish(null) }), submit));
    const sync = () => {
      const preset = presets.find(p => p.id === service.value);
      addressField.hidden = !!preset?.base_url;
      name.placeholder = preset?.base_url ? preset.name : 'My API';
    };
    service.addEventListener('change', sync);
    sync();
    form.addEventListener('submit', async event => {
      event.preventDefault();
      error.textContent = '';
      const preset = presets.find(p => p.id === service.value);
      if (!preset?.base_url && !address.value.trim()) { error.textContent = 'Enter the service’s address.'; address.focus(); return; }
      if (!key.value.trim()) { error.textContent = 'Paste your API key.'; key.focus(); return; }
      submit.disabled = true; submit.textContent = 'Adding…';
      try {
        const body = { preset: service.value, name: name.value.trim() || undefined, api_key: key.value.trim() };
        if (!preset?.base_url) body.base_url = address.value.trim();
        const conn = await request('/v1/api-connections', { method: 'POST', body });
        key.value = '';
        finish(conn);
      } catch (e) { error.textContent = errorText(e); }
      finally { submit.disabled = false; submit.textContent = 'Next: choose models'; }
    });
    const modal = openModal({ title: 'Add a cloud API', content: form, onClose: () => finish(null) });
  });
}

/** Replace a connection's key; resolves true when saved. */
function replaceKey(conn) {
  return new Promise(resolve => {
    let done = false;
    const finish = value => { if (done) return; done = true; modal.close(); resolve(value); };
    const key = h('input', { type: 'password', autocomplete: 'new-password', spellcheck: 'false', required: true });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const submit = h('button', { class: 'btn primary', type: 'submit', text: 'Replace key' });
    const form = h('form', {},
      h('p', { class: 'muted small', text: `The current key ends in ${conn.key_hint || '…'}. The new key replaces it.` }),
      h('label', { class: 'field' }, h('span', { text: 'New API key' }), key), error,
      h('div', { class: 'modal-actions pair' }, h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => finish(false) }), submit));
    form.addEventListener('submit', async event => {
      event.preventDefault();
      if (!key.value.trim()) { error.textContent = 'Paste the new API key.'; key.focus(); return; }
      submit.disabled = true;
      try {
        await request(`/v1/api-connections/${conn.id}`, { method: 'PATCH', body: { api_key: key.value.trim() } });
        key.value = '';
        toast(`Key replaced for ${conn.name}`, 'info');
        finish(true);
      } catch (e) { error.textContent = errorText(e); }
      finally { submit.disabled = false; }
    });
    const modal = openModal({ title: `Replace the key for ${conn.name}`, content: form, onClose: () => finish(false) });
  });
}

/** The Cloud APIs settings section. */
export function cloudApisSection() {
  const node = h('section', { class: 'settings-section' }, h('h3', { text: 'Cloud APIs' }));
  const body = h('div', {}, h('p', { class: 'muted small', role: 'status', text: 'Loading…' }));
  node.append(body);
  let state = null;

  async function load() {
    try {
      state = await request('/v1/api-connections');
      render();
    } catch (e) {
      body.replaceChildren(h('p', { class: 'form-error', text: errorText(e) }),
        h('button', { class: 'btn', type: 'button', text: 'Try again', onclick: () => { body.replaceChildren(h('p', { class: 'muted small', text: 'Loading…' })); load(); } }));
    }
  }

  function presetName(id) { return state?.presets?.find(p => p.id === id)?.name || id; }

  function connectionRow(conn) {
    const canKey = state.keys_supported !== false;
    const usable = state.enabled !== false;
    const kept = conn.models?.length || 0;
    const service = conn.preset === 'custom' ? conn.base_url : presetName(conn.preset);
    return h('div', { class: 'cloud-connection' },
      h('div', { class: 'cloud-connection-info' },
        h('strong', { text: conn.name }),
        h('span', { class: 'muted small', text: `${service} · key ${conn.key_hint || '…'}` }),
        h('span', { class: 'muted small', text: kept ? `${plural(kept, 'model', 'models')} kept` : 'No models kept yet' })),
      h('div', { class: 'cloud-connection-actions' },
        usable && canKey ? h('button', { class: 'btn small', type: 'button', text: kept ? 'Change models' : 'Choose models', onclick: async () => { if (await chooseModels(conn)) load(); } }) : null,
        canKey ? h('button', { class: 'btn small', type: 'button', text: 'Replace key', onclick: async () => { if (await replaceKey(conn)) load(); } }) : null,
        h('button', { class: 'btn small', type: 'button', text: 'Rename', onclick: () => rename(conn) }),
        h('button', { class: 'btn small danger', type: 'button', text: 'Delete', onclick: () => remove(conn) })));
  }

  async function rename(conn) {
    const next = await promptDialog({ title: `Rename ${conn.name}`, label: 'Name', value: conn.name, maxLength: 60 });
    if (!next || next === conn.name) return;
    try {
      await request(`/v1/api-connections/${conn.id}`, { method: 'PATCH', body: { name: next } });
      modelsChanged();
      toast('Renamed', 'info');
      load();
    } catch (e) { toast(errorText(e)); }
  }

  async function remove(conn) {
    if (!await confirmDialog({ title: `Delete ${conn.name}?`, message: 'Its key and kept models are removed from Burrow. Roles that use its models will skip them.', confirmLabel: 'Delete' })) return;
    try {
      const result = await request(`/v1/api-connections/${conn.id}`, { method: 'DELETE' });
      modelsChanged();
      toast(`${conn.name} deleted`, 'info');
      showWarnings(result?.warnings);
      load();
    } catch (e) { toast(errorText(e)); }
  }

  async function add() {
    const conn = await addConnection(state.presets || []);
    if (!conn) return;
    toast(`${conn.name} added`, 'info');
    await chooseModels(conn);
    load();
  }

  function render() {
    const conns = Array.isArray(state?.connections) ? state.connections : [];
    const out = [h('p', { class: 'muted', text: 'Use your own API keys for services like OpenRouter or OpenAI. The models you keep show up in the model picker and can be used in roles. Usage is billed to your account with that service.' })];
    if (state.enabled === false) out.push(h('p', { class: 'cloud-note', role: 'note', text: 'Your admin has switched cloud APIs off on this server. Your connections are kept, but their models aren’t offered until it’s switched back on.' }));
    else if (state.keys_supported === false) out.push(h('p', { class: 'cloud-note', role: 'note', text: 'This server can’t store API keys yet. Ask your admin to set up the server’s secrets key.' }));
    if (conns.length) out.push(h('div', { class: 'cloud-connections' }, ...conns.map(connectionRow)));
    else out.push(h('p', { class: 'muted small', text: 'No cloud APIs yet.' }));
    if (state.enabled !== false && state.keys_supported !== false) out.push(h('div', { class: 'settings-row' }, h('button', { class: 'btn primary', type: 'button', text: 'Add API', onclick: add })));
    body.replaceChildren(...out);
  }

  load();
  return node;
}
