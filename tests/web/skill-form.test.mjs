import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync, statSync, existsSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseSkillMd, buildSkillMd, serverReading, yamlScalar, nameProblem, slugify, cleanTags } from '../../web/skill-form.js';

const here = dirname(fileURLToPath(import.meta.url));
const catalogRoot = join(here, '..', '..', '.agent-briefs', 'skills-2026-12-01', 'catalog');

function catalogFiles() {
  const out = [];
  if (!existsSync(catalogRoot)) return out;
  (function walk(d) {
    for (const n of readdirSync(d).sort()) {
      const p = join(d, n);
      if (statSync(p).isDirectory()) walk(p);
      else if (n === 'SKILL.md') out.push(p);
    }
  })(catalogRoot);
  return out;
}

// A fixed "random" sample so failures reproduce.
function sample(list, n, seed = 20261201) {
  let x = seed;
  const rnd = () => ((x = (x * 1103515245 + 12345) % 2147483648) / 2147483648);
  const copy = [...list];
  for (let i = copy.length - 1; i > 0; i--) { const j = Math.floor(rnd() * (i + 1)); [copy[i], copy[j]] = [copy[j], copy[i]]; }
  return copy.slice(0, n);
}

const roundTrip = text => buildSkillMd(parseSkillMd(text));

test('the server-rendered shape parses and round-trips', () => {
  const md = '---\nname: make-tea\ndescription: "How to make tea: properly"\ncategory: kitchen\ntriggers: [tea, "earl grey"]\nlicense: MIT\n---\n\nBoil water.\n';
  const p = parseSkillMd(md);
  assert.equal(p.ok, true);
  assert.equal(p.name, 'make-tea');
  assert.equal(p.description, 'How to make tea: properly');
  assert.deepEqual(p.tags, ['tea', 'earl grey']);
  assert.deepEqual(Object.keys(p.extra), ['category', 'license']);
  assert.equal(p.extra.category, 'category: kitchen');
  assert.equal(p.body, 'Boil water.\n');
  assert.equal(buildSkillMd(p), md);
});

test('the old new-skill template parses with empty fields', () => {
  const md = '---\nname: \ndescription: \ntags: []\n---\n\n## When to use\n\n## Steps\n1. \n';
  const p = parseSkillMd(md);
  assert.equal(p.ok, true);
  assert.equal(p.name, '');
  assert.equal(p.description, '');
  assert.deepEqual(p.tags, []);
  assert.equal(buildSkillMd(p), md);
  const filled = buildSkillMd({ ...p, name: 'x', description: 'Use it', tags: ['a'] });
  assert.equal(filled, '---\nname: x\ndescription: Use it\ntags: [a]\n---\n\n## When to use\n\n## Steps\n1. \n');
});

test('block lists, nested maps, comments and blank lines round-trip', () => {
  const md = [
    '---',
    '# leading comment',
    'name: arxiv',
    'description: Search arXiv for papers',
    '',
    'tags:',
    '  - research',
    '  # a comment inside the list',
    '  - "papers: preprints"',
    'metadata:',
    '  hermes:',
    '    tags: [science]',
    '  author: x',
    'platforms:',
    '- linux',
    '- macos',
    'version: 1.0.0',
    '---',
    '# arXiv',
    '',
    'Steps.',
  ].join('\n');
  const p = parseSkillMd(md);
  assert.equal(p.ok, true, p.error);
  assert.deepEqual(p.tags, ['research', 'papers: preprints']);
  assert.equal(p.extra.metadata, 'metadata:\n  hermes:\n    tags: [science]\n  author: x');
  assert.equal(p.extra.platforms, 'platforms:\n- linux\n- macos');
  assert.equal(roundTrip(md), md);

  // Editing the tags keeps the block style and its indentation.
  const edited = buildSkillMd({ ...p, tags: ['research', 'new one'] });
  assert.match(edited, /\ntags:\n {2}- research\n {2}- new one\nmetadata:/);
  assert.ok(edited.includes('platforms:\n- linux\n- macos\nversion: 1.0.0\n---\n# arXiv'));
  assert.deepEqual(serverReading(edited).triggers, ['research', 'new one', 'science']);
});

test('only edited fields change; everything else is byte-identical', () => {
  const md = "---\nname: deploy\ndescription: 'Ship it'\nlicense: Apache-2.0\ntags: [a,  b]\nextra_key: {x: 1}\n---\n\nBody\n";
  const p = parseSkillMd(md);
  assert.equal(p.ok, true, p.error);
  assert.equal(buildSkillMd({ ...p, description: 'Ship it now' }), md.replace("'Ship it'", 'Ship it now'));
  assert.equal(buildSkillMd({ ...p, body: 'New body\n' }), md.replace('Body\n', 'New body\n'));
  assert.equal(buildSkillMd({ ...p, tags: ['a', 'b'] }), md, 'same tags keep their original spacing');
});

test('CRLF files and a BOM round-trip and new lines use CRLF', () => {
  const md = '﻿---\r\nname: crlf\r\ndescription: Windows file\r\n---\r\n\r\nBody\r\n';
  const p = parseSkillMd(md);
  assert.equal(p.ok, true, p.error);
  assert.equal(p.description, 'Windows file');
  assert.equal(roundTrip(md), md);
  const edited = buildSkillMd({ ...p, tags: ['x'] });
  assert.equal(edited, '﻿---\r\nname: crlf\r\ndescription: Windows file\r\ntags: [x]\r\n---\r\n\r\nBody\r\n');
});

test('special characters are quoted so the server reads them back exactly', () => {
  const cases = [
    'plain words',
    'Use when: deploying',
    'has # hash',
    'it\'s quoted "twice"',
    "two '' singles",
    'back\\slash',
    'back\\slash and "quotes"',
    '- starts with a dash',
    '[looks like a list]',
    '{looks: like a map}',
    '> folded?',
    '| literal?',
    '@mention',
    'trailing space ',
    'true',
    'comma, separated',
    'emoji ✓ and ünïcödé',
  ];
  for (const v of cases) {
    const md = buildSkillMd({ name: 'q', description: v, tags: [], body: 'b\n' });
    const server = serverReading(md);
    assert.equal(server.description, v.trim(), `server reads ${JSON.stringify(v)} from ${md}`);
    const p = parseSkillMd(md);
    assert.equal(p.ok, true, p.error);
    assert.equal(p.description, v.trim());
    assert.equal(buildSkillMd(p), md);
  }
  assert.equal(yamlScalar('simple'), 'simple');
  assert.equal(yamlScalar('a: b'), '"a: b"');
  assert.equal(yamlScalar('a\\b'), "'a\\b'");
  assert.equal(yamlScalar(''), '""');
});

test('tags with special characters survive, commas split into separate tags', () => {
  const md = buildSkillMd({ name: 'x', description: 'd', tags: ['c#', 'a: b', 'it\'s', 'one, two', 'c#'], body: '' });
  const p = parseSkillMd(md);
  assert.equal(p.ok, true, p.error);
  assert.deepEqual(p.tags, ['c#', 'a: b', "it's", 'one', 'two']);
  assert.deepEqual(serverReading(md).triggers, p.tags);
  assert.deepEqual(cleanTags([' a ', 'b,c', '', 'a']), ['a', 'b', 'c']);
});

test('empty fields', () => {
  const fresh = buildSkillMd({ name: '', description: '', tags: [], body: '' });
  assert.equal(fresh, '---\nname:\ndescription:\n---\n');
  const p = parseSkillMd(fresh);
  assert.equal(p.ok, true, p.error);
  assert.equal(p.name, '');
  assert.equal(p.body, '');
  assert.equal(buildSkillMd(p), fresh);

  // Clearing every tag leaves an empty list, not a missing key.
  const withTags = parseSkillMd('---\nname: a\ndescription: b\ntriggers: [x, y]\n---\n\nBody\n');
  assert.equal(buildSkillMd({ ...withTags, tags: [] }), '---\nname: a\ndescription: b\ntriggers: []\n---\n\nBody\n');
  // Clearing the description keeps its key.
  assert.equal(buildSkillMd({ ...withTags, description: '' }), '---\nname: a\ndescription:\ntriggers: [x, y]\n---\n\nBody\n');
});

test('a multi-line description in the form is saved on one line', () => {
  const md = buildSkillMd({ name: 'a', description: 'line one\n  line two\r\nthree', tags: [], body: 'x' });
  assert.equal(serverReading(md).description, 'line one line two three');
});

test('fields missing from the file are added in order; removed extras are dropped', () => {
  const p = parseSkillMd('---\nversion: 2\nname: a\n---\nBody');
  assert.equal(p.ok, true, p.error);
  const out = buildSkillMd({ ...p, description: 'New', tags: ['t'], extra: {} });
  assert.equal(out, '---\nname: a\ndescription: New\ntags: [t]\n---\nBody');
  const added = buildSkillMd({ ...p, extra: { ...p.extra, author: 'author: me' } });
  assert.equal(added, '---\nversion: 2\nname: a\nauthor: me\n---\nBody');
});

test('a file without frontmatter is all instructions', () => {
  const p = parseSkillMd('# Just a body\n');
  assert.equal(p.ok, true);
  assert.equal(p.body, '# Just a body\n');
  assert.equal(buildSkillMd(p), '# Just a body\n');
  assert.equal(buildSkillMd({ ...p, name: 'x', description: 'y' }), '---\nname: x\ndescription: y\n---\n\n# Just a body\n');
});

test('closing line at end of file with no body', () => {
  for (const md of ['---\nname: a\ndescription: b\n---', '---\nname: a\ndescription: b\n---\n', '---\n---\n']) {
    const p = parseSkillMd(md);
    assert.equal(p.ok, true, p.error);
    assert.equal(buildSkillMd(p), md);
  }
  assert.equal(buildSkillMd({ ...parseSkillMd('---\nname: a\n---'), body: 'Now a body' }), '---\nname: a\n---\nNow a body');
});

test('unsafe files are refused rather than mangled', () => {
  const bad = {
    unclosed: '---\nname: a\ndescription: b\n\nBody',
    folded: '---\nname: a\ndescription: >\n  folded text\n  more\n---\nBody',
    literal: '---\nname: a\ndescription: |\n  literal\n---\nBody',
    blockScalarNoBody: '---\nname: a\ndescription: >-\n---\nBody',
    continued: '---\nname: a\ndescription: first\n  second line\n---\nBody',
    listDescription: '---\nname: a\ndescription: [x, y]\n---\nBody',
    unclosedQuote: '---\nname: a\ndescription: "oops\n---\nBody',
    duplicate: '---\nname: a\nname: b\n---\nBody',
    bothTagKeys: '---\nname: a\ntags: [x]\ntriggers: [y]\n---\nBody',
    notAKey: '---\nname: a\njust some words\n---\nBody',
    orphan: '---\n  - item\nname: a\n---\nBody',
    sneakyName: '---\nname: a\nfoo: bar\n  name: b\n---\nBody',
    oddClose: '---\nname: a\n--- trailing\nBody',
    commaInQuotedTag: '---\nname: a\ntags: ["a, b"]\n---\nBody',
  };
  for (const [label, md] of Object.entries(bad)) {
    const p = parseSkillMd(md);
    assert.equal(p.ok, false, `${label} should be refused`);
    assert.ok(p.error, `${label} explains why`);
    assert.equal(p.body, md, `${label} keeps the text`);
  }
});

test('name rules match the server', () => {
  for (const ok of ['deploy-to-vm', 'a1', 'a_b.c', '0x']) assert.equal(nameProblem(ok), '', ok);
  for (const bad of ['Deploy', '-x', 'a b', '', 'x'.repeat(65), '.hidden']) assert.notEqual(nameProblem(bad), '', bad);
  assert.match(nameProblem('Deploy to VM!'), /deploy-to-vm/);
  assert.equal(slugify('  Deploy to VM! '), 'deploy-to-vm');
});

const files = catalogFiles();

test('catalog sample: ~20 real SKILL.md files round-trip byte for byte', { skip: !files.length && 'catalog not present' }, () => {
  const picked = sample(files, 20);
  let parsed = 0;
  for (const f of picked) {
    const text = readFileSync(f, 'utf8');
    const p = parseSkillMd(text);
    if (!p.ok) { assert.match(p.error, /several lines|isn't a plain line/, f); continue; }
    parsed++;
    assert.equal(buildSkillMd(p), text, f);
  }
  assert.ok(parsed >= 15, `parsed ${parsed} of ${picked.length}`);
});

test('whole catalog: every parsable file round-trips and survives an edit', { skip: !files.length && 'catalog not present' }, () => {
  let parsed = 0;
  let refused = 0;
  for (const f of files) {
    const text = readFileSync(f, 'utf8');
    const p = parseSkillMd(text);
    if (!p.ok) {
      // The only refusals are multi-line ("|" / ">") descriptions, which the server can't read either.
      assert.match(p.error, /description spans several lines|description isn't a plain line/, f);
      refused++;
      continue;
    }
    parsed++;
    assert.equal(buildSkillMd(p), text, f);
    const desc = 'Edited: "quoted" it\'s a \\ test';
    const edited = buildSkillMd({ ...p, description: desc, tags: [...p.tags, 'zz top'] });
    const server = serverReading(edited);
    assert.equal(server.description, desc, f);
    assert.ok(server.triggers.includes('zz top'), f);
    const again = parseSkillMd(edited);
    assert.equal(again.ok, true, `${f}: ${again.error}`);
    for (const [k, v] of Object.entries(p.extra)) assert.equal(again.extra[k], v, `${f}: ${k} preserved`);
    assert.equal(again.body, p.body, f);
  }
  assert.ok(parsed > files.length * 0.9, `parsed ${parsed}, refused ${refused}`);
});
