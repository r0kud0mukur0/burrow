// Remote control in the browser: the account's live event channel, the
// "Remote sessions" list (CLI agents on other computers), the bar shown on a
// remote conversation (presence, approval mode) and approval cards.
import { request, stream } from './api.js';
import { h, toast, readableText } from './ui.js';
import { applyChatRunEvent, replaceActiveRuns, runStatusRevision } from './chat-run-status.js';
import { questionCard } from './question-card.js';

export class Remote {
  constructor({ chat, sidebar, onOpen }) {
    this.chat = chat;
    this.sidebar = sidebar;
    this.onOpen = onOpen;
    this.listEl = document.getElementById('remote-sessions');
    this.barEl = document.getElementById('remote-bar');
    this.approvalsEl = document.getElementById('approval-area');
    this.sessions = [];
    this.approvals = [];
    this.questionCards = new Map();
    this.detailRemote = null;
    this.abort = null;
    this.running = false;
    this.refreshTimer = 0;
    this.convTimers = new Map();
    this.epoch = 0;
  }

  start() {
    if (this.running) return;
    this.running = true;
    this.epoch++;
    this.refreshSessions();
    if (window.parent !== window && new URLSearchParams(location.search).get('pane') === '1') {
      this.parentEvents = event => {
        if (event.origin === location.origin && event.source === window.parent && event.data?.type === 'harness-remote-event') this.onEvent(event.data.event);
      };
      window.addEventListener('message', this.parentEvents);
      const epoch = this.epoch;
      Promise.all([request('/v1/approvals'), request('/v1/runs')]).then(([approvals,runs]) => {
        if(this.running && epoch===this.epoch)this.onEvent({event:'hello',data:{approvals:approvals.data||[],active_runs:runs.data||[]}});
      }).catch(()=>{});
    } else this.loop();
  }

  stop() {
    this.running = false;
    if(this.parentEvents)window.removeEventListener('message',this.parentEvents);
    this.parentEvents=null;
    this.epoch++;
    replaceActiveRuns();
    if (this.abort) this.abort.abort();
    window.clearTimeout(this.refreshTimer);
    for (const timer of this.convTimers.values()) window.clearTimeout(timer);
    this.convTimers.clear();
    this.detailRemote = null;
    this.sessions = [];
    this.approvals = [];
    this.render();
  }

  async loop() {
    const epoch = this.epoch;
    let attempt = 0;
    while (this.running && epoch === this.epoch) {
      this.abort = new AbortController();
      try {
        await stream('/v1/events', {
          signal: this.abort.signal,
          onEvent: (event) => {
            if (epoch !== this.epoch) return;
            attempt = 0;
            this.onEvent(event);
          },
        });
      } catch (error) {
        if (!this.running || (error && error.name === 'AbortError')) return;
        if (error && error.status === 401) return;
      }
      attempt += 1;
      await new Promise((resolve) => window.setTimeout(resolve, Math.min(10000, 600 * attempt)));
    }
  }

  onEvent(event) {
    if(window.parent===window)for(const frame of document.querySelectorAll('.chat-pane-frame'))frame.contentWindow?.postMessage({type:'harness-remote-event',event},location.origin);
    const d = event.data || {};
    switch (event.event) {
      case 'hello':
        void this.chat?.approvals?.refresh();
        replaceActiveRuns(d.active_runs || []);
        this.approvals = Array.isArray(d.approvals) ? d.approvals : [];
        this.refreshSessions();
        for (const run of d.active_runs || []) this.maybeAttach(run.conversation_id);
        this.renderApprovals();
        break;
      case 'resync':
        void this.chat?.approvals?.refresh();
        this.refreshRunStatus();
        this.refreshSessions();
        request('/v1/approvals').then((r) => { this.approvals = r.data || []; this.renderApprovals(); }).catch(() => {});
        break;
      case 'tool_policy.updated':
        if (!d.conversation_id || d.conversation_id === this.chat?.conversationId) void this.chat?.approvals?.refresh();
        break;
      case 'run.started':
        applyChatRunEvent(event);
        this.refreshSoon();
        this.maybeAttach(d.conversation_id);
        break;
      case 'run.ended':
        applyChatRunEvent(event);
        this.refreshSoon();
        break;
      case 'agent.presence':
      case 'agent.updated':
        this.refreshSoon();
        break;
      case 'conversation.updated':
        this.conversationChanged(d.conversation_id, d.deleted);
        break;
      case 'approval.requested':
        if (!this.approvals.some((a) => a.approval_id === d.approval_id)) this.approvals.push(d);
        this.renderApprovals();
        this.renderSessions();
        break;
      case 'approval.resolved':
        this.approvals = this.approvals.filter((a) => a.approval_id !== d.approval_id);
        this.renderApprovals();
        this.renderSessions();
        break;
      default:
        break;
    }
  }

  async refreshRunStatus() {
    const epoch = this.epoch, revision = runStatusRevision();
    try {
      const result = await request('/v1/runs');
      // A late snapshot must not overwrite a newer event or another account.
      if (this.running && epoch === this.epoch && revision === runStatusRevision()) replaceActiveRuns(result.data || []);
    } catch { /* Keep the last observed status until the channel reconnects. */ }
  }

  // A run started somewhere else on the conversation that is open here: follow it.
  maybeAttach(conversationId) {
    const chat = this.chat;
    if (!conversationId || conversationId !== chat.conversationId || chat.streaming) return;
    chat.reloadConversation(chat.streamToken);
  }

  conversationChanged(id, deleted) {
    if (!id) return;
    if (deleted) {
      this.sidebar.remove(id);
      if (this.chat.conversationId === id) this.chat.newChat();
      this.refreshSoon();
      return;
    }
    window.clearTimeout(this.convTimers.get(id));
    this.convTimers.set(id, window.setTimeout(async () => {
      this.convTimers.delete(id);
      try {
        const detail = await request(`/v1/conversations/${id}`);
        if (detail && detail.conversation) {
          this.sidebar.upsert(detail.conversation);
          if (this.chat.conversationId === id) {
            this.chat.titleEl.textContent = detail.conversation.title || 'New chat';
            this.setDetail(detail);
          }
        }
      } catch {
        // The list catches up on the next change.
      }
    }, 300));
    this.refreshSoon();
  }

  refreshSoon() {
    window.clearTimeout(this.refreshTimer);
    this.refreshTimer = window.setTimeout(() => this.refreshSessions(), 250);
  }

  async refreshSessions() {
    try {
      const r = await request('/v1/agent/sessions');
      this.sessions = Array.isArray(r?.data) ? r.data : [];
    } catch {
      return;
    }
    this.render();
  }

  // Called by the chat whenever it loads a conversation (null for a new chat).
  setDetail(detail) {
    this.detailRemote = detail && detail.remote ? detail.remote : null;
    this.renderBar();
    this.renderApprovals();
    this.renderSessions();
  }

  currentSession() {
    const id = this.chat.conversationId;
    if (!id) return null;
    return this.sessions.find((s) => s.conversation_id === id)
      || (this.detailRemote && this.detailRemote.conversation_id === id ? this.detailRemote : null);
  }

  render() {
    this.renderSessions();
    this.renderBar();
    this.renderApprovals();
  }

  renderSessions() {
    const el = this.listEl;
    if (!el) return;
    el.replaceChildren();
    el.hidden = this.sessions.length === 0;
    if (!this.sessions.length) return;
    el.append(h('div', { class: 'remote-heading', text: 'Remote sessions' }));
    for (const s of this.sessions) {
      const waiting = this.approvals.filter((a) => a.conversation_id === s.conversation_id).length;
      const active = s.conversation_id === this.chat.conversationId;
      const status = waiting ? `${waiting} waiting for you` : s.active_run_id ? 'working…' : s.online ? 'online' : `offline · ${ago(s.last_seen_at)}`;
      const item = h('button', {
        type: 'button',
        class: `remote-item ${active ? 'active' : ''}`,
        title: `${s.host} · ${s.cwd}`,
      },
      h('span', { class: `presence ${s.online ? 'on' : 'off'}`, 'aria-label': s.online ? 'Online' : 'Offline' }),
      h('span', { class: 'remote-text' },
        h('span', { class: 'remote-title', text: s.title || folderName(s.cwd) }),
        h('span', { class: `remote-sub ${waiting ? 'attention' : ''}`, text: `${s.host} · ${status}` }),
      ));
      item.addEventListener('click', () => this.onOpen?.(s.conversation_id));
      el.append(item);
    }
  }

  renderBar() {
    const el = this.barEl;
    if (!el) return;
    const s = this.currentSession();
    el.hidden = !s;
    if (!s) { el.replaceChildren(); this.bar = null; return; }
    // Every presence/run/approval event re-renders this bar. Build it once and
    // update it in place so an open or focused approval-mode menu is not closed.
    if (!this.bar || !el.contains(this.bar.select)) {
      const bar = this.bar = {};
      bar.presence = h('span', { class: 'presence' });
      bar.host = h('strong');
      bar.cwd = h('span', { class: 'remote-cwd' });
      bar.state = h('span', { class: 'remote-state' });
      bar.select = h('a', { class: 'link-btn', href: '#/settings/approvals', text: 'Tool approvals' });
      el.replaceChildren(bar.presence, h('span', { class: 'remote-bar-text' }, bar.host, bar.cwd, bar.state), bar.select);
    }
    const bar = this.bar;
    bar.sessionId = s.id;
    bar.presence.className = `presence ${s.online ? 'on' : 'off'}`;
    bar.host.textContent = `Remote: ${s.host}`;
    bar.cwd.textContent = s.cwd;
    bar.state.textContent = s.online ? 'online' : `offline · last seen ${ago(s.last_seen_at)} — run burrow agent -c there`;
  }

  renderApprovals() {
    const el = this.approvalsEl;
    if (!el) return;
    const nodes = [];
    for (const id of this.questionCards.keys()) {
      if (!this.approvals.some(a => a.approval_id === id)) this.questionCards.delete(id);
    }
    const here = this.approvals.filter((a) => a.conversation_id === this.chat.conversationId);
    const elsewhere = this.approvals.filter((a) => a.conversation_id !== this.chat.conversationId);
    for (const a of here) nodes.push(this.card(a));
    if (elsewhere.length) {
      const first = elsewhere[0];
      const s = this.sessions.find((x) => x.conversation_id === first.conversation_id);
      const go = h('button', { type: 'button', class: 'approval-elsewhere', text: `${elsewhere.length} request${elsewhere.length > 1 ? 's' : ''} waiting for you${s ? ` in ${s.title || s.host}` : ''} — open` });
      go.addEventListener('click', () => this.onOpen?.(first.conversation_id));
      nodes.push(go);
    }
    for (const child of [...el.children]) if (!nodes.includes(child)) child.remove();
    nodes.forEach((node, index) => { if (el.children[index] !== node) el.insertBefore(node, el.children[index] || null); });
    el.hidden = el.childElementCount === 0;
    // The composer floats over the messages: keep the last message above the cards.
    const messages = this.chat.messagesEl;
    if (messages) messages.style.paddingBottom = el.hidden ? '' : `${el.offsetHeight + 160}px`;
  }

  card(a) {
    if (a.tool === 'ask_user') {
      if (!this.questionCards.has(a.approval_id)) {
        const epoch = this.epoch;
        this.questionCards.set(a.approval_id, questionCard(a, async body => {
          if (epoch !== this.epoch) throw new Error('This account changed. Reopen the question.');
          try { await request(`/v1/runs/${a.run_id}/approvals/${a.approval_id}`, { method: 'POST', body }); }
          catch (error) { if (error.status !== 409) throw error; toast('This question is no longer waiting.', 'info'); }
          if (epoch !== this.epoch) return;
          this.approvals = this.approvals.filter(x => x.approval_id !== a.approval_id);
          this.renderApprovals(); this.renderSessions();
        }));
      }
      return this.questionCards.get(a.approval_id);
    }
    const args = a.arguments || {};
    let detail = '';
    if (a.tool === 'run_shell') detail = args.command || '';
    else if (a.tool === 'edit_file') detail = `${args.path || ''}\n${diff(args.old_string, args.new_string)}`;
    else if (a.tool === 'write_file') detail = `${args.path || ''}\n${clipLines(args.content || '', 40)}`;
    // Other tools: one readable "Name: value" line per argument instead of raw JSON.
    else detail = Object.entries(args).map(([key, value]) => readableText({ [key]: value })).filter(Boolean).join('\n');
    const buttons = h('div', { class: 'approval-actions' });
    const card = h('div', { class: 'approval-card', role: 'group', 'aria-label': 'Approval needed' },
      h('div', { class: 'approval-head' },
        h('span', { class: 'approval-badge', text: 'Approval needed' }),
        h('span', { class: 'approval-summary', text: a.summary || a.tool }),
      ),
      h('pre', { class: 'approval-detail', text: detail }),
      buttons,
    );
    const answer = async (decision, always) => {
      for (const b of buttons.querySelectorAll('button')) b.disabled = true;
      try {
        await request(`/v1/runs/${a.run_id}/approvals/${a.approval_id}`, { method: 'POST', body: { decision, always } });
      } catch (error) {
        if (error.status === 409) toast('Already answered on another device.', 'info');
        else {
          toast(error.message || "Can't reach the server");
          for (const b of buttons.querySelectorAll('button')) b.disabled = false;
          return;
        }
      }
      this.approvals = this.approvals.filter((x) => x.approval_id !== a.approval_id);
      this.renderApprovals();
      this.renderSessions();
    };
    const approve = h('button', { type: 'button', class: 'btn primary', text: 'Approve' });
    approve.addEventListener('click', () => answer('approve'));
    const deny = h('button', { type: 'button', class: 'btn', text: 'Deny' });
    deny.addEventListener('click', () => answer('deny'));
    buttons.append(approve, deny);
    for (const o of a.always_options || []) {
      const b = h('button', { type: 'button', class: 'link-btn', text: o.label });
      b.addEventListener('click', () => answer('approve', o.scope));
      buttons.append(b);
    }
    return card;
  }
}

function folderName(path) {
  if (!path) return 'Remote session';
  const parts = path.split(/[\\/]/).filter(Boolean);
  return parts[parts.length - 1] || path;
}

function ago(value) {
  if (!value) return 'a while ago';
  const s = Math.max(0, (Date.now() - new Date(value).getTime()) / 1000);
  if (s < 60) return 'just now';
  if (s < 3600) return `${Math.round(s / 60)} min ago`;
  if (s < 86400) return `${Math.round(s / 3600)} h ago`;
  return `${Math.round(s / 86400)} d ago`;
}

function clipLines(text, n) {
  const lines = String(text).split('\n');
  return lines.length > n ? `${lines.slice(0, n).join('\n')}\n… ${lines.length - n} more lines` : text;
}

function diff(oldText, newText) {
  const minus = String(oldText || '').split('\n').map((l) => `- ${l}`);
  const plus = String(newText || '').split('\n').map((l) => `+ ${l}`);
  return clipLines([...minus, ...plus].join('\n'), 40);
}
