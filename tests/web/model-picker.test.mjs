import test from 'node:test';
import assert from 'node:assert/strict';
import { modelRows, modelLabel, rememberModelNames } from '../../web/ui.js';

const DS = ['deepseek-instant', 'deepseek-low', 'deepseek-deep', 'deepseek-max'];
const models = [
  ...DS.map((id, i) => ({ id, name: 'DeepSeek', group: 'DeepSeek', efforts: DS, effort: ['Instant', 'Fast', 'Deep', 'Max'][i] })),
  { id: 'meta-llama/llama-3.3-70b-instruct:free', name: 'Llama 3.3 70B Instruct (free)', group: 'Meta', provider: 'meta-llama', efforts: null },
  { id: 'openai/gpt-4o', name: 'GPT-4o', group: 'OpenAI', provider: 'openai', efforts: null },
  { id: 'local' },
];

test('an effort family is one row, showing the current variant', () => {
  const groups = modelRows(models, '', 'deepseek-deep');
  assert.deepEqual(groups.map((g) => g.group), ['DeepSeek', 'Meta', 'OpenAI', 'Other']);
  assert.deepEqual(groups[0].items, [{ id: 'deepseek-deep', name: 'DeepSeek', detail: 'Instant · Fast · Deep · Max', selected: true }]);
  assert.equal(modelRows(models, '', 'openai/gpt-4o')[0].items[0].id, 'deepseek-instant', 'first variant when another model is current');
  assert.deepEqual(groups[1].items[0], { id: 'meta-llama/llama-3.3-70b-instruct:free', name: 'Llama 3.3 70B Instruct (free)', detail: 'meta-llama/llama-3.3-70b-instruct:free', selected: false });
  assert.deepEqual(groups[3].items[0], { id: 'local', name: 'local', detail: '', selected: false });
});

test('search matches names, ids, groups and every term', () => {
  const ids = (q) => modelRows(models, q).flatMap((g) => g.items.map((i) => i.id));
  assert.deepEqual(ids('llama free'), ['meta-llama/llama-3.3-70b-instruct:free']);
  assert.deepEqual(ids('OPENAI'), ['openai/gpt-4o']);
  assert.deepEqual(ids('deepseek-max'), ['deepseek-instant']);
  assert.deepEqual(ids('llama gpt'), []);
  assert.deepEqual(modelRows([], 'x'), []);
});

test('friendly names reach message labels, effort variants keep theirs', () => {
  rememberModelNames(models);
  assert.equal(modelLabel('openai/gpt-4o'), 'GPT-4o');
  assert.equal(modelLabel('deepseek-low'), 'Fast');
  assert.equal(modelLabel('unknown/model'), 'unknown/model');
});
