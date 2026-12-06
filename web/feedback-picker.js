// Pure helpers for the feedback "Point at something" picker: which element a
// pointer means, a stable CSS selector for it, a short label, and the text and
// HTML excerpts sent with the feedback. No DOM globals, so they run in tests
// with plain objects shaped like elements.

export const MAX_TEXT = 2000;
export const MAX_HTML = 4000;

const CONTAINER_TAGS = new Set(['SECTION', 'ARTICLE', 'FORM', 'DIALOG', 'LI']);
// Things people point at on purpose, even without an id.
const CONTROL_TAGS = new Set(['BUTTON', 'A', 'INPUT', 'SELECT', 'TEXTAREA', 'IMG', 'VIDEO', 'CANVAS', 'LABEL', 'TABLE']);
const CLICKABLE_TAGS = new Set(['BUTTON', 'A', 'LABEL', 'SUMMARY', 'SELECT']);
const CLICKABLE_ROLES = new Set(['button', 'link', 'tab', 'radio', 'checkbox', 'switch', 'menuitem', 'option']);
// Classes that describe a passing state, not the element.
const STATE_CLASS = /^(is-|has-)|^(active|open|hidden|selected|current|focus|focused|hover|disabled|loading|busy|show|visible|collapsed|expanded)$/;

function tag(el) { return String(el?.tagName || '').toUpperCase(); }

function attrs(el) { return Array.from(el?.attributes || []); }

export function attr(el, name) {
  if (typeof el?.getAttribute === 'function') return el.getAttribute(name);
  const a = attrs(el).find((x) => x.name === name);
  return a ? a.value : null;
}

function classes(el) {
  const list = el?.classList ? Array.from(el.classList) : String(attr(el, 'class') || '').split(/\s+/);
  return list.filter(Boolean);
}

/** Ids that look generated (uuids, long numbers) change between sessions. */
export function stableId(id) {
  return !!id && !/[0-9a-f]{8,}/i.test(id) && !/\d{4,}/.test(id) && id.length <= 64;
}

/** An element worth naming: an id, a role, a data-* attribute, a landmark container or a control. */
export function isMeaningful(el) {
  if (!el) return false;
  if (el.id) return true;
  if (attr(el, 'role')) return true;
  if (attrs(el).some((a) => a.name.startsWith('data-'))) return true;
  return CONTAINER_TAGS.has(tag(el)) || CONTROL_TAGS.has(tag(el));
}

/**
 * What a pointer at `el` refers to: the nearest meaningful element walking up,
 * but no further than `el`'s own block (the closest block-level ancestor or
 * itself); otherwise that block. `isBlock(node)` says whether a node is
 * block-level (in the page: computed display is not inline-something).
 */
export function pickTarget(el, isBlock) {
  if (!el) return null;
  // Inside an SVG icon, start from the <svg> itself.
  for (let n = el; n; n = n.parentElement) if (tag(n) === 'SVG') { el = n; break; }
  // Parts of a control (an icon or label inside a button, a tab, a link) mean
  // the control. Checked first: flex and grid items count as blocks.
  for (let n = el, depth = 0; n && depth < 6; n = n.parentElement, depth++) {
    if (CLICKABLE_TAGS.has(tag(n)) || CLICKABLE_ROLES.has(String(attr(n, 'role') || ''))) return n;
  }
  let block = el;
  while (block.parentElement && !isBlock(block)) block = block.parentElement;
  if (tag(block) === 'BODY' || tag(block) === 'HTML') block = el;
  for (let n = el; n; n = n.parentElement) {
    if (isMeaningful(n)) return n;
    if (n === block) break;
  }
  return block;
}

/** Minimal CSS identifier escaping (CSS.escape is not available everywhere). */
export function cssEscape(value) {
  return String(value).replace(/[^a-zA-Z0-9_\u00a0-\uffff-]/g, (c) => `\\${c}`).replace(/^(\d)/, '\\3$1 ');
}

function stableData(el) {
  for (const a of attrs(el)) {
    if (!a.name.startsWith('data-') || a.value == null) continue;
    const v = String(a.value);
    if (v.length <= 40 && !/[0-9a-f]{8,}/i.test(v) && !/["\\\n]/.test(v)) return `[${a.name}="${v}"]`;
  }
  return '';
}

function sameTagSiblings(el) {
  const kids = el.parentElement?.children ? Array.from(el.parentElement.children) : [el];
  return kids.filter((k) => tag(k) === tag(el));
}

function step(el, forceIndex) {
  const name = tag(el).toLowerCase() || '*';
  let s = name;
  const cls = classes(el).filter((c) => !STATE_CLASS.test(c) && !/[0-9a-f]{8,}/i.test(c)).slice(0, 2);
  for (const c of cls) s += `.${cssEscape(c)}`;
  const data = stableData(el);
  s += data;
  const role = attr(el, 'role');
  if (role && !data) s += `[role="${role.replace(/["\\]/g, '')}"]`;
  const sibs = sameTagSiblings(el);
  if (sibs.length > 1 && (forceIndex || !data)) s += `:nth-of-type(${sibs.indexOf(el) + 1})`;
  return s;
}

/**
 * A CSS selector for `el` that survives reloads: from the nearest ancestor with a
 * stable id down, tag plus a couple of descriptive classes, a short data-*
 * attribute, and :nth-of-type where siblings share the tag. With `root` (the
 * document), it checks the selector matches only `el` and indexes every step
 * if it does not.
 */
export function cssSelector(el, root = null) {
  if (!el) return '';
  const build = (forceIndex) => {
    const parts = [];
    for (let n = el; n && tag(n) !== 'HTML'; n = n.parentElement) {
      if (stableId(n.id)) { parts.unshift(`#${cssEscape(n.id)}`); break; }
      if (tag(n) === 'BODY') { parts.unshift('body'); break; }
      parts.unshift(step(n, forceIndex));
    }
    return parts.join(' > ');
  };
  let sel = build(false);
  if (root?.querySelectorAll) {
    try {
      const found = root.querySelectorAll(sel);
      if (found.length !== 1 || found[0] !== el) sel = build(true);
    } catch { sel = build(true); }
  }
  return sel;
}

/** Collapse whitespace and clip. */
export function excerpt(text, max = MAX_TEXT) {
  const t = String(text || '').replace(/\s+/g, ' ').trim();
  return t.length > max ? t.slice(0, max) : t;
}

/**
 * outerHTML with scripts, embedded documents, inline handlers and javascript:
 * URLs removed, clipped. It is only ever shown as text.
 */
export function sanitizeSnippet(html, max = MAX_HTML) {
  let s = String(html || '').slice(0, max * 4);
  for (const t of ['script', 'style', 'iframe', 'object', 'embed', 'noscript', 'template']) {
    s = s.replace(new RegExp(`<${t}\\b[\\s\\S]*?(?:<\\/\\s*${t}\\s*>|$)`, 'gi'), '');
  }
  s = s.replace(/<\s*\/?\s*(script|iframe|object|embed)\b[^>]*>?/gi, '');
  s = s.replace(/[\s/]+on[a-z0-9_:-]*\s*=\s*("[^"]*"|'[^']*'|[^\s>]*)/gi, '');
  s = s.replace(/(javascript|vbscript)\s*:/gi, 'blocked:');
  s = s.replace(/[ \t\r\n]+/g, ' ').trim();
  return s.length > max ? s.slice(0, max) : s;
}

/** A short human label: `button#send-btn · "Send"`. */
export function describe(el, text = '') {
  if (!el) return '';
  let name = tag(el).toLowerCase();
  if (stableId(el.id)) name += `#${el.id}`;
  else {
    const c = classes(el).filter((x) => !STATE_CLASS.test(x))[0];
    if (c) name += `.${c}`;
  }
  const words = excerpt(text || attr(el, 'aria-label') || attr(el, 'alt') || attr(el, 'title') || '', 200);
  const short = words.length > 40 ? `${words.slice(0, 39)}…` : words;
  return short ? `${name} · “${short}”` : name;
}
