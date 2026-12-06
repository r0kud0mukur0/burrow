import test from 'node:test';
import assert from 'node:assert/strict';
import { statusLine, secondsLeft, KINDS } from '../../web/whatsapp.js';

test('status line says what state WhatsApp is in', () => {
  assert.equal(statusLine(null).text, 'Not linked');
  assert.equal(statusLine({ status: 'unlinked' }).text, 'Not linked');
  assert.deepEqual(statusLine({ status: 'connected', linked_number: '+96550000001' }), { text: 'Linked to +96550000001', tone: 'ok' });
  assert.equal(statusLine({ status: 'disconnected', linked_number: '+1' }).tone, 'warn');
  assert.match(statusLine({ status: 'logged_out' }).text, /Link again/);
  assert.match(statusLine({ status: 'pairing' }).text, /Waiting/);
});

test('the notification kinds match the server', () => {
  assert.deepEqual(KINDS.map(([k]) => k), ['job_result', 'job_failed', 'notice', 'ship_update', 'import_ready', 'skill_suggestion']);
});

test('seconds left never goes negative', () => {
  const now = Date.parse('2026-12-04T10:00:00Z');
  assert.equal(secondsLeft('2026-12-04T10:00:30Z', now), 30);
  assert.equal(secondsLeft('2026-12-04T09:59:00Z', now), 0);
  assert.equal(secondsLeft(null, now), 0);
});
