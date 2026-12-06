import { test } from 'node:test';
import assert from 'node:assert/strict';
import { presentCode } from '../../web/code-presentation.js';

test('recorded requests become display-only JSON, keeping arguments intact', () => {
  const calls = [{function:{name:'run_shell',arguments:JSON.stringify({command:'printf "hello\\n"\necho done',timeout_s:240})},type:'function'}];
  const rendered = presentCode(`Checking the test.\n[Previously requested tools: ${JSON.stringify(calls)}]\nFinished.`);
  assert.match(rendered, /Checking the test\./);
  assert.match(rendered, /Recorded tool request · display only/);
  assert.deepEqual(JSON.parse(rendered.split('```json\n')[1].split('\n```')[0]), calls);
  assert.match(rendered, /Finished\.$/);
});

test('incomplete streamed records remain literal code and cannot escape the fence', () => {
  const rendered = presentCode('[Previously requested tools: {"command":"```\n');
  assert.match(rendered, /````text\n/);
  assert.match(rendered, /\{"command":"```/);
});

test('standalone JSON is formatted, while prose, links and existing fences stay intact', () => {
  assert.match(presentCode('Before.\n\n{"value":1}\n\nAfter.'), /```json\n\{\n  "value": 1\n\}\n```/);
  for (const source of ['Use {key: value} in the file.', '[docs](https://example.com)', '[1, invalid]', '```text\n[Previously requested tools: []]\n```', '~~~json\n{"value":1}\n~~~']) {
    assert.equal(presentCode(source), source);
  }
});
