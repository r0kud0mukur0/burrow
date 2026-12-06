// Settings → WhatsApp → Burrow phone: an Android phone Burrow runs for this
// account with the official WhatsApp app. The person sets up their dedicated
// number on the phone's screen here (tap the picture, type, use the keys),
// typing the SMS code themselves, then links Burrow to that number.
import { request, fetchBlob, blobToDataUrl } from './api.js';
import { h, toast, confirmDialog } from './ui.js';

const errorText = (e) => e?.message || "Can't reach the server";

/** One line describing the phone, and whether its screen can be used. */
export function phoneLine(p) {
  if (!p) return { text: 'No phone yet', ready: false };
  if (p.error) return { text: `The phone had a problem: ${p.error}`, ready: false };
  if (p.state !== 'running') return { text: 'Asleep. Burrow wakes it about once a week so WhatsApp keeps working.', ready: false };
  if (!p.booted || p.preparing) return { text: 'Starting the phone and installing WhatsApp. This takes a minute or two.', ready: false };
  if (!p.whatsapp_installed) return { text: 'WhatsApp isn’t installed yet.', ready: false };
  return { text: 'Awake', ready: true };
}

/** Map a click on the shown screen to the phone's own pixels. */
export function screenPoint(x, y, shownW, shownH, w, h) {
  if (!shownW || !shownH || !w || !h) return null;
  const px = Math.round((x / shownW) * w);
  const py = Math.round((y / shownH) * h);
  return { x: Math.min(Math.max(px, 0), w - 1), y: Math.min(Math.max(py, 0), h - 1) };
}

export function phonePanel() {
  const panel = h('div', { class: 'wa-phone' }, h('p', { class: 'muted small', text: 'Loading…' }));
  let info = null;
  let poll = null;
  let shot = null;

  const stop = () => { clearTimeout(poll); clearTimeout(shot); poll = shot = null; };
  const live = () => panel.isConnected && document.visibilityState !== 'hidden';

  async function load() {
    try { info = await request('/v1/whatsapp/phone'); } catch (e) { info = { error: errorText(e) }; }
    render();
  }

  async function act(fn, ok) {
    try { const out = await fn(); if (out?.available !== undefined) info = out; if (ok) toast(ok, 'info'); render(); return true; }
    catch (e) { toast(errorText(e)); return false; }
  }

  const send = (body) => request('/v1/whatsapp/phone/input', { method: 'POST', body }).then(() => refresh(400)).catch((e) => toast(errorText(e)));

  function refresh(delay = 1000) {
    clearTimeout(shot);
    shot = setTimeout(async () => {
      if (!panel.isConnected) return stop();
      const img = panel.querySelector('.wa-phone-screen');
      if (!img) return;
      if (live()) {
        try {
          const blob = await fetchBlob('/v1/whatsapp/phone/screen', { limit: 16 * 1024 * 1024 });
          // The app's CSP allows data: images, but deliberately excludes blob:.
          img.src = await blobToDataUrl(blob);
          const error = panel.querySelector('.wa-phone-screen-error');
          if (error) error.textContent = '';
        } catch (e) {
          const error = panel.querySelector('.wa-phone-screen-error');
          if (error) error.textContent = `The phone screen could not load: ${errorText(e)}. Retrying…`;
        }
      }
      refresh();
    }, delay);
  }

  function screen(p) {
    const img = h('img', { class: 'wa-phone-screen', alt: 'The phone’s screen. Click to tap.', draggable: 'false' });
    img.addEventListener('click', (e) => {
      const r = img.getBoundingClientRect();
      const pt = screenPoint(e.clientX - r.left, e.clientY - r.top, r.width, r.height, p.width, p.height);
      if (pt) send({ kind: 'tap', ...pt });
    });
    const text = h('input', { class: 'input', type: 'text', autocomplete: 'off', placeholder: 'Type on the phone', 'aria-label': 'Text to type on the phone' });
    const typeIt = () => { const t = text.value; if (!t) return; text.value = ''; send({ kind: 'text', text: t }); };
    text.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); typeIt(); } });
    const key = (label, k) => h('button', { class: 'btn', type: 'button', text: label, onclick: () => send({ kind: 'key', key: k }) });
    const scroll = (label, dir) => h('button', { class: 'btn', type: 'button', text: label, onclick: () => {
      const x = Math.round(p.width / 2), a = Math.round(p.height * 0.7), b = Math.round(p.height * 0.3);
      send(dir === 'down' ? { kind: 'swipe', x1: x, y1: a, x2: x, y2: b } : { kind: 'swipe', x1: x, y1: b, x2: x, y2: a });
    } });
    refresh(50);
    return h('div', { class: 'wa-phone-live' },
      h('div', { class: 'wa-phone-frame' }, img, h('p', { class: 'wa-phone-screen-error form-error', role: 'status' })),
      h('div', { class: 'wa-phone-controls' },
        h('div', { class: 'row gap' }, text, h('button', { class: 'btn primary', type: 'button', text: 'Type', onclick: typeIt })),
        h('div', { class: 'row gap wrap' }, key('Back', 'back'), key('Home', 'home'), key('Enter', 'enter'), key('Delete', 'delete'), scroll('Scroll down', 'down'), scroll('Scroll up', 'up')),
        h('ol', { class: 'wa-phone-steps small' },
          h('li', { text: 'Tap OK on WhatsApp’s notice, then Agree and continue.' }),
          h('li', { text: 'Enter your dedicated number and tap Next. Type the SMS code WhatsApp sends to that number yourself.' }),
          h('li', { text: 'Finish WhatsApp’s setup (your name; you can skip backups).' }),
          h('li', { text: 'Link Burrow: choose “Link with a phone number instead” below, enter the same number and get a code. Then on this phone: ⋮ → Linked devices → Link a device → Link with phone number instead, and type the code.' })),
        h('p', { class: 'muted tiny', text: 'Only “a–z 0–9 + - . @ _ , : /” and spaces can be typed from here; use the phone’s keyboard on screen for anything else.' })));
  }

  function render() {
    stop();
    if (!info) return;
    if (info.error && info.available === undefined) { panel.replaceChildren(h('p', { class: 'form-error', text: info.error })); return; }
    if (!info.available) { panel.replaceChildren(); return; }
    const p = info.phone;
    const line = phoneLine(p);
    const parts = [h('h3', { text: 'Burrow phone' })];
    if (!p) {
      parts.push(h('p', { class: 'muted small', text: 'No spare phone for the number? Burrow can run an Android phone for your account with the official WhatsApp app. You register your dedicated number on it here, and Burrow links to it. It sleeps when you’re not using it.' }),
        h('button', { class: 'btn primary', type: 'button', text: 'Set up a phone', onclick: (e) => { e.target.disabled = true; act(() => request('/v1/whatsapp/phone', { method: 'POST' })); } }));
      panel.replaceChildren(...parts);
      return;
    }
    parts.push(h('p', { class: 'muted small', role: 'status', text: line.text }));
    if (line.ready) parts.push(screen(p));
    else if (p.state === 'running' && !p.error) poll = setTimeout(load, 3000);
    const actions = h('div', { class: 'row gap' });
    if (line.ready) actions.append(h('button', { class: 'btn primary', type: 'button', text: 'Open WhatsApp', onclick: () => act(() => request('/v1/whatsapp/phone', { method: 'POST' })) }));
    if (p.state !== 'running' || p.error) actions.append(h('button', { class: 'btn primary', type: 'button', text: p.error ? 'Try again' : 'Wake phone', onclick: () => act(() => request('/v1/whatsapp/phone', { method: 'POST' })) }));
    else actions.append(h('button', { class: 'btn', type: 'button', text: 'Put to sleep', onclick: () => act(async () => { await request('/v1/whatsapp/phone/stop', { method: 'POST' }); return request('/v1/whatsapp/phone'); }) }));
    actions.append(h('button', { class: 'btn danger', type: 'button', text: 'Delete phone', onclick: async () => {
      if (!await confirmDialog({ title: 'Delete this phone?', message: 'The phone and the WhatsApp registration on it are deleted. If Burrow is linked to that number it stops working until you link it again.', confirmLabel: 'Delete' })) return;
      act(async () => { await request('/v1/whatsapp/phone', { method: 'DELETE' }); return request('/v1/whatsapp/phone'); }, 'Phone deleted');
    } }));
    parts.push(actions);
    panel.replaceChildren(...parts);
  }

  load();
  return panel;
}
