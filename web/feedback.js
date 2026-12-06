// In-app feedback: an always-visible button opens a small chat-like panel to
// write to the admins, point at a section of the page and attach pictures.
// "Sent" lists what you sent before, with the admin's status and note.
import { request, uploadFile, blobToDataUrl } from './api.js';
import { h, icon, toast, formatDate } from './ui.js';
import { pickTarget, cssSelector, describe, excerpt, sanitizeSnippet } from './feedback-picker.js';

const MAX_IMAGES = 6;
const MAX_MESSAGE = 8000;
const STATUS_LABEL = { new: 'Sent', seen: 'Seen', resolved: 'Resolved' };

function isBlock(node) {
  try {
    const d = getComputedStyle(node).display;
    return !(d.startsWith('inline') || d === 'contents' || d === 'none');
  } catch { return true; }
}

/**
 * Mount the feedback button(s) and panel. `rail` gets a rail-style button for
 * wide screens; a small edge tab covers phones, where the rail is a tab bar
 * that hides inside a chat.
 */
export function installFeedback({ shell, rail, version = '' }) {
  let open = false;
  let tab = 'new';
  let section = null;          // { selector, text, html, rect, label }
  let images = [];             // { file, url, id, error, busy }
  let sending = false;
  let picker = null;

  const railButton = h('button', { class: 'rail-link feedback-rail', type: 'button', 'aria-haspopup': 'dialog', 'aria-expanded': 'false', title: 'Send feedback', onclick: () => toggle() },
    icon('feedback', 22), h('span', { class: 'rail-label', text: 'Feedback' }));
  const edgeButton = h('button', { class: 'feedback-edge', type: 'button', 'aria-haspopup': 'dialog', 'aria-expanded': 'false', 'aria-label': 'Send feedback', title: 'Send feedback', onclick: () => toggle() },
    icon('feedback', 20));
  rail?.append(railButton);

  const log = h('div', { class: 'feedback-log', 'aria-live': 'polite' },
    bubble('them', 'Tell us what to fix or improve. Point at the part of the page you mean, or attach a picture.'));
  const chips = h('div', { class: 'feedback-chips' });
  const input = h('textarea', { class: 'feedback-input', rows: '3', maxlength: String(MAX_MESSAGE), placeholder: 'What should change?', 'aria-label': 'Feedback message' });
  const fileInput = h('input', { type: 'file', accept: 'image/*', multiple: true, hidden: true });
  const pointBtn = h('button', { class: 'btn small', type: 'button', onclick: () => startPicker() }, icon('target', 16), h('span', { text: 'Point at something' }));
  const attachBtn = h('button', { class: 'btn small', type: 'button', onclick: () => fileInput.click() }, icon('image', 16), h('span', { text: 'Attach picture' }));
  const sendBtn = h('button', { class: 'btn small primary feedback-send', type: 'button', text: 'Send', onclick: () => send() });
  const error = h('p', { class: 'form-error feedback-error', role: 'alert' });
  const compose = h('div', { class: 'feedback-compose' }, log, chips, input, error,
    h('div', { class: 'feedback-actions' }, pointBtn, attachBtn, h('span', { class: 'feedback-spacer' }), sendBtn), fileInput);
  const sentList = h('div', { class: 'feedback-sent', hidden: true });

  const tabNew = h('button', { type: 'button', class: 'feedback-tab', role: 'tab', text: 'New', onclick: () => showTab('new') });
  const tabSent = h('button', { type: 'button', class: 'feedback-tab', role: 'tab', text: 'Sent', onclick: () => showTab('sent') });
  const panel = h('section', { class: 'feedback-panel', role: 'dialog', 'aria-label': 'Feedback', hidden: true },
    h('header', { class: 'feedback-head' },
      h('h2', { text: 'Feedback' }),
      h('div', { class: 'feedback-tabs', role: 'tablist', 'aria-label': 'Feedback' }, tabNew, tabSent),
      h('button', { class: 'icon-btn', type: 'button', 'aria-label': 'Close feedback', title: 'Close', onclick: () => toggle(false) }, icon('close', 18))),
    compose, sentList);
  shell.append(edgeButton, panel);

  fileInput.addEventListener('change', () => { addFiles([...fileInput.files]); fileInput.value = ''; });
  input.addEventListener('paste', (event) => {
    const files = [...(event.clipboardData?.files || [])].filter((f) => f.type.startsWith('image/'));
    if (files.length) { event.preventDefault(); addFiles(files); }
  });
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter' && (event.metaKey || event.ctrlKey)) { event.preventDefault(); send(); }
  });
  panel.addEventListener('keydown', (event) => { if (event.key === 'Escape' && !picker) { event.stopPropagation(); toggle(false); } });

  function bubble(who, text, extra = null) {
    return h('div', { class: `feedback-bubble ${who}` }, h('p', { text }), extra);
  }

  function toggle(next = !open) {
    open = next;
    panel.hidden = !open;
    for (const b of [railButton, edgeButton]) b.setAttribute('aria-expanded', String(open));
    railButton.classList.toggle('active', open);
    if (open) { showTab(tab); if (tab === 'new') input.focus(); }
  }

  function showTab(next) {
    tab = next;
    tabNew.setAttribute('aria-selected', String(tab === 'new'));
    tabSent.setAttribute('aria-selected', String(tab === 'sent'));
    compose.hidden = tab !== 'new';
    sentList.hidden = tab !== 'sent';
    if (tab === 'sent') loadSent();
  }

  function renderChips() {
    chips.replaceChildren();
    if (section) {
      chips.append(h('span', { class: 'feedback-chip', title: section.selector },
        icon('target', 14), h('span', { class: 'feedback-chip-text', text: `Section: ${section.label}` }),
        h('button', { type: 'button', class: 'feedback-chip-x', 'aria-label': 'Remove section', onclick: () => { section = null; renderChips(); } }, icon('close', 14))));
    }
    for (const img of images) {
      chips.append(h('span', { class: `feedback-thumb${img.error ? ' failed' : ''}${img.busy ? ' busy' : ''}`, title: img.error || img.file.name },
        img.url ? h('img', { src: img.url, alt: img.file.name || 'Attached picture' }) : null,
        h('button', { type: 'button', class: 'feedback-chip-x', 'aria-label': `Remove ${img.file.name || 'picture'}`, onclick: () => removeImage(img) }, icon('close', 12))));
    }
    attachBtn.disabled = images.length >= MAX_IMAGES;
  }

  function removeImage(img) {
    images = images.filter((x) => x !== img);
    renderChips();
  }

  function addFiles(files) {
    for (const file of files) {
      if (!file.type.startsWith('image/')) { toast(`${file.name} is not a picture`); continue; }
      if (images.length >= MAX_IMAGES) { toast(`Attach at most ${MAX_IMAGES} pictures`); break; }
      const img = { file, url: '', id: null, error: '', busy: true };
      images.push(img);
      blobToDataUrl(file).then((url) => { img.url = url; renderChips(); }).catch(() => {});
      img.upload = uploadFile(file).then((r) => { img.id = r.id; }).catch((e) => { img.error = e.message || 'Upload failed'; })
        .finally(() => { img.busy = false; renderChips(); });
    }
    renderChips();
  }

  async function send() {
    if (sending) return;
    const message = input.value.trim();
    error.textContent = '';
    if (!message) { error.textContent = 'Write what you would like changed.'; input.focus(); return; }
    sending = true; sendBtn.disabled = true; sendBtn.textContent = 'Sending…';
    try {
      await Promise.all(images.map((i) => i.upload));
      const failed = images.find((i) => i.error);
      if (failed) throw new Error(`A picture didn't upload (${failed.error}). Remove it or try again.`);
      const body = {
        message,
        page: `${location.pathname}${location.hash}`,
        client: 'web',
        app_version: version,
        viewport: { width: innerWidth, height: innerHeight, dpr: devicePixelRatio || 1 },
        section: section ? { selector: section.selector, text: section.text, html: section.html, rect: section.rect } : null,
        image_ids: images.map((i) => i.id),
      };
      await request('/v1/feedback', { method: 'POST', body });
      const sentLabel = section ? `Section: ${section.label}` : '';
      log.append(bubble('me', message, sentLabel || images.length
        ? h('p', { class: 'feedback-bubble-meta', text: [sentLabel, images.length ? `${images.length} picture${images.length > 1 ? 's' : ''}` : ''].filter(Boolean).join(' · ') })
        : null), bubble('them', 'Thanks, sent to the admins. You can follow it under Sent.'));
      log.scrollTop = log.scrollHeight;
      input.value = '';
      section = null;

      images = [];
      renderChips();
    } catch (e) {
      error.textContent = e.message || "Can't reach the server";
    } finally {
      sending = false; sendBtn.disabled = false; sendBtn.textContent = 'Send';
    }
  }

  async function loadSent() {
    sentList.replaceChildren(h('p', { class: 'muted small', text: 'Loading…' }));
    try {
      const r = await request('/v1/feedback/mine', { query: { limit: 50 } });
      const rows = Array.isArray(r?.data) ? r.data : [];
      if (!rows.length) { sentList.replaceChildren(h('p', { class: 'muted small', text: 'Nothing sent yet.' })); return; }
      sentList.replaceChildren(...rows.map((f) => h('article', { class: 'feedback-item' },
        h('div', { class: 'feedback-item-head' },
          h('span', { class: `badge feedback-status ${f.status}`, text: STATUS_LABEL[f.status] || f.status }),
          h('span', { class: 'muted tiny', text: formatDate(f.created_at) }),
          f.page ? h('span', { class: 'muted tiny feedback-page', text: f.page }) : null),
        h('p', { class: 'feedback-item-msg', text: f.message }),
        f.section ? h('p', { class: 'muted tiny', text: `Section: ${f.section.selector}` }) : null,
        f.images?.length ? h('p', { class: 'muted tiny', text: `${f.images.length} picture${f.images.length > 1 ? 's' : ''}` }) : null,
        f.admin_note ? h('p', { class: 'feedback-note' }, h('strong', { text: 'Admin: ' }), f.admin_note) : null)));
    } catch (e) {
      sentList.replaceChildren(h('p', { class: 'form-error', text: e.message || "Can't reach the server" }));
    }
  }

  // ---------- "Point at something" ----------

  function ours(node) {
    return !!node && (panel.contains(node) || railButton.contains(node) || edgeButton.contains(node) || picker?.root.contains(node));
  }

  function startPicker() {
    if (picker) return;
    const box = h('div', { class: 'feedback-pick-box', hidden: true });
    const label = h('div', { class: 'feedback-pick-label', hidden: true });
    const cancel = h('button', { class: 'btn small', type: 'button', text: 'Cancel', onclick: () => stopPicker() });
    const hint = h('div', { class: 'feedback-pick-hint', role: 'status' }, h('span', { text: 'Click the part of the page you mean. Esc cancels.' }), cancel);
    const root = h('div', { class: 'feedback-pick', 'aria-hidden': 'false' }, box, label, hint);
    document.body.append(root);
    panel.hidden = true;
    let target = null;

    const at = (event) => {
      const el = document.elementFromPoint(event.clientX, event.clientY);
      if (!el || ours(el) || el === document.documentElement || el === document.body) return null;
      return pickTarget(el, isBlock);
    };
    const show = (t) => {
      target = t;
      if (!t) { box.hidden = true; label.hidden = true; return; }
      const r = t.getBoundingClientRect();
      Object.assign(box.style, { left: `${r.left}px`, top: `${r.top}px`, width: `${r.width}px`, height: `${r.height}px` });
      label.textContent = describe(t, t.innerText || t.textContent);
      const above = r.top > 64; // keep clear of the hint bar at the top
      Object.assign(label.style, { left: `${Math.max(4, Math.min(r.left, innerWidth - 260))}px`, top: `${above ? r.top - 26 : Math.max(Math.min(r.bottom + 4, innerHeight - 26), 60)}px` });
      box.hidden = false; label.hidden = false;
    };
    const move = (event) => { if (!ours(event.target)) show(at(event)); };
    const block = (event) => {
      if (ours(event.target)) return;
      event.preventDefault();
      event.stopPropagation();
    };
    const click = (event) => {
      if (ours(event.target)) return;
      event.preventDefault();
      event.stopPropagation();
      const t = at(event) || target;
      if (t) choose(t);
    };
    const key = (event) => { if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); stopPicker(); } };
    const scroll = () => { if (target) show(target); };
    const listeners = [['pointermove', move], ['pointerdown', block], ['mousedown', block], ['pointerup', block], ['mouseup', block], ['click', click], ['dblclick', block], ['contextmenu', block], ['keydown', key], ['scroll', scroll]];
    for (const [type, fn] of listeners) window.addEventListener(type, fn, true);
    picker = { root, listeners };
  }

  function stopPicker() {
    if (!picker) return;
    for (const [type, fn] of picker.listeners) window.removeEventListener(type, fn, true);
    picker.root.remove();
    picker = null;
    if (open) { panel.hidden = false; input.focus(); }
  }

  function choose(el) {
    const r = el.getBoundingClientRect();
    const text = tagName(el) === 'IMG' ? (el.getAttribute('alt') || el.getAttribute('src') || '') : (el.innerText || el.textContent || '');
    section = {
      selector: cssSelector(el, document),
      text: excerpt(text),
      html: sanitizeSnippet(el.outerHTML),
      rect: { x: Math.round(r.left), y: Math.round(r.top), width: Math.round(r.width), height: Math.round(r.height), scroll_x: Math.round(scrollX), scroll_y: Math.round(scrollY) },
      label: describe(el, text),
    };
    stopPicker();
    renderChips();
  }

  function tagName(el) { return String(el.tagName || '').toUpperCase(); }

  showTab('new');
  return {
    open: () => toggle(true),
    close: () => { stopPicker(); toggle(false); },
    /** Forget everything typed (sign-out or account switch). */
    reset() {
      stopPicker(); toggle(false);
      input.value = ''; section = null;

      images = []; renderChips();
      log.replaceChildren(log.firstChild);
      tab = 'new';
    },
  };
}
