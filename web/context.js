// Chat- and project-level context: custom instructions, Claude/Codex sign-in,
// scoped artifacts and pinned knowledge, the project codebase diagram and the
// skills and connectors a project can use.
import { request, uploadFile, getToken } from './api.js';
import { h, toast, openModal, formatDate, copyText, confirmDialog, promptDialog, featureOff } from './ui.js';

const btn = (text, onclick, extra = {}) => h('button', { class: 'btn', type: 'button', text, onclick, ...extra });

// ---------- Custom instructions ----------

export function instructionsEditor({ value, max, hint, placeholder, save }) {
  const area = h('textarea', { rows: '8', maxlength: String(max), placeholder, 'aria-label': 'Instructions' });
  area.value = value || '';
  const count = h('span', { class: 'muted small' });
  const status = h('span', { class: 'muted small', role: 'status' });
  const saveBtn = h('button', { class: 'btn primary', type: 'button', text: 'Save' });
  let saved = area.value;
  const refresh = () => { count.textContent = `${area.value.length} of ${max} characters`; saveBtn.disabled = area.value === saved; };
  area.addEventListener('input', () => { status.textContent = ''; refresh(); });
  const doSave = async () => {
    saveBtn.disabled = true; status.textContent = 'Saving…';
    let ok = false;
    try { saved = area.value = await save(area.value); status.textContent = 'Saved.'; ok = true; }
    catch (error) { status.textContent = error.message || 'Could not save.'; }
    refresh();
    return ok;
  };
  saveBtn.addEventListener('click', doSave);
  refresh();
  const node = h('div', { class: 'settings-form' }, h('p', { class: 'muted small', text: hint }), area, h('div', { class: 'modal-actions' }, saveBtn, count, status));
  // Lets a sheet ask before closing over unsaved text (see confirmUnsaved).
  node.isDirty = () => area.value !== saved;
  node.save = doSave;
  return node;
}

export function instructionsSection() {
  const section = h('section', { class: 'settings-section' }, h('h3', { text: 'Custom instructions' }), h('p', { class: 'muted small', text: 'Loading…' }));
  request('/v1/me/instructions').then((v) => {
    const pick = h('select', { class: 'input', 'aria-label': 'Documents for new projects' },
      h('option', { value: 'off', text: 'None' }), h('option', { value: 'standard', text: 'Standard set' }));
    pick.value = v.new_project_documents || 'off';
    const status = h('span', { class: 'muted small', role: 'status' });
    pick.addEventListener('change', async () => {
      status.textContent = 'Saving…';
      try { await request('/v1/me/instructions', { method: 'PUT', body: { new_project_documents: pick.value } }); status.textContent = 'Saved.'; }
      catch (e) { status.textContent = e.message; }
    });
    section.replaceChildren(h('h3', { text: 'Custom instructions' }), instructionsEditor({
      value: v.instructions, max: v.max_chars || 8000,
      hint: 'Burrow follows these in every chat and project, together with any project instructions.',
      placeholder: 'For example: Answer in British English. Keep replies short unless I ask for detail.',
      save: async (text) => (await request('/v1/me/instructions', { method: 'PUT', body: { instructions: text } })).instructions,
    }),
    h('h3', { text: 'Documents for new projects' }),
    h('p', { class: 'muted small', text: `The document set a new project starts with. Standard: ${(v.standard_documents || []).map((d) => d.path).join(', ')}. Change it for each project in its settings.` }),
    h('div', { class: 'inline-form' }, pick, status));
  }).catch((e) => { section.lastChild.textContent = e.message; });
  return section;
}

/** Edit a project's document set: standard, a custom list ("path: what it holds" per line) or none. */
export function documentSetEditor({ value, save }) {
  const set = value || { mode: 'off' };
  const mode = h('select', { class: 'input', 'aria-label': 'Document set' },
    h('option', { value: 'standard', text: 'Standard set' }), h('option', { value: 'custom', text: 'Custom list' }), h('option', { value: 'off', text: 'None' }));
  mode.value = set.mode;
  const list = h('textarea', { class: 'input', rows: 6, 'aria-label': 'Documents, one per line',
    placeholder: 'docs/INDEX.md: Map of every document\ndocs/DECISIONS.md: Decisions log',
    value: (set.documents || []).map((d) => d.purpose ? `${d.path}: ${d.purpose}` : d.path).join('\n') });
  const preview = h('p', { class: 'muted small' });
  const status = h('span', { class: 'muted small', role: 'status' });
  const standard = h('ul', { class: 'small' });
  request('/v1/me/instructions').then((v) => standard.replaceChildren(...(v.standard_documents || []).map((d) => h('li', { text: `${d.path}: ${d.purpose}` })))).catch(() => {});
  const refresh = () => {
    list.hidden = mode.value !== 'custom';
    standard.hidden = mode.value !== 'standard';
    preview.textContent = mode.value === 'off'
      ? 'Burrow manages no documents in this project. Use this when the project’s instructions already define its documents.'
      : 'Chats in this project create these documents when missing and keep them current. Other projects are not affected.';
  };
  mode.addEventListener('change', refresh);
  const saveBtn = h('button', { class: 'btn primary', type: 'button', text: 'Save documents', onclick: async () => {
    const documents = mode.value === 'custom' ? list.value.split('\n').map((l) => l.trim()).filter(Boolean).map((l) => {
      const i = l.indexOf(':');
      return i > 0 ? { path: l.slice(0, i).trim(), purpose: l.slice(i + 1).trim() } : { path: l, purpose: '' };
    }) : [];
    status.textContent = 'Saving…';
    try { await save({ mode: mode.value, documents }); status.textContent = 'Saved.'; }
    catch (e) { status.textContent = e.message; }
  } });
  refresh();
  return h('div', { class: 'settings-form' }, mode, preview, standard, list, h('div', { class: 'modal-actions' }, saveBtn, status));
}

export function openProjectInstructions(project, onSaved) {
  let current = project;
  openModal({ title: `Instructions · ${project.name}`, content: instructionsEditor({
    value: project.instructions, max: 8000,
    hint: 'Burrow follows these in every chat in this project, after your own custom instructions.',
    placeholder: 'For example: This is a Rust 2024 workspace. Run cargo test before saying a change is done.',
    save: async (text) => {
      current = await request(`/v1/projects/${current.id}`, { method: 'PATCH', body: { expected_revision: current.revision, instructions: text } });
      onSaved?.(current);
      return current.instructions;
    },
  }) });
}

// ---------- Subscriptions (Claude Code, Codex, Kimi, ...) ----------

const PROVIDER_NAMES = { claude: 'Claude', codex: 'Codex', kimi: 'Kimi' };
const providerName = (p) => PROVIDER_NAMES[String(p).split('.')[0]] || p;

export function codingAgentsSection() {
  const list = h('div', {}, h('p', { class: 'muted small', text: 'Checking your workspace…' }));
  const section = h('section', { class: 'settings-section' }, h('h3', { text: 'Add your subscription' }),
    h('p', { class: 'muted small', text: 'Use the plan you already pay for in chats, roles and projects. You sign in on the provider’s website from your private workspace; Burrow never sees your password, and the sign-in stays in your workspace.' }),
    list,
    h('p', { class: 'muted small', text: 'More than one account? Add another and sign it in. In a role or the model picker, “Claude (any of your accounts)” tries each account in turn when one is out of usage; “Claude · work” uses only that account.' }));
  const status = (p) => !p.installed ? 'not installed' : p.signed_in ? 'signed in' : p.login?.active ? 'sign-in in progress' : 'not signed in';
  const row = (p) => h('div', { class: 'settings-row' },
    h('span', { class: 'label' }, h('strong', { text: p.account && p.account !== 'main' ? p.account : 'Main account' }), h('span', { class: 'muted small', text: ` · ${status(p)}` })),
    h('span', { class: 'settings-row-actions' },
      !p.installed && p.installable && (!p.account || p.account === 'main') ? btn('Install', (e) => install(p, e.currentTarget), { class: 'btn primary' }) : '',
      p.installed ? btn(p.signed_in ? 'Manage' : 'Sign in', () => openProviderSignIn(p.id || p.provider, () => load(), p.name)) : '',
      p.account && p.account !== 'main' ? btn('Remove', () => remove(p)) : ''));
  const install = async (p, button) => {
    if (!await confirmDialog({ title: `Install ${p.name || providerName(p.provider)}?`, message: `This installs ${providerName(p.provider)}’s official command-line app from npm into your private workspace. It takes a minute or two.`, confirmLabel: 'Install', danger: false })) return;
    button.disabled = true; button.textContent = 'Installing…';
    try { await request(`/v1/providers/${p.provider}/install`, { method: 'POST' }); toast('Installed', 'info'); } catch (e) { toast(e.message); }
    load();
  };
  const remove = async (p) => {
    if (!await confirmDialog({ title: `Remove ${p.name}?`, message: 'This signs the account out of your workspace and removes it. Roles that name it will stop using it.', confirmLabel: 'Remove' })) return;
    try { await request(`/v1/providers/${p.id}`, { method: 'DELETE' }); } catch (e) { toast(e.message); }
    load();
  };
  const addAccount = async (provider) => {
    const label = await promptDialog({ title: `Add another ${providerName(provider)} account`, label: 'A short name, such as work or personal (lowercase letters, digits and _)', placeholder: 'work', maxLength: 20, confirmLabel: 'Add and sign in' });
    if (!label) return;
    try {
      const acct = await request(`/v1/providers/${provider}/accounts`, { method: 'POST', body: { label: label.toLowerCase() } });
      openProviderSignIn(acct.id, () => load(), acct.name);
    } catch (e) { toast(e.message); }
    load();
  };
  const render = (accounts) => {
    const groups = new Map();
    for (const p of accounts) { if (!groups.has(p.provider)) groups.set(p.provider, []); groups.get(p.provider).push(p); }
    list.replaceChildren(...[...groups].map(([provider, items]) => {
      const main = items[0];
      return h('div', { class: 'subscription-group' },
        h('h4', {}, providerName(provider), main?.plan ? h('span', { class: 'muted small', text: ` · ${main.plan}` }) : ''),
        ...items.map(row),
        main?.installed ? h('div', { class: 'modal-actions' }, btn('Add another account', () => addAccount(provider))) : '');
    }));
  };
  const load = () => request('/v1/providers').then((v) => render(v.data || [])).catch((e) => {
    // Switched off on this server: say so plainly instead of offering a Retry that can't help.
    if (featureOff(e)) list.replaceChildren(h('p', { class: 'muted small', text: 'Not available on this server.' }));
    else list.replaceChildren(h('p', { role: 'alert', text: e.message }), btn('Retry', load));
  });
  load();
  return section;
}

export function openProviderSignIn(name, onChanged, title = '') {
  const account = getToken();
  let closed = false, timer = 0, busy = false;
  const body = h('div', { class: 'provider-signin' });
  const modal = openModal({ title: title || providerName(name), content: body, onClose: () => { closed = true; clearTimeout(timer); onChanged?.(); } });
  const alive = () => !closed && account === getToken();
  // Requests run one at a time. An action that arrives while a status check is
  // in flight waits for it instead of being dropped. Returns true on success.
  let queue = Promise.resolve();
  let polling = false;
  const call = (path, options) => {
    const run = queue.then(async () => {
      busy = true;
      try { const status = await request(`/v1/providers/${name}${path}`, options); if (alive()) render(status); return true; }
      catch (e) {
        if (alive()) {
          toast(e.message);
          // Keep checking while a sign-in is running, so one failed request
          // does not freeze the sheet on "Signing in…".
          if (polling) { clearTimeout(timer); timer = setTimeout(() => { if (alive()) call(''); }, 4000); }
        }
        return false;
      }
      finally { busy = false; }
    });
    queue = run.catch(() => {});
    return run;
  };

  // Built once. Polling only updates text and links, so typing in the code box
  // is never interrupted.
  const statusEl = h('p', { class: 'provider-status' });
  const detailEl = h('pre', { class: 'workspace-code' });
  const detailBox = h('details', { class: 'provider-detail' }, h('summary', { text: 'Technical details' }), detailEl);
  const linkEl = h('a', { target: '_blank', rel: 'noopener noreferrer', class: 'btn primary', text: 'Open sign-in page' });
  const waitingEl = h('p', { class: 'muted', text: 'Waiting for the sign-in link…' });
  const copyLink = btn('Copy link', () => { if (linkEl.href) copyText(linkEl.href); });
  const linkRow = h('div', { class: 'provider-actions' }, linkEl, copyLink);
  const codeValue = h('strong', { class: 'mono' });
  const codeRow = h('p', { class: 'provider-code' }, 'Code to enter: ', codeValue, ' ', btn('Copy', () => copyText(codeValue.textContent)));
  const input = h('input', { type: 'text', class: 'provider-code-input', placeholder: 'Paste the code from the website', autocomplete: 'off', spellcheck: 'false', 'aria-label': 'Code from the website' });
  const send = h('form', { class: 'provider-code-form' }, input, h('button', { class: 'btn primary', type: 'submit', text: 'Send code' }));
  const sendButton = send.querySelector('button');
  send.addEventListener('submit', async (e) => {
    e.preventDefault();
    const text = input.value; if (!text.trim()) return;
    sendButton.disabled = true; sendButton.textContent = 'Sending…';
    const ok = await call('/login/input', { method: 'POST', body: { text } });
    sendButton.disabled = false; sendButton.textContent = 'Send code';
    // Keep the code in the box if sending failed, so it can be sent again.
    if (ok) { input.value = ''; toast('Code sent', 'info'); } else input.focus();
  });
  const screenEl = h('pre', { class: 'workspace-code' });
  const keys = h('div', { class: 'modal-actions' }, ...[['↑', 'up'], ['↓', 'down'], ['Enter', 'enter'], ['Esc', 'escape']].map(([t, key]) => btn(t, () => call('/login/input', { method: 'POST', body: { key } }), { 'aria-label': key })));
  const loginEl = h('div', { class: 'provider-login' },
    h('h3', { text: '1. Approve on the website' }), waitingEl, linkRow, codeRow,
    h('h3', { text: '2. Paste the code, if the website shows one' }), send,
    h('details', { class: 'provider-detail' }, h('summary', { text: 'Sign-in screen' }), screenEl, keys),
    h('div', { class: 'modal-actions' }, btn('Cancel sign-in', () => call('/login', { method: 'DELETE' }))));
  const idleActions = h('div', { class: 'modal-actions' });

  function render(s) {
    clearTimeout(timer);
    const login = s.login?.active ? s.login : null;
    polling = !!login;
    statusEl.textContent = `${!s.installed ? 'Not installed' : s.signed_in ? 'Signed in' : login ? 'Signing in…' : 'Not signed in'}${s.version ? ` · ${s.version}` : ''}`;
    detailEl.textContent = s.detail || '';
    detailBox.hidden = !s.detail;
    if (login) {
      const url = login.urls[0] || '';
      waitingEl.hidden = !!url;
      linkRow.hidden = !url;
      if (url && linkEl.getAttribute('href') !== url) linkEl.setAttribute('href', url);
      codeRow.hidden = !login.code;
      if (login.code) codeValue.textContent = login.code;
      screenEl.textContent = login.screen || '(empty)';
      timer = setTimeout(() => { if (alive()) call(''); }, 2000);
    } else if (s.installed) {
      idleActions.replaceChildren(
        btn(s.signed_in ? 'Sign in with another account' : 'Sign in', () => call('/login', { method: 'POST' }), { class: 'btn primary' }),
        s.signed_in ? btn('Sign out', async () => { if (await confirmDialog({ title: `Sign out of ${providerName(name)}?`, message: 'Projects cannot use it until you sign in again.', confirmLabel: 'Sign out' })) call('/logout', { method: 'POST' }); }, { class: 'btn danger' }) : '');
    }
    const want = [statusEl, ...(login ? [loginEl] : s.installed ? [idleActions] : []), detailBox];
    if (want.length !== body.children.length || want.some((n, i) => body.children[i] !== n)) {
      body.replaceChildren(...want);
      if (login && !input.value) input.focus();
    }
  }
  body.textContent = 'Checking your workspace…';
  call('');
  return modal;
}

// ---------- Scoped artifacts ----------

const scopeQuery = (scope) => (scope.conversationId ? { conversation_id: scope.conversationId } : { project_id: scope.projectId });

export function openScopedArtifacts(scope, { onOpenArtifact } = {}) {
  const noun = scope.conversationId ? 'chat' : 'project';
  const body = h('div');
  const modal = openModal({ title: `${noun === 'chat' ? 'Chat' : 'Project'} artifacts`, content: body });
  renderScopedArtifacts(body, scope, { onOpenArtifact: async id => { modal.close(); await onOpenArtifact?.(id); } });
}

const KIND_LABEL = { whiteboard: 'Whiteboard', sheet: 'Sheet', dashboard: 'Dashboard', document: 'Document' };

/** Artifacts for one chat or project, rendered into any container (inspector, project tab). */
export function renderScopedArtifacts(body, scope, { onOpenArtifact } = {}) {
  const noun = scope.conversationId ? 'chat' : 'project';
  body.replaceChildren();
  const kind = h('select', { 'aria-label': 'Kind' }, ...['whiteboard', 'sheet', 'dashboard'].map((k) => h('option', { value: k, text: KIND_LABEL[k] })));
  const title = h('input', { type: 'text', placeholder: 'Title for a new artifact', maxlength: '200', 'aria-label': 'Title' });
  const form = h('form', { class: 'inline-form' }, title, kind, h('button', { class: 'btn primary', type: 'submit', text: 'Create' }));
  const list = h('div', { class: 'card-list' }, h('p', { class: 'muted', text: 'Loading…' }));
  body.append(h('p', { class: 'muted small', text: noun === 'chat' ? 'Artifacts made in this chat, by you or Burrow.' : 'Artifacts made in this project or any of its chats.' }), form, list);
  const open = async (id) => { await onOpenArtifact?.(id); };
  form.addEventListener('submit', async (e) => {
    e.preventDefault();
    if (!title.value.trim()) { title.focus(); return; }
    try {
      const r = await request('/v1/artifacts', { method: 'POST', body: { kind: kind.value, title: title.value.trim(), ...scopeQuery(scope) } });
      open(r.artifact.id);
    } catch (error) { toast(error.message); }
  });
  request('/v1/artifacts', { query: scopeQuery(scope) }).then((v) => {
    const rows = (v.data || []).map((a) => h('button', { class: 'card-row', type: 'button', onclick: () => open(a.id) },
      h('span', { class: 'card-row-title', text: a.title || 'Untitled' }), h('span', { class: 'card-row-sub', text: `${KIND_LABEL[a.kind] || a.kind} · updated ${formatDate(a.updated_at)}` })));
    list.replaceChildren(...(rows.length ? rows : [h('p', { class: 'muted empty-line', text: `No artifacts in this ${noun} yet. Ask Burrow to make a sheet, board or dashboard, or create one above.` })]));
  }).catch((e) => { list.replaceChildren(h('p', { role: 'alert', text: e.message })); });
}

// ---------- Pinned knowledge ----------

export function openContextKnowledge(scope) {
  const noun = scope.conversationId ? 'chat' : 'project';
  const body = h('div');
  openModal({ title: `${noun === 'chat' ? 'Chat' : 'Project'} knowledge`, content: body, wide: true });
  renderContextKnowledge(body, scope);
}

/** Pinned knowledge for one chat or project, rendered into any container. */
export function renderContextKnowledge(body, scope) {
  const noun = scope.conversationId ? 'chat' : 'project';
  const base = scope.conversationId ? `/v1/conversations/${scope.conversationId}/knowledge` : `/v1/projects/${scope.projectId}/knowledge`;
  body.replaceChildren();
  const pinsEl = h('div');
  const status = h('p', { class: 'muted small', role: 'status' });
  const picker = h('div');
  const upload = h('input', { type: 'file', multiple: true, hidden: true });
  body.append(
    h('p', { class: 'muted small', text: noun === 'chat' ? 'Burrow searches these for every reply in this chat.' : 'Burrow searches these for every reply in every chat in this project.' }),
    pinsEl, status,
    h('div', { class: 'modal-actions' }, btn('Upload a document', () => upload.click()), upload),
    // Your whole library (every project's knowledge), so it stays folded until asked for.
    h('details', { class: 'library-picker' },
      h('summary', { text: 'Pin something from your library' }),
      h('p', { class: 'muted small', text: `Everything in your library, from all your projects. Nothing here is used by this ${noun} until you pin it.` }),
      picker),
  );
  let pinned = new Set();
  const render = (pins) => {
    pinned = new Set(pins.map((p) => p.ref_id));
    pinsEl.replaceChildren(...(pins.length ? pins.map((p) => h('div', { class: 'settings-row' },
      h('span', { class: 'label', text: `${p.name || 'Unavailable'} · ${p.type === 'file' ? 'Document' : 'Knowledge base'}${p.type === 'file' && p.status && p.status !== 'ready' ? ` · ${p.status}` : ''}` }),
      btn('Remove', async () => { try { await request(`${base}/${p.id}`, { method: 'DELETE' }); load(); } catch (e) { toast(e.message); } }),
    )) : [h('p', { class: 'muted', text: 'Nothing pinned yet.' })]));
    renderPicker();
  };
  const pin = async (type, id) => {
    try { render((await request(base, { method: 'POST', body: { type, id } })).data || []); status.textContent = ''; }
    catch (e) { status.textContent = e.message; }
  };
  let library = { files: [], kbs: [] };
  const renderPicker = () => {
    const row = (type, id, label) => h('div', { class: 'settings-row' }, h('span', { class: 'label', text: label }),
      pinned.has(id) ? h('span', { class: 'muted small', text: 'Pinned' }) : btn('Pin', () => pin(type, id)));
    picker.replaceChildren(
      h('h4', { text: 'Knowledge bases' }), ...(library.kbs.length ? library.kbs.map((k) => row('knowledge', k.id, `${k.name} · ${k.file_count} files`)) : [h('p', { class: 'muted small', text: 'None yet.' })]),
      h('h4', { text: 'Documents' }), ...(library.files.length ? library.files.map((f) => row('file', f.id, f.name)) : [h('p', { class: 'muted small', text: 'None yet.' })]),
    );
  };
  const load = () => request(base).then((v) => render(v.data || [])).catch((e) => { pinsEl.replaceChildren(h('p', { role: 'alert', text: e.message })); });
  upload.addEventListener('change', async () => {
    for (const file of upload.files) {
      status.textContent = `Uploading ${file.name}…`;
      try { const f = await uploadFile(file); await pin('file', f.id); library.files.unshift(f); }
      catch (e) { status.textContent = `${file.name}: ${e.message}`; }
    }
    upload.value = '';
    if (status.textContent.startsWith('Uploading')) status.textContent = '';
    renderPicker();
  });
  Promise.all([request('/v1/files', { query: { kind: 'document' } }), request('/v1/knowledge')])
    .then(([f, k]) => { library = { files: f.data || [], kbs: k.data || [] }; renderPicker(); })
    .catch((e) => { picker.replaceChildren(h('p', { role: 'alert', text: e.message })); });
  load();
}

// ---------- Skills and connectors ----------

export function openProjectIntegrations(project) {
  const body = h('div');
  openModal({ title: `Skills & connectors · ${project.name}`, content: body });
  renderProjectIntegrations(body, project);
}

export function renderProjectIntegrations(body, project) {
  body.replaceChildren(h('p', { class: 'muted', text: 'Loading…' }));
  const badge = (scope) => h('span', { class: 'muted small', text: scope === 'project' ? 'This project' : 'All projects' });
  request(`/v1/projects/${project.id}/integrations`).then((v) => {
    body.replaceChildren(
      h('h3', { text: 'Skills' }),
      ...(v.skills.length ? v.skills.map((s) => h('div', { class: 'settings-row' }, h('span', { class: 'label', text: s.name, title: s.description }), badge(s.scope))) : [h('p', { class: 'muted', text: 'No skills available.' })]),
      h('h3', { text: 'Connectors' }),
      ...(v.connectors.length ? v.connectors.map((c) => h('div', { class: 'settings-row' },
        h('span', { class: 'label', text: `${c.name} · ${c.tool_count} tools${c.last_error ? ' · needs attention' : ''}` }), badge(c.scope))) : [h('p', { class: 'muted', text: 'No connectors available.' })]),
      h('p', { class: 'muted small', text: 'Change which projects can use a skill or connector from Memory and Integrations.' }),
    );
  }).catch((e) => { body.replaceChildren(h('p', { role: 'alert', text: e.message })); });
}

// ---------- Codebase diagram ----------

const LANG_COLORS = { rust: '#cc5c33', swift: '#f2733f', python: '#3873b3', typescript: '#d9b31a', javascript: '#d9b31a', go: '#009ebf', c: '#6666b3', cpp: '#6666b3', sql: '#738c59' };

export function layoutGraph(graph) {
  const key = (path, depth) => { const parts = path.split('/').slice(0, -1); return parts.length ? parts.slice(0, depth).join('/') : '(root)'; };
  const group = (depth) => { const m = new Map(); for (const f of graph.files) { const k = key(f.path, depth); if (!m.has(k)) m.set(k, []); m.get(k).push(f.path); } return m; };
  let depth = 1, groups = group(1);
  while (groups.size < 4 && depth < 4 && graph.files.length > 20) { const deeper = group(depth + 1); if (deeper.size === groups.size) break; depth++; groups = deeper; }
  const ordered = [...groups].sort((a, b) => b[1].length - a[1].length || a[0].localeCompare(b[0]));
  const spacing = 9, radii = ordered.map(([, files]) => spacing * Math.sqrt(files.length) + 18);
  const rowWidth = Math.max(Math.sqrt(radii.reduce((s, r) => s + (r * 2 + 40) ** 2, 0)) * 1.3, (radii[0] || 0) * 2 + 40);
  const clusters = [], points = new Map();
  let x = 0, y = 30, rowHeight = 0, width = 0;
  ordered.forEach(([name, files], i) => {
    const r = radii[i], d = r * 2 + 40;
    if (x + d > rowWidth && x > 0) { x = 0; y += rowHeight; rowHeight = 0; }
    const cx = x + d / 2, cy = y + d / 2;
    clusters.push({ name, cx, cy, r });
    files.sort().forEach((p, j) => { const a = j * 2.399963, dist = spacing * Math.sqrt(j + 0.5); points.set(p, { x: cx + Math.cos(a) * dist, y: cy + Math.sin(a) * dist }); });
    x += d; rowHeight = Math.max(rowHeight, d + 24); width = Math.max(width, x);
  });
  return { clusters, points, width, height: y + rowHeight };
}

export function showCodeGraph(project, map) {
  // The server reports when coding tools (which run the scan) are switched off.
  const runtimeOff = project.kind === 'sandbox' && project.execution && project.execution.state !== 'ready';
  let canScan = project.kind === 'sandbox' && project.access?.role !== 'member' && !project.archived && !runtimeOff;
  const body = h('div', { class: 'codegraph' });
  const modal = openModal({ title: `Codebase · ${project.name}`, content: body, wide: true, page: true });
  const features = (map?.nodes || []).filter((n) => n.kind !== 'file' && n.path);
  let graph = null, layout = null, scale = 1, ox = 0, oy = 0, selected = null, lit = new Set();
  const canvas = h('canvas', { class: 'codegraph-canvas', role: 'img', tabindex: '0' });
  const info = h('div', { class: 'muted small', role: 'status' });
  const featureSelect = h('select', { 'aria-label': 'Highlight a feature' }, h('option', { value: '', text: 'No highlight' }), ...features.map((n) => h('option', { value: n.id, text: n.label })));
  const scanBtn = btn('Scan project', () => scan());
  const toolbar = h('div', { class: 'modal-actions' }, canScan ? scanBtn : '', features.length ? featureSelect : '', btn('Reset view', () => { scale = 1; ox = oy = 0; draw(); }));
  const listEl = h('details', {}, h('summary', { text: 'File list' }));
  body.append(toolbar, info, canvas, listEl);
  featureSelect.addEventListener('change', () => {
    const node = features.find((n) => n.id === featureSelect.value);
    const folder = node ? (node.path.endsWith('/') ? node.path : `${node.path}/`) : null;
    lit = new Set(node && graph ? graph.files.map((f) => f.path).filter((p) => p === node.path || p.startsWith(folder)) : []);
    draw();
  });
  const fit = () => { const w = canvas.clientWidth, hgt = canvas.clientHeight; return Math.min(w / Math.max(layout.width, 1), hgt / Math.max(layout.height, 1)) * 0.92; };
  const origin = () => { const k = fit() * scale; return { k, x: (canvas.clientWidth - layout.width * k) / 2 + ox, y: (canvas.clientHeight - layout.height * k) / 2 + oy }; };
  function draw() {
    if (!layout) return;
    const dpr = window.devicePixelRatio || 1;
    canvas.width = canvas.clientWidth * dpr; canvas.height = canvas.clientHeight * dpr;
    const ctx = canvas.getContext('2d');
    const style = getComputedStyle(document.body);
    const fg = style.color || '#222', accent = style.getPropertyValue('--accent').trim() || '#013E37';
    const { k, x, y } = origin();
    ctx.setTransform(dpr * k, 0, 0, dpr * k, dpr * x, dpr * y);
    ctx.clearRect(-x / k, -y / k, canvas.width / k, canvas.height / k);
    for (const c of layout.clusters) { ctx.beginPath(); ctx.arc(c.cx, c.cy, c.r, 0, Math.PI * 2); ctx.globalAlpha = 0.06; ctx.fillStyle = accent; ctx.fill(); ctx.globalAlpha = 0.25; ctx.lineWidth = 1 / k; ctx.strokeStyle = accent; ctx.stroke(); }
    const dim = lit.size || selected;
    for (const hot of [false, true]) {
      ctx.beginPath();
      for (const e of graph.edges) {
        const a = layout.points.get(e.from), b = layout.points.get(e.to); if (!a || !b) continue;
        const isHot = selected === e.from || selected === e.to || (lit.has(e.from) && lit.has(e.to));
        if (isHot !== hot) continue; ctx.moveTo(a.x, a.y); ctx.lineTo(b.x, b.y);
      }
      ctx.globalAlpha = hot ? 0.9 : dim ? 0.08 : 0.2; ctx.strokeStyle = hot ? accent : fg; ctx.lineWidth = (hot ? 1.4 : 0.6) / k; ctx.stroke();
    }
    const dot = Math.max(3, 5 / k);
    for (const f of graph.files) {
      const p = layout.points.get(f.path); if (!p) continue;
      const size = dot * (selected === f.path ? 2.2 : lit.has(f.path) ? 1.6 : 1);
      ctx.globalAlpha = dim && !lit.has(f.path) && selected !== f.path ? 0.25 : 1;
      ctx.fillStyle = LANG_COLORS[f.lang] || accent; ctx.beginPath(); ctx.arc(p.x, p.y, size / 2, 0, Math.PI * 2); ctx.fill();
    }
    ctx.globalAlpha = 1; ctx.fillStyle = fg; ctx.textAlign = 'center'; ctx.font = `600 ${Math.max(11, 13 / k)}px system-ui, sans-serif`;
    for (const c of layout.clusters) ctx.fillText(c.name, c.cx, c.cy - c.r - 8 / k);
  }
  function describe(path) {
    if (!path) { info.textContent = `${graph.files.length} files · ${graph.edges.length} imports${graph.truncated ? ' · large project, only the first files were drawn' : ''}. Scroll to zoom, drag to move, click a dot for details.`; return; }
    const f = graph.files.find((x) => x.path === path);
    const owners = (map?.nodes || []).filter((n) => n.kind !== 'file' && n.path && path.startsWith(n.path)).map((n) => n.label);
    info.textContent = `${path} · ${f?.lang} · ${f?.lines} lines · imports ${graph.edges.filter((e) => e.from === path).length} · imported by ${graph.edges.filter((e) => e.to === path).length}${owners.length ? ` · part of ${owners.join(', ')}` : ''}`;
  }
  let drag = null;
  canvas.addEventListener('wheel', (e) => { if (!layout) return; e.preventDefault(); const factor = Math.exp(-e.deltaY * 0.0015); const r = canvas.getBoundingClientRect(); const mx = e.clientX - r.left, my = e.clientY - r.top; const before = origin(); const gx = (mx - before.x) / before.k, gy = (my - before.y) / before.k; scale = Math.min(12, Math.max(0.4, scale * factor)); const after = origin(); ox += mx - (after.x + gx * after.k); oy += my - (after.y + gy * after.k); draw(); }, { passive: false });
  canvas.addEventListener('pointerdown', (e) => { drag = { x: e.clientX, y: e.clientY, ox, oy, moved: false }; canvas.setPointerCapture(e.pointerId); });
  canvas.addEventListener('pointermove', (e) => { if (!drag) return; const dx = e.clientX - drag.x, dy = e.clientY - drag.y; if (Math.abs(dx) + Math.abs(dy) > 4) drag.moved = true; ox = drag.ox + dx; oy = drag.oy + dy; if (drag.moved) draw(); });
  canvas.addEventListener('pointerup', (e) => {
    const wasDrag = drag?.moved; drag = null; if (wasDrag || !layout) return;
    const r = canvas.getBoundingClientRect(), { k, x, y } = origin();
    const gx = (e.clientX - r.left - x) / k, gy = (e.clientY - r.top - y) / k;
    let best = null, bestD = 14 / k;
    for (const [p, pt] of layout.points) { const d = Math.hypot(pt.x - gx, pt.y - gy); if (d < bestD) { best = p; bestD = d; } }
    selected = best; describe(best); draw();
  });
  new ResizeObserver(() => draw()).observe(canvas);
  function apply(v) {
    graph = v.graph; layout = graph ? layoutGraph(graph) : null; selected = null;
    if (!graph) {
      canvas.hidden = true; listEl.hidden = true;
      info.textContent = canScan ? 'No diagram yet. Scan the project to draw its folders, files and imports.' : runtimeOff ? 'No diagram yet. Scanning is not available on this server.' : project.kind === 'sandbox' ? 'Only the project owner can scan its workspace.' : 'Diagrams are available for projects in your private workspace.';
      return;
    }
    canvas.hidden = false; listEl.hidden = false;
    canvas.setAttribute('aria-label', `Diagram of ${graph.files.length} files in ${layout.clusters.length} folders. Use the file list for details.`);
    scanBtn.textContent = 'Scan again';
    describe(null);
    if (v.scanned_at) info.append(` Scanned ${formatDate(v.scanned_at)}.`);
    const byFolder = new Map();
    for (const f of graph.files) { const folder = f.path.includes('/') ? f.path.slice(0, f.path.lastIndexOf('/')) : '(root)'; if (!byFolder.has(folder)) byFolder.set(folder, []); byFolder.get(folder).push(f); }
    listEl.replaceChildren(h('summary', { text: 'File list' }), ...[...byFolder].sort((a, b) => a[0].localeCompare(b[0])).map(([folder, files]) =>
      h('details', {}, h('summary', { text: `${folder} (${files.length})` }), h('ul', {}, ...files.map((f) => h('li', { class: 'small', text: `${f.path.split('/').pop()} · ${f.lang} · ${f.lines} lines` }))))));
    draw();
  }
  async function scan() {
    scanBtn.disabled = true; info.textContent = 'Scanning the workspace. This can take up to a minute…';
    try { apply(await request(`/v1/projects/${project.id}/scan`, { method: 'POST' })); }
    catch (e) {
      if (featureOff(e)) { canScan = false; scanBtn.remove(); info.textContent = 'Scanning is not available on this server.'; }
      else info.textContent = e.message;
    }
    finally { scanBtn.disabled = false; }
  }
  info.textContent = 'Loading…';
  request(`/v1/projects/${project.id}/codegraph`).then(apply).catch((e) => { info.textContent = e.message; });
  return modal;
}
