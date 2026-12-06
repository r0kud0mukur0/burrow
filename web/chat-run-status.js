import { h } from './ui.js';

// Account events cover chats that are not currently open, including other devices.
const runs = new Map();
const listeners = new Set();
let revision = 0;
export const runStatusRevision = () => revision;
export const chatIsRunning = id => [...runs.values()].includes(id);
function changed() { revision++; for (const notify of listeners) notify(); }
export function replaceActiveRuns(active = []) {
  runs.clear();
  for (const run of active) if (run.run_id && run.conversation_id) runs.set(run.run_id, run.conversation_id);
  changed();
}
export function applyChatRunEvent(event) {
  const { run_id, conversation_id } = event.data || {};
  if (event.event === 'run.started' && run_id && conversation_id) {
    runs.set(run_id, conversation_id); changed();
  } else if (event.event === 'run.ended' && run_id && runs.delete(run_id)) changed();
}
export function subscribeRunStatus(notify) { listeners.add(notify); return () => listeners.delete(notify); }
export function chatRunBadge(conversationId) {
  return h('span', { class: 'chat-run-status', dataset: { runConversation: conversationId }, hidden: !chatIsRunning(conversationId) },
    h('span', { class: 'spinner', 'aria-hidden': 'true' }), h('span', { text: 'Running' }));
}
export function updateRunBadges(container) {
  for (const badge of container.querySelectorAll('[data-run-conversation]')) badge.hidden = !chatIsRunning(badge.dataset.runConversation);
}
