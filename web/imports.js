// Share to Burrow: import a skill, MCP server or connector from a post.
//
// The server reads the post, finds what it mentions, scans it and says where
// it fits. Nothing is added until the user approves it here; a clean result
// can be accepted with one tap, anything flagged goes through an approval card.

import { request, postRaw } from './api.js';
import { h, openModal, toast, formatDate } from './ui.js';
import { cardNode } from './learning.js';
import { MEDIA_TYPES, isImportableLink, verdictLabel, targetLabel, canOneTap } from './import-links.js';

export { isImportableLink };

const FINAL = new Set(['ready', 'needs_input', 'failed']);

const STATE_LABEL = {
  installed: 'Already added', staged: 'Waiting for your approval', approved: 'Added: every chat can use it', saved: 'Saved for later: no chat uses it yet', rejected: 'Rejected',
  dismissed: 'Dismissed', unresolved: 'Not found',
};

function targetsFor(c, projects) {
  if (c.kind === 'skill') return [{ label: 'All projects', body: { target: 'library' } }, ...projects.map((p) => ({ label: `Only project: ${p.name}`, body: { target: 'project', project_id: p.id } }))];
  if (c.kind === 'mcp') return [{ label: 'MCP servers', body: { target: 'mcp' } }];
  if (c.kind === 'connector') return [{ label: 'Connectors', body: { target: 'connector' } }];
  return [];
}

function recBody(rec) {
  return rec?.target === 'project' ? { target: 'project', project_id: rec.project_id } : { target: rec?.target };
}

function safeLink(url, text) {
  return /^https:\/\//i.test(url || '') ? h('a', { href: url, target: '_blank', rel: 'noopener noreferrer', text: text || url }) : h('span', { text: text || url || '' });
}

async function loadProjects() {
  try { return (await request('/v1/projects', { query: { limit: 200 } })).data || []; } catch { return []; }
}

async function uploadAll(files) {
  const ids = [];
  for (const f of files) {
    const v = await postRaw('/v1/imports/media', f, f.type || 'application/octet-stream');
    ids.push(v.media_id);
  }
  return ids;
}

/** Open the import sheet: a new import from `url`/`text`, or an existing one by `importId`. */
export function openImportSheet({ url = '', text = '', importId = null, projectId = null, onChanged } = {}) {
  const body = h('div', { class: 'import-sheet' });
  let closed = false;
  let timer = null;
  let projects = [];
  const cards = new Map();
  const modal = openModal({ title: 'Add from a post', content: body, wide: true, onClose: () => { closed = true; clearTimeout(timer); } });
  loadProjects().then((p) => { projects = p; });

  function startForm() {
    const link = h('input', { type: 'url', class: 'input', placeholder: 'Paste a link to a post or repo', value: url, 'aria-label': 'Link' });
    const pasted = h('textarea', { class: 'input', rows: 4, placeholder: 'Or paste the post’s text', 'aria-label': 'Post text' });
    pasted.value = text;
    const files = h('input', { type: 'file', multiple: true, accept: MEDIA_TYPES, 'aria-label': 'Screenshots or video' });
    const project = h('select', { class: 'input', 'aria-label': 'Project' }, h('option', { value: '', text: 'Let Burrow pick' }));
    loadProjects().then((list) => {
      for (const p of list) project.append(h('option', { value: p.id, text: p.name, selected: p.id === projectId }));
    });
    const go = h('button', { class: 'btn primary', type: 'submit', text: 'Find what it mentions' });
    const form = h('form', { class: 'import-form' },
      h('p', { class: 'muted small', text: 'Share a post from GitHub, Reddit, X, Instagram, YouTube or TikTok. Burrow finds the skills, MCP servers and connectors it mentions, checks them, and asks before adding anything.' }),
      h('label', { class: 'field' }, h('span', { text: 'Link' }), link),
      h('label', { class: 'field' }, h('span', { text: 'Text (optional)' }), pasted),
      h('label', { class: 'field' }, h('span', { text: 'Screenshots or a video (optional)' }), files),
      h('label', { class: 'field' }, h('span', { text: 'For project' }), project),
      h('div', { class: 'import-actions' }, go),
    );
    form.addEventListener('submit', async (e) => {
      e.preventDefault();
      if (!link.value.trim() && !pasted.value.trim() && !files.files.length) { toast('Paste a link, some text, or add a screenshot.'); return; }
      go.disabled = true; go.textContent = 'Starting…';
      try {
        const media_ids = await uploadAll([...files.files]);
        const v = await request('/v1/imports', { method: 'POST', body: {
          ...(link.value.trim() ? { url: link.value.trim() } : {}), ...(pasted.value.trim() ? { text: pasted.value.trim() } : {}),
          media_ids, ...(project.value ? { project_id: project.value } : {}),
        } });
        show(v);
      } catch (error) {
        toast(error.message || "Can't reach the server");
        go.disabled = false; go.textContent = 'Find what it mentions';
      }
    });
    body.replaceChildren(form);
    link.focus();
  }

  async function refresh(id) {
    if (closed) return;
    try { show(await request(`/v1/imports/${id}`)); } catch (error) { body.replaceChildren(h('p', { class: 'muted', text: error.message })); }
  }

  function show(imp) {
    if (closed) return;
    clearTimeout(timer);
    if (!FINAL.has(imp.status)) timer = setTimeout(() => refresh(imp.id), 1000);
    body.replaceChildren(header(imp), ...content(imp));
  }

  function header(imp) {
    const d = imp.decoded || {};
    return h('div', { class: 'import-head' },
      h('div', { class: 'import-title', text: d.title || imp.url || 'Pasted post' }),
      imp.url ? h('div', { class: 'muted small' }, safeLink(imp.url)) : null,
      (d.via || []).length ? h('div', { class: 'muted small', text: `Read from ${d.via.join(', ')}` }) : null,
      ...(d.notes || []).map((n) => h('div', { class: 'muted small', text: n })),
    );
  }

  function content(imp) {
    if (!FINAL.has(imp.status)) return [h('p', { class: 'import-progress', role: 'status', text: imp.stage_note || 'Working…' })];
    if (imp.status === 'failed') {
      const again = h('button', { class: 'btn primary', type: 'button', text: 'Try again', onclick: async () => {
        again.disabled = true; again.textContent = 'Starting…';
        try { show(await request(`/v1/imports/${imp.id}/retry`, { method: 'POST' })); onChanged?.(); }
        catch (error) { toast(error.message); again.disabled = false; again.textContent = 'Try again'; }
      } });
      return [h('p', { class: 'import-error', text: imp.error || 'The import failed.' }), h('div', { class: 'import-actions' }, again, h('button', { class: 'btn', type: 'button', text: 'Start over', onclick: () => { url = imp.url || url; startForm(); } }))];
    }
    if (imp.status === 'needs_input') return [needsInput(imp)];
    const cands = (imp.candidates || []).filter((c) => c.state !== 'dismissed');
    const gone = (imp.candidates || []).filter((c) => c.state === 'dismissed');
    const out = [cands.length
      ? h('div', { class: 'import-list' }, cands.map((c) => candidateNode(imp, c)))
      : h('p', { class: 'muted', text: gone.length ? 'You dismissed everything this post had.' : 'Nothing to add was mentioned in this post.' })];
    if (gone.length) {
      out.push(h('div', { class: 'import-dismissed' }, h('h4', { class: 'sub', text: 'Dismissed' }), gone.map((c) => h('div', { class: 'import-actions' },
        h('span', { text: `${c.name} (${c.kind === 'mcp' ? 'MCP server' : c.kind})` }),
        h('button', { class: 'btn small', type: 'button', text: 'Bring back', onclick: async (e) => {
          e.currentTarget.disabled = true;
          try { await request(`/v1/imports/${imp.id}/candidates/${c.id}/restore`, { method: 'POST', body: {} }); onChanged?.(); await refresh(imp.id); }
          catch (error) { toast(error.message || "Can't reach the server"); e.currentTarget.disabled = false; }
        } })))));
    }
    return out;
  }

  function needsInput(imp) {
    const shot = imp.needs === 'screenshot';
    const pasted = h('textarea', { class: 'input', rows: 5, placeholder: 'Paste the post’s text here', 'aria-label': 'Post text' });
    const files = h('input', { type: 'file', multiple: true, accept: MEDIA_TYPES, 'aria-label': 'Screenshot' });
    const go = h('button', { class: 'btn primary', type: 'button', text: 'Continue' });
    go.addEventListener('click', async () => {
      if (!pasted.value.trim() && !files.files.length) { toast(shot ? 'Add a screenshot or paste the text.' : 'Paste the text.'); return; }
      go.disabled = true;
      try {
        const media_ids = await uploadAll([...files.files]);
        show(await request(`/v1/imports/${imp.id}/input`, { method: 'POST', body: { ...(pasted.value.trim() ? { text: pasted.value.trim() } : {}), media_ids } }));
      } catch (error) { toast(error.message); go.disabled = false; }
    });
    return h('div', { class: 'import-needs' },
      h('p', { text: imp.stage_note || (shot ? 'Burrow couldn’t read this post. Add a screenshot or paste its text.' : 'Paste the post’s text.') }),
      pasted, files, h('div', { class: 'import-actions' }, go));
  }

  function candidateNode(imp, c) {
    const scan = c.scan || {};
    const rec = c.recommendation || {};
    const node = h('div', { class: `import-cand verdict-${scan.verdict || 'none'}` });
    node.append(h('div', { class: 'import-cand-head' },
      h('span', { class: 'import-cand-name', text: c.name }),
      h('span', { class: 'chip small', text: c.kind === 'mcp' ? 'MCP server' : c.kind }),
      c.source?.generated ? h('span', { class: 'chip small', text: 'Written from this post' }) : null,
      scan.verdict ? h('span', { class: `chip small chip-${scan.verdict}`, text: verdictLabel(scan.verdict) }) : null,
      STATE_LABEL[c.state] ? h('span', { class: 'chip small', text: STATE_LABEL[c.state] }) : null,
    ));
    const src = c.source?.url || (c.source?.repo ? `https://github.com/${c.source.repo}` : '');
    if (src) node.append(h('div', { class: 'muted small' }, safeLink(src), c.source?.sha && c.source.sha !== 'HEAD' ? h('span', { text: ` @ ${c.source.sha.slice(0, 12)}` }) : null));
    if (c.evidence) node.append(h('div', { class: 'import-evidence small', text: `“${c.evidence}”` }));
    if (c.source?.generated && c.source?.preview) {
      node.append(h('details', { class: 'import-preview' }, h('summary', { text: 'Read the skill' }), h('pre', { class: 'small', text: c.source.preview })));
    }
    for (const f of (scan.flags || []).slice(0, 8)) node.append(h('div', { class: 'import-flag small', text: f }));
    if (c.state === 'found' || c.state === 'staged') for (const n of (scan.notes || []).slice(0, 4)) node.append(h('div', { class: 'muted small', text: n }));
    if (c.state === 'found' && rec.reason) node.append(h('div', { class: 'import-reason small', text: `Best fit: ${targetLabel(rec)}. ${rec.reason}` }));

    const actions = h('div', { class: 'import-actions' });
    const busy = (on) => actions.querySelectorAll('button,select').forEach((b) => { b.disabled = on; });
    const post = async (what, payload) => {
      busy(true);
      try {
        const v = await request(`/v1/imports/${imp.id}/candidates/${c.id}/${what}`, { method: 'POST', body: payload || {} });
        if (v?.card) cards.set(v.card.id, v.card);
        onChanged?.();
        if (what === 'accept') toast(payload?.target === 'later' ? `Saved ${c.name} for later. Find it under Archived in your Library skills.` : `Added ${c.name}.`, 'success');
        await refresh(imp.id);
      } catch (error) { toast(error.message || "Can't reach the server"); busy(false); }
    };
    if (c.state === 'found' && scan.verdict !== 'block') {
      if (canOneTap(c)) actions.append(h('button', { class: 'btn small primary', type: 'button', text: `Add to ${targetLabel(rec)}`, onclick: () => post('accept', recBody(rec)) }));
      else if (targetLabel(rec)) actions.append(h('button', { class: 'btn small primary', type: 'button', text: 'Review before adding', onclick: () => post('stage', recBody(rec)) }));
      const options = targetsFor(c, projects);
      if (options.length > 1 || (!targetLabel(rec) && options.length)) {
        const pick = h('select', { class: 'input small', 'aria-label': `Where to add ${c.name}` }, h('option', { value: '', text: 'Somewhere else…' }), options.map((o, i) => h('option', { value: String(i), text: o.label })));
        pick.addEventListener('change', () => { if (pick.value) post('stage', options[Number(pick.value)].body); });
        actions.append(pick);
      }
      if (c.kind === 'skill') {
        actions.append(h('button', { class: 'btn small', type: 'button', text: 'Save for later', title: 'Keep it in your Library, archived: no chat uses it until you restore it.',
          onclick: () => post(scan.verdict === 'clean' ? 'accept' : 'stage', { target: 'later' }) }));
      }
    }
    if (c.kind === 'skill' && c.state === 'approved') actions.append(h('button', { class: 'btn small', type: 'button', text: 'Save for later instead', title: 'Archive it in your Library so no chat uses it until you turn it back on.', onclick: () => post('later') }));
    if (c.kind === 'skill' && c.state === 'saved') actions.append(h('button', { class: 'btn small primary', type: 'button', text: 'Use in every chat', onclick: () => post('use') }));
    if (c.state === 'found') actions.append(h('button', { class: 'btn small', type: 'button', text: 'Dismiss', onclick: () => post('dismiss') }));
    if (actions.children.length) node.append(actions);
    if (c.state === 'staged' && c.card_id) {
      const slot = h('div', { class: 'import-card' });
      node.append(slot);
      const put = (card) => slot.replaceChildren(cardNode(card, () => refresh(imp.id).then(() => onChanged?.())));
      if (cards.has(c.card_id)) put(cards.get(c.card_id));
      else request('/v1/learning/cards', { query: { status: 'pending', limit: 200 } }).then((v) => {
        const card = (v.data || []).find((x) => x.id === c.card_id);
        if (card) { cards.set(card.id, card); put(card); }
      }).catch(() => {});
    }
    return node;
  }

  if (importId) refresh(importId);
  else startForm();
  return modal;
}

/** Recent imports, each opening its sheet. */
export async function renderImportsList(container, { onChanged } = {}) {
  container.replaceChildren(h('p', { class: 'muted small', text: 'Loading…' }));
  let rows;
  try { rows = (await request('/v1/imports')).data || []; } catch (error) {
    container.replaceChildren(h('p', { class: 'muted small', text: error.message || "Can't reach the server" }));
    return;
  }
  const list = h('div', { class: 'library-list' });
  if (!rows.length) list.append(h('p', { class: 'muted small', text: 'Nothing imported yet. Share a post that mentions a skill or MCP server.' }));
  for (const r of rows) {
    const waiting = Number(r.waiting) || 0;
    list.append(h('button', { class: 'library-row import-row', type: 'button', onclick: () => openImportSheet({ importId: r.id, onChanged: () => { onChanged?.(); renderImportsList(container, { onChanged }); } }) },
      h('div', { class: 'library-main' },
        h('div', { class: 'library-title' }, h('span', { class: 'library-name', text: r.title || r.url || 'Pasted post' })),
        h('div', { class: 'muted small', text: `${r.status === 'ready' ? `${r.candidates} found` : (r.stage_note || r.status)}${waiting ? ` · ${waiting} waiting for approval` : ''} · ${formatDate(r.created_at)}` }),
      )));
  }
  container.replaceChildren(
    h('div', { class: 'library-head' }, h('h3', { text: 'Imports' }),
      h('button', { class: 'btn primary', type: 'button', text: 'Add from a post', onclick: () => openImportSheet({ onChanged: () => { onChanged?.(); renderImportsList(container, { onChanged }); } }) })),
    list);
}
