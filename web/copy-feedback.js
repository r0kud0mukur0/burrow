import { copyText, toast } from './ui.js';

// Both states occupy the same cell so feedback never moves nearby controls.
export const copyFeedbackMarkup = `<span class="copy-state copy-idle" aria-hidden="true"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6"><rect x="8" y="8" width="12" height="12" rx="2"/><path d="M16 8V5a2 2 0 0 0-2-2H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h3"/></svg><span class="copy-label">Copy</span></span><span class="copy-state copy-done" aria-hidden="true"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.6"><path d="M5 12.5l4.5 4.5L19 7"/></svg><span class="copy-label">Copied</span></span><span class="sr-only copy-announcement" role="status"></span>`;

const resets = new WeakMap();

export async function copyWithFeedback(button, text) {
  try {
    await copyText(text);
    clearTimeout(resets.get(button));
    button.dataset.copied = 'true';
    button.setAttribute('aria-label', 'Copied');
    button.querySelector('.copy-announcement').textContent = 'Copied to clipboard';
    if (document.activeElement === document.body) button.focus({ preventScroll: true });
    resets.set(button, setTimeout(() => {
      delete button.dataset.copied;
      button.setAttribute('aria-label', button.dataset.action === 'copy-code' ? 'Copy code' : 'Copy message');
      button.querySelector('.copy-announcement').textContent = '';
      resets.delete(button);
    }, 2000));
  } catch {
    button.querySelector('.copy-announcement').textContent = 'Could not copy. Select the text and copy it manually.';
    toast('Could not copy. Select the text and copy it manually.');
  }
}

export function handleCodeCopy(event) {
  const button = event.target.closest('[data-action="copy-code"]');
  const code = button?.closest('.code-block')?.querySelector('code');
  if (code) copyWithFeedback(button, code.textContent);
}
