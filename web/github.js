// Coding credentials live in the private workspace, with an account/repository
// selection per project. This is independent of the GitHub MCP connector.
import { request } from './api.js';
import { h, toast, confirmDialog } from './ui.js';

const button = (text, onclick, disabled = false) => h('button', { class: 'btn', type: 'button', text, onclick, disabled });
const field = (text, control) => h('label', { class: 'field' }, h('span', { text }), control);
export function accountText(a) { return a.login ? `${a.label} · @${a.login}` : `${a.label} · Not connected`; }

export function githubSection() {
  const section = h('section', { class: 'settings-section' });
  const accounts = h('div');
  const label = h('input', { class: 'input', maxlength: 60, placeholder: 'Personal, Work…', 'aria-label': 'GitHub account name', required: true });
  const add = h('button', { class: 'btn primary', type: 'submit', text: 'Add GitHub account' });
  const form = h('form', { class: 'settings-form' }, field('Account name', label), add);
  section.append(h('p', { class: 'muted small', text: 'Connect the GitHub accounts you use for coding. Each project chooses its account and repository in Project settings. Git clone, push and pull requests use that selection.' }), accounts, form);
  form.addEventListener('submit', async e => {
    e.preventDefault(); if (!label.value.trim()) return;
    add.disabled = true;
    try {
      const a = await request('/v1/github/accounts', { method: 'POST', body: { label: label.value.trim() } });
      label.value = ''; const row = accountRow(a); accounts.append(row.node); await row.connect();
    } catch (e) { toast(e.message); }
    finally { add.disabled = false; }
  });
  request('/v1/github/accounts').then(v => {
    for (const a of v.data || []) { const row = accountRow(a); accounts.append(row.node); row.check(); }
  }).catch(e => { accounts.replaceChildren(h('p', { class: 'form-error', text: e.message })); add.disabled = true; });
  return section;
}

function accountRow(initial) {
  let state = initial, timer, busy = false;
  const node = h('div', { class: 'sheet-section' });
  const endpoint = `/v1/github/accounts/${initial.id}`;
  function poll() {
    clearTimeout(timer);
    timer = setTimeout(async () => {
      if (!node.isConnected) return;
      try { state = await request(endpoint); render(); }
      catch (e) { toast(e.message); }
    }, 2500);
  }
  async function action(path, method) {
    if (busy) return;
    busy = true; clearTimeout(timer); render();
    try { state = await request(path, { method }); }
    catch (e) { toast(e.message); }
    finally { busy = false; render(); }
  }
  const connect = () => action(`${endpoint}/login`, 'POST');
  function render() {
    const parts = [h('h3', { text: accountText(state) })];
    if (state.error) parts.push(h('p', { class: 'form-error', role: 'alert', text: state.error }));
    if (state.pairing && !state.pairing.finished) {
      parts.push(h('p', { class: 'muted small', text: 'Open GitHub, sign in to the account you want, and enter this code. Burrow will update when you finish.' }));
      if (state.pairing.code) parts.push(h('p', { class: 'wa-code mono', text: state.pairing.code }),
        h('a', { class: 'btn primary', href: 'https://github.com/login/device', target: '_blank', rel: 'noopener noreferrer', text: 'Open GitHub' }));
      else parts.push(h('p', { role: 'status', text: 'Waiting for GitHub’s sign-in code…' }));
      parts.push(button('Cancel sign-in', () => action(`${endpoint}/login`, 'DELETE'), busy));
      if (!busy) poll();
    } else {
      parts.push(h('div', { class: 'row gap wrap' },
        button(busy ? 'Connecting…' : state.login ? 'Reconnect' : 'Connect', connect, busy),
        button('Check connection', () => action(endpoint, 'GET'), busy),
        button('Remove account', async () => {
          if (!await confirmDialog({ title: 'Remove GitHub account?', message: `This removes ${state.label}’s sign-in from the sandbox. Remove its project assignments first. Repositories and files are kept.`, confirmLabel: 'Remove' })) return;
          busy = true; clearTimeout(timer); render();
          try { await request(endpoint, { method: 'DELETE' }); node.remove(); }
          catch (e) { busy = false; toast(e.message); render(); }
        }, busy)));
    }
    node.replaceChildren(...parts);
  }
  render();
  return { node, connect, check: () => action(endpoint, 'GET') };
}

export function projectGitHub(getProject, changed, manage) {
  const host = h('div', {}, h('p', { class: 'muted small', text: 'Loading GitHub accounts…' }));
  (async () => {
    try {
      const response = await request('/v1/github/accounts');
      const selected = getProject();
      const account = h('select', { 'aria-label': 'GitHub account' }, h('option', { value: '', text: 'No managed GitHub account' }),
        ...(response.data || []).map(a => h('option', { value: a.id, text: accountText(a), disabled: !a.login })));
      account.value = selected.github_account_id || '';
      const choices = h('datalist', { id: `github-repos-${selected.id}` });
      const repository = h('input', { class: 'input', 'aria-label': 'Repository', value: selected.github_repository || '', list: choices.id, placeholder: 'owner/repository', maxlength: 140 });
      const message = h('p', { class: 'muted small', role: 'status' });
      let page = 1, generation = 0;
      const load = button('Browse repositories', async () => {
        const current = account.value, mine = ++generation;
        if (!current) return;
        load.disabled = true; message.textContent = 'Loading repositories…';
        try {
          const result = await request(`/v1/github/accounts/${current}/repos?page=${page}`);
          if (mine !== generation || current !== account.value) return;
          if (page === 1) choices.replaceChildren();
          for (const repo of result.data || []) choices.append(h('option', { value: repo.name }));
          message.textContent = `${choices.children.length} repositories loaded. Choose a suggestion or type owner/repository.`;
          page++; load.textContent = result.data?.length === 100 ? 'Load more repositories' : 'Refresh repositories';
          if (result.data?.length !== 100) page = 1;
        } catch (e) { if (mine === generation) message.textContent = e.message; }
        finally { load.disabled = !account.value; }
      });
      const save = button('Save GitHub selection', async () => {
        save.disabled = true; message.textContent = 'Saving…';
        try {
          const p = getProject();
          const result = await request(`/v1/projects/${p.id}/github`, { method: 'PUT', body: {
            expected_revision: p.revision, account_id: account.value || null, repository: account.value ? repository.value.trim() || null : null,
          } });
          changed(result); message.textContent = 'Saved. New chats and newly opened terminals use this account.'; update();
        } catch (e) { message.textContent = e.message; }
        finally { save.disabled = false; }
      });
      const clone = button('Clone repository into this project', async () => {
        const p = getProject();
        if (!await confirmDialog({ title: 'Clone repository?', message: `Clone ${p.github_repository} into ${p.name}? The project folder must be empty. Existing files will be kept.`, confirmLabel: 'Clone', danger: false })) return;
        clone.disabled = true; save.disabled = true; account.disabled = true; repository.disabled = true;
        message.textContent = 'Cloning repository…';
        try {
          await request(`/v1/projects/${p.id}/github/clone`, { method: 'POST' });
          changed(await request(`/v1/projects/${p.id}`)); message.textContent = 'Repository cloned. You can start coding in this project.';
        } catch (e) { message.textContent = e.message; }
        finally { account.disabled = false; save.disabled = false; update(); }
      });
      function update() {
        const p = getProject();
        repository.disabled = !account.value;
        load.disabled = !account.value;
        clone.disabled = !p.github_repository || account.value !== p.github_account_id || repository.value.trim() !== p.github_repository;
      }
      account.addEventListener('change', () => { generation++; page = 1; choices.replaceChildren(); repository.value = ''; update(); });
      repository.addEventListener('input', update);
      update();
      host.replaceChildren(field('GitHub account', account), field('Repository', repository), choices,
        h('div', { class: 'row gap wrap' }, load, save), message, clone,
        h('p', { class: 'muted tiny', text: 'Commits use the selected GitHub username and its private noreply email. Reopen existing terminals after changing accounts. Saving a selection does not change an existing repository’s remote.' }),
        h('a', { href: '#/settings/github', text: 'Manage GitHub accounts', onclick: manage }));
    } catch (e) { host.replaceChildren(h('p', { class: 'form-error', text: e.message })); }
  })();
  return host;
}
