import { request } from './api.js';
import { renderMarkdown } from './markdown.js';
import { h, icon, shortHost, modelLabel } from './ui.js';
import { copyFeedbackMarkup, copyWithFeedback, handleCodeCopy } from './copy-feedback.js';
import { openFeedback } from './lifeos.js';
import { cardNode } from './learning.js';
import { attachmentChips } from './files.js';
import { askAdvisor, advisorKnownOff } from './advisor.js';

export function elapsedLabel(start, now = Date.now()) {
  const seconds = Math.max(0, Math.floor((now - start) / 1000));
  return `${Math.floor(seconds / 60)}m ${seconds % 60}s`;
}

export function thinkingPreview(message) {
  if (message.status !== 'streaming') return '';
  const text = Array.from((message.liveThinking || message.thinking || '').trim());
  return text.length > 2000 ? `…${text.slice(-2000).join('')}` : text.join('');
}

export function answerParts(message) {
  const content = message.content || '';
  const calls = Array.isArray(message.tool_calls) ? message.tool_calls : Array.isArray(message.tool_calls?.calls) ? message.tool_calls.calls : [];
  const offsets = [message.progressEnd, ...calls.map(call => call.progress_end)];
  const end = Math.max(0, ...offsets.filter(value => Number.isInteger(value) && value >= 0 && value <= content.length));
  if (message.status !== 'done') return { progress: content, final: '' };
  return { progress: content.slice(0, end), final: content.slice(end) };
}

export function renderAnswer(message) {
  const parts = answerParts(message);
  const progress = parts.progress.trim() ? `<section class="answer-progress" aria-label="Progress updates"><div class="answer-phase-label">Progress updates</div>${renderMarkdown(parts.progress)}</section>` : '';
  const final = parts.final.trim() ? `<section class="answer-final" aria-label="Answer">${progress ? '<div class="answer-phase-label">Final answer</div>' : ''}${renderMarkdown(parts.final)}</section>` : '';
  return progress + final;
}

export class MessageView {
  constructor(chat) {
    this.chat = chat;
    this.listEl = chat.listEl;
    this.messagesEl = chat.messagesEl;
    this.emptyEl = chat.emptyEl;
    this.jumpEl = chat.jumpEl;
    this.inputEl = chat.inputEl;
    this.programmaticScrollTop = null;
    // Open/closed state the user chose for a <details> (thinking, tool output,
    // subagents, learned cards). Stream ticks and background events rebuild the
    // message nodes; without this they would snap back to their defaults.
    this.detailsState = new Map();
    this.listEl.addEventListener('click', (event) => {
      const summary = event.target.closest('summary');
      const details = summary?.parentElement;
      if (!details || details.tagName !== 'DETAILS' || !this.listEl.contains(details) || event.target.closest('button, a')) return;
      const key = this.detailsKey(details);
      // The click runs before the element toggles.
      if (key) this.detailsState.set(key, !details.open);
    }, true);
    if (typeof ResizeObserver === 'function') {
      this.resizeObserver = new ResizeObserver(() => this.scrollToBottom());
      this.resizeObserver.observe(this.listEl);
      this.resizeObserver.observe(this.messagesEl);
    }
  }

  renderMessages() {
    const chat = this.chat;
    const scrollTop = this.messagesEl.scrollTop;
    // A message being edited survives the rebuild (learning events and run
    // updates re-render the whole list): keep its text, caret and focus.
    const editing = chat.editingId ? this.listEl.querySelector(`[data-message-id="${cssEscape(chat.editingId)}"] textarea`) : null;
    const draft = editing ? {
      value: editing.value, focused: document.activeElement === editing,
      start: editing.selectionStart, end: editing.selectionEnd, scroll: editing.scrollTop,
    } : null;
    this.listEl.replaceChildren();
    this.cardsByMessage = chat.learnedByMessage ? chat.learnedByMessage() : new Map();
    for (const message of chat.messages) {
      this.listEl.append(this.messageNode(message));
    }
    this.restoreDetails(this.listEl);
    if (draft) {
      const textarea = this.listEl.querySelector(`[data-message-id="${cssEscape(chat.editingId)}"] textarea`);
      if (textarea) {
        textarea.value = draft.value;
        textarea.scrollTop = draft.scroll;
        if (draft.focused) {
          textarea.focus({ preventScroll: true });
          textarea.setSelectionRange(draft.start, draft.end);
        }
      }
    }
    this.emptyEl.hidden = chat.messages.length > 0;
    if (chat.stick) {
      this.scrollToBottom();
    } else {
      this.setScrollTop(scrollTop);
      this.updateJump();
    }
  }

  detailsKey(details) {
    const message = details.closest('[data-message-id]');
    if (!message) return null;
    const same = [...message.querySelectorAll('details')].filter((node) => node.className === details.className);
    return `${message.dataset.messageId}|${details.className}|${same.indexOf(details)}`;
  }

  restoreDetails(root) {
    if (!this.detailsState.size) return;
    for (const details of root.querySelectorAll('details')) {
      const key = this.detailsKey(details);
      if (key && this.detailsState.has(key)) details.open = this.detailsState.get(key);
    }
  }

  messageNode(message) {
    return message.role === 'user' ? this.userNode(message) : this.assistantNode(message);
  }

  userNode(message) {
    const chat = this.chat;
    const node = h('article', { class: 'message user', dataset: { messageId: message.id } });
    if (chat.editingId === message.id) {
      const textarea = h('textarea', { 'aria-label': 'Edit message' });
      textarea.value = message.content || '';
      node.append(h('div', { class: 'user-bubble editing' }, textarea,
        h('div', { class: 'edit-actions' },
          h('button', { class: 'btn', type: 'button', dataset: { action: 'cancel-edit' }, text: 'Cancel' }),
          h('button', { class: 'btn primary', type: 'button', dataset: { action: 'save-edit' }, text: 'Save' }),
        ),
      ));
    } else {
      const chips = attachmentChips(message.attachments);
      if (chips) node.append(chips);
      node.append(h('div', { class: 'user-bubble', text: message.content || '' }));
    }
    node.append(h('div', { class: 'message-actions' },
      h('button', { class: 'action-btn copy-feedback', type: 'button', 'aria-label': 'Copy message', title: 'Copy message', dataset: { action: 'copy' }, html: copyFeedbackMarkup }),
      h('button', { class: 'action-btn', type: 'button', 'aria-label': 'Edit', title: 'Edit', dataset: { action: 'edit' }, disabled: chat.streaming }, icon('compose', 16)),
    ));
    const siblings = this.siblingNode(message);
    if (siblings) node.append(siblings);
    return node;
  }

  assistantNode(message) {
    const chat = this.chat;
    const node = h('article', { class: 'message assistant', dataset: { messageId: message.id } });
    node.append(h('div', { class: 'msg-head' },
      h('span', { class: 'msg-role', text: 'Burrow' }),
      h('span', { class: 'msg-model', text: modelLabel(message.model || chat.model) }),
    ));

    const tools = h('div', { class: 'tools' });
    this.fillTools(tools, message);
    node.append(tools);

    node.append(h('div', { class: 'answer', 'aria-live': 'polite', html: renderAnswer(message) }));
    const thinking = this.thinkingNode(message);
    if (thinking) node.append(thinking);

    const typing = h('div', { class: 'typing' });
    this.fillProgress(typing, message);
    node.append(typing);

    const sources = h('div', { class: 'sources' });
    this.fillSources(sources, message);
    node.append(sources);

    const cards = this.cardsByMessage?.get(message.id) || [];
    if (cards.length) {
      node.append(h('div', { class: 'learned-list' }, cards.map((card) => cardNode(card, (updated) => chat.addLearned(updated)))));
    }

    const status = h('div', { class: 'msg-status' });
    this.fillStatus(status, message);
    node.append(status);

    node.append(h('div', { class: 'message-actions' },
      h('button', { class: 'action-btn copy-feedback', type: 'button', 'aria-label': 'Copy message', title: 'Copy message', dataset: { action: 'copy' }, html: copyFeedbackMarkup }),
      h('button', { class: 'action-btn', type: 'button', 'aria-label': 'Regenerate', title: 'Regenerate', dataset: { action: 'regenerate' }, disabled: chat.streaming }, icon('regenerate', 16)),
      message.status === 'done' ? h('button', { class: 'action-btn', type: 'button', 'aria-label': 'Feedback', title: 'Feedback', dataset: { action: 'feedback' } }, icon('feedback', 16)) : null,
      message.status === 'done' && !advisorKnownOff() ? h('button', { class: 'action-btn', type: 'button', 'aria-label': 'Ask advisor', title: 'Ask advisor', dataset: { action: 'advisor' } }, icon('person', 16)) : null,
    ));
    const siblings = this.siblingNode(message);
    if (siblings) node.append(siblings);
    return node;
  }

  siblingNode(message) {
    const ids = Array.isArray(message.sibling_ids) ? message.sibling_ids : [];
    if (ids.length <= 1) return null;
    const index = ids.indexOf(message.id);
    if (index < 0) return null;
    return h('div', { class: 'siblings' },
      h('button', { type: 'button', 'aria-label': 'Previous version', dataset: { action: 'sibling-prev' }, text: '‹', disabled: this.chat.streaming || index === 0 }),
      h('span', { text: `${index + 1}/${ids.length}` }),
      h('button', { type: 'button', 'aria-label': 'Next version', dataset: { action: 'sibling-next' }, text: '›', disabled: this.chat.streaming || index === ids.length - 1 }),
    );
  }

  toolsFor(message) {
    const live = this.chat.toolActivities.get(message.id);
    if (live && live.length) return live;
    const stored = message.tool_calls;
    const calls = Array.isArray(stored) ? stored : (stored && Array.isArray(stored.calls) ? stored.calls : []);
    return calls.map((call) => ({
      id: call.id, name: call.name, args: call.arguments, parent: call.parent_call_id, status: call.status, output: call.ok === false ? call.preview : '', done: true, ok: call.ok !== false,
    }));
  }

  sourcesFor(message) {
    if (Array.isArray(message.sources) && message.sources.length) return message.sources;
    return this.chat.sources.get(message.id) || [];
  }

  toolLabel(tool) {
    const args = tool.args && typeof tool.args === 'object' ? tool.args : {};
    switch (tool.name) {
      case 'ask_user': return tool.done ? 'Asked a question' : 'Waiting for your answer';
      case 'web_search': return `Searching the web: ${args.query || ''}`;
      case 'fetch_url': return `Reading ${args.url || ''}`;
      case 'run_shell': return args.command ? `$ ${String(args.command).split('\n')[0]}` : 'Running a command';
      case 'edit_file': return `Editing ${args.path || 'a file'}`;
      case 'search_files': return `Searching files for ${args.pattern || ''}`;
      case 'read_file': return `Reading ${args.path || 'a file'}`;
      case 'write_file': return `Writing ${args.path || 'a file'}`;
      case 'list_files': return `Listing ${args.path || 'files'}`;
      case 'memory': return 'Updating memory';
      case 'skills_list': return 'Looking through skills';
      case 'code_mode': return 'Running a tool program';
      case 'skill_view': return `Reading skill ${args.name || ''}`;
      case 'skill_manage': return `Updating skill ${args.name || ''}`;
      case 'delegate_agent': return `Delegating to ${args.role || args.provider || 'a helper'}`;
      case 'delegate_task': {
        const n = Array.isArray(args.tasks) ? args.tasks.length : 1;
        return n === 1 ? 'Delegating to a subagent' : `Delegating to ${n} subagents`;
      }
      case 'schedule': return args.action === 'create' ? `Scheduling “${args.name || 'a job'}”` : 'Managing scheduled jobs';
      case 'kb_search': return `Searching documents: ${args.query || ''}`;
      case 'read_document': return 'Reading a document';
      case 'retrieval': {
        const files = Array.isArray(args.files) ? args.files : [];
        if (!tool.done && Array.isArray(args.waiting) && args.waiting.length) return `Waiting for ${args.waiting.join(', ')} to be processed`;
        return files.length === 1 ? `Reading ${files[0]}` : `Reading ${files.length} documents`;
      }
      default: return `Using ${tool.name || 'a tool'}`;
    }
  }

  thinkingNode(message) {
    const text = thinkingPreview(message);
    if (!text) return null;
    return h('section', { class: 'thinking live-thinking', 'aria-label': 'Live thinking' },
      h('div', { class: 'thinking-label', text: message.liveThinkingActive ? 'Thinking…' : 'Latest thinking' }),
      h('div', { class: 'thinking-body', text }));
  }

  fillTools(container, message) {
    const tools = this.toolsFor(message);
    container.replaceChildren();
    container.hidden = tools.length === 0;
    let activity = container;
    // Keep the full trail behind a disclosure; summarize failures without hiding their count.
    if (tools.length >= 4) {
      activity = h('div', { class: 'tool-history-body' });
      container.append(h('details', { class: 'tool-history' },
        h('summary', {}, h('span', { class: 'tool-history-count', text: `${tools.filter(t => t.done).length}/${tools.length} steps${tools.some(t => t.done && !t.ok) ? ` · ${tools.filter(t => t.done && !t.ok).length} failed` : ''}` }),
          h('span', { class: 'tool-history-hint', 'aria-hidden': 'true', text: 'View activity' })),
        activity,
      ));
    }
    for (const tool of tools) {
      const icon = tool.done
        ? h('span', { class: tool.ok ? 'tool-ok' : 'tool-fail', text: tool.ok ? '✓' : '✗' })
        : h('span', { class: 'spinner' });
      activity.append(h('div', { class: 'tool-line' },
        h('span', { class: 'tool-icon' }, icon),
        h('span', { text: `${tool.parent ? 'CodeMode · ' : ''}${tool.status === 'cancelled' ? 'Cancelled · ' : tool.done && !tool.ok ? 'Failed · ' : ''}${this.toolLabel(tool)}` }),
      ));
      if (tool.output) {
        // Remote agent tools: show the output, open while it runs.
        const details = h('details', { class: 'tool-output', open: !tool.done || !tool.ok },
          h('summary', { text: tool.done ? 'Output' : 'Live output' }),
          h('pre', { text: tool.output }),
        );
        activity.append(details);
      }
    }
    if (tools.some(t => t.name === 'delegate_task' || t.name === 'delegate_agent')) container.append(this.subagentList(message, container));
    // Rebuilt on every stream tick; keep any output the user opened or closed.
    if (container.isConnected) this.restoreDetails(container);
  }

  // Workers are listed once per message, including custom-role fallbacks. Live from
  // subagent.* events; for finished messages fetched once from the server.
  subagentList(message, container) {
    const all = this.chat.subagents.get(message.id);
    const list = h('div', { class: 'subagents' });
    if (!all) {
      if (message.status !== 'streaming' && !String(message.id).startsWith('pending')) {
        this.chat.subagents.set(message.id, []);
        request(`/v1/messages/${message.id}/subagents`).then((res) => {
          const subs = (res?.data || []).map((r) => ({
            tool_call_id: null, run_id: r.id, conversation_id: r.conversation_id, goal: r.title || 'Subagent',
            status: r.status, preview: (r.content || r.error || '').slice(0, 300),
          }));
          this.chat.subagents.set(message.id, subs);
          if (subs.length) this.fillTools(container, message);
        }).catch(() => {});
      }
      return list;
    }
    for (const sub of all) {
      const running = sub.status === 'running';
      const icon = running
        ? h('span', { class: 'spinner' })
        : h('span', { class: sub.status === 'done' ? 'tool-ok' : 'tool-fail', text: sub.status === 'done' ? '✓' : '✗' });
      const item = h('details', { class: 'subagent' },
        h('summary', {},
          h('span', { class: 'tool-icon' }, icon),
          h('span', { class: 'subagent-goal', text: sub.goal }),
          h('button', {
            class: 'link-btn small', type: 'button', text: 'Open',
            onclick: (event) => { event.preventDefault(); this.chat.openConversation(sub.conversation_id); },
          }),
        ),
        h('div', { class: 'subagent-preview', text: sub.preview || (running ? 'Working…' : '') }),
      );
      list.append(item);
    }
    return list;
  }

  fillSources(container, message) {
    const sources = this.sourcesFor(message);
    container.replaceChildren();
    container.hidden = sources.length === 0;
    if (!sources.length) return;
    const details = h('details', { class: 'source-details' }, h('summary', { text: `${sources.length} ${sources.length === 1 ? 'source' : 'sources'}` }));
    const list = h('div', { class: 'source-list' });
    details.append(list);
    container.append(details);
    for (const source of sources) {
      if (source && source.kind === 'file') {
        const n = source.n ? `[${source.n}] ` : '';
        list.append(h('span', { class: 'source-file', title: source.snippet || source.title || '', text: `${n}${source.title || 'Document'}` }));
        continue;
      }
      if (!source || !/^https?:\/\//i.test(source.url || '')) continue;
      const label = source.title || shortHost(source.url);
      list.append(h('a', {
        href: source.url, target: '_blank', rel: 'noopener noreferrer', text: label, title: source.url,
      }));
    }
    if (container.isConnected) this.restoreDetails(container);
  }

  fillProgress(container, message) {
    container.hidden = message.status !== 'streaming';
    if (container.hidden) return;
    const start = Date.parse(message.created_at || '') || this.chat.runStartedAt || Date.now();
    const tools = this.toolsFor(message);
    const active = tools.filter(t => !t.done);
    const label = this.chat.retrying ? 'Reconnecting to the same model' : this.chat.queued ? 'Waiting for the model' : active.length ? (active[active.length - 1].name === 'run_shell' ? 'Running a command' : this.toolLabel(active[active.length - 1])) : message.liveThinkingActive && thinkingPreview(message) ? 'Thinking' : 'Working';
    if (!container.querySelector('.spinner')) {
      container.replaceChildren(h('span', { class: 'spinner', 'aria-hidden': 'true' }),
        h('span', { class: 'work-label' }), h('span', { class: 'work-elapsed' }));
    }
    container.querySelector('.work-label').textContent = label;
    const elapsed = container.querySelector('.work-elapsed');
    elapsed.textContent = elapsedLabel(start);
    elapsed.setAttribute('aria-label', `Elapsed ${elapsedLabel(start)}`);
  }

  updateElapsed() {
    const message = this.chat.currentAssistant();
    if (!message) return;
    const node = this.listEl.querySelector(`[data-message-id="${cssEscape(message.id)}"]`);
    const progress = node?.querySelector('.typing');
    if (progress) this.fillProgress(progress, message);
  }

  fillStatus(container, message) {
    container.replaceChildren();
    container.classList.toggle('failed', message.status === 'failed');
    if (message.status === 'failed' || message.status === 'cancelled') {
      container.hidden = false;
      container.append(h('span', { text: message.status === 'failed' ? 'Failed' : 'Stopped' }));
      container.append(h('button', { class: 'action-btn', type: 'button', dataset: { action: 'retry' }, text: 'Retry' }));
      return;
    }
    if (this.chat.queued && message.status === 'streaming') {
      container.hidden = false;
      container.append(h('span', { text: 'Waiting for the model…' }));
      return;
    }
    container.hidden = true;
  }

  updateStreamingNode() {
    const chat = this.chat;
    const message = chat.currentAssistant();
    if (!message) return;
    const node = this.listEl.querySelector(`[data-message-id="${cssEscape(message.id)}"]`);
    if (!node) {
      this.renderMessages();
      return;
    }
    const answer = node.querySelector('.answer');
    if (answer) answer.innerHTML = renderAnswer(message);

    const thinking = node.querySelector('.thinking');
    const preview = thinkingPreview(message);
    if (preview) {
      if (!thinking) {
        node.querySelector('.typing').before(this.thinkingNode(message));
      } else {
        thinking.querySelector('.thinking-body').textContent = preview;
        thinking.querySelector('.thinking-label').textContent = message.liveThinkingActive ? 'Thinking…' : 'Latest thinking';
      }
      const body = node.querySelector('.thinking-body');
      body.scrollTop = body.scrollHeight;
    } else if (thinking) {
      thinking.remove();
    }

    const tools = node.querySelector('.tools');
    if (tools) this.fillTools(tools, message);
    else if (this.toolsFor(message).length) {
      this.renderMessages();
      return;
    }

    const sources = node.querySelector('.sources');
    if (sources) this.fillSources(sources, message);
    else if (this.sourcesFor(message).length) {
      this.renderMessages();
      return;
    }

    const status = node.querySelector('.msg-status');
    if (status) this.fillStatus(status, message);

    const typing = node.querySelector('.typing');
    if (typing) this.fillProgress(typing, message);

    node.querySelectorAll('[data-action="regenerate"]').forEach((button) => { button.disabled = chat.streaming; });
    node.querySelectorAll('[data-action="sibling-prev"], [data-action="sibling-next"]').forEach((button) => { button.disabled = chat.streaming; });
    this.scrollToBottom();
  }

  onClick(event) {
    const chat = this.chat;
    const actionEl = event.target.closest('[data-action]');
    if (!actionEl) return;
    const action = actionEl.dataset.action;
    const messageEl = actionEl.closest('[data-message-id]');
    const id = messageEl ? messageEl.dataset.messageId : null;
    const message = id ? chat.messages.find((m) => m.id === id) : null;

    if (action === 'copy-code') {
      handleCodeCopy(event);
      return;
    }
    if (action === 'copy' && message) {
      copyWithFeedback(actionEl, message.content);
      return;
    }
    if (action === 'edit' && message) {
      chat.editingId = message.id;
      this.renderMessages();
      const textarea = this.listEl.querySelector(`[data-message-id="${cssEscape(message.id)}"] textarea`);
      if (textarea) {
        textarea.focus();
        textarea.setSelectionRange(textarea.value.length, textarea.value.length);
      }
      return;
    }
    if (action === 'cancel-edit') {
      chat.editingId = null;
      this.renderMessages();
      return;
    }
    if (action === 'save-edit' && message) {
      const textarea = messageEl.querySelector('textarea');
      if (textarea) chat.edit(message, textarea.value);
      return;
    }
    if (action === 'regenerate' && message) {
      chat.regenerate(message);
      return;
    }
    if (action === 'feedback' && message?.status === 'done') { openFeedback(message.id); return; }
    if (action === 'advisor' && message?.status === 'done' && messageEl) {
      askAdvisor(message, messageEl);
      return;
    }
    if (action === 'retry' && message) {
      chat.retry(message);
      return;
    }
    if (action === 'sibling-prev' && message) {
      chat.switchSibling(message, -1);
      return;
    }
    if (action === 'sibling-next' && message) {
      chat.switchSibling(message, 1);
    }
  }

  onScroll() {
    const el = this.messagesEl;
    const expected = this.programmaticScrollTop;
    this.programmaticScrollTop = null;
    if (expected !== null && Math.abs(el.scrollTop - expected) < 1) {
      this.updateJump();
      return;
    }
    this.chat.stick = el.scrollHeight - el.scrollTop - el.clientHeight < 90;
    this.updateJump();
  }

  updateJump() {
    const el = this.messagesEl;
    const overflow = el.scrollHeight > el.clientHeight + 20;
    this.jumpEl.hidden = !(overflow && !this.chat.stick && this.chat.messages.length > 0);
  }

  setScrollTop(value) {
    this.messagesEl.scrollTop = value;
    this.programmaticScrollTop = this.messagesEl.scrollTop;
  }

  scrollToBottom(force = false) {
    if (force) this.chat.stick = true;
    if (!this.chat.stick) return;
    this.setScrollTop(this.messagesEl.scrollHeight);
    this.updateJump();
  }

  autoGrow() {
    this.inputEl.style.height = 'auto';
    this.inputEl.style.height = `${Math.min(this.inputEl.scrollHeight, 200)}px`;
  }
}

function cssEscape(value) {
  if (window.CSS && typeof window.CSS.escape === 'function') return window.CSS.escape(value);
  return String(value).replace(/["\\]/g, '\\$&');
}
