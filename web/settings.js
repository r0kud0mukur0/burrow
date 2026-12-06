// Settings: the account card and an iOS-style list of sections; the open
// section shows beside the list (or pushed, on a phone). Admin tools from the
// old admin dialog live here too, one section per page.
import { request } from './api.js';
import { h, toast, openModal, formatDate, pageFrame, navList, icon, confirmDialog, mountView } from './ui.js';
import { advisorSection } from './advisor.js';
import { instructionsSection, codingAgentsSection } from './context.js';
import { openLibrary } from './library.js';
import { openAdmin } from './admin.js';
import { renderAdminAutomations } from './automations.js';
import { sandboxSection } from './sandbox-settings.js';
import { cloudApisSection } from './cloud-apis.js';
import { rolesSection } from './roles.js';
import { whatsappSection } from './whatsapp.js';
import { githubSection } from './github.js';
import { toolApprovalsSection } from './tool-approvals.js';
import { serverConfigurationSection } from './server-config.js';

export const UI_VERSION = 'ui-20261201b';

const TITLES = {
  server: 'Server configuration',
  approvals: 'Tool approvals', approvalpolicy: 'Tool approval policy',
  account: 'Account', devices: 'Signed-in devices', instructions: 'Custom instructions', advisor: 'Advisor', roles: 'Roles', cloud: 'Cloud APIs', coding: 'Subscriptions', compact: 'Long chats', whatsapp: 'WhatsApp',
  prompts: 'Prompts', presets: 'Presets', imports: 'Imports', sandbox: 'Your workspace', github: 'GitHub', privacy: 'Privacy', about: 'About',
  users: 'Users', invite: 'Invite someone', automations: 'Automations for everyone', usage: 'Usage', groups: 'Groups', signin: 'Sign-in options', models: 'Models offered', audit: 'Audit log', feedback: 'Feedback',
};
const ADMIN = { server: 'server', users: 'users', invite: 'invites', usage: 'usage', groups: 'groups', signin: 'signin', models: 'models', audit: 'audit', feedback: 'feedback', approvalpolicy: 'approvalpolicy' };

export function renderSettings(container, options = {}) {
  const { onSignOut, onDeleted, onUserChanged, onLibraryChanged, googleAvailable } = options;
  let user = options.user;
  let current = '';
  const view = mountView({ container, title: 'Settings' });
  const frame = pageFrame({ title: 'Settings', dest: 'settings' });
  view.body.append(frame.root);
  const nav = h('div');
  frame.listBody.append(accountCard(), nav);

  function accountCard() {
    const initial = (user?.name || user?.email || '?').trim().charAt(0).toUpperCase();
    return h('a', { class: 'account-card', href: '#/settings/account' },
      h('span', { class: 'avatar', 'aria-hidden': 'true', text: initial }),
      h('span', { class: 'card-row-text' }, h('strong', { text: user?.name || 'Your account' }), h('span', { class: 'muted small', text: user?.email || '' })),
      h('span', { class: 'nav-row-chevron' }, icon('chevron', 16)));
  }

  function renderNav() {
    const admin = user?.role === 'admin';
    nav.replaceChildren(navList([
      { title: 'Assistant', items: [
        { id: 'approvals', href: '#/settings/approvals', icon: 'lock', title: 'Tool approvals', subtitle: 'Manual or Auto' },
        { id: 'instructions', href: '#/settings/instructions', icon: 'notes', title: 'Custom instructions' },
        { id: 'advisor', href: '#/settings/advisor', icon: 'sparkles', title: 'Advisor', subtitle: 'A second opinion from another model' },
        { id: 'roles', href: '#/settings/roles', icon: 'users', title: 'Roles', subtitle: 'Helpers you can call with @name' },
        { id: 'cloud', href: '#/settings/cloud', icon: 'key', title: 'Cloud APIs', subtitle: 'Your own keys for OpenRouter, OpenAI and more' },
        { id: 'coding', href: '#/settings/coding', icon: 'terminal', title: 'Subscriptions', subtitle: 'Use your Claude, Codex or Kimi plan' },
        { id: 'compact', href: '#/settings/compact', icon: 'notes', title: 'Long chats', subtitle: 'When to summarise and what to keep' },
      ], footer: 'Instructions apply to every chat. Sign in to Claude or Codex so projects can use them.' },
      { title: 'Library', items: [
        { id: 'prompts', href: '#/settings/prompts', icon: 'list', title: 'Prompts', subtitle: 'Reusable messages, available with /' },
        { id: 'presets', href: '#/settings/presets', icon: 'sliders', title: 'Presets', subtitle: 'Starting points for new chats' },
        { id: 'imports', href: '#/settings/imports', icon: 'upload', title: 'Imports', subtitle: 'Skills and MCP servers added from shared posts' },
      ] },
      { title: 'Account and security', items: [
        { id: 'account', href: '#/settings/account', icon: 'person', title: 'Account', subtitle: 'Name, sign-in and password' },
        { id: 'devices', href: '#/settings/devices', icon: 'devices', title: 'Signed-in devices' },
        { id: 'sandbox', href: '#/settings/sandbox', icon: 'shield', title: 'Your workspace', subtitle: 'The private computer Burrow works in' },
        { id: 'github', href: '#/settings/github', icon: 'terminal', title: 'GitHub', subtitle: 'Accounts and repositories for coding' },
        { id: 'whatsapp', href: '#/settings/whatsapp', icon: 'chats', title: 'WhatsApp', subtitle: 'Notifications and chats from your phone' },
      ] },
      admin ? { title: 'Admin', items: [
        { id: 'server', href: '#/settings/server', icon: 'sliders', title: 'Server configuration', subtitle: 'Local AI, service addresses and run limits' },
        { id: 'approvalpolicy', href: '#/settings/approvalpolicy', icon: 'lock', title: 'Tool approval policy', subtitle: 'Manual / Auto for all users' },
        { id: 'users', href: '#/settings/users', icon: 'users', title: 'Users' },
        { id: 'invite', href: '#/settings/invite', icon: 'mail', title: 'Invite someone' },
        { id: 'automations', href: '#/settings/automations', icon: 'automations', title: 'Automations for everyone' },
        { id: 'usage', href: '#/settings/usage', icon: 'chart', title: 'Usage' },
        { id: 'groups', href: '#/settings/groups', icon: 'users', title: 'Groups' },
        { id: 'signin', href: '#/settings/signin', icon: 'lock', title: 'Sign-in options' },
        { id: 'models', href: '#/settings/models', icon: 'sparkles', title: 'Models offered', subtitle: 'What the model picker shows' },
        { id: 'audit', href: '#/settings/audit', icon: 'list', title: 'Audit log' },
        { id: 'feedback', href: '#/settings/feedback', icon: 'feedback', title: 'Feedback', subtitle: 'What people sent with the Feedback button' },
      ] } : null,
      { title: 'About', items: [
        { id: 'privacy', href: '#/settings/privacy', icon: 'lock', title: 'Privacy' },
        { id: 'about', href: '#/settings/about', icon: 'info', title: 'Version', trailing: h('span', { class: 'muted small', text: UI_VERSION.replace('ui-', '') }) },
      ] },
      { items: [{ icon: 'logout', title: 'Sign out', onclick: signOut }] },
      { items: [{ icon: 'trash', title: 'Delete account', danger: true, onclick: askDelete }] },
    ], current));
  }

  async function signOut() {
    if (!await confirmDialog({ title: 'Sign out?', message: 'Sign out of Burrow on this device?', confirmLabel: 'Sign out', danger: false })) return;
    try { await request('/v1/auth/logout', { method: 'POST' }); } catch { /* token may already be gone */ }
    onSignOut?.();
  }

  function askDelete() {
    const input = h('input', { class: 'input', type: 'password', autocomplete: 'current-password', 'aria-label': 'Password' });
    const emailInput = h('input', { class: 'input', type: 'email', autocomplete: 'off', 'aria-label': 'Email' });
    const error = h('p', { class: 'form-error', role: 'alert' });
    const content = h('div', {},
      h('p', { class: 'muted', text: 'This permanently deletes your account, chats, memories, devices and workspace. It can’t be undone.' }),
      h('label', { class: 'field' }, h('span', { text: 'Password' }), input),
      user?.google_linked ? h('label', { class: 'field' }, h('span', { text: 'Or, without a password, type your email' }), emailInput) : '',
      error,
      h('div', { class: 'modal-actions pair' },
        h('button', { class: 'btn', type: 'button', text: 'Cancel', onclick: () => confirm.close() }),
        h('button', { class: 'btn primary danger', type: 'button', text: 'Delete account', onclick: () => remove() })));
    const confirm = openModal({ title: 'Delete account?', content });
    const remove = async () => {
      const password = input.value, confirmEmail = emailInput.value.trim();
      if (!password && !confirmEmail) { error.textContent = 'Enter your password to confirm.'; input.focus(); return; }
      try { await request('/v1/me', { method: 'DELETE', body: { password, confirm_email: confirmEmail } }); confirm.close(); onDeleted?.(); }
      catch (e) { error.textContent = e.message || "Can't reach the server"; }
    };
    input.addEventListener('keydown', event => { if (event.key === 'Enter') { event.preventDefault(); remove(); } });
  }

  function show(section) {
    const wide = window.matchMedia('(min-width: 800px)').matches;
    const admin = user?.role === 'admin';
    const allowed = TITLES[section] && (admin || !(section in ADMIN || section === 'automations'));
    const key = allowed ? section : wide ? 'account' : '';
    current = key;
    nav.firstChild?.setCurrent?.(key);
    frame.showDetail(!!allowed);
    if (!key) { frame.setDetail(''); frame.detailBody.replaceChildren(); return; }
    frame.setDetail(TITLES[key]);
    const host = h('div', { class: 'detail-content' });
    frame.detailBody.replaceChildren(host);
    if (key === 'account') host.append(...accountSections());
    else if (key === 'devices') host.append(devicesSection());
    else if (key === 'approvals') host.append(toolApprovalsSection());
    else if (key === 'approvalpolicy') host.append(toolApprovalsSection(true));
    else if (key === 'server') host.append(serverConfigurationSection());
    else if (key === 'instructions') host.append(instructionsSection());
    else if (key === 'advisor') host.append(advisorSection());
    else if (key === 'roles') host.append(rolesSection());
    else if (key === 'cloud') host.append(cloudApisSection());
    else if (key === 'coding') host.append(codingAgentsSection());
    else if (key === 'compact') host.append(compactSection());
    else if (key === 'prompts' || key === 'presets' || key === 'imports') openLibrary({ tab: key, container: host, onChanged: onLibraryChanged });
    else if (key === 'sandbox') host.append(sandboxSection(null));
    else if (key === 'whatsapp') host.append(whatsappSection());
    else if (key === 'github') host.append(githubSection());
    else if (key === 'privacy') host.append(privacyContent());
    else if (key === 'about') host.append(h('dl', { class: 'facts' }, h('dt', { text: 'Web app' }), h('dd', { class: 'mono', text: UI_VERSION }), h('dt', { text: 'Server' }), h('dd', { text: window.location.host })));
    else if (key === 'automations') renderAdminAutomations(host);
    else if (ADMIN[key]) openAdmin({ currentUser: user, container: host, section: ADMIN[key] });
    for (const section of host.querySelectorAll(':scope > .settings-section > h3:first-child')) if (section.textContent === TITLES[key]) section.remove();
  }

  /** Auto-compact: when a long chat is summarised, and whether details go to memory. */
  function compactSection() {
    const section = h('section', { class: 'settings-section' }, h('p', { class: 'muted', text: 'Loading…' }));
    (async () => {
      let s;
      try { s = await request('/v1/learning/settings'); }
      catch (error) { section.replaceChildren(h('p', { class: 'form-error', text: error.message || "Can't reach the server" })); return; }
      const save = async (body, undo) => {
        try { s = await request('/v1/learning/settings', { method: 'PATCH', body }); toast('Saved', 'info'); }
        catch (error) { undo(); toast(error.message || "Can't reach the server"); }
      };
      const pct = (v) => `${Math.round(v * 100)}%`;
      const select = h('select', { id: 'compact-at' },
        h('option', { value: '', text: `Server default (${pct(s.compact_default ?? 0.5)})` }),
        ...[0.5, 0.6, 0.7, 0.8, 0.9].map((v) => h('option', { value: String(v), text: pct(v) })));
      const current = s.compact_at == null ? '' : String(s.compact_at);
      if (current && ![...select.options].some((o) => o.value === current)) select.append(h('option', { value: current, text: pct(s.compact_at) }));
      select.value = current;
      let last = select.value;
      select.addEventListener('change', () => {
        const prev = last; last = select.value;
        save({ compact_at: select.value === '' ? null : Number(select.value) }, () => { select.value = prev; last = prev; });
      });
      const keep = h('input', { type: 'checkbox', id: 'compact-memories' });
      keep.checked = !!s.compact_memories;
      keep.disabled = !s.memory_enabled;
      keep.addEventListener('change', () => save({ compact_memories: keep.checked }, () => { keep.checked = !keep.checked; }));
      section.replaceChildren(
        h('p', { class: 'muted', text: 'When a chat gets long, Burrow summarises the earlier part into key points and carries on from the summary, so the model keeps working. Your messages stay in the chat; only what the model reads is shortened. This happens on its own.' }),
        h('label', { class: 'field', for: 'compact-at' }, h('span', { text: 'Summarise when the chat fills' }), select,
          h('span', { class: 'muted tiny', text: "Share of the model's context window. Lower keeps chats fast; higher keeps more of the conversation word for word." })),
        h('label', { class: 'option-row' }, keep, h('div', {},
          h('div', { text: 'Save details for later to memory' }),
          h('div', { class: 'muted tiny', text: s.memory_enabled
            ? "While summarising, Burrow keeps facts that don't matter to this chat but will later: decisions, names, numbers. In a project chat they go to that project's memory; otherwise to your memory. Find them under Memory."
            : 'Turn on memory (Memory → Options) to use this.' }))),
      );
    })();
    return section;
  }

  function accountSections() {
    const out = [h('section', { class: 'settings-section' }, h('dl', { class: 'facts' },
      h('dt', { text: 'Name' }), h('dd', { text: user?.name || '—' }), h('dt', { text: 'Email' }), h('dd', { text: user?.email || '—' }), h('dt', { text: 'Role' }), h('dd', { text: user?.role === 'admin' ? 'Admin' : 'Member' })))];
    if (googleAvailable) {
      const google = h('section', { class: 'settings-section' }, h('h3', { text: 'Google sign-in' }));
      if (user?.google_linked) google.append(h('p', { class: 'muted small', text: 'Your Google account is linked. Set a password before unlinking, or you will not be able to sign in.' }),
        h('button', { class: 'btn', type: 'button', text: 'Unlink Google', onclick: async () => {
          try { await request('/v1/me/google', { method: 'DELETE' }); user = { ...user, google_linked: false }; onUserChanged?.(user); toast('Google unlinked', 'info'); show('account'); }
          catch (e) { toast(e.message || "Can't reach the server"); }
        } }));
      else google.append(h('p', { class: 'muted small', text: 'Sign in with Google using the same email as this account to link it.' }));
      out.push(google);
    }
    out.push(passwordSection());
    return out;
  }

  function passwordSection() {
    const error = h('p', { class: 'form-error', role: 'alert', id: 'password-error' });
    const currentInput = h('input', { type: 'password', autocomplete: 'current-password', placeholder: user?.google_linked ? 'Leave empty if you only use Google' : '', 'aria-describedby': 'password-error' });
    const nextInput = h('input', { type: 'password', autocomplete: 'new-password', minlength: '10', required: true, 'aria-describedby': 'password-error' });
    const button = h('button', { class: 'btn primary', type: 'submit', text: 'Change password' });
    const form = h('form', { class: 'settings-form' }, h('label', { class: 'field' }, h('span', { text: 'Current password' }), currentInput),
      h('label', { class: 'field' }, h('span', { text: 'New password (at least 10 characters)' }), nextInput), button, error);
    form.addEventListener('submit', async event => {
      event.preventDefault();
      error.textContent = '';
      if (nextInput.value.length < 10) { error.textContent = 'The new password needs at least 10 characters.'; nextInput.focus(); return; }
      button.disabled = true; button.textContent = 'Changing…';
      try { await request('/v1/me/password', { method: 'POST', body: { current: currentInput.value, new: nextInput.value } }); currentInput.value = ''; nextInput.value = ''; toast('Password changed. Other devices were signed out.', 'info'); }
      catch (e) { error.textContent = e.message || "Can't reach the server. Your entries are unchanged; try again."; }
      finally { button.disabled = false; button.textContent = 'Change password'; }
    });
    return h('section', { class: 'settings-section' }, h('h3', { text: 'Change password' }), form);
  }

  function devicesSection() {
    const node = h('section', { class: 'settings-section' }, h('p', { class: 'muted small', text: 'Loading…' }));
    const load = async () => {
      try {
        const result = await request('/v1/auth/sessions');
        const list = Array.isArray(result?.data) ? result.data : [];
        const currentId = result?.current || null;
        node.replaceChildren(h('p', { class: 'muted small', text: 'Devices signed in to your account. Sign out any you don’t recognise.' }));
        if (!list.length) node.append(h('p', { class: 'muted small', text: 'No active devices.' }));
        for (const device of list) {
          const isCurrent = device.id === currentId;
          node.append(h('div', { class: 'device' },
            h('div', { class: 'device-info' }, h('div', { class: 'device-label', text: `${device.label || 'Device'}${isCurrent ? ' (this device)' : ''}` }), h('div', { class: 'device-meta', text: `Last seen ${formatDate(device.last_seen_at)}` })),
            h('button', { class: 'btn', type: 'button', text: 'Sign out', onclick: async () => {
              if (!await confirmDialog({ title: 'Sign out this device?', message: `${device.label || 'This device'} will need to sign in again.`, confirmLabel: 'Sign out', danger: false })) return;
              try { await request(`/v1/auth/sessions/${device.id}`, { method: 'DELETE' }); if (isCurrent) onSignOut?.(); else load(); }
              catch (e) { toast(e.message || "Can't reach the server"); }
            } })));
        }
      } catch (e) { node.replaceChildren(h('p', { class: 'form-error', text: e.message || "Can't reach the server" })); }
    };
    load();
    return node;
  }

  renderNav();
  return {
    view,
    update: route => show(route[0] || ''),
    setUser(next) { user = next; frame.listBody.firstChild.replaceWith(accountCard()); renderNav(); },
  };
}

/** What the app sends and where it goes; also shown from the sign-in screen. */
export function privacyContent() {
  const list = items => h('ul', { class: 'privacy-list' }, ...items.map(([name, text]) => h('li', {}, icon(name, 18), h('span', { text }))));
  return h('div', { class: 'privacy' },
    h('p', { text: 'Burrow is an app for your own AI server. The developer of this app does not run that server and does not receive your data.' }),
    h('h3', { text: 'What the app sends' }),
    list([['person', 'Your name and email, to sign in'], ['chats', 'Your chats, files, memories and automations'], ['bell', 'A notification token, if you turn notifications on']]),
    h('h3', { text: 'Where it goes' }),
    h('p', { text: 'Only to the server address you are signed in to. Your messages, files and memories are sent to your Burrow server and to the AI models it’s set up to use. Some of those models may be run by other companies. Your server’s admin chooses them.' }),
    h('p', { text: 'If you connect an account such as Linear or Notion, the server signs in to that service for you and keeps the access in encrypted storage.' }),
    h('h3', { text: 'What the app does not do' }),
    list([['shield', 'No ads and no tracking'], ['chart', 'No analytics sent to the developer'], ['hand', 'No selling or sharing of your data']]),
    h('h3', { text: 'Your choices' }),
    h('p', { text: 'You can delete any chat or memory, sign out other devices, and delete your account in Settings. Deleting your account removes your data from the server right away.' }),
    h('p', { text: 'Questions about how a server is run go to that server’s admin.' }));
}
