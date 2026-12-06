import { request } from './api.js';
import { h, toast, openModal } from './ui.js';

export function serverConfigurationSection() {
  const root = h('section', { class: 'stack' });
  const status = h('p', { class: 'muted small', role: 'status', text: 'Loading server configuration…' });
  const content = h('div', { class: 'stack' });
  root.append(status, content);
  let data;
  async function load() {
    try {
      data = await request('/v1/admin/settings/server');
      status.textContent = data.pending_restart ? `Saved changes are waiting. ${data.apply}` : 'Changes are saved for the next restart. Running chats keep their current configuration.';
      content.replaceChildren();
      for (const group of new Set(data.fields.map(row => row.definition.group))) {
        const section = h('details', { open: group === 'Local AI' || group === 'Instance' });
        section.append(h('summary', { text: group }));
        if (group === 'Deployment-managed') section.append(h('p', { class: 'muted small', text: data.deployment_note }));
        for (const row of data.fields.filter(row => row.definition.group === group)) {
          const f = row.definition;
          const value = f.kind === 'secret' ? (row.configured ? 'Configured · hidden' : 'Not configured') : row.value || 'Automatic / not set';
          const entry = h('div', { class: 'server-setting-row' },
            h('div', { class: 'card-row-text' }, h('strong', { text: f.label }),
              h('span', { class: 'muted small', text: value }),
              h('span', { class: 'muted small', text: row.pending ? 'Saved · restart required' : `Source: ${row.source}` })));
          if (f.editable) entry.append(h('button', { class: 'btn small', text: 'Edit', 'aria-label': `Edit ${f.label}`, onclick: () => edit(row) }));
          section.append(entry);
        }
        content.append(section);
      }
    } catch (error) {
      status.textContent = error.message;
      content.replaceChildren(h('button', { class: 'btn', text: 'Retry', onclick: load }));
    }
  }
  function edit(row) {
    const f = row.definition;
    const input = ['boolean', 'choice'].includes(f.kind)
      ? h('select', { class: 'input', 'aria-label': f.label }, ...(f.kind === 'boolean' ? ['1', '0'] : f.choices).map(value => h('option', { value, text: f.kind === 'boolean' ? (value === '1' ? 'Enabled' : 'Disabled') : value })))
      : h('input', { class: 'input', type: f.kind === 'secret' ? 'password' : f.kind === 'number' ? 'number' : 'text', autocomplete: 'off', 'aria-label': f.label });
    input.value = row.value;
    if (f.kind === 'number') { input.min = f.min; input.max = f.max; input.step = 1; }
    const key = h('input', { class: 'input', type: 'password', autocomplete: 'new-password', 'aria-label': 'API key for this address' });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const save = h('button', { class: 'btn primary', text: 'Save for restart', onclick: () => submit(input.value) });
    const reset = h('button', { class: 'btn', text: 'Use deployment default', disabled: !row.override, onclick: () => submit(null) });
    const form = h('div', { class: 'stack' }, h('label', { class: 'field' }, h('span', { text: f.label }), input));
    if (f.key === 'ENGINE_BASE_URL') form.append(h('label', { class: 'field' }, h('span', { text: 'API key for this address (empty means no key)' }), key),
      h('p', { class: 'muted small', text: 'Enter the key again when changing the address. The previous key will not be sent to the new service.' }));
    if (f.kind === 'secret') form.append(h('p', { class: 'muted small', text: 'Enter a replacement key, or leave empty and save to remove it. Saved keys are encrypted and never displayed.' }));
    if (f.key === 'HARNESS_PUBLIC_URL') form.append(h('p', { class: 'muted small', text: 'This changes generated links. Configure DNS, TLS and sign-in callbacks separately before applying it.' }));
    form.append(h('p', { class: 'muted small', text: data.apply }), error, h('div', { class: 'modal-actions pair' }, reset, save));
    const modal = openModal({ title: f.label, content: form });
    async function submit(value) {
      save.disabled = true; reset.disabled = true; error.textContent = '';
      const changes = { [f.key]: value };
      if (f.key === 'ENGINE_BASE_URL') changes.ENGINE_API_KEY = key.value;
      try {
        await request('/v1/admin/settings/server', { method: 'PUT', body: { revision: data.revision, changes } });
        modal.close(); toast('Saved · restart Burrow after active work finishes', 'info'); await load();
      } catch (e) { error.textContent = e.message; save.disabled = false; reset.disabled = !row.override; }
    }
  }
  load();
  return root;
}
