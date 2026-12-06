// Advisor: opt-in second opinion from up to three user-chosen advisors, tried in
// order, each answer shown with its attribution. Settings section plus the
// advice card rendered under a message.
import { request } from './api.js';
import { h, toast, formatDate } from './ui.js';

function section(title) { return h('section', { class: 'settings-section' }, h('h3', { text: title })); }

// Once we know the advisor is off, "Ask advisor" is no longer offered under replies.
let knownOff = false;
export const advisorKnownOff = () => knownOff;
const isAdvisorOff = (error) => /advisor is off/i.test(error?.message || '');

/** Friendly name for an advisor id: an account (claude, codex[:model]) or an engine model. */
const AGENT_NAMES = { claude: 'Claude', codex: 'Codex' };
let modelNames = new Map();
export function advisorLabel(id) {
  if (!id) return 'unknown model';
  const [provider, model] = String(id).split(':');
  if (AGENT_NAMES[provider]) return model ? `${AGENT_NAMES[provider]} (your account, ${model})` : `${AGENT_NAMES[provider]} (your account)`;
  return modelNames.get(id) || id;
}

const SLOT_LABELS = ['First choice', 'If that fails', 'If both fail'];

/** The Advisor settings section (opt-in toggle, up to three advisors in order, bounds). */
export function advisorSection() {
  const node = section('Advisor');
  const placeholder = h('p', { class: 'muted small', text: 'Loading…' });
  node.append(placeholder);
  (async () => {
    let settings;
    let models;
    try {
      [settings, models] = await Promise.all([request('/v1/advisor/settings'), request('/v1/advisor/models')]);
    } catch (error) {
      placeholder.replaceWith(h('p', { class: 'muted small', text: error.message || "Can't reach the server" }));
      return;
    }
    try {
      const all = await request('/v1/models', { query: { all: 1 } });
      modelNames = new Map((all?.data || []).filter((m) => m.id && m.name).map((m) => [m.id, m.name]));
    } catch { /* ids still work as labels */ }
    const ids = Array.isArray(models?.data) ? models.data : [];
    const agents = Array.isArray(models?.agents) ? models.agents : [];
    const chosen = Array.isArray(settings?.models) && settings.models.length ? settings.models : (settings?.model ? [settings.model] : []);
    const choices = [...agents.map((a) => a.id), ...ids];
    knownOff = !settings?.enabled;
    const enabled = h('input', { type: 'checkbox' });
    enabled.checked = !!settings?.enabled;
    const selects = SLOT_LABELS.map((label, i) => {
      const select = h('select', { 'aria-label': `Advisor: ${label.toLowerCase()}` });
      select.append(h('option', { value: '', text: i === 0 ? (choices.length ? 'Choose an advisor' : 'No advisors available') : 'None' }));
      if (agents.length) {
        const group = h('optgroup', { label: 'Your signed-in accounts' });
        for (const a of agents) group.append(h('option', { value: a.id, text: advisorLabel(a.id) }));
        select.append(group);
      }
      if (ids.length) {
        const group = h('optgroup', { label: 'Models on this server' });
        for (const id of ids) group.append(h('option', { value: id, text: advisorLabel(id) }));
        select.append(group);
      }
      // A saved advisor that is not offered right now (engine down, no workspace) stays visible.
      const saved = chosen[i];
      if (saved && !choices.includes(saved)) select.append(h('option', { value: saved, text: `${advisorLabel(saved)} (not available now)` }));
      select.value = saved || '';
      return select;
    });
    const fields = selects.map((select, i) => h('label', { class: 'field' }, h('span', { text: SLOT_LABELS[i] }), select));
    const tokens = h('input', { type: 'number', min: '256', max: '8192', step: '256', 'aria-label': 'Maximum tokens per review' });
    tokens.value = String(settings?.max_tokens ?? 2048);
    const save = h('button', { class: 'btn', type: 'button', text: 'Save' });
    const status = h('p', { class: 'muted small', role: 'status' });
    const options = h('div', {},
      ...fields,
      h('p', { class: 'muted small', text: 'Burrow asks your first choice. If it fails, it asks the next one. Each review shows who answered and who failed. Claude and Codex use your own signed-in account and count against its usage.' }),
      models?.engine_error ? h('p', { class: 'muted small', text: "This server's own models aren't answering right now, so only your accounts are listed." }) : null,
      h('details', {}, h('summary', { text: 'Advanced: review length' }), h('label', { class: 'field' }, h('span', { text: 'Maximum tokens per review' }), tokens)),
    );
    const form = h('div', {},
      h('p', { class: 'muted', text: 'Get a second opinion on a reply from an advisor you choose. You decide whether to use its advice; it does not change your work or memory.' }),
      h('div', { class: 'settings-row' }, h('label', { class: 'toggle' }, enabled, 'Enable second opinions')),
      options,
      h('div', { class: 'settings-row' }, save),
      status,
    );
    const picked = () => {
      const out = [];
      for (const s of selects) {
        if (!s.value) break;
        if (!out.includes(s.value)) out.push(s.value);
      }
      return out;
    };
    const sync = () => {
      options.hidden = !enabled.checked;
      for (const s of selects) s.disabled = !enabled.checked;
      tokens.disabled = !enabled.checked;
      // A backup slot opens once the slot before it is set.
      fields.forEach((f, i) => { if (i > 0) f.hidden = !selects[i - 1].value; });
      const none = !choices.length && !chosen.length;
      save.disabled = enabled.checked && none;
      if (enabled.checked && none) status.textContent = 'No advisors are available. You can turn this off or try Settings again after reconnecting.';
    };
    enabled.addEventListener('change', sync);
    selects.forEach((s) => s.addEventListener('change', sync));
    placeholder.replaceWith(form);
    sync();
    save.addEventListener('click', async () => {
      const list = picked();
      if (enabled.checked && (!list.length || !tokens.reportValidity())) { status.textContent = 'Choose at least one advisor and a valid review length.'; return; }
      save.disabled = true;
      status.textContent = '';
      try {
        const body = { enabled: enabled.checked, models: list, max_tokens: Number(tokens.value) || undefined };
        await request('/v1/advisor/settings', { method: 'PATCH', body });
        knownOff = !enabled.checked || !list.length;
        status.textContent = enabled.checked
          ? (list.length ? `Advisor on · ${list.map(advisorLabel).join(' → ')}` : 'Advisor is on, but no advisor is chosen yet.')
          : 'Advisor off.';
        toast('Advisor settings saved', 'info');
      } catch (error) {
        status.textContent = error.message || "Can't reach the server. Nothing changed.";
      } finally {
        sync();
      }
    });
    node.append(await recentReviews());
  })();
  return node;
}

/** Recent advice with model attribution (newest first). */
async function recentReviews() {
  const wrap = h('div', {});
  try {
    const res = await request('/v1/advisor/reviews', { query: { limit: 10 } });
    const list = Array.isArray(res?.data) ? res.data : [];
    if (!list.length) return wrap;
    wrap.append(h('div', { class: 'settings-row' }, h('span', { class: 'label', text: 'Recent advice' })));
    for (const r of list) {
      wrap.append(h('div', { class: 'card-row' },
        adviceCard(r),
        h('div', { class: 'muted tiny', text: formatDate(r.created_at) }),
      ));
    }
  } catch {
    // The settings section stays usable without the history.
  }
  return wrap;
}

/** One advice card: labeled opinion, who answered (and who failed first), reviewed revision. */
export function adviceCard(review) {
  const ok = review.status === 'done';
  const node = h('div', { class: `learned-card advisor-card ${ok ? '' : 'status-rejected'}`, dataset: { reviewId: review.id } });
  const reviewed = review.reviewed || {};
  node.append(h('div', { class: 'learned-head' },
    h('span', { class: 'learned-kind', text: `Advisor · ${advisorLabel(review.model)}` }),
    h('span', { class: `chip ${ok ? '' : 'chip-rejected'}`, text: ok ? 'Opinion' : 'Failed' }),
  ));
  if (ok) {
    node.append(h('div', { class: 'learned-summary', text: review.advice || '' }));
  } else {
    node.append(h('div', { class: 'learned-summary', text: review.error || 'The review failed.' }));
  }
  const failed = (Array.isArray(review.attempts) ? review.attempts : []).filter((a) => !a.ok);
  if (ok && failed.length) {
    node.append(h('div', { class: 'learned-why muted small', text: `Answered after ${failed.map((a) => `${advisorLabel(a.model)} failed (${a.error || 'no answer'})`).join('; ')}.` }));
  }
  const refs = [
    reviewed.message_id ? `message ${String(reviewed.message_id).slice(0, 8)}…` : null,
    reviewed.run_id ? `run ${String(reviewed.run_id).slice(0, 8)}…` : null,
  ].filter(Boolean).join(' · ');
  node.append(h('div', { class: 'learned-why muted small', text: `Opinion only — nothing was applied or remembered. Reviewed ${refs || 'the selected message'}.` }));
  return node;
}

/** Ask the advisor about one message; render the attributed advice under it. */
export async function askAdvisor(message, messageEl) {
  const actions = messageEl.querySelectorAll('[data-action="advisor"]');
  actions.forEach((b) => { b.disabled = true; });
  let list = messageEl.querySelector('.advisor-list');
  if (!list) {
    list = h('div', { class: 'learned-list advisor-list' });
    const anchor = messageEl.querySelector('.message-actions');
    messageEl.insertBefore(list, anchor);
  }
  const pending = h('div', { class: 'learned-card advisor-card' },
    h('div', { class: 'learned-head' }, h('span', { class: 'learned-kind', text: 'Advisor' })),
    h('div', { class: 'learned-why muted small', text: 'Asking the advisor… (foreground chat goes first)' }));
  list.append(pending);
  try {
    const review = await request('/v1/advisor/reviews', { method: 'POST', body: { message_id: message.id } });
    pending.replaceWith(adviceCard(review));
  } catch (error) {
    pending.remove();
    if (isAdvisorOff(error)) {
      knownOff = true;
      document.querySelectorAll('[data-action="advisor"]').forEach((b) => b.remove());
      toast('Second opinions are turned off. You can turn them on in Settings › Advisor.', 'info');
    } else toast(error.message || "Can't reach the server");
  } finally {
    actions.forEach((b) => { b.disabled = false; });
  }
}
