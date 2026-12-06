// Admin modal: users, usage, groups, invites, Google sign-in settings, models offered, audit and feedback.

import { request, fetchBlob, blobToDataUrl } from './api.js';
import { h, toast, openModal, confirmDialog, copyText, formatDate, debounce, readableText, switchControl } from './ui.js';

const TABS = [
  { id: 'users', label: 'Users' },
  { id: 'usage', label: 'Usage' },
  { id: 'groups', label: 'Groups' },
  { id: 'invites', label: 'Invites' },
  { id: 'signin', label: 'Sign-in' },
  { id: 'models', label: 'Models' },
  { id: 'audit', label: 'Audit' },
  { id: 'feedback', label: 'Feedback' },
];

function ensureStyles() {
  if (document.querySelector('link[data-admin-css]')) return;
  const link = document.createElement('link');
  link.rel = 'stylesheet';
  link.href = '/admin.css';
  link.dataset.adminCss = '';
  document.head.append(link);
}

function panel(id, label) {
  return h('div', {
    class: 'admin-panel',
    role: 'tabpanel',
    id: `admin-panel-${id}`,
    'aria-labelledby': `admin-tab-${id}`,
    hidden: true,
  });
}

function number(value) {
  return Number(value || 0).toLocaleString();
}

function errorText(error) {
  return error?.message || "Can't reach the server";
}

function formatStamp(value) {
  if (!value) return '—';
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return String(value);
  return `${formatDate(value)}, ${date.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}`;
}

function detailText(detail) {
  if (detail === undefined || detail === null || detail === '') return '';
  if (typeof detail === 'string') return detail;
  try {
    return readableText(detail);
  } catch {
    return String(detail);
  }
}

function compactDetail(detail) {
  const text = detailText(detail);
  if (!text) return '—';
  return text.length > 90 ? `${text.slice(0, 87)}…` : text;
}

function roleBadge(role) {
  const value = role || 'user';
  return h('span', { class: `badge role-${value}`, text: value });
}

function statusBadges(user) {
  const badges = h('div', { class: 'badges' });
  if (user.disabled) badges.append(h('span', { class: 'badge danger', text: 'Disabled' }));
  if (user.must_change_password) badges.append(h('span', { class: 'badge warn', text: 'Must change password' }));
  if (user.placeholder) badges.append(h('span', { class: 'badge', text: 'Placeholder' }));
  if (!badges.children.length) badges.append(h('span', { class: 'badge ok', text: 'Active' }));
  return badges;
}

function passwordFields({ mustChange = true } = {}) {
  const generate = h('input', { type: 'radio', name: 'password-mode', value: 'generate', checked: true });
  const type = h('input', { type: 'radio', name: 'password-mode', value: 'type' });
  const input = h('input', {
    class: 'input',
    type: 'password',
    autocomplete: 'new-password',
    minlength: '10',
    placeholder: 'At least 10 characters',
    hidden: true,
    disabled: true,
  });
  const modes = h('div', { class: 'admin-radio-group' },
    h('label', { class: 'radio-row' }, generate, h('span', { text: 'Generate' })),
    h('label', { class: 'radio-row' }, type, h('span', { text: 'Type one' })),
  );
  const update = () => {
    input.hidden = !type.checked;
    input.disabled = !type.checked;
    if (type.checked) input.focus();
  };
  generate.addEventListener('change', update);
  type.addEventListener('change', update);

  const must = h('input', { type: 'checkbox' });
  must.checked = mustChange;

  const field = h('div', { class: 'admin-password-field' },
    h('div', { class: 'field' }, h('span', { text: 'Password' }), modes, input),
    h('label', { class: 'admin-check' }, must, h('span', { text: 'Must change password at next sign-in' })),
  );

  const read = () => {
    if (type.checked) {
      const password = input.value;
      if (password.length < 10) return { error: 'Password must be at least 10 characters.' };
      return { body: { password, must_change_password: must.checked } };
    }
    return { body: { must_change_password: must.checked } };
  };

  return { field, read };
}

function showPasswordDialog({ title, password, email }) {
  const input = h('input', { class: 'input', readonly: true, value: password, 'aria-label': 'Password' });
  const copy = h('button', { class: 'btn', type: 'button', text: 'Copy' });
  copy.addEventListener('click', () => {
    copyText(password).then(() => toast('Password copied', 'info')).catch(() => toast('Copy failed'));
  });
  const content = h('div', { class: 'admin-password-shown' },
    h('p', { class: 'muted small', text: email ? `Password for ${email}` : 'Password' }),
    h('div', { class: 'invite-code-row' }, input, copy),
    h('p', { class: 'muted small', text: 'Shown once. Give it to the user privately.' }),
  );
  openModal({ title, content });
}

export function openAdmin({ currentUser, container = null, section = 'users' } = {}) {
  ensureStyles();

  const content = h('div', { class: 'admin' });
  const tablist = h('div', { class: 'admin-tabs', role: 'tablist', 'aria-label': 'Admin sections' });
  const panels = h('div', { class: 'admin-panels' });
  content.append(tablist, panels);

  // Settings → Admin shows one section at a time in its own page.
  if (container) { tablist.hidden = true; container.replaceChildren(content); }
  const modal = container ? { close() {}, body: container, dialog: container } : openModal({ title: 'Admin', wide: true, content });
  if (!container) modal.dialog.classList.add('modal-wide');

  let usersCache = null;
  let groupsDirty = false;

  async function getUsers(force = false) {
    if (!usersCache || force) {
      const result = await request('/v1/admin/users');
      usersCache = Array.isArray(result?.data) ? result.data : [];
    }
    return usersCache;
  }

  function usersView() {
    const el = panel('users', 'Users');
    const search = h('input', {
      class: 'input admin-search',
      type: 'search',
      placeholder: 'Search name or email',
      'aria-label': 'Search users',
    });
    const add = h('button', { class: 'btn primary', type: 'button', text: 'Add user' });
    const toolbar = h('div', { class: 'admin-toolbar' }, search, add);
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const wrap = h('div', { class: 'admin-table-wrap' });
    el.append(toolbar, status, wrap);

    let query = '';
    let sequence = 0;

    async function refresh() {
      const token = ++sequence;
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        const result = await request('/v1/admin/users', { query: { q: query } });
        if (token !== sequence) return;
        const users = Array.isArray(result?.data) ? result.data : [];
        wrap.replaceChildren(users.length
          ? usersTable(users, refresh)
          : h('p', { class: 'muted small', text: query ? 'No matching users.' : 'No users.' }));
        status.hidden = true;
      } catch (error) {
        if (token !== sequence) return;
        status.textContent = errorText(error);
      }
    }

    function usersTable(users, reload) {
      const table = h('table', { class: 'admin-table admin-users-table' },
        h('thead', {},
          h('tr', {},
            h('th', { text: 'Name' }),
            h('th', { text: 'Email' }),
            h('th', { text: 'Role' }),
            h('th', { text: 'Status' }),
            h('th', { text: 'Last login' }),
            h('th', { class: 'admin-num', text: 'Messages 30d' }),
            h('th', { class: 'admin-num', text: 'Tokens 30d' }),
            h('th', { text: 'Actions' }),
          ),
        ),
      );
      const tbody = h('tbody', {});

      for (const user of users) {
        const self = !!currentUser && user.id === currentUser.id;
        tbody.append(h('tr', {},
          h('td', {}, h('div', { class: 'admin-user-name', text: user.name || '—' })),
          h('td', {}, h('div', { class: 'admin-user-email', text: user.email || '' })),
          h('td', {}, roleBadge(user.role)),
          h('td', {}, statusBadges(user)),
          h('td', { class: 'admin-nowrap', text: formatDate(user.last_login_at) || 'Never' }),
          h('td', { class: 'admin-num', text: number(user.messages_30d) }),
          h('td', { class: 'admin-num', text: number(user.tokens_30d) }),
          h('td', {}, rowActions(user, self, reload)),
        ));
      }

      table.append(tbody);
      return table;
    }

    function rowActions(user, self, reload) {
      const actions = h('div', { class: 'admin-row-actions' });

      const edit = h('button', { class: 'btn small', type: 'button', text: 'Edit' });
      edit.addEventListener('click', () => openEditUser(user, self, reload));
      actions.append(edit);

      const reset = h('button', { class: 'btn small', type: 'button', text: 'Reset password' });
      reset.addEventListener('click', () => openResetPassword(user, reload));
      actions.append(reset);

      if (!self) {
        const toggle = h('button', { class: 'btn small', type: 'button', text: user.disabled ? 'Enable' : 'Disable' });
        toggle.addEventListener('click', () => toggleUser(user, reload));
        actions.append(toggle);

        const remove = h('button', { class: 'btn small danger', type: 'button', text: 'Delete' });
        remove.addEventListener('click', () => deleteUser(user, reload));
        actions.append(remove);
      }

      return actions;
    }

    function openAddUserDialog(reload) {
      const email = h('input', { class: 'input', type: 'email', autocomplete: 'email', required: true, placeholder: 'person@example.com' });
      const name = h('input', { class: 'input', type: 'text', autocomplete: 'name', required: true, placeholder: 'Full name' });
      const role = h('select', { class: 'input' },
        h('option', { value: 'user', text: 'user' }),
        h('option', { value: 'admin', text: 'admin' }),
      );
      const password = passwordFields({ mustChange: true });

      const form = h('form', { class: 'admin-form' },
        h('label', { class: 'field' }, h('span', { text: 'Email' }), email),
        h('label', { class: 'field' }, h('span', { text: 'Name' }), name),
        h('label', { class: 'field' }, h('span', { text: 'Role' }), role),
        password.field,
        h('div', { class: 'modal-actions' },
          h('button', { class: 'btn primary', type: 'submit', text: 'Add user' }),
        ),
      );
      const dialog = openModal({ title: 'Add user', content: form });

      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        const emailValue = email.value.trim();
        const nameValue = name.value.trim();
        if (!emailValue) {
          toast('Email is required.');
          email.focus();
          return;
        }
        if (!nameValue) {
          toast('Name is required.');
          name.focus();
          return;
        }
        const passwordValue = password.read();
        if (passwordValue.error) {
          toast(passwordValue.error);
          return;
        }
        try {
          const created = await request('/v1/admin/users', {
            method: 'POST',
            body: {
              email: emailValue,
              name: nameValue,
              role: role.value,
              ...passwordValue.body,
            },
          });
          dialog.close();
          usersCache = null;
          groupsDirty = true;
          await reload();
          if (created?.password) {
            showPasswordDialog({
              title: 'Password created',
              password: created.password,
              email: created.user?.email || emailValue,
            });
          } else {
            toast('User added', 'info');
          }
        } catch (error) {
          toast(errorText(error));
        }
      });
    }

    function openEditUser(user, self, reload) {
      const name = h('input', { class: 'input', type: 'text', value: user.name || '', required: true });
      const email = h('input', { class: 'input', type: 'email', value: user.email || '', required: true });
      const role = h('select', { class: 'input' },
        h('option', { value: 'admin', text: 'admin' }),
        h('option', { value: 'user', text: 'user' }),
        h('option', { value: 'pending', text: 'pending' }),
      );
      role.value = user.role || 'user';

      const must = h('input', { type: 'checkbox' });
      must.checked = !!user.must_change_password;

      const fields = [
        h('label', { class: 'field' }, h('span', { text: 'Name' }), name),
        h('label', { class: 'field' }, h('span', { text: 'Email' }), email),
      ];
      if (!self) fields.push(h('label', { class: 'field' }, h('span', { text: 'Role' }), role));
      fields.push(h('label', { class: 'admin-check' }, must, h('span', { text: 'Must change password at next sign-in' })));

      const form = h('form', { class: 'admin-form' },
        ...fields,
        h('div', { class: 'modal-actions' },
          h('button', { class: 'btn primary', type: 'submit', text: 'Save' }),
        ),
      );
      const dialog = openModal({ title: 'Edit user', content: form });

      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        const nameValue = name.value.trim();
        const emailValue = email.value.trim();
        if (!nameValue) {
          toast('Name is required.');
          name.focus();
          return;
        }
        if (!emailValue) {
          toast('Email is required.');
          email.focus();
          return;
        }
        const body = {
          name: nameValue,
          email: emailValue,
          must_change_password: must.checked,
        };
        if (!self) body.role = role.value;
        try {
          await request(`/v1/admin/users/${user.id}`, { method: 'PATCH', body });
          dialog.close();
          usersCache = null;
          groupsDirty = true;
          await reload();
          toast('User updated', 'info');
        } catch (error) {
          toast(errorText(error));
        }
      });
    }

    function openResetPassword(user, reload) {
      const password = passwordFields({ mustChange: true });
      const form = h('form', { class: 'admin-form' },
        password.field,
        h('div', { class: 'modal-actions' },
          h('button', { class: 'btn primary', type: 'submit', text: 'Reset password' }),
        ),
      );
      const dialog = openModal({ title: 'Reset password', content: form });

      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        const passwordValue = password.read();
        if (passwordValue.error) {
          toast(passwordValue.error);
          return;
        }
        try {
          const result = await request(`/v1/admin/users/${user.id}/password`, {
            method: 'POST',
            body: passwordValue.body,
          });
          dialog.close();
          if (result?.password) {
            showPasswordDialog({
              title: 'Password reset',
              password: result.password,
              email: user.email,
            });
          } else {
            toast('Password updated', 'info');
          }
          usersCache = null;
          if (user.id !== currentUser?.id) await reload();
        } catch (error) {
          toast(errorText(error));
        }
      });
    }

    async function toggleUser(user, reload) {
      if (!user.disabled) {
        const ok = await confirmDialog({
          title: 'Disable account?',
          message: 'Signs them out everywhere.',
          confirmLabel: 'Disable',
        });
        if (!ok) return;
      }
      try {
        await request(`/v1/admin/users/${user.id}`, {
          method: 'PATCH',
          body: { disabled: !user.disabled },
        });
        usersCache = null;
        groupsDirty = true;
        await reload();
      } catch (error) {
        toast(errorText(error));
      }
    }

    async function deleteUser(user, reload) {
      const ok = await confirmDialog({
        title: 'Delete account?',
        message: 'Deletes the account, chats and sandbox. This cannot be undone.',
        confirmLabel: 'Delete',
        danger: true,
      });
      if (!ok) return;
      try {
        await request(`/v1/admin/users/${user.id}`, { method: 'DELETE' });
        usersCache = null;
        groupsDirty = true;
        await reload();
      } catch (error) {
        toast(errorText(error));
      }
    }

    search.addEventListener('input', debounce(() => {
      query = search.value.trim();
      refresh();
    }, 250));
    add.addEventListener('click', () => openAddUserDialog(refresh));

    return { el, load: refresh };
  }

  function usageView() {
    const el = panel('usage', 'Usage');
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const body = h('div', { class: 'admin-usage' });
    el.append(status, body);

    function usageContent(stats) {
      const totals = stats.totals || {};
      const tiles = [
        ['Users', totals.users],
        ['Active users', totals.active_users],
        ['Conversations', totals.conversations],
        ['Messages', totals.messages],
        ['Prompt tokens', totals.prompt_tokens],
        ['Completion tokens', totals.completion_tokens],
      ];
      const tileWrap = h('div', { class: 'stat-tiles' });
      for (const [label, value] of tiles) {
        tileWrap.append(h('div', { class: 'stat-tile' },
          h('div', { class: 'stat-value', text: number(value) }),
          h('div', { class: 'stat-label', text: label }),
        ));
      }

      const daily = Array.isArray(stats.daily) ? stats.daily : [];
      const max = daily.reduce((highest, day) => Math.max(highest, Number(day.messages) || 0), 0) || 1;
      const chart = h('div', { class: 'bar-chart' });
      for (const day of daily) {
        const value = Number(day.messages) || 0;
        const bar = h('div', { class: 'bar', title: `${value} messages on ${day.day}` });
        bar.style.height = `${(value / max) * 100}%`;
        chart.append(bar);
      }

      const users = Array.isArray(stats.users) ? stats.users : [];
      const userRows = users.map((user) => h('tr', {},
        h('td', {},
          h('div', { class: 'admin-user-name', text: user.name || '—' }),
          h('div', { class: 'admin-user-email', text: user.email || '' }),
        ),
        h('td', { class: 'admin-num', text: number(user.conversations) }),
        h('td', { class: 'admin-num', text: number(user.messages) }),
        h('td', { class: 'admin-num', text: number(user.prompt_tokens) }),
        h('td', { class: 'admin-num', text: number(user.completion_tokens) }),
        h('td', { class: 'admin-nowrap', text: formatDate(user.last_message_at) || '—' }),
      ));

      return h('div', { class: 'admin-usage-body' },
        tileWrap,
        h('section', { class: 'admin-section' },
          h('h4', { class: 'admin-subhead', text: 'Messages per day' }),
          daily.length ? chart : h('p', { class: 'muted small', text: 'No messages in the last 30 days.' }),
        ),
        h('section', { class: 'admin-section' },
          h('h4', { class: 'admin-subhead', text: 'Per user' }),
          users.length
            ? h('div', { class: 'admin-table-wrap' },
              h('table', { class: 'admin-table' },
                h('thead', {},
                  h('tr', {},
                    h('th', { text: 'User' }),
                    h('th', { text: 'Conversations' }),
                    h('th', { text: 'Messages' }),
                    h('th', { text: 'Tokens in' }),
                    h('th', { text: 'Tokens out' }),
                    h('th', { text: 'Last message' }),
                  ),
                ),
                h('tbody', {}, userRows),
              ),
            )
            : h('p', { class: 'muted small', text: 'No usage in the last 30 days.' }),
        ),
      );
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        const stats = await request('/v1/admin/stats', { query: { days: 30 } });
        body.replaceChildren(usageContent(stats || {}));
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  function groupsView() {
    const el = panel('groups', 'Groups');
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const body = h('div', { class: 'admin-groups' });
    el.append(status, body);

    async function refresh() {
      const result = await request('/v1/admin/groups');
      const groups = Array.isArray(result?.data) ? result.data : [];
      const users = await getUsers();
      body.replaceChildren(groupsContent(groups, users, refresh));
    }

    function groupsContent(groups, users, reload) {
      const wrap = h('div', { class: 'admin-groups-body' });

      const name = h('input', { class: 'input', name: 'name', required: true, placeholder: 'Group name' });
      const description = h('input', { class: 'input', name: 'description', placeholder: 'Description (optional)' });
      const form = h('form', { class: 'admin-form admin-form-inline' },
        h('label', { class: 'field' }, h('span', { text: 'Name' }), name),
        h('label', { class: 'field' }, h('span', { text: 'Description' }), description),
        h('button', { class: 'btn primary', type: 'submit', text: 'Create group' }),
      );
      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        if (!name.value.trim()) {
          toast('Group name is required.');
          return;
        }
        try {
          await request('/v1/admin/groups', {
            method: 'POST',
            body: { name: name.value.trim(), description: description.value.trim() },
          });
          form.reset();
          await reload();
        } catch (error) {
          toast(errorText(error));
        }
      });
      wrap.append(form);

      if (!groups.length) wrap.append(h('p', { class: 'muted small', text: 'No groups yet.' }));
      for (const group of groups) wrap.append(groupRow(group, users, reload));
      return wrap;
    }

    function groupRow(group, users, reload) {
      const name = h('input', { class: 'input', value: group.name || '', 'aria-label': 'Group name' });
      const description = h('input', { class: 'input', value: group.description || '', 'aria-label': 'Group description' });

      const save = h('button', { class: 'btn', type: 'button', text: 'Save' });
      save.addEventListener('click', async () => {
        try {
          await request(`/v1/admin/groups/${group.id}`, {
            method: 'PATCH',
            body: { name: name.value.trim(), description: description.value.trim() },
          });
          await reload();
        } catch (error) {
          toast(errorText(error));
        }
      });

      const remove = h('button', { class: 'btn danger', type: 'button', text: 'Delete' });
      remove.addEventListener('click', async () => {
        const ok = await confirmDialog({
          title: 'Delete group?',
          message: `“${group.name}” will be removed. Grants to it stop applying.`,
          confirmLabel: 'Delete',
        });
        if (!ok) return;
        try {
          await request(`/v1/admin/groups/${group.id}`, { method: 'DELETE' });
          await reload();
        } catch (error) {
          toast(errorText(error));
        }
      });

      const members = h('div', { class: 'member-list' });
      const selected = Array.isArray(group.members) ? group.members : [];
      for (const user of users) {
        const checkbox = h('input', { type: 'checkbox', value: user.id });
        checkbox.checked = selected.includes(user.id);
        members.append(h('label', { class: 'member' }, checkbox, h('span', { text: user.name || user.email || '—' })));
      }
      if (!users.length) members.append(h('p', { class: 'muted small', text: 'No users.' }));

      const saveMembers = h('button', { class: 'btn', type: 'button', text: 'Save members' });
      saveMembers.addEventListener('click', async () => {
        const ids = [...members.querySelectorAll('input[type="checkbox"]')]
          .filter((checkbox) => checkbox.checked)
          .map((checkbox) => checkbox.value);
        try {
          await request(`/v1/admin/groups/${group.id}/members`, { method: 'PUT', body: { user_ids: ids } });
          toast('Members updated', 'info');
          await reload();
        } catch (error) {
          toast(errorText(error));
        }
      });

      const details = h('details', { class: 'group-members' },
        h('summary', { text: 'Members' }),
        members,
        saveMembers,
      );

      return h('div', { class: 'admin-group' },
        h('div', { class: 'group-row' },
          h('label', { class: 'field' }, h('span', { text: 'Name' }), name),
          h('label', { class: 'field' }, h('span', { text: 'Description' }), description),
          h('div', { class: 'group-actions' }, save, remove),
        ),
        details,
      );
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        await refresh();
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  function invitesView() {
    const el = panel('invites', 'Invites');
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const body = h('div', { class: 'admin-invites' });
    el.append(status, body);
    let mounted = false;

    async function refreshList() {
      const result = await request('/v1/admin/invites');
      const invites = Array.isArray(result?.data) ? result.data : [];
      const list = body.querySelector('.admin-invite-list');
      if (list) list.replaceChildren(invitesTable(invites));
    }

    function invitesTable(invites) {
      if (!invites.length) return h('p', { class: 'muted small', text: 'No invites yet.' });
      return h('div', { class: 'admin-table-wrap' },
        h('table', { class: 'admin-table' },
          h('thead', {},
            h('tr', {},
              h('th', { text: 'Role' }),
              h('th', { text: 'Email' }),
              h('th', { text: 'Expires' }),
              h('th', { text: 'Used' }),
            ),
          ),
          h('tbody', {}, invites.map((invite) => h('tr', {},
            h('td', { text: invite.role || '—' }),
            h('td', { class: 'admin-email', text: invite.email || '—' }),
            h('td', { class: 'admin-nowrap', text: formatDate(invite.expires_at) || '—' }),
            h('td', { class: 'admin-nowrap', text: formatDate(invite.used_at) || '—' }),
          ))),
        ),
      );
    }

    function invitesContent() {
      const role = h('select', { class: 'input' },
        h('option', { value: 'user', text: 'user' }),
        h('option', { value: 'admin', text: 'admin' }),
      );
      const email = h('input', { class: 'input', type: 'email', autocomplete: 'email', placeholder: 'Email (optional)' });
      const days = h('input', { class: 'input', type: 'number', min: '1', max: '30', value: '7', required: true });
      const result = h('div', { class: 'invite-result' });

      const form = h('form', { class: 'admin-form admin-form-inline' },
        h('label', { class: 'field' }, h('span', { text: 'Role' }), role),
        h('label', { class: 'field' }, h('span', { text: 'Email' }), email),
        h('label', { class: 'field' }, h('span', { text: 'Days' }), days),
        h('button', { class: 'btn primary', type: 'submit', text: 'Create invite' }),
      );
      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        try {
          const created = await request('/v1/admin/invites', {
            method: 'POST',
            body: {
              role: role.value,
              email: email.value.trim() || undefined,
              days: Number(days.value) || 7,
            },
          });
          const code = created?.code || '';
          const input = h('input', { class: 'input', readonly: true, value: code, 'aria-label': 'Invite code' });
          const copy = h('button', { class: 'btn', type: 'button', text: 'Copy' });
          copy.addEventListener('click', () => {
            copyText(code).then(() => toast('Invite code copied', 'info')).catch(() => toast('Copy failed'));
          });
          result.replaceChildren(
            h('div', { class: 'invite-code-row' }, input, copy),
            h('p', { class: 'muted small', text: 'Shown once. Send it to the person; it works on the sign-in screen under “Have an invite?”, with a password or with Google.' }),
          );
          email.value = '';
          await refreshList();
        } catch (error) {
          toast(errorText(error));
        }
      });

      return h('div', { class: 'admin-invites-body' },
        form,
        result,
        h('div', { class: 'admin-invite-list' }, invitesTable([])),
      );
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        if (!mounted) {
          body.replaceChildren(invitesContent());
          mounted = true;
        }
        await refreshList();
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  function signinView() {
    const el = panel('signin', 'Sign-in');
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const body = h('div', { class: 'admin-signin' });
    el.append(status, body);

    function signinContent(settings) {
      const domains = h('textarea', { class: 'input', rows: '4', placeholder: 'example.com', 'aria-label': 'Allowed Google domains' });
      const emails = h('textarea', { class: 'input', rows: '4', placeholder: 'person@example.com', 'aria-label': 'Allowed Google emails' });
      domains.value = (Array.isArray(settings.google_allowed_domains) ? settings.google_allowed_domains : []).join('\n');
      emails.value = (Array.isArray(settings.google_allowed_emails) ? settings.google_allowed_emails : []).join('\n');

      const signup = h('select', { class: 'input' },
        h('option', { value: 'invite', text: 'Invite required for new accounts (recommended)' }),
        h('option', { value: 'pending', text: 'Allowed Google accounts can sign up; an admin approves them' }),
        h('option', { value: 'user', text: 'Allowed Google accounts can sign up directly' }),
      );
      signup.value = settings.google_signup || 'invite';

      const lines = (value) => value.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);

      const form = h('form', { class: 'admin-form' },
        h('label', { class: 'field' },
          h('span', { text: 'Allowed Google domains' }),
          h('p', { class: 'muted small', text: 'One per line. Empty = anyone with a verified Google email.' }),
          domains,
        ),
        h('label', { class: 'field' },
          h('span', { text: 'Allowed Google emails' }),
          h('p', { class: 'muted small', text: 'One per line.' }),
          emails,
        ),
        h('label', { class: 'field' }, h('span', { text: 'New Google accounts' }), signup),
        h('button', { class: 'btn primary', type: 'submit', text: 'Save' }),
      );
      form.addEventListener('submit', async (event) => {
        event.preventDefault();
        try {
          await request('/v1/admin/settings/auth', {
            method: 'PUT',
            body: {
              google_allowed_domains: lines(domains.value),
              google_allowed_emails: lines(emails.value),
              google_signup: signup.value,
            },
          });
          toast('Sign-in settings saved', 'info');
        } catch (error) {
          toast(errorText(error));
        }
      });
      return form;
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        const settings = await request('/v1/admin/settings/auth');
        body.replaceChildren(signinContent(settings || {}));
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  function modelsView() {
    const el = panel('models', 'Models');
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const body = h('div', { class: 'admin-models' });
    const cloud = h('section', { class: 'admin-section admin-cloud-apis' });
    el.append(cloud, status, body);

    // "Allow cloud APIs": whether people may add their own API keys (OpenRouter, OpenAI…).
    async function loadCloud() {
      try {
        const settings = await request('/v1/admin/settings/cloud-apis');
        const control = switchControl('Allow cloud APIs', settings?.enabled !== false, async (on, input) => {
          input.disabled = true;
          try {
            const saved = await request('/v1/admin/settings/cloud-apis', { method: 'PUT', body: { enabled: on } });
            input.checked = saved?.enabled !== false;
            toast(input.checked ? 'Cloud APIs allowed' : 'Cloud APIs switched off', 'info');
          } catch (error) {
            input.checked = !on;
            toast(errorText(error));
          } finally { input.disabled = false; }
        }, { help: 'Lets people add their own API keys for services like OpenRouter or OpenAI in Settings › Cloud APIs. When off, their keys are kept but not used.' });
        cloud.replaceChildren(h('h3', { class: 'admin-subhead', text: 'Cloud APIs' }), control);
      } catch (error) {
        cloud.replaceChildren(h('h3', { class: 'admin-subhead', text: 'Cloud APIs' }), h('p', { class: 'muted small', text: errorText(error) }));
      }
    }

    function modelsContent(saved, all, allError) {
      // The offered list, in picker order: { id, name, group }.
      let offered = (Array.isArray(saved?.models) ? saved.models : []).map((m) => ({ id: m.id, name: m.name || '', group: m.group || '' }));
      const byId = new Map(all.map((m) => [m.id, m]));
      const offeredList = h('div', { class: 'admin-models-offered' });
      const count = h('span', { class: 'muted small' });
      const search = h('input', { class: 'input admin-search', type: 'search', placeholder: 'Search all models', 'aria-label': 'Search all models', autocomplete: 'off' });
      const results = h('div', { class: 'admin-models-results', role: 'group', 'aria-label': 'All models' });
      const save = h('button', { class: 'btn primary', type: 'button', text: 'Save' });
      const reset = h('button', { class: 'btn', type: 'button', text: 'Use the automatic list' });

      const has = (id) => offered.some((m) => m.id === id);
      function add(id) { if (!has(id)) offered.push({ id, name: '', group: '' }); renderOffered(); renderResults(); }
      function remove(id) { offered = offered.filter((m) => m.id !== id); renderOffered(); renderResults(); }
      function move(index, by) {
        const to = index + by;
        if (to < 0 || to >= offered.length) return;
        [offered[index], offered[to]] = [offered[to], offered[index]];
        renderOffered();
        offeredList.querySelectorAll('.admin-model-row')[to]?.querySelector(by < 0 ? '[data-move="up"]' : '[data-move="down"]')?.focus();
      }

      function renderOffered() {
        count.textContent = offered.length ? `${offered.length} offered` : 'None offered: the picker shows the default, recently used and local models.';
        offeredList.replaceChildren(...offered.map((m, index) => {
          const info = byId.get(m.id);
          const name = h('input', { class: 'input', type: 'text', value: m.name, maxlength: '80', placeholder: info?.name || 'Display name', 'aria-label': `Display name for ${m.id}`, oninput: (e) => { m.name = e.target.value; } });
          const group = h('input', { class: 'input', type: 'text', value: m.group, maxlength: '80', placeholder: info?.group || 'Group', 'aria-label': `Group for ${m.id}`, oninput: (e) => { m.group = e.target.value; } });
          return h('div', { class: 'admin-model-row' },
            h('div', { class: 'admin-model-id' },
              h('span', { class: 'mono', text: m.id }),
              info || !all.length ? null : h('span', { class: 'badge warn', text: 'Not listed by the provider' })),
            name, group,
            h('div', { class: 'admin-row-actions' },
              h('button', { class: 'btn small', type: 'button', text: '↑', title: 'Move up', 'aria-label': `Move ${m.id} up`, dataset: { move: 'up' }, disabled: index === 0, onclick: () => move(index, -1) }),
              h('button', { class: 'btn small', type: 'button', text: '↓', title: 'Move down', 'aria-label': `Move ${m.id} down`, dataset: { move: 'down' }, disabled: index === offered.length - 1, onclick: () => move(index, 1) }),
              h('button', { class: 'btn small danger', type: 'button', text: 'Remove', 'aria-label': `Stop offering ${m.id}`, onclick: () => remove(m.id) })));
        }));
      }

      function renderResults() {
        const terms = search.value.toLowerCase().split(/\s+/).filter(Boolean);
        const match = all.filter((m) => terms.every((t) => [m.id, m.name, m.group, m.provider].filter(Boolean).join(' ').toLowerCase().includes(t)));
        const shown = match.slice(0, 200);
        const rows = shown.map((m) => h('label', { class: 'admin-model-pick' },
          h('input', { type: 'checkbox', checked: has(m.id), onchange: (e) => (e.target.checked ? add(m.id) : remove(m.id)) }),
          h('span', { class: 'admin-model-pick-text' },
            h('span', { text: m.effort ? `${m.name} ${m.effort}` : (m.name || m.id) }),
            h('span', { class: 'mono muted small', text: m.group ? `${m.group} · ${m.id}` : m.id }))));
        const typed = search.value.trim();
        if (typed && !byId.has(typed) && !has(typed) && !/\s/.test(typed)) {
          rows.push(h('button', { class: 'btn small', type: 'button', text: `Add “${typed}” by id`, onclick: () => { add(typed); search.value = ''; renderResults(); } }));
        }
        if (!rows.length) rows.push(h('p', { class: 'muted small', text: allError ? `Couldn't list the provider's models: ${allError}` : 'No models match.' }));
        if (match.length > shown.length) rows.push(h('p', { class: 'muted small', text: `Showing ${shown.length} of ${match.length}. Keep typing to narrow the list.` }));
        results.replaceChildren(...rows);
      }

      async function store(models) {
        save.disabled = reset.disabled = true;
        try {
          const result = await request('/v1/admin/settings/models', { method: 'PUT', body: { models } });
          offered = (result?.models || []).map((m) => ({ id: m.id, name: m.name || '', group: m.group || '' }));
          renderOffered(); renderResults();
          toast(offered.length ? 'Models saved. Reload Burrow to see them in the picker.' : 'The picker uses the automatic list again.', 'info');
        } catch (error) {
          toast(errorText(error));
        } finally { save.disabled = reset.disabled = false; }
      }
      save.addEventListener('click', () => store(offered.map((m) => ({ id: m.id, name: m.name.trim() || null, group: m.group.trim() || null }))));
      reset.addEventListener('click', async () => {
        if (!await confirmDialog({ title: 'Use the automatic list?', message: 'This clears the offered models. The picker then shows the default model, recently used models and local models.', confirmLabel: 'Clear list', danger: false })) return;
        store([]);
      });
      search.addEventListener('input', debounce(renderResults, 120));
      renderOffered();
      renderResults();

      return h('div', { class: 'admin-models-body' },
        h('p', { class: 'muted small', text: 'Choose the models people see in the model picker, in this order. Leave a name or group empty to use the suggestion. Everyone can still search every model with More models…' }),
        h('section', { class: 'admin-section' },
          h('h3', { class: 'admin-subhead', text: 'Offered' }), count, offeredList,
          h('div', { class: 'admin-toolbar admin-models-actions' }, save, reset)),
        h('section', { class: 'admin-section' },
          h('h3', { class: 'admin-subhead', text: 'All models' }),
          h('div', { class: 'admin-toolbar' }, search), results));
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      loadCloud();
      try {
        const [saved, all] = await Promise.all([
          request('/v1/admin/settings/models'),
          request('/v1/models', { query: { all: 1 } }).then((r) => ({ data: Array.isArray(r?.data) ? r.data : [] }), (e) => ({ data: [], error: errorText(e) })),
        ]);
        body.replaceChildren(modelsContent(saved || {}, all.data, all.error));
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  function auditView() {
    const el = panel('audit', 'Audit');
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const body = h('div', { class: 'admin-audit' });
    el.append(status, body);

    function auditTable(entries) {
      if (!entries.length) return h('p', { class: 'muted small', text: 'No audit entries yet.' });
      return h('div', { class: 'admin-table-wrap' },
        h('table', { class: 'admin-table admin-audit-table' },
          h('thead', {},
            h('tr', {},
              h('th', { text: 'Time' }),
              h('th', { text: 'Actor' }),
              h('th', { text: 'Action' }),
              h('th', { text: 'Target' }),
              h('th', { text: 'Detail' }),
            ),
          ),
          h('tbody', {}, entries.map((entry) => h('tr', {},
            h('td', { class: 'admin-nowrap', text: formatStamp(entry.created_at) }),
            h('td', { class: 'admin-email', text: entry.actor_email || '—' }),
            h('td', {}, h('span', { class: 'badge', text: entry.action || '—' })),
            h('td', { class: 'admin-email', text: entry.target_email || '—' }),
            h('td', { class: 'admin-detail', title: detailText(entry.detail), text: compactDetail(entry.detail) }),
          ))),
        ),
      );
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        const result = await request('/v1/admin/audit', { query: { limit: 100 } });
        const entries = Array.isArray(result?.data) ? result.data : [];
        body.replaceChildren(auditTable(entries));
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  function feedbackView() {
    const el = panel('feedback', 'Feedback');
    const filter = h('select', { class: 'input admin-feedback-filter', 'aria-label': 'Show' },
      ...[['', 'All'], ['new', 'New'], ['seen', 'Seen'], ['resolved', 'Resolved']].map(([value, text]) => h('option', { value, text })));
    filter.value = 'new';
    const reload = h('button', { class: 'btn', type: 'button', text: 'Refresh', onclick: () => load() });
    const status = h('p', { class: 'muted small', text: 'Loading…' });
    const list = h('div', { class: 'admin-feedback-list' });
    el.append(
      h('p', { class: 'muted small', text: 'What people sent with the Feedback button, newest first. Sections are shown as text; the HTML snippet is never rendered. From a terminal: burrow admin feedback list.' }),
      h('div', { class: 'admin-toolbar' }, filter, reload), status, list);
    filter.addEventListener('change', () => load());

    function statusBadge(value) {
      return h('span', { class: `badge feedback-status ${value}`, text: value });
    }

    function thumbnails(item) {
      if (!item.images?.length) return null;
      const row = h('div', { class: 'admin-feedback-thumbs' });
      for (const img of item.images) {
        const link = h('a', { class: 'admin-feedback-thumb', href: '#', title: img.name || 'Picture', 'aria-label': `Open ${img.name || 'picture'}` },
          h('span', { class: 'muted tiny', text: img.missing ? 'Deleted' : '…' }));
        row.append(link);
        if (img.missing) continue;
        let blob = null;
        fetchBlob(img.url).then(async (b) => {
          blob = b;
          link.replaceChildren(h('img', { src: await blobToDataUrl(b), alt: img.name || 'Attached picture' }));
        }).catch((error) => { link.replaceChildren(h('span', { class: 'muted tiny', text: errorText(error) })); });
        link.addEventListener('click', (event) => {
          event.preventDefault();
          if (!blob) return;
          // A blob: URL opened as its own page; the app page's CSP doesn't apply there.
          const url = URL.createObjectURL(blob);
          window.open(url, '_blank', 'noopener');
          setTimeout(() => URL.revokeObjectURL(url), 60000);
        });
      }
      return row;
    }

    function sectionBlock(s) {
      if (!s) return null;
      const rect = s.rect && typeof s.rect === 'object'
        ? `${Math.round(s.rect.width || 0)}×${Math.round(s.rect.height || 0)} at ${Math.round(s.rect.x || 0)},${Math.round(s.rect.y || 0)}` : '';
      return h('div', { class: 'admin-feedback-section' },
        h('div', { class: 'admin-feedback-label', text: 'Section' }),
        h('code', { class: 'admin-feedback-selector', text: s.selector || '—' }),
        s.text ? h('p', { class: 'admin-feedback-excerpt', text: s.text.length > 400 ? `${s.text.slice(0, 399)}…` : s.text }) : null,
        rect ? h('p', { class: 'muted tiny', text: rect }) : null,
        s.html ? h('details', {}, h('summary', { class: 'muted small', text: 'HTML snippet (as text)' }), h('pre', { class: 'admin-feedback-html', text: s.html })) : null);
    }

    function pageLink(item) {
      if (!item.page) return null;
      if (item.client === 'web' && item.page.startsWith('/') && !item.page.startsWith('//')) {
        return h('a', { class: 'admin-feedback-page', href: item.page, target: '_blank', rel: 'noopener', text: item.page });
      }
      return h('span', { class: 'admin-feedback-page', text: item.page });
    }

    function card(item) {
      const note = h('textarea', { class: 'input admin-feedback-note', rows: '2', maxlength: '4000', placeholder: 'Note (the author sees it)', 'aria-label': 'Admin note' });
      note.value = item.admin_note || '';
      const save = async (patch, button) => {
        if (button) button.disabled = true;
        try {
          const updated = await request(`/v1/admin/feedback/${encodeURIComponent(item.id)}`, { method: 'PATCH', body: patch });
          node.replaceWith(card(updated));
          toast('Saved', 'info');
        } catch (error) { toast(errorText(error)); if (button) button.disabled = false; }
      };
      const action = (label, value) => item.status === value ? null
        : h('button', { class: 'btn small', type: 'button', text: label, onclick: (event) => save({ status: value }, event.currentTarget) });
      const who = item.author?.name || item.author?.email || 'Someone';
      const meta = [item.client, item.app_version, item.viewport?.width ? `${item.viewport.width}×${item.viewport.height}` : ''].filter(Boolean).join(' · ');
      const node = h('article', { class: `admin-feedback-card status-${item.status}` },
        h('header', { class: 'admin-feedback-head' },
          statusBadge(item.status),
          h('strong', { class: 'admin-feedback-who', text: who, title: item.author?.email || '' }),
          h('span', { class: 'muted tiny', text: formatStamp(item.created_at) }),
          h('span', { class: 'muted tiny', text: meta })),
        pageLink(item),
        h('p', { class: 'admin-feedback-message', text: item.message }),
        sectionBlock(item.section),
        thumbnails(item),
        h('div', { class: 'admin-feedback-actions' },
          action('Mark seen', 'seen'), action('Resolve', 'resolved'), action('Reopen', 'new'),
          h('span', { class: 'muted tiny admin-feedback-id', text: item.id })),
        h('div', { class: 'admin-feedback-noterow' }, note,
          h('button', { class: 'btn small', type: 'button', text: 'Save note', onclick: (event) => save({ admin_note: note.value }, event.currentTarget) })));
      return node;
    }

    async function load() {
      status.hidden = false;
      status.textContent = 'Loading…';
      try {
        const result = await request('/v1/admin/feedback', { query: { status: filter.value || 'all', limit: 200 } });
        const items = Array.isArray(result?.data) ? result.data : [];
        const counts = result?.counts || {};
        for (const option of filter.options) {
          const n = option.value ? counts[option.value] : Object.values(counts).reduce((a, b) => a + Number(b || 0), 0);
          option.textContent = `${option.value ? option.value[0].toUpperCase() + option.value.slice(1) : 'All'} (${number(n)})`;
        }
        list.replaceChildren(...(items.length ? items.map(card) : [h('p', { class: 'muted small', text: 'No feedback here.' })]));
        status.hidden = true;
      } catch (error) {
        status.textContent = errorText(error);
      }
    }

    return { el, load };
  }

  const views = new Map([
    ['users', usersView()],
    ['feedback', feedbackView()],
    ['usage', usageView()],
    ['groups', groupsView()],
    ['invites', invitesView()],
    ['signin', signinView()],
    ['models', modelsView()],
    ['audit', auditView()],
  ]);
  const buttons = new Map();
  let active = null;

  function select(id) {
    if (active === id) return;
    active = id;
    for (const [tabId, button] of buttons) {
      const on = tabId === id;
      button.setAttribute('aria-selected', on ? 'true' : 'false');
      button.tabIndex = on ? 0 : -1;
      button.classList.toggle('active', on);
    }
    for (const [tabId, view] of views) {
      view.el.hidden = tabId !== id;
    }
    const view = views.get(id);
    if (view && (!view.loaded || id === 'audit' || id === 'feedback' || (id === 'groups' && groupsDirty))) {
      if (id === 'groups') groupsDirty = false;
      view.loaded = true;
      view.load();
    }
  }

  for (const tab of TABS) {
    const button = h('button', {
      class: 'admin-tab',
      type: 'button',
      role: 'tab',
      id: `admin-tab-${tab.id}`,
      'aria-controls': `admin-panel-${tab.id}`,
      'aria-selected': 'false',
      tabindex: '-1',
      text: tab.label,
    });
    button.addEventListener('click', () => select(tab.id));
    tablist.append(button);
    buttons.set(tab.id, button);
  }

  for (const view of views.values()) panels.append(view.el);
  select(views.has(section) ? section : 'users');

  return modal;
}
