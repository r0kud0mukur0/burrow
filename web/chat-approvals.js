import { request } from './api.js';
import { h, icon, toast } from './ui.js';

// This choice belongs to the chat. Admin enforcement is always resolved by the server.
export class ChatApprovals {
  constructor() {
    this.id = null;
    this.revision = 0;
    this.choice = null;
    this.settings = null;
    this.busy = false;
    this.loading = false;
    this.select = h('select', { 'aria-label': 'Tool approval mode for this chat', disabled: true },
      h('option', { value: 'manual', text: 'Manual' }), h('option', { value: 'auto', text: 'Auto' }));
    this.symbol = h('span', { 'aria-hidden': 'true' }, icon('shield', 16));
    this.retry = h('button', { type: 'button', class: 'link-btn', text: 'Retry approvals', hidden: true, onclick: () => this.refresh() });
    this.status = h('span', { class: 'sr-only', role: 'status' });
    this.element = h('div', { class: 'chat-approval-mode' }, this.symbol, this.select, this.retry, this.status);
    this.select.addEventListener('change', () => this.change(this.select.value));
    window.addEventListener('focus', () => { if (this.settings) void this.refresh(); });
  }

  setContext(id) {
    this.id = id || null;
    this.choice = null;
    this.settings = null;
    this.busy = false;
    this.revision++;
    void this.refresh();
  }

  path() { return this.id ? `/v1/conversations/${this.id}/tool-approvals` : '/v1/me/tool-approvals'; }
  newChatMode() { return this.settings?.enforcement === 'user_choice' ? this.choice : null; }

  async refresh() {
    if (this.busy) return;
    const revision = ++this.revision;
    this.loading = true; this.render();
    try {
      const settings = await request(this.path());
      if (revision !== this.revision) return;
      this.settings = settings;
      if (settings.enforcement !== 'user_choice') this.choice = null;
      this.retry.hidden = true;
    } catch {
      if (revision !== this.revision) return;
      this.settings = null; this.retry.hidden = false;
      this.status.textContent = 'Could not load tool approval mode. Retry to change it.';
    } finally {
      if (revision === this.revision) { this.loading = false; this.render(); }
    }
  }

  render() {
    const settings = this.settings;
    const enforced = settings && settings.enforcement !== 'user_choice';
    this.select.value = !this.id && this.choice && !enforced ? this.choice : settings?.effective_mode || 'manual';
    this.select.disabled = !settings || this.busy || this.loading || enforced || settings.can_change === false;
    this.symbol.replaceChildren(icon(enforced || settings?.can_change === false ? 'lock' : 'shield', 16));
    this.element.dataset.mode = this.select.value;
    this.element.title = !settings ? 'Loading tool approval mode'
      : enforced ? `Your administrator enforces ${this.select.value === 'auto' ? 'Auto' : 'Manual'}.`
      : settings.can_change === false ? 'Only the chat owner can change approval mode.'
      : 'Manual asks before tool actions. Auto runs permitted tools. Pending approvals still need your answer.';
    this.select.title = this.element.title;
  }

  async change(mode) {
    if (!this.settings || this.busy || this.settings.enforcement !== 'user_choice' || this.settings.can_change === false) { this.render(); return; }
    if (!this.id) { this.choice = mode; this.render(); return; }
    const revision = ++this.revision;
    this.busy = true; this.render();
    try {
      const saved = await request(this.path(), { method: 'PUT', body: { mode } });
      if (revision !== this.revision) return;
      this.settings = saved;
      this.status.textContent = `${mode === 'auto' ? 'Auto' : 'Manual'} enabled for this chat. Pending approvals still need your answer.`;
      toast(this.status.textContent, 'info');
    } catch (error) {
      if (revision !== this.revision) return;
      toast(error.message || 'Could not save approval mode');
    } finally {
      if (revision === this.revision) { this.busy = false; this.render(); void this.refresh(); }
    }
  }
}
