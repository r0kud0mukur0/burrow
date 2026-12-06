import test from 'node:test';
import assert from 'node:assert/strict';
import { modelRows } from '../../web/ui.js';
import { filterModelChoices } from '../../web/cloud-apis.js';
import { roleModelChoices, roleModelLabel, chainText, NAME_PATTERN } from '../../web/roles.js';

// Shaped like cloud_api::entries on the server.
const api = (slug, group, model) => {
  const id = `api:${slug}/${model}`;
  const efforts = [id, `${id}@low`, `${id}@medium`, `${id}@high`];
  return efforts.map((v, i) => ({ id: v, name: model, provider: 'api', group, efforts, effort: ['Default', 'Low', 'Medium', 'High'][i], account: true, connection: slug }));
};
const models = [
  { id: 'deepseek-v4', name: 'DeepSeek V4', group: 'DeepSeek' },
  ...api('openrouter', 'OpenRouter', 'openai/gpt-5'),
  ...api('openrouter', 'OpenRouter', 'anthropic/claude-x:free'),
];

test('the chat picker shows each cloud model once, with its efforts', () => {
  const groups = modelRows(models, '', 'api:openrouter/openai/gpt-5@high');
  const or = groups.find((g) => g.group === 'OpenRouter');
  assert.equal(or.items.length, 2);
  assert.deepEqual(or.items[0], { id: 'api:openrouter/openai/gpt-5@high', name: 'openai/gpt-5', detail: 'Default · Low · Medium · High', selected: true });
  assert.equal(or.items[1].id, 'api:openrouter/anthropic/claude-x:free');
});

test('the models checklist puts kept models first and filters as you type', () => {
  const all = ['a/one', 'b/two', 'c/three', 'd/four'];
  const kept = new Set(['c/three', 'gone/model']);
  const { items, total } = filterModelChoices(all, kept);
  assert.deepEqual(items.map((i) => i.id), ['c/three', 'gone/model', 'a/one', 'b/two', 'd/four']);
  assert.equal(total, 5);
  assert.deepEqual(items.slice(0, 2).map((i) => [i.checked, i.listed]), [[true, true], [true, false]]);
  assert.deepEqual(filterModelChoices(all, kept, 'O T').items.map((i) => i.id), ['b/two']);
  const many = Array.from({ length: 3000 }, (_, i) => `m/${i}`);
  const big = filterModelChoices(many, new Set(), 'm/', 200);
  assert.equal(big.items.length, 200);
  assert.equal(big.total, 3000);
});

test('role model choices include the current chat and local model and keep every variant', () => {
  const groups = roleModelChoices(models);
  assert.deepEqual(groups[1], { group: 'This server', options: [{ value: 'local', label: 'Local model (default)' }] });
  assert.deepEqual(groups.map((g) => g.group), ['This chat', 'This server', 'DeepSeek', 'OpenRouter']);
  const or = groups[3].options;
  assert.equal(or.length, 8);
  assert.deepEqual(or[1], { value: 'api:openrouter/openai/gpt-5@low', label: 'openai/gpt-5 · Low' });
});

test('role models read plainly, in order', () => {
  const byId = new Map(models.map((m) => [m.id, m]));
  assert.equal(roleModelLabel('current'), 'Current chat model');
  assert.equal(roleModelLabel('local'), 'Local model (default)');
  assert.equal(roleModelLabel('api:openrouter/openai/gpt-5@high', byId), 'openai/gpt-5 · High');
  assert.equal(roleModelLabel('api:gone/some/model@low'), 'some/model (gone) · low');
  assert.equal(roleModelLabel('claude:opus@max'), 'Claude opus · max');
  assert.equal(roleModelLabel('codex'), 'Codex');
  assert.equal(chainText(['local', 'codex'], (id) => roleModelLabel(id)), 'Local model (default), then Codex');
  assert.ok(NAME_PATTERN.test('advisor') && NAME_PATTERN.test('qa_2') && !NAME_PATTERN.test('Advisor') && !NAME_PATTERN.test('2x'));
});
