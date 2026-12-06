import { h } from './ui.js';

export function questionAnswer(selected, text) {
  return [selected, text.trim()].filter(Boolean).join('\n\n');
}

// The caller keeps this node while the question is pending, preserving draft and focus.
export function questionCard(question, send) {
  let selected = '', busy = false;
  const options = Array.isArray(question.arguments?.options) ? question.arguments.options : [];
  const group = `question-${question.approval_id}`;
  const choices = h('div', { class: 'question-options' });
  const text = h('textarea', { id: `${group}-answer`, class: 'input', rows: 2, maxlength: 4000, placeholder: 'Write your answer…', autocomplete: 'off' });
  const error = h('p', { id: `${group}-error`, class: 'question-error', role: 'alert', hidden: true });
  text.setAttribute('aria-describedby', error.id);
  const submit = h('button', { type: 'submit', class: 'btn primary', text: 'Continue' });
  const skip = h('button', { type: 'button', class: 'btn', text: 'Skip question' });
  const update = () => {
    submit.disabled = busy;
    text.removeAttribute('aria-invalid');
    error.hidden = true;
  };
  for (const [index, option] of options.entries()) {
    const radio = h('input', { type: 'radio', name: group, value: String(index) });
    radio.addEventListener('change', () => { selected = option.label; update(); });
    choices.append(h('label', { class: 'question-option' }, radio,
      h('span', {}, h('span', { class: 'question-option-label', text: option.label }),
        option.description ? h('span', { class: 'question-option-description', text: option.description }) : null)));
  }
  const card = h('form', { class: 'approval-card question-card', 'aria-label': 'Question for you' },
    h('span', { class: 'approval-badge', text: 'Question for you' }),
    h('fieldset', {}, h('legend', { text: question.summary }), choices),
    h('label', { for: text.id, class: 'question-answer-label', text: options.length ? 'Your own answer or additional context' : 'Your answer' }),
    text, error, h('div', { class: 'approval-actions' }, submit, skip));
  text.addEventListener('input', update);
  const answer = async (skipped) => {
    if (busy) return;
    const value = questionAnswer(selected, text.value);
    if (!skipped && (!value || [...value].length > 4000)) {
      error.textContent = value ? 'Keep your answer under 4,000 characters.' : 'Choose an option or write your answer.';
      error.hidden = false; text.setAttribute('aria-invalid', 'true'); text.focus(); return;
    }
    busy = true; error.hidden = true;
    for (const control of card.querySelectorAll('input, textarea, button')) control.disabled = true;
    try { await send(skipped ? { decision: 'skip' } : { decision: 'answer', answer: questionAnswer(selected, text.value) }); }
    catch (failure) {
      error.textContent = failure.message || 'Could not send your answer. Try again.'; error.hidden = false;
      for (const control of card.querySelectorAll('input, textarea, button')) control.disabled = false;
      busy = false; submit.disabled = false;
    }
  };
  card.addEventListener('submit', event => { event.preventDefault(); void answer(false); });
  skip.addEventListener('click', () => void answer(true));
  return card;
}
