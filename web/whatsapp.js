// Settings → WhatsApp: link a WhatsApp number as a linked device (QR or
// 8-character code), verify the owner's personal number, choose which
// notifications go there, send a test, unlink. The QR is drawn here from the
// text the server returns; no image is fetched from anywhere.
import { request } from './api.js';
import { h, toast, confirmDialog, formatDate } from './ui.js';
import { qrSvg } from './qr.js';
import { phonePanel } from './whatsapp-phone.js';

export const KINDS = [
  ['job_result', 'Finished jobs', 'When a background job or automation finishes'],
  ['job_failed', 'Failed jobs', 'When a job stops with an error'],
  ['notice', 'Notices', 'Reminders and messages Burrow leaves for you'],
  ['ship_update', 'Ship updates', 'Progress on Ship projects'],
  ['import_ready', 'Imports', 'When something you shared to Burrow is ready'],
  ['skill_suggestion', 'Skill suggestions', 'New skills Burrow suggests'],
];

const errorText = (e) => e?.message || "Can't reach the server";

/** A short line for the account state, and whether it is healthy. */
export function statusLine(s) {
  if (!s) return { text: 'Not linked', tone: 'muted' };
  const n = s.linked_number || '';
  switch (s.status) {
    case 'connected': return { text: `Linked to ${n}`, tone: 'ok' };
    case 'pairing': return { text: 'Waiting for your phone…', tone: 'muted' };
    case 'disconnected': return { text: `Linked to ${n}, reconnecting`, tone: 'warn' };
    case 'logged_out': return { text: 'WhatsApp removed this device. Link again to use it.', tone: 'warn' };
    default: return { text: 'Not linked', tone: 'muted' };
  }
}

/** Seconds left on a pairing QR, never negative. */
export function secondsLeft(iso, now = Date.now()) {
  if (!iso) return 0;
  return Math.max(0, Math.round((Date.parse(iso) - now) / 1000));
}

export function whatsappSection() {
  const section = h('section', { class: 'settings-section whatsapp' }, h('p', { class: 'muted', text: 'Loading…' }));
  let state = null;
  let timer = null;
  let usePhone = false;
  let phone = null;

  const stopPolling = () => { if (timer) { clearTimeout(timer); timer = null; } };
  const poll = () => {
    stopPolling();
    timer = setTimeout(async () => {
      if (!section.isConnected) return stopPolling();
      try { state = await request('/v1/whatsapp'); render(); } catch { /* try again next tick */ }
      if (state?.status === 'pairing') poll();
      else if (state?.status === 'connected') toast(`WhatsApp linked to ${state.linked_number}`, 'info');
    }, 2000);
  };

  async function act(fn, ok) {
    try { const out = await fn(); if (out && out.status !== undefined) state = out; if (ok) toast(ok, 'info'); render(); return true; }
    catch (e) { toast(errorText(e)); return false; }
  }

  function linkPanel() {
    const phone = h('input', { class: 'input', type: 'tel', autocomplete: 'tel', placeholder: '+965 5xxx xxxx', 'aria-label': 'WhatsApp number to link' });
    const start = h('button', { class: 'btn primary', type: 'button', text: usePhone ? 'Get a code' : 'Show QR code' });
    start.addEventListener('click', async () => {
      if (usePhone && !phone.value.trim()) { toast('Enter the number with its country code'); phone.focus(); return; }
      start.disabled = true;
      const ok = await act(() => request('/v1/whatsapp/link', { method: 'POST', body: usePhone ? { phone: phone.value.trim() } : {} }));
      start.disabled = false;
      if (ok) poll();
    });
    const toggle = h('button', { class: 'btn link', type: 'button', text: usePhone ? 'Use a QR code instead' : 'Link with a phone number instead',
      onclick: () => { usePhone = !usePhone; render(); } });
    return h('div', { class: 'wa-link' },
      h('p', { class: 'muted small', text: usePhone
        ? 'Enter the WhatsApp number to link. Burrow shows an 8-character code; type it on that phone under Settings → Linked devices → Link a device → Link with phone number instead.'
        : 'Burrow shows a QR code. On the phone, open WhatsApp → Settings → Linked devices → Link a device, and scan it.' }),
      usePhone ? h('label', { class: 'field' }, h('span', { text: 'Number to link' }), phone) : null,
      h('div', { class: 'row gap' }, start, toggle));
  }

  function pairingPanel(p) {
    const box = h('div', { class: 'wa-pairing', 'aria-live': 'polite' });
    if (p?.code) {
      box.append(h('p', { text: `On the phone with ${p.phone || 'that number'}: WhatsApp → Settings → Linked devices → Link a device → Link with phone number instead, and enter:` }),
        h('p', { class: 'wa-code mono', text: p.code }));
    } else if (p?.qr) {
      box.append(h('p', { text: 'Scan with WhatsApp → Settings → Linked devices → Link a device.' }),
        h('div', { class: 'wa-qr', html: qrSvg(p.qr, { title: 'WhatsApp link QR code' }) }),
        h('p', { class: 'muted tiny', text: 'The code refreshes by itself every few seconds.' }));
    } else {
      box.append(h('p', { class: 'muted', text: 'Starting…' }));
    }
    if (p?.error) box.append(h('p', { class: 'form-error', role: 'alert', text: p.error }));
    box.append(h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => act(() => request('/v1/whatsapp/unlink', { method: 'POST' })) }));
    return box;
  }

  function ownersPanel() {
    const wrap = h('div', { class: 'wa-owners' }, h('h3', { text: 'Your number' }),
      h('p', { class: 'muted small', text: 'Only numbers you verify here can give Burrow instructions on WhatsApp and get notifications. Messages from anyone else are ignored and never reach the assistant.' }));
    for (const o of state.owners || []) {
      const row = h('div', { class: 'device' },
        h('div', { class: 'device-info' }, h('div', { class: 'device-label', text: o.number }),
          h('div', { class: 'device-meta', text: o.verified ? `Verified ${formatDate(o.verified_at)}` : 'Waiting for the code we sent on WhatsApp' })));
      const actions = h('div', { class: 'row gap' });
      if (!o.verified) {
        const code = h('input', { class: 'input wa-code-input', inputmode: 'numeric', autocomplete: 'one-time-code', maxlength: '6', placeholder: 'Code', 'aria-label': `Code for ${o.number}` });
        const verify = () => act(() => request(`/v1/whatsapp/owners/${o.id}/verify`, { method: 'POST', body: { code: code.value.trim() } }), `${o.number} verified`);
        code.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); verify(); } });
        actions.append(code, h('button', { class: 'btn primary', type: 'button', text: 'Verify', onclick: verify }),
          h('button', { class: 'btn', type: 'button', text: 'Send again', onclick: () => act(() => request(`/v1/whatsapp/owners/${o.id}/resend`, { method: 'POST' }), 'Sent a new code') }));
      }
      actions.append(h('button', { class: 'btn', type: 'button', text: 'Remove', onclick: async () => {
        if (!await confirmDialog({ title: 'Remove this number?', message: `${o.number} will no longer be able to give Burrow instructions.`, confirmLabel: 'Remove' })) return;
        act(async () => { await request(`/v1/whatsapp/owners/${o.id}`, { method: 'DELETE' }); return request('/v1/whatsapp'); });
      } }));
      row.append(actions);
      wrap.append(row);
    }
    if ((state.owners || []).length < 3) {
      const number = h('input', { class: 'input', type: 'tel', autocomplete: 'tel', placeholder: '+965 5xxx xxxx', 'aria-label': 'Your personal WhatsApp number' });
      const add = async () => {
        if (!number.value.trim()) { number.focus(); return; }
        const ok = await act(async () => { await request('/v1/whatsapp/owners', { method: 'POST', body: { number: number.value.trim() } }); return request('/v1/whatsapp'); },
          'Sent a code on WhatsApp. Reply there with it, or type it here.');
        if (ok) number.value = '';
      };
      number.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); add(); } });
      wrap.append(h('div', { class: 'row gap wa-add' }, number, h('button', { class: 'btn', type: 'button', text: 'Add number', onclick: add })));
    }
    return wrap;
  }

  function settingsPanel() {
    const st = state.settings || {};
    const patch = (body, undo) => act(() => request('/v1/whatsapp/settings', { method: 'PATCH', body })).then((ok) => { if (!ok) undo(); });
    const check = (checked, disabled, onchange) => {
      const box = h('input', { type: 'checkbox', checked: !!checked, disabled: !!disabled });
      box.addEventListener('change', () => onchange(box));
      return box;
    };
    const notify = check(st.notify !== false, false, (b) => patch({ notify: b.checked }, () => { b.checked = !b.checked; }));
    const replies = check(st.replies !== false, false, (b) => patch({ replies: b.checked }, () => { b.checked = !b.checked; }));
    return h('div', { class: 'wa-settings' }, h('h3', { text: 'What Burrow sends' }),
      h('label', { class: 'option-row' }, replies, h('div', {}, h('div', { text: 'Replies to your WhatsApp messages' }),
        h('div', { class: 'muted tiny', text: 'When you start a chat from WhatsApp, the answer comes back there too.' }))),
      h('label', { class: 'option-row' }, notify, h('div', {}, h('div', { text: 'Notifications' }),
        h('div', { class: 'muted tiny', text: 'Copies of your notifications, chosen below.' }))),
      ...KINDS.map(([key, title, sub]) => h('label', { class: 'option-row indent' },
        check(st.kinds?.[key] !== false, st.notify === false, (b) => patch({ kinds: { [key]: b.checked } }, () => { b.checked = !b.checked; })),
        h('div', {}, h('div', { text: title }), h('div', { class: 'muted tiny', text: sub })))),
      h('div', { class: 'row gap' },
        h('button', { class: 'btn', type: 'button', text: 'Send a test message', disabled: !(state.owners || []).some((o) => o.verified),
          onclick: () => act(() => request('/v1/whatsapp/test', { method: 'POST' }), 'Test message sent') })));
  }

  function render() {
    const s = state;
    const line = statusLine(s);
    const parts = [
      h('p', { class: 'muted small', text: 'Use a WhatsApp number registered on your phone. Link Burrow by scanning a QR code in WhatsApp → Settings → Linked devices, like WhatsApp Web.' }),
      h('p', { class: 'muted tiny', text: 'This uses an unofficial WhatsApp connection. WhatsApp may restrict numbers that act like bots. Keep WhatsApp registered and regularly open it on your primary phone.' }),
    ];
    if (!s.available) {
      parts.push(h('p', { class: 'form-error', text: "This server can't store WhatsApp sign-ins safely yet. Ask your admin to set a secrets key." }));
      section.replaceChildren(...parts);
      return;
    }
    if (s.phone_available) {
      phone ||= phonePanel();
      if (s.linked_number && s.status !== 'pairing') parts.push(h('details', { class: 'wa-phone-more' }, h('summary', { text: 'Burrow phone' }), phone));
      else parts.push(h('details', { class: 'wa-phone-more' }, h('summary', { text: 'Use a hosted phone instead' }), phone));
    }
    parts.push(h('h3', { text: s.linked_number && s.status !== 'pairing' ? 'Burrow connection' : 'Link Burrow to your phone' }),
      h('p', { class: `wa-status ${line.tone}`, role: 'status', text: line.text }));
    if (s.last_error && s.status !== 'connected') parts.push(h('p', { class: 'muted small', text: s.last_error }));
    if (s.status === 'pairing') parts.push(pairingPanel(s.pairing));
    else if (s.status === 'unlinked' || s.status === 'logged_out') parts.push(linkPanel());
    if (s.linked_number && s.status !== 'pairing') {
      parts.push(ownersPanel(), settingsPanel());
      if (s.current_chat) parts.push(h('p', { class: 'muted small' }, 'Messages you send now go to ', h('a', { href: `#/chats/${s.current_chat.id}`, text: s.current_chat.title || 'your current chat' }), '. Send /help on WhatsApp for commands.'));
      parts.push(h('div', { class: 'wa-unlink' }, h('button', { class: 'btn danger', type: 'button', text: 'Unlink WhatsApp', onclick: async () => {
        if (!await confirmDialog({ title: 'Unlink WhatsApp?', message: 'Burrow removes itself from your linked devices and forgets the sign-in. Your chats stay.', confirmLabel: 'Unlink' })) return;
        stopPolling();
        act(() => request('/v1/whatsapp/unlink', { method: 'POST' }), 'Unlinked');
      } })));
    }
    section.replaceChildren(...parts);
  }

  (async () => {
    try { state = await request('/v1/whatsapp'); }
    catch (e) { section.replaceChildren(h('p', { class: 'form-error', text: errorText(e) })); return; }
    render();
    if (state.status === 'pairing') poll();
  })();
  return section;
}
