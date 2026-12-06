// Projects: the library list, the routed project page (Chats | Artifacts |
// Knowledge | Goals | Map) and the Project settings sheet.
import { openPlan } from './lifeos.js';
import { chatRunBadge, subscribeRunStatus, updateRunBadges } from './chat-run-status.js';
import { projectGitHub } from './github.js';
import { projectCredentials } from './credentials.js';
import { infrastructureKinds, infrastructureLinks, infrastructureDiagram } from './infrastructure.js';
import { request, getToken } from './api.js';
import { h, openModal, confirmDialog, confirmUnsaved, toast, segmented, icon, iconButton, emptyState, mountView, formatDate, readableValue } from './ui.js';
import { instructionsEditor, documentSetEditor, renderScopedArtifacts, renderContextKnowledge, showCodeGraph, renderProjectIntegrations } from './context.js';

const button = (text, onclick, disabled = false, cls = 'btn') => h('button', { class: cls, type: 'button', text, onclick, disabled });
const field = (label, input) => h('label', { class: 'field' }, h('span', { text: label }), input);
const input = (value = '', max = 120) => h('input', { value, maxlength: max, required: true });
const select = (values, value) => {
  const node = h('select', {}, values.map(([id, label]) => h('option', { value: id, text: label })));
  node.value = value;
  return node;
};
const connectionNames = { contains: 'Includes feature', implements: 'Implements', depends_on: 'Depends on', tests: 'Tests', ...infrastructureLinks };
const isMember = project => project?.access?.role === 'member';
// Map records carry a basis (who said so) and a freshness (how current it is).
const basisNames = { declared: 'Added by you', inferred: 'Inferred · needs checking', observed: 'Seen in the project files' };
const freshnessNames = { observed: 'Checked against the files', stale: 'May be out of date', partial: 'Partly checked against the files', unknown: 'Not checked against the files yet', unobserved: 'Not checked against the files yet' };
const humanize = value => String(value || '').replaceAll('_', ' ').replace(/^./, c => c.toUpperCase());
const basisText = basis => basisNames[basis] || humanize(basis);
const freshnessText = freshness => freshnessNames[freshness] || (freshness && freshness !== 'declared' ? humanize(freshness) : '');
const recordText = item => [basisText(item.basis), item.freshness !== item.basis ? freshnessText(item.freshness) : ''].filter(Boolean).join(' · ');
const isoDate = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/;
const readableDates = value => {
  if (typeof value === 'string' && isoDate.test(value)) return formatDate(value.replace(/(\.\d{3})\d+/, '$1'));
  if (Array.isArray(value)) return value.map(readableDates);
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, readableDates(v)]));
  return value;
};
const errorNode = e => h('p', { class: 'form-error', role: 'alert', text: e?.message || String(e) });

export function projectStatus(project) {
  if (project.archived) return { label: 'Archived', tone: 'muted', detail: 'Archived · Your chats and files are kept.' };
  if (isMember(project)) return { label: 'Shared with you', tone: 'info', detail: 'Shared project. You can read and reply in the chats shared with you.' };
  if (project.execution?.state === 'ready') return { label: 'Ready', tone: 'ok', detail: 'Ready to work' };
  const reason = project.execution?.reason;
  return { label: 'Plan & chat only', tone: 'warn', detail: !reason ? 'Coding is currently unavailable. You can still plan and chat.'
    : /not enabled/i.test(reason) ? 'Coding tools aren’t available on this server. You can still plan and chat.' : reason };
}

// ---------- Library list (#/chats/projects) ----------

export function renderProjectsLibrary(container, { onCreate } = {}) {
  const account = getToken();
  let archived = false, turn = 0;
  const rows = h('div', { class: 'card-list' });
  const notice = h('div', { role: 'status' });
  const toggle = h('label', { class: 'switch-inline' }, h('input', { type: 'checkbox', role: 'switch', onchange: e => { archived = e.target.checked; load(); } }), h('span', { text: 'Show archived' }));
  container.replaceChildren(h('div', { class: 'page-toolbar' }, h('p', { class: 'muted', text: 'Keep chats, files, knowledge and a feature map together.' }), toggle), notice, rows);
  async function load(before) {
    const mine = ++turn;
    if (!before) { rows.replaceChildren(); notice.textContent = 'Loading projects…'; }
    try {
      const v = await request('/v1/projects', { query: { archived, limit: 50, ...(before ? { before } : {}) } });
      if (mine !== turn || account !== getToken()) return;
      notice.replaceChildren();
      for (const p of v.data || []) {
        const status = projectStatus(p);
        rows.append(h('a', { class: 'card-row', href: `#/chats/project/${encodeURIComponent(p.id)}` },
          h('span', { class: 'card-row-icon' }, icon('folder', 20)),
          h('span', { class: 'card-row-text' }, h('span', { class: 'card-row-title', text: p.name }), h('span', { class: 'card-row-sub', text: p.kind === 'agent' ? 'Connected workspace' : isMember(p) ? 'Shared with you' : 'Private project' })),
          h('span', { class: `status-chip tone-${status.tone}`, text: status.label })));
      }
      if (!rows.children.length) notice.replaceChildren(archived ? h('p', { class: 'muted pad', text: 'No archived projects.' })
        : emptyState({ icon: 'folder', title: 'No projects yet', text: 'A project keeps related chats, files and instructions together.', action: button('New project', () => onCreate?.(), false, 'btn primary') }));
      if (v.next_before) { const more = button('Load more', async () => { more.disabled = true; await load(v.next_before); more.remove(); }); notice.append(more); }
    } catch (e) { if (mine === turn) notice.replaceChildren(errorNode(e), button('Try again', () => load(before))); }
  }
  load();
}

// ---------- Create (sheet) ----------

export function openCreateProject({ onCreated } = {}) {
  let busy = false, dirty = false;
  const name = input('', 200), source = select([['sandbox', 'New private project'], ['agent', 'Existing connected workspace']], 'sandbox');
  const agents = select([['', 'Choose a workspace']], ''), agentField = field('Workspace', agents), notice = h('div');
  agentField.hidden = true;
  const info = h('p', { class: 'muted small', text: 'Your project gets its own folder on the server.' });
  source.addEventListener('change', () => { agentField.hidden = source.value !== 'agent'; info.hidden = source.value === 'agent'; agents.required = source.value === 'agent'; });
  const save = h('button', { class: 'btn primary', text: 'Create project', type: 'submit' });
  const form = h('form', { class: 'sheet-form' }, field('Project name', name), field('Location', source), agentField, info, notice,
    h('div', { class: 'modal-actions pair' }, button('Cancel', () => modal.close()), save));
  form.addEventListener('input', () => { dirty = true; });
  const modal = openModal({ title: 'New project', content: form, sheet: true,
    beforeClose: async () => !busy && (!dirty || await confirmDialog({ title: 'Discard this project?', message: 'The name you typed will be lost.', confirmLabel: 'Discard' })) });
  form.addEventListener('submit', async e => {
    e.preventDefault(); if (busy) return;
    if (!name.value.trim()) { name.focus(); return; }
    busy = true; save.disabled = true;
    try {
      const p = await request('/v1/projects', { method: 'POST', body: { name: name.value.trim(), kind: source.value, ...(source.value === 'agent' ? { agent_session_id: agents.value } : {}) } });
      dirty = false; busy = false; modal.close(); onCreated?.(p);
    } catch (err) { notice.replaceChildren(errorNode(err), h('p', { class: 'muted small', text: 'If the connection was lost, check your projects before creating another.' })); }
    finally { busy = false; save.disabled = false; }
  });
  request('/v1/projects', { query: { limit: 1 } }).then(v => { if (v.capabilities && !v.capabilities.sandbox?.available) info.textContent = 'Coding is unavailable on this server. You can still plan and chat.'; }).catch(() => {});
  request('/v1/agent/sessions').then(v => { for (const a of v.data || []) agents.append(h('option', { value: a.id, text: `${a.host} · ${a.cwd}${a.online ? '' : ' · Offline'}` })); }).catch(() => {});
  return modal;
}

// ---------- Project page (#/chats/project/<id>/<tab>) ----------

const TABS = [['chats', 'Chats', 'chats'], ['artifacts', 'Artifacts', 'artifacts'], ['knowledge', 'Knowledge', 'knowledge'], ['goals', 'Goals', 'goals'], ['map', 'Code map', 'map'], ['infrastructure', 'Infrastructure', 'globe']];

export function renderProjectPage(container, { projectId, tab = 'chats', onOpenConversation, onOpenArtifact, onNewChat, onChanged } = {}) {
  const account = getToken(), controller = new AbortController();
  let closed = false, dirty = false, busy = false, generation = 0, project = null, map = null, showArchived = false;
  let unsubscribeRuns = () => {};
  const alive = () => !closed && getToken() === account;
  const api = (path, options = {}) => request(path, { ...options, signal: controller.signal });
  const view = mountView({ container, title: 'Project',
    beforeClose: async () => !busy && (!dirty || await confirmDialog({ title: 'Discard changes?', message: 'Your unsaved map changes will be lost.', confirmLabel: 'Discard changes' })),
    onClose: () => { closed = true; controller.abort(); generation++; unsubscribeRuns(); } });
  const root = view.body;
  root.classList.add('project-page');
  const header = h('header', { class: 'page-header' });
  const tabsHost = h('div', { class: 'page-tabs' });
  const body = h('div', { class: 'page-body' });
  unsubscribeRuns = subscribeRunStatus(() => { if (alive()) updateRunBadges(body); });
  root.replaceChildren(header, tabsHost, body);
  header.append(h('p', { class: 'muted', role: 'status', text: 'Loading project…' }));

  async function load() {
    try {
      const info = await api(`/v1/projects/${projectId}`);
      if (!alive()) return;
      map = isMember(info) ? { project: info, nodes: [], edges: [] } : await api(`/v1/projects/${projectId}/map`);
      if (!alive()) return;
      project = map.project || info;
      if (!project.access && info.access) project.access = info.access;
      renderHeader();
      renderTab();
    } catch (e) { if (alive()) header.replaceChildren(h('a', { class: 'btn', href: '#/chats/projects', text: 'All projects' }), errorNode(e), button('Try again', load)); }
  }

  function renderHeader() {
    const status = projectStatus(project);
    const canChat = !project.archived && project.access?.can_create_chat !== false;
    header.replaceChildren(
      h('a', { class: 'icon-btn back-btn', href: '#/chats/projects', 'aria-label': 'All projects', title: 'All projects' }, icon('back')),
      h('div', { class: 'page-title-block' }, h('h1', { class: 'page-title', text: project.name }),
        h('div', { class: 'page-meta' }, h('span', { class: `status-chip tone-${status.tone}`, text: status.label }), h('span', { class: 'muted small', text: status.label === 'Plan & chat only' ? status.detail : '' }))),
      h('div', { class: 'page-actions' },
        h('button', { class: 'btn primary', type: 'button', disabled: !canChat, title: canChat ? 'Start a chat in this project' : 'This project is archived', onclick: () => onNewChat?.(project.id) }, icon('compose', 18), h('span', { text: 'New chat' })),
        h('button', { class: 'btn', type: 'button', onclick: () => openProjectSettings(project, { onChanged: updated => { project = { ...project, ...updated }; if (map) map.project = project; renderHeader(); onChanged?.(project); }, onArchived: () => { load(); onChanged?.(project); }, onDeleted: () => { onChanged?.(project); if (alive()) location.hash = '#/chats/projects'; } }) }, icon('settings', 18), h('span', { text: 'Project settings' }))));
    const tabs = TABS.filter(([id]) => !isMember(project) || ['chats', 'artifacts'].includes(id));
    if (!tabs.some(([id]) => id === tab)) tab = 'chats';
    tabsHost.replaceChildren(segmented(tabs.map(([value, label, name]) => ({ value, label, icon: name })), tab, next => { leave(() => { history.replaceState(null, '', `#/chats/project/${encodeURIComponent(project.id)}/${next}`); tab = next; renderTab(); }); }, { label: 'Project sections' }));
  }

  async function leave(next) {
    // Staying put keeps the tab highlight and the address on the current tab.
    const stay = () => { tabsHost.firstChild?.set(tab); if (project) history.replaceState(null, '', `#/chats/project/${encodeURIComponent(project.id)}/${tab}`); };
    if (busy) { stay(); return; }
    if (dirty && !await confirmDialog({ title: 'Discard changes?', message: 'Your unsaved changes will be lost.', confirmLabel: 'Discard changes' })) { stay(); return; }
    if (alive()) { dirty = false; next(); }
  }
  function screen(...nodes) { dirty = false; body.replaceChildren(...nodes.filter(n => n !== false && n !== null && n !== undefined && n !== '')); }

  function renderTab() {
    generation++;
    if (tab === 'chats') return chatsTab();
    if (tab === 'artifacts') { screen(h('div')); renderScopedArtifacts(body.firstChild, { projectId: project.id }, { onOpenArtifact: id => onOpenArtifact?.(id, { fromProject: project.id }) }); return; }
    if (tab === 'knowledge') { screen(h('div')); renderContextKnowledge(body.firstChild, { projectId: project.id }); return; }
    if (tab === 'goals') { const host = h('div'); screen(host); openPlan({ container: host, projectId: project.id }); return; }
    if (tab === 'map') return mapTab();
    if (tab === 'infrastructure') return infrastructureTab();
  }

  function chatsTab() {
    const turn = generation, list = h('div', { class: 'card-list' }), status = h('div', { role: 'status' });
    const toggle = h('label', { class: 'switch-inline' }, h('input', { type: 'checkbox', role: 'switch', checked: showArchived, onchange: e => { showArchived = e.target.checked; chatsTab(); } }), h('span', { text: 'Show archived' }));
    screen(h('div', { class: 'page-toolbar' }, h('p', { class: 'muted', text: showArchived ? 'Archived chats in this project.' : 'Chats in this project.' }), toggle), status, list);
    async function more(before) {
      status.textContent = 'Loading chats…';
      try {
        const v = await api(`/v1/projects/${project.id}/conversations`, { query: { limit: 50, archived: showArchived, ...(before ? { before } : {}) } });
        if (!alive() || generation !== turn) return;
        status.replaceChildren();
        for (const c of v.data || []) list.append(h('button', { class: 'card-row', type: 'button', onclick: () => onOpenConversation?.(c.id) },
          h('span', { class: 'card-row-icon' }, icon('chats', 20)),
          h('span', { class: 'card-row-text' }, h('span', { class: 'card-row-title', text: c.title || 'New chat' }), h('span', { class: 'card-row-sub', text: `Updated ${formatDate(c.updated_at)}` })), chatRunBadge(c.id)));
        if (!list.children.length) status.replaceChildren(showArchived ? h('p', { class: 'muted pad', text: 'No archived chats in this project.' })
          : emptyState({ icon: 'chats', title: 'No chats yet', text: 'Chats in this project share its instructions, knowledge and files.', action: project.archived ? null : button('New chat', () => onNewChat?.(project.id), false, 'btn primary') }));
        if (v.next_before) status.append(button('Load more chats', () => more(v.next_before)));
      } catch (e) { if (generation === turn) status.replaceChildren(errorNode(e), button('Try again', () => more(before))); }
    }
    more();
  }

  // ---------- Map tab: features, files and how they connect ----------
  function mapTab() {
    const codeNodes=map.nodes.filter(n=>!infrastructureKinds[n.kind]),codeIds=new Set(codeNodes.map(n=>n.id));
    const empty = !map.edges.some(e=>codeIds.has(e.from_id)&&codeIds.has(e.to_id)) && codeNodes.every(n => n.kind === 'core' && n.label === 'Core' && !n.description?.trim());
    screen(h('p', { text: 'The project map records features, the files that implement them, and their dependencies and tests. Use it to understand the project and see what a change might affect.' }),
      h('p', { class: 'muted small', text: 'Burrow updates this map as it works in project chats. You can also add or edit records here. It is a working record, not a complete scan of your code.' }),
      empty ? emptyState({ icon: 'map', title: 'No features or files mapped yet', text: 'Core is the starting point for the project. Add your first feature below, or ask Burrow in a project chat: “Inspect this project and map its main features, files and dependencies.”' })
        : h('p', { class: 'muted', text: `Known connections · ${freshnessText(project.map_freshness || 'unknown') || freshnessNames.unknown}. Some connections may be missing.` }),
      h('div', { class: 'button-row' }, button('Add feature', () => editNode('feature'), project.archived), button('Add file', () => editNode('file'), project.archived), button('Add connection', () => editEdge(), project.archived), button('Codebase diagram', () => showCodeGraph(project, map))),
      ...(empty ? [] : mapRows()));
  }
  async function reloadMap() {
    try { map = await api(`/v1/projects/${project.id}/map`); if (!alive()) return; project = { ...project, ...map.project }; if(tab!=='infrastructure')tab = 'map'; renderHeader(); renderTab(); }
    catch (e) { if (alive()) body.prepend(errorNode(e)); }
  }
  function infrastructureTab() {
    const components=map.nodes.filter(n=>infrastructureKinds[n.kind]);
    screen(h('p',{text:'Servers, databases, edge services and repositories: where each part runs and how it communicates. This map is shared with the assistant in project chats.'}),
      h('p',{class:'muted small',text:'Declared architecture is not proof that a service is deployed or healthy. Record the environment, provider, endpoint and source in each description. Never put passwords or keys here.'}),
      h('div',{class:'button-row'},...Object.keys(infrastructureKinds).map(kind=>button('Add '+kind,()=>editNode(kind),project.archived)),button('Add connection',()=>editEdge(),project.archived)),
      components.length?infrastructureDiagram(map):emptyState({icon:'globe',title:'No infrastructure mapped yet',text:'Ask Burrow in this project to inspect deployment files and document servers, databases, Cloudflare, GitHub and their connections. You can also add components here.'}),
      ...(components.length?[h('details',{},h('summary',{text:'Edit components & connections'}),...mapRows(Object.keys(infrastructureKinds),true))]:[]));
  }
  function mapRows(kinds=['core','feature','file'],infrastructure=false) {
    const nodes = new Map(map.nodes.map(n => [n.id, n]));
    const visibleEdges=map.edges.filter(e=>{const infra=infrastructureKinds[nodes.get(e.from_id)?.kind]||infrastructureKinds[nodes.get(e.to_id)?.kind];return infrastructure?infra:!infra;});
    return kinds.filter(kind=>!infrastructure||map.nodes.some(n=>n.kind===kind)).map(kind => h('section', { class: 'map-section' }, h('h3', { text: { core: 'Core', feature: 'Features', file: 'Files', ...infrastructureKinds }[kind] }),
      ...(map.nodes.filter(n => n.kind === kind).length ? map.nodes.filter(n => n.kind === kind).map(n => h('div', { class: 'map-card' }, h('strong', { text: n.label }), n.path && h('p', { class: 'mono small', text: n.path }),
        h('details', {}, h('summary', { text: 'Details & evidence' }), h('p', { text: n.description }), h('p', { class: 'muted small', text: recordText(n) }), readableValue(readableDates(n.evidence), 'No evidence recorded.')),
        h('div', { class: 'button-row' }, button('Edit', () => editNode(kind, n), project.archived), button('Impact', () => impact(n)), kind !== 'core' && button('Delete', () => remove('node', n), project.archived, 'btn danger'))))
        : [h('p', { class: 'muted small', text: 'None yet.' })])))
      .concat(h('section', { class: 'map-section' }, h('h3', { text: 'Connections' }), ...(visibleEdges.length ? visibleEdges.map(e => h('div', { class: 'map-card' },
        h('p', { text: `${nodes.get(e.from_id)?.label || 'Unknown'} → ${connectionNames[e.kind] || e.kind} → ${nodes.get(e.to_id)?.label || 'Unknown'}` }),
        h('p', { class: 'muted small', text: `${recordText(e)}${e.note ? ' · ' + e.note : ''}` }),
        h('div', { class: 'button-row' }, button('Edit', () => editEdge(e), project.archived), button('Delete', () => remove('edge', e), project.archived, 'btn danger')))) : [h('p', { class: 'muted small', text: 'None yet.' })])));
  }
  function editor(title, fields, mutation) {
    let revision = project.revision;
    const id = project.id, turn = ++generation, notice = h('div'), form = h('form', { class: 'map-editor' }, h('h3', { text: title }), ...fields, notice);
    const save = h('button', { class: 'btn primary', type: 'submit', text: 'Save changes' });
    form.append(h('div', { class: 'modal-actions pair' }, button('Cancel', () => leave(() => renderTab())), save));
    screen(form); form.addEventListener('input', () => { dirty = true; });
    form.addEventListener('submit', async event => {
      event.preventDefault(); if (busy) return; busy = true; save.disabled = true;
      try {
        await api(`/v1/projects/${id}/map`, { method: 'PATCH', body: { expected_revision: revision, ...mutation() } });
        if (alive() && generation === turn) { dirty = false; busy = false; await reloadMap(); }
      } catch (e) {
        if (alive() && generation === turn) {
          notice.replaceChildren(errorNode(e));
          if (e.status === 409) notice.append(h('p', { text: 'Your draft is kept. Review the latest project before saving again.' }), button('Review latest project', async () => {
            try {
              const latest = await api(`/v1/projects/${id}/map`);
              if (!alive() || generation !== turn) return;
              notice.replaceChildren(h('h4', { text: 'Latest saved version' }), h('p', { text: `${latest.project.name} · Revision ${latest.project.revision}${latest.project.archived ? ' · Archived' : ''}` }),
                h('ul', {}, latest.nodes.map(n => h('li', { text: `${n.label}${n.path ? ' · ' + n.path : ''} · ${n.description || ''}` }))),
                h('ul', {}, latest.edges.map(e => h('li', { text: `${latest.nodes.find(n => n.id === e.from_id)?.label || e.from_id} → ${connectionNames[e.kind]} → ${latest.nodes.find(n => n.id === e.to_id)?.label || e.to_id}${e.note ? ' · ' + e.note : ''}` }))),
                button('Use this revision for my draft', () => { revision = latest.project.revision; notice.textContent = 'Latest version reviewed. Check your draft, then choose Save changes.'; }));
            } catch (err) { notice.replaceChildren(errorNode(err)); }
          }));
        }
      } finally { busy = false; save.disabled = false; }
    });
  }
  function editNode(kind, node) {
    const label = input(node?.label || ''), description = h('textarea', { maxlength: 5000, rows: 4 }, node?.description || ''), file = input(node?.path || '', 512);
    const basis = select([['declared', 'Planned or confirmed by you'], ['inferred', 'Inferred · needs checking']], node?.basis === 'inferred' ? 'inferred' : 'declared');
    const id = node?.id || crypto.randomUUID();
    editor(node ? 'Edit ' + node.label : `Add ${kind}`, [field('Name', label), field('Description', description), ...(kind === 'file' ? [field('File path within project', file)] : []), field('Evidence', basis)],
      () => ({ upsert_nodes: [{ id, kind, label: label.value.trim(), description: description.value, ...(kind === 'file' ? { path: file.value.trim() } : {}), basis: basis.value }] }));
  }
  function editEdge(edge) {
    const options = map.nodes.filter(n=>tab!=='infrastructure'||infrastructureKinds[n.kind]).map(n => [n.id, `${n.label}${n.path ? ' · ' + n.path : ''}`]);
    const from = select(options, edge?.from_id || options[0]?.[0]), to = select(options, edge?.to_id || options[1]?.[0]);
    const kind = select(Object.entries(tab==='infrastructure'?infrastructureLinks:connectionNames), edge?.kind || (tab==='infrastructure'?'calls':'contains')), note = h('textarea', { maxlength: 5000, rows: 3 }, edge?.note || '');
    const basis = select([['declared', 'Planned or confirmed by you'], ['inferred', 'Inferred · needs checking']], edge?.basis === 'inferred' ? 'inferred' : 'declared');
    const id = edge?.id || crypto.randomUUID();
    editor(edge ? 'Edit connection' : 'Add connection', [field('From', from), field('Relationship', kind), field('To', to), field('Notes', note), field('Evidence', basis)],
      () => ({ upsert_edges: [{ id, from_id: from.value, to_id: to.value, kind: kind.value, basis: basis.value, note: note.value }] }));
  }
  function remove(kind, item) {
    editor(item.label ? 'Delete ' + item.label : 'Delete connection', [h('p', { text: kind === 'node' ? 'Deleting this entry also removes its map connections. Your files are kept.' : 'Remove this map connection?' })],
      () => ({ [kind === 'node' ? 'delete_node_ids' : 'delete_edge_ids']: [item.id] }));
  }
  async function impact(node) {
    const turn = ++generation, id = project.id, revision = project.revision, notice = h('div', { text: 'Loading impact…' });
    screen(button('← Map', () => renderTab()), h('h3', { text: 'Impact of ' + node.label }), notice);
    try {
      const result = await api(`/v1/projects/${id}/impact`, { query: { node_id: node.id, limit: 100 } });
      if (!alive() || generation !== turn) return;
      if (result.revision !== revision) { notice.replaceChildren(h('p', { text: 'The map changed. Refresh the project and check impact again.' }), button('Refresh project', () => reloadMap())); return; }
      notice.replaceChildren(h('p', { class: 'muted', text: `Known impact only · ${freshnessText(result.freshness) || freshnessNames.unknown}. Other connections may be missing.${result.truncated ? ' More results exist.' : ''}` }),
        h('ul', {}, result.node_ids.map(nid => { const n = map.nodes.find(x => x.id === nid); return h('li', { text: n ? `${n.label}${n.path ? ' · ' + n.path : ''}` : nid }); })));
    } catch (e) { if (generation === turn) notice.replaceChildren(errorNode(e)); }
  }

  load();
  // Back/forward between tabs of the same project switch in place.
  view.update = (_, route) => {
    const next = route?.tab || 'chats';
    if (!project || next === tab) return;
    leave(() => { tab = next; renderHeader(); renderTab(); });
  };
  return view;
}

// ---------- Project settings (sheet) ----------

export function openProjectSettings(initial, { onChanged, onArchived, onDeleted } = {}) {
  let project = initial;
  const owner = !isMember(project);
  const body = h('div', { class: 'settings-sheet' });
  let instructions = null;
  const modal = openModal({ title: 'Project settings', content: body, sheet: true,
    beforeClose: () => !instructions?.isDirty() || confirmUnsaved(() => instructions.save()) });
  const section = (title, ...nodes) => h('section', { class: 'sheet-section' }, h('h3', { text: title }), ...nodes);
  const patch = async (changes) => {
    project = await request(`/v1/projects/${project.id}`, { method: 'PATCH', body: { expected_revision: project.revision, ...changes } });
    onChanged?.(project);
    return project;
  };

  // Name
  const name = h('input', { value: project.name, maxlength: 200, 'aria-label': 'Project name', disabled: !owner || project.archived });
  const nameStatus = h('span', { class: 'muted small', role: 'status' });
  const saveName = button('Save name', async () => {
    const next = name.value.trim();
    if (!next || next === project.name) return;
    saveName.disabled = true; nameStatus.textContent = 'Saving…';
    try { await patch({ name: next }); nameStatus.textContent = 'Saved.'; }
    catch (e) { nameStatus.textContent = e.status === 409 ? 'Someone changed this project. Close and reopen settings, then try again.' : e.message; }
    finally { saveName.disabled = name.value.trim() === project.name; }
  }, true, 'btn primary');
  name.addEventListener('input', () => { saveName.disabled = !name.value.trim() || name.value.trim() === project.name; nameStatus.textContent = ''; });
  body.append(section('Name', h('div', { class: 'inline-form' }, name, owner ? saveName : null), nameStatus));

  if (owner) {
    instructions = instructionsEditor({
      value: project.instructions, max: 8000,
      hint: 'Burrow follows these in every chat in this project, after your own custom instructions.',
      placeholder: 'For example: This is a Rust 2024 workspace. Run cargo test before saying a change is done.',
      save: async (text) => (await patch({ instructions: text })).instructions,
    });
    body.append(section('Instructions', instructions));
    body.append(section('Documents', documentSetEditor({ value: project.document_set, save: (document_set) => patch({ document_set }) })));
  }

  if (project.access?.can_manage_members !== false && owner) {
    const host = h('div', {}, h('p', { class: 'muted small', text: 'Loading sharing…' }));
    body.append(section('Sharing', host));
    renderSharing(host, project);
  }

  if (owner) {
    const host = h('div');
    body.append(section('Skills & connectors', host));
    renderProjectIntegrations(host, project);
    body.append(section('Secrets & SSH keys',projectCredentials(project,()=>modal.close())));
  }
  if (owner && project.kind === 'sandbox' && !project.archived) {
    body.append(section('GitHub', projectGitHub(() => project, updated => {
      project = { ...project, ...updated }; onChanged?.(project);
    }, () => modal.close())));
  }

  if (owner) {
    const status = projectStatus(project);
    body.append(section('Workspace',
      h('dl', { class: 'facts' },
        h('dt', { text: 'Kind' }), h('dd', { text: project.kind === 'agent' ? 'Connected workspace' : 'Private project on this server' }),
        h('dt', { text: 'Status' }), h('dd', { text: status.detail })),
      h('p', { class: 'muted small', text: 'Project folders organize files. Commands use your workspace permissions.' }),
      project.workspace_root ? h('details', { class: 'provider-detail' }, h('summary', { text: 'Technical details' }),
        h('p', { class: 'muted small' }, 'Folder on the server: ', h('span', { class: 'mono', text: project.workspace_root }))) : null));

    const restore = project.archived;
    body.append(h('section', { class: 'sheet-section danger-zone' }, h('h3', { text: 'Danger zone' }),
      h('p', { class: 'muted small', text: restore ? 'Restore this project to start new work or edit its map.' : 'Archiving stops new project work and map edits. Existing files, chats and map records stay available to read.' }),
      button(restore ? 'Restore project' : 'Archive project', async () => {
        const ok = await confirmDialog({ title: restore ? 'Restore project?' : 'Archive project?', message: restore ? `${project.name} becomes active again.` : `New chats and map edits stop in ${project.name}. Nothing is deleted.`, confirmLabel: restore ? 'Restore' : 'Archive', danger: !restore });
        if (!ok) return;
        try { await patch({ archived: !restore }); toast(restore ? 'Project restored.' : 'Project archived.', 'info'); modal.close(); onArchived?.(project); }
        catch (e) { toast(e.status === 409 ? 'Someone changed this project. Reopen settings and try again.' : e.message); }
      }, false, restore ? 'btn' : 'btn danger-solid'),
      restore ? h('p', { class: 'muted small', text: 'Deleting removes the project for good. You can keep its chats.' }) : null,
      restore ? button('Delete permanently…', () => openDeleteProject(project, { onDeleted: result => { modal.close(); onDeleted?.(project, result); } }), false, 'btn danger-solid') : null));
  }
  return modal;
}

// ---------- Permanent deletion (archived projects, owner only) ----------

const plural = (count, one, many = `${one}s`) => `${count} ${count === 1 ? one : many}`;
const listText = items => items.length < 2 ? items.join('') : `${items.slice(0, -1).join(', ')} and ${items.at(-1)}`;

/** Plain-words description of what deleting a project does, from its delete preview. */
export function deleteProjectSummary(preview, deleteChats = false) {
  const n = key => Math.max(0, Number(preview?.[key]) || 0);
  const gone = [];
  if (deleteChats && n('chats')) gone.push(plural(n('chats'), 'chat'));
  if (n('goals')) gone.push(plural(n('goals'), 'goal'));
  if (n('knowledge')) gone.push(plural(n('knowledge'), 'knowledge item'));
  const lines = [gone.length ? `Deletes ${listText(gone)}, along with the project’s instructions and map.` : 'Deletes the project’s instructions and map.'];
  if (!deleteChats && n('chats')) lines.push(`${plural(n('chats'), 'chat')} will move to Chats.`);
  if (n('artifacts')) lines.push(`${plural(n('artifacts'), 'artifact')} will stay in your Library.`);
  if (n('members')) lines.push(`${n('members') === 1 ? '1 person' : `${n('members')} people`} will lose access.`);
  return lines;
}

/** Friendly text for a failed delete. */
export function deleteProjectError(e) {
  if (e?.status === 409) return /in progress|reply/i.test(e.message || '')
    ? 'A chat in this project is still replying. Stop the reply or wait for it to finish, then try again.'
    : 'This project isn’t archived any more. Archive it again before deleting it.';
  if (e?.status === 404) return 'This project no longer exists, or only its owner can delete it.';
  return e?.message || String(e);
}

export function openDeleteProject(project, { onDeleted } = {}) {
  let closed = false, busy = false;
  const controller = new AbortController();
  const root = h('div', { class: 'delete-project' }, h('p', { class: 'muted', role: 'status', text: 'Checking what’s in this project…' }));
  const modal = openModal({ title: 'Delete project permanently?', content: root, beforeClose: () => !busy, onClose: () => { closed = true; controller.abort(); } });
  (async () => {
    let preview;
    try { preview = await request(`/v1/projects/${project.id}/delete-preview`, { signal: controller.signal }); }
    catch (e) { if (!closed) root.replaceChildren(h('p', { class: 'form-error', role: 'alert', text: deleteProjectError(e) }), h('div', { class: 'modal-actions' }, button('Close', () => modal.close()))); return; }
    if (closed) return;
    const name = preview.name || project.name;
    let deleteChats = false;
    const summary = h('ul', { class: 'delete-summary' });
    const renderSummary = () => summary.replaceChildren(...deleteProjectSummary(preview, deleteChats).map(text => h('li', { text })));
    const choice = (value, label, hint, checked) => {
      const radio = h('input', { type: 'radio', name: 'delete-project-chats', value, checked });
      radio.onchange = () => { deleteChats = value === 'delete'; renderSummary(); };
      return h('label', { class: 'check-row' }, radio, h('span', {}, h('strong', { text: label }), h('span', { class: 'muted small', text: ` ${hint}` })));
    };
    const chatChoices = preview.chats > 0 ? h('fieldset', { class: 'check-list' }, h('legend', { class: 'small', text: `Chats (${preview.chats})` }),
      choice('move', 'Keep the chats (move them to Chats)', 'They stay in your chat list, outside any project.', true),
      choice('delete', 'Delete the chats too', 'They are removed the same way as deleting a chat.', false)) : null;
    const confirm = h('input', { type: 'text', autocomplete: 'off', spellcheck: 'false', 'aria-label': `Type ${name} to confirm` });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const remove = h('button', { class: 'btn danger-solid', type: 'submit', text: 'Delete project', disabled: true });
    const sync = () => { remove.disabled = busy || confirm.value.trim() !== name; };
    confirm.addEventListener('input', () => { error.textContent = ''; sync(); });
    const form = h('form', { class: 'sheet-form' },
      h('p', { text: `This permanently deletes ${name}. It can’t be undone.` }),
      summary,
      preview.active_runs > 0 ? h('p', { class: 'notice tone-warn', text: 'A chat in this project is still replying. Stop it, or wait for it to finish, before deleting.' }) : null,
      chatChoices,
      h('label', { class: 'field' }, h('span', {}, 'Type ', h('strong', { text: name }), ' to confirm'), confirm),
      error,
      h('div', { class: 'modal-actions pair' }, button('Cancel', () => modal.close()), remove));
    form.onsubmit = async event => {
      event.preventDefault();
      if (busy || confirm.value.trim() !== name) return;
      busy = true; sync(); remove.textContent = 'Deleting…';
      try {
        const result = await request(`/v1/projects/${project.id}`, { method: 'DELETE', query: { chats: deleteChats ? 'delete' : 'move' } });
        busy = false; modal.close();
        toast(result?.chats_moved ? `Project deleted. ${plural(result.chats_moved, 'chat')} moved to Chats.` : 'Project deleted.', 'info');
        onDeleted?.(result);
      } catch (e) {
        busy = false; remove.textContent = 'Delete project';
        if (!closed) { error.textContent = deleteProjectError(e); sync(); }
      }
    };
    renderSummary();
    root.replaceChildren(form);
    confirm.focus();
  })();
  return modal;
}

async function renderSharing(host, project) {
  const id = project.id;
  const notice = h('div', { role: 'status' });
  try {
    const members = await request(`/v1/projects/${id}/members`);
    if (!members.access?.can_manage_members) { host.replaceChildren(h('p', { class: 'muted small', text: 'Only the project owner can manage sharing.' })); return; }
    const chats = []; let before;
    do { const page = await request(`/v1/projects/${id}/conversations`, { query: { limit: 200, ...(before ? { before } : {}) } }); chats.push(...(page.data || [])); before = page.next_before; } while (before);
    const email = h('input', { type: 'email', required: true, placeholder: 'person@example.com', 'aria-label': 'Member email' });
    const visibility = select([['all', 'All project chats, including future chats'], ['selected', 'Only selected chats']], 'all');
    const choices = h('div', { class: 'check-list', hidden: true });
    for (const c of chats) choices.append(h('label', { class: 'check-row' }, h('input', { type: 'checkbox', value: c.id }), h('span', { text: c.title || 'New chat' })));
    visibility.onchange = () => { choices.hidden = visibility.value !== 'selected'; };
    const save = h('button', { class: 'btn primary', type: 'submit', text: 'Share' });
    const form = h('form', { class: 'sheet-form' }, field('Burrow account email', email), field('Chat access', visibility), choices, save);
    form.onsubmit = async e => {
      e.preventDefault(); save.disabled = true;
      try { await request(`/v1/projects/${id}/members`, { method: 'POST', body: { email: email.value.trim(), visibility: visibility.value, conversation_ids: visibility.value === 'selected' ? [...choices.querySelectorAll('input:checked')].map(n => n.value) : [] } }); await renderSharing(host, project); }
      catch (err) { notice.replaceChildren(errorNode(err)); } finally { save.disabled = false; }
    };
    const rows = h('div', { class: 'card-list' });
    for (const m of members.data || []) rows.append(h('div', { class: 'member-row' },
      h('span', { class: 'card-row-text' }, h('strong', { text: m.name || m.email }), h('span', { class: 'muted small', text: `${m.email} · ${m.visibility === 'all' ? 'All project chats' : m.conversation_ids.length + ' selected chats'}` })),
      h('div', { class: 'button-row' },
        button('Edit', () => { email.value = m.email; visibility.value = m.visibility; choices.hidden = m.visibility !== 'selected'; for (const n of choices.querySelectorAll('input')) n.checked = m.conversation_ids.includes(n.value); email.focus(); }),
        button('Remove', async () => { if (!await confirmDialog({ title: 'Remove project access?', message: m.email + ' will lose access to these chats.', confirmLabel: 'Remove access' })) return; try { await request(`/v1/projects/${id}/members/${m.user_id}`, { method: 'DELETE' }); await renderSharing(host, project); } catch (err) { notice.replaceChildren(errorNode(err)); } }, false, 'btn danger'))));
    if (!rows.children.length) rows.append(h('p', { class: 'muted small', text: 'Not shared with anyone.' }));
    host.replaceChildren(h('p', { class: 'muted small', text: 'Members can read and reply in shared chats. Your personal connectors, account files and coding runtime are not shared.' }), rows, form, notice);
  } catch (e) { host.replaceChildren(errorNode(e)); }
}
