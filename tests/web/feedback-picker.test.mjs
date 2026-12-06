import test from 'node:test';
import assert from 'node:assert/strict';
import { pickTarget, cssSelector, isMeaningful, stableId, sanitizeSnippet, excerpt, describe, cssEscape, MAX_HTML } from '../../web/feedback-picker.js';

// Minimal element stand-ins: tagName, id, attributes, classList, parent/children.
function el(tagName, { id = '', attrs = {}, cls = [], display = 'block' } = {}, ...kids) {
  const node = {
    tagName: tagName.toUpperCase(), id, classList: cls, display, parentElement: null, children: [],
    attributes: Object.entries(attrs).map(([name, value]) => ({ name, value })),
  };
  for (const k of kids) { k.parentElement = node; node.children.push(k); }
  return node;
}
const isBlock = (n) => !String(n.display).startsWith('inline') && n.display !== 'contents';

function page() {
  const label = el('span', { display: 'inline' });
  const svgPath = el('path', { display: 'inline' });
  const svg = el('svg', { display: 'inline' }, svgPath);
  const icon = el('span', { cls: ['icon'], display: 'inline-grid' }, svg);
  const send = el('button', { id: 'send-btn', display: 'inline-flex' }, icon);
  const row = el('div', { cls: ['composer-row'] }, el('span', { display: 'inline' }), send);
  const items = [1, 2, 3].map((n) => el('li', { cls: ['conv', n === 2 ? 'active' : 'x'] }, el('span', { display: 'inline' })));
  const list = el('ul', { cls: ['conversation-list'] }, ...items);
  const plain = el('div', { cls: ['card'] }, el('div', {}, el('em', { display: 'inline' }, label)));
  const rail = el('nav', { id: 'app-rail' },
    el('a', { cls: ['rail-link'], attrs: { 'data-dest': 'chats' } }),
    el('a', { cls: ['rail-link'], attrs: { 'data-dest': 'settings' } }));
  const generated = el('div', { id: 'msg-0192fe3a7b1c' }, el('p', {}), el('p', {}));
  const body = el('body', {}, rail, el('main', {}, row, list, plain, generated));
  el('html', {}, body);
  return { label, svgPath, icon, send, row, items, list, plain, rail, generated, body };
}

test('pointer targets prefer meaningful containers inside the hovered block', () => {
  const p = page();
  assert.equal(pickTarget(p.svgPath, isBlock), p.send, 'icon inside a button picks the button (has an id)');
  assert.equal(pickTarget(p.items[1].children[0], isBlock), p.items[1], 'inline text in a list item picks the li');
  // <em><span> inside a plain div: nothing meaningful, so the hovered element's own block.
  assert.equal(pickTarget(p.label, isBlock), p.plain.children[0]);
  assert.equal(pickTarget(p.plain, isBlock), p.plain, 'a plain block is its own target');
  assert.equal(pickTarget(null, isBlock), null);
  // A flex item is blockified, but a label inside a tab still means the tab.
  const tabLabel = el('span', { cls: ['segment-label'], display: 'block' });
  const tab = el('button', { cls: ['segment'], attrs: { role: 'radio' }, display: 'flex' }, tabLabel);
  el('div', { cls: ['segmented'] }, tab);
  assert.equal(pickTarget(tabLabel, isBlock), tab);
});

test('meaningful means id, role, data-*, a landmark container or a control', () => {
  assert.ok(isMeaningful(el('div', { id: 'x' })));
  assert.ok(isMeaningful(el('div', { attrs: { role: 'dialog' } })));
  assert.ok(isMeaningful(el('div', { attrs: { 'data-dest': 'chats' } })));
  for (const t of ['section', 'article', 'form', 'dialog', 'li', 'button', 'img']) assert.ok(isMeaningful(el(t)), t);
  assert.ok(!isMeaningful(el('div', { cls: ['card'] })));
  assert.ok(stableId('send-btn') && !stableId('msg-0192fe3a7b1c') && !stableId('row-12345') && !stableId(''));
});

test('selectors anchor on stable ids, keep descriptive classes and index siblings', () => {
  const p = page();
  assert.equal(cssSelector(p.send), '#send-btn');
  assert.equal(cssSelector(p.items[1]), 'body > main > ul.conversation-list > li.conv:nth-of-type(2)', 'state class "active" is left out');
  assert.equal(cssSelector(p.rail.children[1]), '#app-rail > a.rail-link[data-dest="settings"]', 'a short data-* attribute replaces the index');
  assert.equal(cssSelector(p.generated.children[1]), 'body > main > div:nth-of-type(3) > p:nth-of-type(2)', 'generated ids are skipped');
  assert.equal(cssSelector(p.row), 'body > main > div.composer-row:nth-of-type(1)');
  assert.equal(cssSelector(null), '');
});

test('selectors get indexed everywhere when the short form is not unique', () => {
  const p = page();
  const root = { querySelectorAll: () => [p.rail.children[0], p.rail.children[1]] };
  assert.equal(cssSelector(p.rail.children[1], root), '#app-rail > a.rail-link[data-dest="settings"]:nth-of-type(2)');
  const broken = { querySelectorAll: () => { throw new Error('bad selector'); } };
  assert.match(cssSelector(p.items[0], broken), /li\.conv\.x:nth-of-type\(1\)$/);
});

test('css escaping, excerpts, labels and sanitised snippets', () => {
  assert.equal(cssEscape('a:b'), 'a\\:b');
  assert.equal(cssEscape('1x'), '\\31 x');
  assert.equal(excerpt('  a \n\n b  '), 'a b');
  assert.equal(excerpt('x'.repeat(3000)).length, 2000);
  const p = page();
  assert.equal(describe(p.send, 'Send'), 'button#send-btn · “Send”');
  assert.equal(describe(p.list, ''), 'ul.conversation-list');
  const dirty = `<div onclick="x()" data-a="1"><script>alert(1)</script><a href="javascript:evil()">y</a><img/onerror=z src=a.png><style>p{}</style></div>`;
  const clean = sanitizeSnippet(dirty);
  assert.equal(clean, '<div data-a="1"><a href="blocked:evil()">y</a><img src=a.png></div>');
  assert.equal(sanitizeSnippet('<p>a</p><script>never closed'), '<p>a</p>');
  assert.equal(sanitizeSnippet('<p>z</p>'.repeat(2000)).length, MAX_HTML);
});
