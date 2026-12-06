import { openIntegrationScope } from './integration-scopes.js';
// Memory, skills and "Learned" cards: the screens for the learning loop,
// the inline cards in a chat, and the per-user live events stream.

import { request, stream } from './api.js';
import { h, toast, openModal, confirmDialog, confirmUnsaved, segmented, formatDate } from './ui.js';
import { memoryManager } from './lifeos.js';
import { renderMarkdown } from './markdown.js';
import { handleCodeCopy } from './copy-feedback.js';
import { parseSkillMd, buildSkillMd, serverReading, nameProblem, cleanTags, NEW_SKILL_BODY, MAX_DESCRIPTION, MAX_BODY } from './skill-form.js';

// ---------- cards ----------

const STATUS_LABEL = {
  applied: 'Saved',
  pending: 'Needs approval',
  rejected: 'Rejected',
  undone: 'Undone',
  expired: 'Expired',
};

const KIND_LABEL = { memory: 'Memory', skill: 'Skill', mcp: 'MCP server' };

function reasonsOf(card) {
  return Array.isArray(card.taint_reasons) ? card.taint_reasons : [];
}

/** One "Learned" card. `onChange(card)` gets the updated card after an action. */
export function cardNode(card, onChange) {
  const node = h('div', { class: `learned-card status-${card.status}`, dataset: { cardId: card.id } });
  node.append(h('div', { class: 'learned-head' },
    h('span', { class: 'learned-kind', text: `${card.proposal?.source_url ? 'Imported' : 'Learned'} · ${KIND_LABEL[card.kind] || card.kind}` }),
    h('span', { class: `chip chip-${card.status}`, text: STATUS_LABEL[card.status] || card.status }),
  ));
  node.append(h('div', { class: 'learned-summary', text: card.summary || '' }));

  const reasons = reasonsOf(card);
  if (card.status === 'pending' && reasons.length) {
    node.append(h('div', { class: 'learned-why muted small', text: `Held for review: ${reasons.join(', ')}` }));
  }
  const detail = proposalDetail(card);
  if (detail) {
    node.append(h('details', { class: 'learned-detail' }, h('summary', { text: 'Details' }), h('pre', { text: detail })));
  }

  const actions = h('div', { class: 'learned-actions' });
  if (reasons.some((reason) => reason.startsWith('Text comparison '))) {
    actions.append(h('button', { class: 'btn small', type: 'button', text: 'Compare evidence', onclick: async () => {
      try {
        const { data } = await request('/v1/learning/experiments', { query: { card_id: card.id } });
        const evidence = data?.[0]?.evidence;
        if (!evidence) { toast('Comparison evidence is no longer available.'); return; }
        const content = h('div', {},
          h('p', { text: evidence.limit }),
          h('p', { text: evidence.comparison?.lesson || '' }),
          h('details', {}, h('summary', { text: 'Task' }), h('pre', { text: evidence.task })),
          h('details', {}, h('summary', { text: 'Original guidance' }), h('pre', { text: evidence.baseline })),
          h('details', {}, h('summary', { text: 'Proposed guidance' }), h('pre', { text: evidence.candidate })));
        openModal({ title: 'Learning comparison', content });
      } catch (error) { toast(error.message); }
    } }));
  }
  const act = async (what) => {
    actions.querySelectorAll('button').forEach((b) => { b.disabled = true; });
    try {
      const updated = await request(`/v1/learning/cards/${card.id}/${what}`, { method: 'POST' });
      onChange?.(updated);
    } catch (error) {
      toast(error.message || "Can't reach the server");
      actions.querySelectorAll('button').forEach((b) => { b.disabled = false; });
    }
  };
  if (card.status === 'pending') {
    actions.append(
      h('button', { class: 'btn small primary', type: 'button', text: 'Approve', onclick: () => act('approve') }),
      h('button', { class: 'btn small', type: 'button', text: 'Reject', onclick: () => act('reject') }),
    );
  } else if (card.status === 'applied') {
    actions.append(h('button', { class: 'btn small', type: 'button', text: 'Undo', onclick: () => act('undo') }));
  }
  if (actions.children.length) node.append(actions);
  return node;
}

function proposalDetail(card) {
  const p = card.proposal || {};
  switch (p.op) {
    case 'memory_add': return p.content || '';
    case 'memory_replace': return `Before:\n${p.old || ''}\n\nAfter:\n${p.new || ''}`;
    case 'memory_remove': return p.content || '';
    case 'skill_upsert': {
      const s = p.snapshot || {};
      return `${s.name || ''}: ${s.description || ''}\n\n${s.body || ''}`.trim();
    }
    case 'skill_delete': return p.name || card.skill_name || '';
    case 'skill_import': {
      const sn = p.snapshot || {};
      const files = (p.files || []).map((f) => f[0]).join(', ');
      return `From ${p.source_url || ''}

${sn.name || ''}: ${sn.description || ''}${files ? `
Files: ${files}` : ''}

${sn.body || ''}`.trim();
    }
    case 'mcp_add': {
      const m = p.server || {};
      return `From ${p.source_url || ''}

${m.name || ''} (${m.transport || ''})
${m.url || m.command || ''}
${m.description || ''}

It is added switched off; turn it on in Integrations after approving.`.trim();
    }
    default: return '';
  }
}

/**
 * Place each card under the assistant message it belongs to: the last
 * assistant message created before the card. Returns Map(messageId -> cards).
 */
export function anchorCards(messages, cards) {
  const map = new Map();
  const assistants = messages.filter((m) => m.role === 'assistant');
  if (!assistants.length) return map;
  const sorted = [...cards].sort((a, b) => String(a.created_at).localeCompare(String(b.created_at)));
  for (const card of sorted) {
    let anchor = assistants[assistants.length - 1];
    for (const m of assistants) {
      if (m.created_at && card.created_at && String(m.created_at) <= String(card.created_at)) anchor = m;
    }
    const list = map.get(anchor.id) || [];
    list.push(card);
    map.set(anchor.id, list);
  }
  return map;
}

// ---------- live events ----------

/**
 * Follow /v1/learning/events (background review results, decisions made on
 * other devices). Reconnects with backoff. Returns a stop function.
 */
export function startLearningEvents(onCard) {
  let stopped = false;
  let abort = null;
  (async () => {
    let delay = 1000;
    while (!stopped) {
      abort = new AbortController();
      try {
        await stream('/v1/learning/events', {
          signal: abort.signal,
          onEvent: (event) => {
            delay = 1000;
            if (event.event === 'learning.learned' || event.event === 'learning.updated') onCard(event.data, event.event);
          },
        });
      } catch (error) {
        if (stopped || (error && error.name === 'AbortError')) return;
        if (error && error.status === 401) return;
      }
      if (stopped) return;
      await new Promise((resolve) => window.setTimeout(resolve, delay));
      delay = Math.min(delay * 2, 30000);
    }
  })();
  return () => {
    stopped = true;
    abort?.abort();
  };
}

// ---------- the Memory & skills screen ----------

export function openLearning({ onChanged, page = false, container = null, section = 'learned' } = {}) {
  const tabs = [
    ['learned', 'Learned'],
    ['memory', 'Memory'],
    ['skills', 'Skills'],
    ['groups', 'Tool groups'],
    ['library', 'Skill library'],
    ['options', 'Options'],
  ];
  const tabBar = h('div', { class: 'tab-bar', role: 'tablist', 'aria-label': 'Memory and skills sections' });
  // With a container (the Memory destination) one section renders without tabs.
  const panel = container || h('div', { class: 'tab-panel', role: 'tabpanel', id: 'learning-panel' });
  // A routed container stays where it is; only the dialog wraps the panel.
  const content = container ? null : h('div', { class: 'learning' }, tabBar, panel);
  // Set while the skill editor is open: asks before its unsaved changes are lost.
  let leaveGuard = null;
  const mayLeave = async () => !leaveGuard || !!(await leaveGuard());
  const modal = container ? { close() {}, body: container, dialog: container } : openModal({ page, title: 'Memory & skills', content, beforeClose: mayLeave });
  if (!container) modal.dialog.classList.add('modal-wide');

  let current = section;
  const buttons = new Map();
  for (const [key, label] of container ? [] : tabs) {
    const b = h('button', {
      class: 'tab', type: 'button', role: 'tab', text: label, id: `learning-tab-${key}`,
      'aria-controls': 'learning-panel', tabindex: key === current ? '0' : '-1', onclick: () => guardedShow(key),
    });
    buttons.set(key, b);
    tabBar.append(b);
  }
  tabBar.addEventListener('keydown', (event) => {
    const index = tabs.findIndex(([key]) => key === current);
    let next = null;
    if (event.key === 'ArrowRight') next = (index + 1) % tabs.length;
    else if (event.key === 'ArrowLeft') next = (index - 1 + tabs.length) % tabs.length;
    else if (event.key === 'Home') next = 0;
    else if (event.key === 'End') next = tabs.length - 1;
    if (next === null) return;
    event.preventDefault();
    const key = tabs[next][0];
    guardedShow(key).then((moved) => { if (moved) buttons.get(key).focus(); });
  });

  async function guardedShow(key) {
    if (!(await mayLeave())) return false;
    show(key);
    return true;
  }

  const changed = (card) => { onChanged?.(card); show(current); };

  function show(key) {
    leaveGuard = null;
    current = key;
    for (const [k, b] of buttons) {
      b.classList.toggle('active', k === key);
      b.setAttribute('aria-selected', k === key ? 'true' : 'false');
      b.setAttribute('tabindex', k === key ? '0' : '-1');
    }
    if (!container) panel.setAttribute('aria-labelledby', `learning-tab-${key}`);
    panel.replaceChildren(h('p', { class: 'muted small', role: 'status', text: 'Loading…' }));
    const loaders = { learned: loadLearned, review: () => loadLearned('review'), recent: () => loadLearned('recent'), memory: loadMemory, skills: loadSkills, groups: loadGroups, library: loadLibrary, options: loadOptions };
    loaders[key]().catch((error) => {
      panel.replaceChildren(h('p', { class: 'form-error', role: 'alert', text: error.message || "Can't reach the server" }));
    });
  }

  async function loadLearned(only = '') {
    const [pending, recent] = await Promise.all([
      request('/v1/learning/cards', { query: { status: 'pending', limit: 100 } }),
      request('/v1/learning/cards', { query: { limit: 60 } }),
    ]);
    const p = pending?.data || [];
    const rest = (recent?.data || []).filter((c) => c.status !== 'pending');
    const learnedTab = buttons.get('learned');
    if (learnedTab) learnedTab.textContent = p.length ? `Learned (${p.length})` : 'Learned';
    const out = [];
    if (only === 'review') {
      out.push(h('p', { class: 'muted small', text: 'Anything learned from web pages or other outside content waits here until you approve it.' }));
      if (!p.length) out.push(h('div', { class: 'empty-block' }, h('h3', { text: 'Nothing to review' }), h('p', { text: 'When Burrow wants to remember something it found outside your chats, it asks here first.' })));
      for (const c of p) out.push(cardNode(c, changed));
      panel.replaceChildren(...out);
      return;
    }
    out.push(h('p', { class: 'muted small', text: 'What Burrow saved or proposed from your chats, with undo.' }));
    if (p.length && only !== 'recent') {
      out.push(h('h3', { class: 'sub', text: 'Waiting for approval' }));
      for (const c of p) out.push(cardNode(c, changed));
    }
    if (only !== 'recent') out.push(h('h3', { class: 'sub', text: 'Recent' }));
    if (!rest.length) out.push(h('p', { class: 'muted small', text: 'Nothing learned yet.' }));
    for (const c of rest) out.push(h('div', { class: 'learned-row' }, cardNode(c, changed), h('div', { class: 'muted tiny', text: formatDate(c.created_at) })));
    panel.replaceChildren(...out);
  }

  async function loadMemory() { panel.replaceChildren(memoryManager()); }

  // Skills grouped by tool: on everywhere, or off except chosen projects.
  async function loadGroups() {
    const [groups, pending, projectPage] = await Promise.all([
      request('/v1/skills/groups'),
      request('/v1/skills/groups/suggestions', { query: { status: 'pending' } }),
      request('/v1/projects', { query: { limit: 200 } }).catch(() => ({ data: [] })),
    ]);
    const projects = projectPage?.data || [];
    const projectName = (id) => projects.find((p) => p.id === id)?.name || 'a project';
    const out = [h('div', { class: 'skills-top' },
      h('p', { class: 'muted small', text: 'Skills for one tool, such as Stripe or Twilio, kept together. Turn a group off to keep its skills out of chats, then on for the projects that use that tool. When a project chat mentions a tool that is off there, Burrow suggests turning it on.' }),
      h('button', { class: 'btn small', type: 'button', text: 'Group skills by tool', onclick: () => act(async () => {
        const r = await request('/v1/skills/groups/auto', { method: 'POST', body: {} });
        toast(r.grouped ? `${r.grouped} skills grouped` : 'No new skills to group');
        show('groups');
      }) }),
    )];
    const suggestions = pending?.data || [];
    if (suggestions.length) {
      out.push(h('h3', { class: 'sub', text: 'Suggested' }));
      for (const x of suggestions) {
        out.push(h('div', { class: 'skill-row' },
          h('div', { class: 'skill-name', text: `${x.group_name} for ${x.project_name}` }),
          h('div', { class: 'skill-desc', text: x.reason }),
          h('div', { class: 'row-actions' },
            h('button', { class: 'btn small primary', type: 'button', text: `Turn on ${x.skills} skills`, onclick: () => act(async () => { await request(`/v1/skills/groups/suggestions/${x.id}/accept`, { method: 'POST', body: {} }); show('groups'); }) }),
            h('button', { class: 'btn small', type: 'button', text: 'Dismiss', onclick: () => act(async () => { await request(`/v1/skills/groups/suggestions/${x.id}/dismiss`, { method: 'POST', body: {} }); show('groups'); }) }))));
      }
    }
    const list = groups?.data || [];
    out.push(h('h3', { class: 'sub', text: `Groups (${list.length})` }));
    if (!list.length) out.push(h('p', { class: 'muted small', text: 'No groups yet. Choose Group skills by tool to sort your skills.' }));
    for (const g of list) {
      const where = g.everywhere ? 'On everywhere' : g.project_ids.length ? `On in ${g.project_ids.map(projectName).join(', ')}` : 'Off everywhere';
      const put = (body) => act(async () => { await request(`/v1/skills/groups/${encodeURIComponent(g.key)}`, { method: 'PUT', body: { ...body, name: g.name } }); show('groups'); });
      out.push(h('div', { class: 'skill-row' },
        h('div', { class: 'skill-name', text: g.name }),
        h('div', { class: 'muted tiny', text: `${g.skills} skills · ${where}` }),
        h('details', {}, h('summary', { class: 'muted small', text: 'Skills and keywords' }),
          h('p', { class: 'small', text: g.skill_names.join(', ') || 'No skills' }),
          h('p', { class: 'muted tiny', text: `Suggested when a chat mentions: ${g.keywords.join(', ')}` })),
        h('div', { class: 'row-actions' },
          g.everywhere
            ? h('button', { class: 'btn small', type: 'button', text: 'Turn off', onclick: () => put({ everywhere: false, project_ids: [] }) })
            : h('button', { class: 'btn small', type: 'button', text: 'Turn on everywhere', onclick: () => put({ everywhere: true, project_ids: [] }) }),
          h('button', { class: 'btn small', type: 'button', text: 'Choose projects', onclick: () => chooseProjects(g, projects, (ids) => put({ everywhere: false, project_ids: ids })) }))));
    }
    if (groups?.ungrouped) out.push(h('p', { class: 'muted tiny', text: `${groups.ungrouped} skills aren't tied to one tool and stay on everywhere.` }));
    panel.replaceChildren(...out);
  }

  function chooseProjects(g, projects, save) {
    const boxes = projects.map((p) => h('input', { type: 'checkbox', value: p.id, checked: !g.everywhere && g.project_ids.includes(p.id) }));
    const body = h('div', { class: 'life-panel' },
      h('p', { class: 'muted small', text: `${g.name} skills are used only in the projects you tick, and stay out of every other chat.` }),
      ...projects.map((p, i) => h('label', { class: 'life-checkbox' }, boxes[i], p.name)),
      h('div', { class: 'row-actions' }, h('button', { class: 'btn primary', type: 'button', text: 'Save', onclick: () => { dialog.close(); save(boxes.filter((b) => b.checked).map((b) => b.value)); } })));
    const dialog = openModal({ title: `${g.name}: projects`, content: body });
  }

  async function act(fn) {
    try { await fn(); } catch (error) { toast(error.message || "Can't reach the server"); }
  }

  async function loadLibrary() {
    const all = (await request('/v1/skills/catalog'))?.data || [];
    if (!all.length) {
      panel.replaceChildren(h('p', { class: 'muted small', text: 'No skill catalog is installed on this server.' }));
      return;
    }
    const search = h('input', { type: 'search', class: 'input', placeholder: `Search ${all.length} skills`, 'aria-label': 'Search the skill library' });
    const list = h('div', { class: 'library-list' });
    const render = () => {
      const rows = filterCatalog(all, search.value);
      const shown = rows.slice(0, 150);
      list.replaceChildren(
        h('p', { class: 'muted tiny', role: 'status', text: search.value.trim() ? `${rows.length} found${rows.length > 150 ? ', showing 150' : ''}` : 'Popular skills. Search to see all of them.' }),
        ...shown.map(libraryRow),
      );
    };
    function libraryRow(s) {
      const add = h('button', { class: 'btn small', type: 'button', text: s.installed ? 'Added' : 'Add', disabled: s.installed });
      const edit = h('button', { class: 'btn small', type: 'button', text: s.installed ? 'Open' : 'Add and edit' });
      const install = async (open) => {
        if (!s.installed) {
          add.disabled = true; edit.disabled = true;
          try {
            await request('/v1/skills/catalog', { method: 'POST', body: { id: s.id } });
            s.installed = true;
          } catch (error) {
            toast(error.message || "Can't add that skill"); add.disabled = false; edit.disabled = false; return;
          }
          add.textContent = 'Added'; edit.textContent = 'Open'; edit.disabled = false;
        }
        if (open) skillDetail(s.name);
      };
      add.addEventListener('click', () => install(false));
      edit.addEventListener('click', () => install(true));
      return h('div', { class: 'skill-row' },
        h('div', { class: 'skill-name', text: s.name }),
        h('div', { class: 'skill-desc', text: s.description || '' }),
        h('div', { class: 'muted tiny', text: [s.featured ? 'Popular' : null, s.collection, s.source].filter(Boolean).join(' · ') }),
        h('div', { class: 'row-actions' }, add, edit),
      );
    }
    search.addEventListener('input', render);
    panel.replaceChildren(search, list);
    render();
  }

  async function loadSkills() {
    const [active, all] = await Promise.all([
      request('/v1/skills', { query: { summary: true } }),
      request('/v1/skills', { query: { archived: true, summary: true } }),
    ]);
    const live = active?.data || [];
    const archived = (all?.data || []).filter((s) => s.state === 'archived');
    const out = [h('div', { class: 'skills-top' },
      h('p', { class: 'muted small', text: 'Procedures Burrow has learned. Every change is versioned and can be rolled back.' }),
      h('button', { class: 'btn small', type: 'button', text: 'New skill', onclick: () => skillEditor(null) }),
    )];
    if (!live.length) out.push(h('p', { class: 'muted small', text: 'No skills yet.' }));
    for (const s of live) out.push(skillRow(s));
    if (archived.length) {
      out.push(h('h3', { class: 'sub', text: `Archived (${archived.length})` }));
      for (const s of archived) out.push(skillRow(s));
    }
    out.push(h('h3', { class: 'sub', text: 'Recent changes' }));
    const ledger = await request('/v1/skills/ledger', { query: { limit: 30 } });
    const entries = ledger?.data || [];
    if (!entries.length) out.push(h('p', { class: 'muted small', text: 'No changes yet.' }));
    for (const e of entries) out.push(ledgerRow(e));
    panel.replaceChildren(...out);
  }

  function skillRow(s) {
    const flags = [s.category, `v${s.version}`, s.origin === 'user' ? 'yours' : `learned (${s.origin})`];
    if (s.state !== 'active') flags.push(s.state);
    if (s.pinned) flags.push('pinned');
    if (s.locked) flags.push('locked');
    if (s.tainted) flags.push('from outside content');
    return h('button', { class: 'skill-row', type: 'button', onclick: () => skillDetail(s.name) },
      h('div', { class: 'skill-name', text: s.name }),
      h('div', { class: 'skill-desc', text: s.description || '' }),
      h('div', { class: 'muted tiny', text: flags.join(' · ') }),
    );
  }

  function ledgerRow(e) {
    const label = `${e.skill_name} · ${e.action} · v${e.version} · by ${e.actor}`;
    return h('div', { class: 'ledger-row' },
      h('div', {}, h('div', { text: label }), h('div', { class: 'muted tiny', text: formatDate(e.created_at) })),
      h('div', { class: 'row-actions' },
        h('button', { class: 'btn small', type: 'button', text: 'View', onclick: () => ledgerDetail(e) }),
        h('button', { class: 'btn small', type: 'button', text: 'Roll back', onclick: () => rollback(e) }),
      ),
    );
  }

  async function rollback(e) {
    const what = e.before_hash ? `Restore ${e.skill_name} to how it was before this ${e.action}.` : `This ${e.action} created ${e.skill_name}; rolling it back deletes the skill.`;
    const ok = await confirmDialog({ title: 'Roll back this change?', message: what, confirmLabel: 'Roll back', danger: !e.before_hash });
    if (!ok) return;
    try {
      await request(`/v1/skills/ledger/${e.id}/rollback`, { method: 'POST' });
      toast('Rolled back', 'info');
      show('skills');
    } catch (error) {
      toast(error.message || "Can't reach the server");
    }
  }

  async function ledgerDetail(e) {
    try {
      const d = await request(`/v1/skills/ledger/${e.id}`);
      const body = h('div', { class: 'ledger-diff' },
        h('div', {}, h('h3', { class: 'sub', text: 'Before' }), h('pre', { text: d.before ?? '(did not exist)' })),
        h('div', {}, h('h3', { class: 'sub', text: 'After' }), h('pre', { text: d.after ?? '(deleted)' })),
      );
      const m = openModal({ title: `${e.skill_name} · ${e.action}`, content: body });
      m.dialog.classList.add('modal-wide');
    } catch (error) {
      toast(error.message || "Can't reach the server");
    }
  }

  async function skillDetail(name) {
    let d;
    try {
      d = await request(`/v1/skills/${encodeURIComponent(name)}`);
    } catch (error) {
      toast(error.message || "Can't reach the server");
      return;
    }
    const s = d.skill;
    const out = [
      h('div', { class: 'skill-detail-head' },
        h('button', { class: 'link-btn', type: 'button', text: '‹ All skills', onclick: () => show('skills') }),
        h('div', { class: 'row-actions' },
          h('button', { class: 'btn small', type: 'button', text: 'Projects', onclick: () => openIntegrationScope('skill', s.id, s.name) }),
          h('button', { class: 'btn small', type: 'button', text: 'Edit', onclick: () => skillEditor(d) }),
          h('button', { class: 'btn small', type: 'button', text: s.pinned ? 'Unpin' : 'Pin', onclick: () => patchSkill({ pinned: !s.pinned }) }),
          h('button', { class: 'btn small', type: 'button', text: s.locked ? 'Unlock' : 'Lock', onclick: () => patchSkill({ locked: !s.locked }) }),
          h('button', { class: 'btn small', type: 'button', text: s.state === 'archived' ? 'Restore' : 'Archive', onclick: () => patchSkill({ state: s.state === 'archived' ? 'active' : 'archived' }) }),
          h('button', { class: 'btn small danger', type: 'button', text: 'Delete', onclick: () => removeSkill() }),
        ),
      ),
      h('p', { class: 'muted small', text: 'Pinned skills are never archived by the curator. Locked skills can only be changed by you.' }),
      h('pre', { class: 'skill-md', text: d.skill_md || '' }),
    ];
    if (Array.isArray(d.files) && d.files.length) {
      out.push(h('h3', { class: 'sub', text: 'Files' }));
      for (const path of d.files) {
        out.push(h('button', { class: 'link-btn', type: 'button', text: path, onclick: () => viewFile(path) }));
      }
    }
    out.push(h('h3', { class: 'sub', text: 'History' }));
    const ledger = await request(`/v1/skills/${encodeURIComponent(name)}/ledger`).catch(() => ({ data: [] }));
    for (const e of ledger?.data || []) out.push(ledgerRow(e));
    panel.replaceChildren(...out);

    async function patchSkill(body) {
      try {
        await request(`/v1/skills/${encodeURIComponent(name)}`, { method: 'PATCH', body });
        skillDetail(name);
      } catch (error) {
        toast(error.message || "Can't reach the server");
      }
    }
    async function removeSkill() {
      const ok = await confirmDialog({ title: `Delete ${name}?`, message: 'The deletion is recorded in the history and can be rolled back.', confirmLabel: 'Delete' });
      if (!ok) return;
      try {
        await request(`/v1/skills/${encodeURIComponent(name)}`, { method: 'DELETE' });
        show('skills');
      } catch (error) {
        toast(error.message || "Can't reach the server");
      }
    }
    async function viewFile(path) {
      try {
        const f = await request(`/v1/skills/${encodeURIComponent(name)}/file`, { query: { path } });
        const m = openModal({ title: path, content: h('pre', { class: 'skill-md', text: f.content || '' }) });
        m.dialog.classList.add('modal-wide');
      } catch (error) {
        toast(error.message || "Can't reach the server");
      }
    }
  }

  // The skill editor: a form over SKILL.md (name, description, tags,
  // instructions), with "Edit as file" for the raw text. skill-form.js does the
  // conversion and keeps every frontmatter key the form doesn't show.
  function skillEditor(d) {
    const creating = !d;
    const initial = d ? (d.skill_md || '') : buildSkillMd({ name: '', description: '', tags: [], body: NEW_SKILL_BODY });
    let fields = parseSkillMd(initial);
    let mode = fields.ok ? 'form' : 'file';
    let tags = [...fields.tags];
    let nameTouched = false;
    let saving = false;
    const uid = `skill-ed-${Math.random().toString(36).slice(2, 8)}`;

    // Name (only when creating; an existing skill's name is fixed).
    const nameInput = h('input', { class: 'input mono', type: 'text', id: `${uid}-name`, placeholder: 'deploy-to-vm', spellcheck: 'false', autocapitalize: 'off', autocomplete: 'off', maxlength: '64', 'aria-describedby': `${uid}-name-hint` });
    const nameHint = h('p', { class: 'field-hint', id: `${uid}-name-hint`, 'aria-live': 'polite', text: 'Lowercase letters, digits and dashes.' });
    const checkName = () => {
      const problem = nameTouched ? nameProblem(nameInput.value.trim()) : '';
      nameHint.textContent = problem || 'Lowercase letters, digits and dashes.';
      nameHint.classList.toggle('error', !!problem);
      nameInput.setAttribute('aria-invalid', problem ? 'true' : 'false');
      return problem;
    };
    nameInput.addEventListener('input', () => { nameTouched = true; checkName(); });
    nameInput.addEventListener('blur', () => { if (nameInput.value) { nameTouched = true; checkName(); } });

    // Description.
    const descInput = h('textarea', { class: 'input skill-desc-input', id: `${uid}-desc`, rows: '2', maxlength: String(MAX_DESCRIPTION), placeholder: 'e.g. When the user asks to deploy the app to the VM', 'aria-describedby': `${uid}-desc-hint` });
    // The server reads the description as one line.
    descInput.addEventListener('keydown', (event) => { if (event.key === 'Enter') event.preventDefault(); });

    // Tags as chips: type, then Enter or comma.
    const tagInput = h('input', { type: 'text', id: `${uid}-tags`, placeholder: 'Add a tag', spellcheck: 'false', autocapitalize: 'off', autocomplete: 'off', 'aria-describedby': `${uid}-tags-hint` });
    const tagList = h('ul', { class: 'skill-tag-list', 'aria-label': 'Tags' });
    const tagBox = h('div', { class: 'skill-tags', onclick: (event) => { if (event.target === tagBox || event.target === tagList) tagInput.focus(); } }, tagList, tagInput);
    const renderTags = () => {
      tagList.replaceChildren(...tags.map((t, i) => h('li', { class: 'chip skill-tag' },
        h('span', { class: 'skill-tag-text', text: t }),
        h('button', { class: 'skill-tag-remove', type: 'button', 'aria-label': `Remove tag ${t}`, text: '×', onclick: () => { tags.splice(i, 1); renderTags(); tagInput.focus(); } }),
      )));
    };
    const commitTags = () => {
      const added = cleanTags([tagInput.value]);
      tagInput.value = '';
      if (!added.length) return;
      tags = cleanTags([...tags, ...added]);
      renderTags();
    };
    tagInput.addEventListener('keydown', (event) => {
      if ((event.key === 'Enter' || event.key === ',') && !event.isComposing) {
        event.preventDefault();
        commitTags();
      } else if (event.key === 'Backspace' && !tagInput.value && tags.length) {
        tags.pop();
        renderTags();
      }
    });
    tagInput.addEventListener('input', () => { if (tagInput.value.includes(',')) commitTags(); });
    tagInput.addEventListener('blur', commitTags);

    // Instructions, with Write / Preview.
    const bodyInput = h('textarea', { class: 'input mono skill-body-input', id: `${uid}-body`, rows: '14', spellcheck: 'true', 'aria-label': 'Instructions' });
    const preview = h('div', { class: 'answer skill-preview', hidden: true, tabindex: '0', 'aria-label': 'Instructions preview' });
    preview.addEventListener('click', handleCodeCopy);
    const bodyTabs = segmented([{ value: 'write', label: 'Write' }, { value: 'preview', label: 'Preview' }], 'write', (value) => {
      const showPreview = value === 'preview';
      if (showPreview) preview.innerHTML = bodyInput.value.trim() ? renderMarkdown(bodyInput.value) : '<p class="muted">Nothing to preview yet.</p>';
      preview.hidden = !showPreview;
      bodyInput.hidden = showPreview;
    }, { label: 'Instructions view', compact: true });

    const extrasNote = h('p', { class: 'muted tiny skill-extras' });

    // File view.
    const fileInput = h('textarea', { class: 'input mono skill-file-input', id: `${uid}-file`, rows: '20', spellcheck: 'false', 'aria-label': 'SKILL.md', 'aria-describedby': `${uid}-file-note` });
    const fileNote = h('p', { class: 'field-hint', id: `${uid}-file-note`, role: 'status' });

    const formView = h('div', { class: 'skill-form' },
      creating ? h('div', { class: 'field' }, h('label', { for: nameInput.id, text: 'Name' }), nameInput, nameHint) : null,
      h('div', { class: 'field' },
        h('label', { for: descInput.id, text: 'Description' }), descInput,
        h('p', { class: 'field-hint', id: `${uid}-desc-hint`, text: 'When should Burrow use this skill?' })),
      h('div', { class: 'field' },
        h('label', { for: tagInput.id, text: 'Tags' }), tagBox,
        h('p', { class: 'field-hint', id: `${uid}-tags-hint`, text: 'Press Enter or type a comma to add a tag.' })),
      h('div', { class: 'field' },
        h('div', { class: 'skill-body-head' }, h('label', { for: bodyInput.id, text: 'Instructions' }), bodyTabs),
        bodyInput, preview),
      extrasNote,
    );
    const fileView = h('div', { class: 'skill-file' }, fileNote, fileInput);

    const toggle = h('button', { class: 'link-btn', type: 'button', onclick: () => switchMode() });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const save = h('button', { class: 'btn primary', type: 'button', text: creating ? 'Create skill' : 'Save', onclick: () => submit() });
    const cancel = h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => leave() });

    panel.replaceChildren(
      h('div', { class: 'skill-editor-head' },
        h('h3', { class: 'sub', text: creating ? 'New skill' : `Edit ${d.skill.name}` }), toggle),
      formView, fileView, error,
      h('div', { class: 'modal-actions' }, cancel, save),
    );

    fillForm(fields);
    if (mode === 'file') {
      fileInput.value = initial;
      fileNote.textContent = `This file can't be shown as a form: ${fields.error} Edit it as a file; nothing is lost.`;
    }
    applyMode();
    leaveGuard = () => !dirty() || confirmUnsaved(async () => !!(await submit({ stay: true })));
    (creating ? nameInput : mode === 'form' ? descInput : fileInput).focus();

    function fillForm(p) {
      if (!p.ok) return;
      if (creating) { nameInput.value = p.name; nameTouched = !!p.name; checkName(); }
      descInput.value = p.description;
      tags = [...p.tags];
      renderTags();
      bodyInput.value = p.body;
      bodyTabs.set('write');
      bodyInput.hidden = false;
      preview.hidden = true;
      const keys = Object.keys(p.extra);
      extrasNote.textContent = keys.length ? `Also kept from the file: ${keys.join(', ')}. Use “Edit as file” to change them.` : '';
      extrasNote.hidden = !keys.length;
    }

    function applyMode() {
      formView.hidden = mode !== 'form';
      fileView.hidden = mode !== 'file';
      toggle.textContent = mode === 'form' ? 'Edit as file' : 'Edit as form';
      toggle.setAttribute('aria-pressed', mode === 'file' ? 'true' : 'false');
    }

    function current() {
      if (mode === 'file') return fileInput.value;
      const pending = cleanTags([tagInput.value]);
      return buildSkillMd({
        ...fields,
        name: creating ? nameInput.value.trim() : fields.name,
        description: descInput.value,
        tags: cleanTags([...tags, ...pending]),
        body: bodyInput.value,
      });
    }

    function dirty() {
      return current() !== initial;
    }

    function switchMode() {
      error.textContent = '';
      if (mode === 'form') {
        commitTags();
        fileInput.value = current();
        fileNote.textContent = 'The whole SKILL.md: frontmatter between the “---” lines, then the instructions.';
        mode = 'file';
        applyMode();
        fileInput.focus();
        return;
      }
      const p = parseSkillMd(fileInput.value);
      if (!p.ok) {
        fileNote.textContent = `Can't switch to the form: ${p.error}`;
        fileNote.classList.add('error');
        fileInput.focus();
        return;
      }
      fileNote.classList.remove('error');
      fields = p;
      fillForm(p);
      mode = 'form';
      applyMode();
      descInput.focus();
    }

    // Checks the server would make, shown before the round trip.
    function problem() {
      if (mode === 'file') return null;
      if (creating) {
        nameTouched = true;
        const n = checkName();
        if (n) return [n, nameInput];
      }
      const desc = descInput.value.trim();
      if (!desc) return ['Add a description: when should Burrow use this skill?', descInput];
      if (desc.length > MAX_DESCRIPTION) return [`The description is over ${MAX_DESCRIPTION} characters.`, descInput];
      if (!bodyInput.value.trim()) return ['Add instructions.', bodyInput];
      if (bodyInput.value.length > MAX_BODY) return [`The instructions are over ${MAX_BODY.toLocaleString()} characters; move detail into supporting files.`, bodyInput];
      return null;
    }

    // Returns the saved skill's name, or false.
    async function submit({ stay = false } = {}) {
      if (saving) return false;
      commitTags();
      const bad = problem();
      if (bad) {
        error.textContent = bad[0];
        if (bad[1] === bodyInput && bodyInput.hidden) { bodyTabs.set('write'); bodyInput.hidden = false; preview.hidden = true; }
        bad[1].focus();
        return false;
      }
      error.textContent = '';
      const skillMd = current();
      saving = true;
      save.disabled = true;
      try {
        let saved;
        if (creating) {
          const name = mode === 'form' ? nameInput.value.trim() : undefined;
          const created = await request('/v1/skills', { method: 'POST', body: { name, skill_md: skillMd } });
          saved = created.skill.name;
        } else {
          const body = { skill_md: skillMd };
          // The server keeps the old tags when the file has none; say so explicitly.
          if (!serverReading(skillMd).triggers.length) body.triggers = [];
          await request(`/v1/skills/${encodeURIComponent(d.skill.name)}`, { method: 'PATCH', body });
          saved = d.skill.name;
        }
        leaveGuard = null;
        if (!stay) skillDetail(saved);
        return saved;
      } catch (err) {
        error.textContent = err.message || "Can't reach the server";
        return false;
      } finally {
        saving = false;
        save.disabled = false;
      }
    }

    async function leave() {
      let saved = null;
      if (dirty()) {
        let savedName = null;
        const ok = await confirmUnsaved(async () => { savedName = await submit({ stay: true }); return !!savedName; });
        if (!ok) return;
        saved = savedName;
      }
      leaveGuard = null;
      if (saved || d) skillDetail(saved || d.skill.name);
      else show('skills');
    }
  }

  async function loadOptions() {
    const s = await request('/v1/learning/settings');
    const toggle = (key, label, help) => {
      const input = h('input', { type: 'checkbox' });
      input.checked = !!s[key];
      input.addEventListener('change', async () => {
        try {
          await request('/v1/learning/settings', { method: 'PATCH', body: { [key]: input.checked } });
        } catch (error) {
          input.checked = !input.checked;
          toast(error.message || "Can't reach the server");
        }
      });
      return h('label', { class: 'option-row' }, input, h('div', {}, h('div', { text: label }), h('div', { class: 'muted tiny', text: help })));
    };
    const report = s.last_curator_report;
    const curate = h('button', { class: 'btn small', type: 'button', text: 'Tidy up now', onclick: async () => {
      try {
        await request('/v1/learning/curate', { method: 'POST' });
        toast('Memory and skills tidied', 'info');
        show('options');
      } catch (error) {
        toast(error.message || "Can't reach the server");
      }
    } });
    panel.replaceChildren(
      toggle('memory_enabled', 'Use memory and skills', 'Relevant memories and skills are added to each chat, and Burrow can save new ones.'),
      toggle('review_enabled', 'Learn in the background', 'After some turns, Burrow looks back over the chat for things worth keeping. It only runs when the model is idle.'),
      toggle('auto_apply', 'Save without asking', 'When off, everything Burrow learns waits for your approval. Learning from outside content always waits.'),
      h('div', { class: 'option-row' },
        h('div', {},
          h('div', { text: 'Curator' }),
          h('div', { class: 'muted tiny', text: s.last_curated_at ? `Last run ${formatDate(s.last_curated_at)}${curatorSummary(report)}` : 'Merges duplicates and archives unused learned skills about once a week.' }),
        ),
        curate,
      ),
    );
  }

  show(current);
  return modal;
}

function curatorSummary(r) {
  if (!r) return '';
  const parts = [];
  const dedup = r.memory?.deduplicated?.length || 0;
  const archived = r.skills?.archived?.length || 0;
  const stale = r.skills?.marked_stale?.length || 0;
  if (dedup) parts.push(`${dedup} duplicate${dedup === 1 ? '' : 's'} merged`);
  if (stale) parts.push(`${stale} skill${stale === 1 ? '' : 's'} marked stale`);
  if (archived) parts.push(`${archived} archived`);
  return parts.length ? ` · ${parts.join(', ')}` : ' · nothing to change';
}

/** Search the skill library: popular first, then by name. */
export function filterCatalog(all, query) {
  const q = (query || '').trim().toLowerCase();
  const hits = q ? all.filter((s) => s.name.toLowerCase().includes(q) || (s.description || '').toLowerCase().includes(q)) : all.filter((s) => s.featured);
  return hits.slice().sort((a, b) => (b.featured - a.featured) || a.name.localeCompare(b.name));
}
