import test from 'node:test';
import assert from 'node:assert/strict';

import { isImportableLink, canOneTap, targetLabel, verdictLabel } from '../../web/import-links.js';

test('importable links are single links to sites people share tools on', () => {
  assert.equal(isImportableLink('https://github.com/acme/skills'), 'https://github.com/acme/skills');
  assert.equal(isImportableLink(' https://www.reddit.com/r/mcp/comments/abc/x/ '), 'https://www.reddit.com/r/mcp/comments/abc/x/');
  assert.ok(isImportableLink('https://x.com/a/status/1'));
  assert.ok(isImportableLink('https://www.instagram.com/p/XYZ/'));
  assert.ok(isImportableLink('https://youtu.be/abc'));
  assert.equal(isImportableLink('https://example.com/post'), null);
  assert.equal(isImportableLink('see https://github.com/a/b'), null);
  assert.equal(isImportableLink('javascript:alert(1)'), null);
  assert.equal(isImportableLink('https://github.com.evil.test/a'), null);
  assert.equal(isImportableLink(''), null);
});

test('one tap only for clean, found candidates with a target', () => {
  const rec = { target: 'project', project_id: 'p', project_name: 'Taxes' };
  assert.equal(canOneTap({ state: 'found', scan: { verdict: 'clean' }, recommendation: rec }), true);
  assert.equal(canOneTap({ state: 'found', scan: { verdict: 'warn' }, recommendation: rec }), false);
  assert.equal(canOneTap({ state: 'found', scan: { verdict: 'block' }, recommendation: rec }), false);
  assert.equal(canOneTap({ state: 'staged', scan: { verdict: 'clean' }, recommendation: rec }), false);
  assert.equal(canOneTap({ state: 'found', scan: { verdict: 'clean' }, recommendation: { target: 'none' } }), false);
  assert.equal(targetLabel(rec), 'project Taxes');
  assert.equal(targetLabel({ target: 'library' }), 'all projects');
  assert.equal(verdictLabel('block'), 'Scan: blocked');
});
