import test from 'node:test';
import assert from 'node:assert/strict';

globalThis.localStorage ??= { getItem: () => null, setItem() {}, removeItem() {} };
const { phoneLine, screenPoint } = await import('../../web/whatsapp-phone.js');

test('phoneLine says what the phone is doing', () => {
  assert.equal(phoneLine(null).ready, false);
  assert.match(phoneLine({ state: 'exited' }).text, /Asleep/);
  assert.match(phoneLine({ state: 'running', booted: false }).text, /Starting/);
  assert.match(phoneLine({ state: 'running', booted: true, preparing: true }).text, /installing WhatsApp/);
  assert.match(phoneLine({ state: 'running', error: 'boom' }).text, /boom/);
  assert.deepEqual(phoneLine({ state: 'running', booted: true, preparing: false, whatsapp_installed: true }), { text: 'Awake', ready: true });
});

test('screenPoint maps a click on the shown picture to phone pixels', () => {
  assert.deepEqual(screenPoint(150, 300, 300, 600, 720, 1440), { x: 360, y: 720 });
  assert.deepEqual(screenPoint(300, 600, 300, 600, 720, 1440), { x: 719, y: 1439 });
  assert.deepEqual(screenPoint(-5, 0, 300, 600, 720, 1440), { x: 0, y: 0 });
  assert.equal(screenPoint(1, 1, 0, 600, 720, 1440), null);
});
