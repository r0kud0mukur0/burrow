import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { encodeQr, pickVersion, qrSvg } from '../../web/qr.js';

// Matrices made by the Rust `qrcode` crate (see the CLI test
// qr_fixture_matches_the_qrcode_crate), for fixed version, level and mask.
const fixture = JSON.parse(readFileSync(new URL('./fixtures/qr-crate.json', import.meta.url), 'utf8'));

test('web QR encoder matches the qrcode crate module for module', () => {
  assert.ok(fixture.length >= 8);
  for (const c of fixture) {
    const q = encodeQr(c.text, { ecl: c.ecl, version: c.version, mask: c.mask });
    assert.equal(q.size, c.rows.length, `size v${c.version}`);
    const rows = q.modules.map((r) => r.map((m) => (m ? '1' : '0')).join(''));
    assert.deepEqual(rows, c.rows, `v${c.version} ${c.ecl} mask ${c.mask}`);
  }
});

test('version is the smallest that fits', () => {
  assert.equal(pickVersion(17, 'L'), 1);
  assert.equal(pickVersion(18, 'L'), 2);
  assert.equal(pickVersion(14, 'M'), 1);
  assert.equal(pickVersion(15, 'M'), 2);
  assert.throws(() => pickVersion(3000, 'L'));
});

test('automatic mask and version give a valid symbol', () => {
  const text = '2@' + 'A1b2C3d4'.repeat(20) + ',x,y,1';
  const q = encodeQr(text);
  assert.equal(q.size, q.version * 4 + 17);
  assert.ok(q.mask >= 0 && q.mask < 8);
  // Same as forcing the chosen version and mask.
  assert.deepEqual(encodeQr(text, { version: q.version, mask: q.mask }).modules, q.modules);
});

test('svg output has a quiet zone, a title and no markup from the payload', () => {
  const svg = qrSvg('<script>"&', { title: 'Scan <me>' });
  assert.match(svg, /^<svg[^>]+viewBox="0 0 (\d+) \1"/);
  assert.ok(!svg.includes('<script>'));
  assert.ok(svg.includes('Scan &lt;me&gt;'));
});
