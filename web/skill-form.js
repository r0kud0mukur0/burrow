// SKILL.md <-> form fields for the skill editor. Pure functions, no DOM.
//
// The server (crates/harness-server/src/learning/skills.rs, parse_skill_md)
// reads a forgiving YAML subset: `---` frontmatter of `key: value` lines,
// inline `[a, b]` and block `- a` lists, and one level of nested maps. It
// reads `name` and `description` as single-line scalars and gathers every
// `tags`/`triggers` key into the skill's triggers. It has no block scalars
// (`description: >` is read as the literal ">"), so neither do we.
//
// parseSkillMd keeps the original text of every frontmatter line, so
// buildSkillMd(parseSkillMd(t)) === t whenever ok is true. Only the fields the
// form changed are rewritten; everything else is copied through verbatim.

/** The server's name rule (skills::valid_name): `^[a-z0-9][a-z0-9._-]*$`, at most 64 characters. */
export const NAME_RE = /^[a-z0-9][a-z0-9._-]*$/;
export const MAX_NAME = 64;
export const MAX_DESCRIPTION = 1024;
export const MAX_BODY = 40000;

/** A message when `name` would be refused by the server, else ''. */
export function nameProblem(name) {
  if (!name) return 'Give the skill a name.';
  if (name.length > MAX_NAME) return `Names are at most ${MAX_NAME} characters.`;
  if (!NAME_RE.test(name)) {
    const slug = slugify(name);
    const hint = slug && slug !== name ? ` Try “${slug}”.` : '';
    if (!/^[a-z0-9]/.test(name)) return `Start with a lowercase letter or digit.${hint}`;
    return `Use lowercase letters, digits, dashes, dots or underscores.${hint}`;
  }
  return '';
}

/** The server's slugify: "Deploy to VM!" -> "deploy-to-vm". */
export function slugify(s) {
  let out = '';
  for (const c of String(s).trim().toLowerCase()) {
    if (/^[a-z0-9]$/.test(c)) out += c;
    else if (out && !out.endsWith('-')) out += '-';
  }
  out = out.replace(/^-+|-+$/g, '');
  return out.slice(0, 64).replace(/-+$/, '');
}

// ---------- the server's reading, ported ----------

/** skills::unquote. */
function unquote(raw) {
  const s = raw.trim();
  if (s.length >= 2 && ((s[0] === '"' && s.endsWith('"')) || (s[0] === "'" && s.endsWith("'")))) {
    return s.slice(1, -1).replaceAll('\\"', '"').replaceAll("''", "'");
  }
  return s;
}

/** skills::inline_list, or null when `s` is not `[...]`. */
function inlineList(raw) {
  const s = raw.trim();
  if (!s.startsWith('[') || !s.endsWith(']') || s.length < 2) return null;
  return s.slice(1, -1).split(',').map(unquote).filter(x => x !== '');
}

const rustTrim = s => s.replace(/^[\s﻿]+|[\s﻿]+$/g, '');

/**
 * What the server would read from `text`: { name, description, triggers }.
 * A port of skills::parse_skill_md limited to the fields the form edits
 * (null when the server would see no value).
 */
export function serverReading(text) {
  text = String(text).replace(/^﻿+/, '');
  const out = { name: null, description: null, triggers: [] };
  if (!text.startsWith('---')) return out;
  const rest = text.slice(3);
  if (!rest.startsWith('\n') && !rest.startsWith('\r\n')) return out;
  const end = rest.indexOf('\n---');
  if (end < 0) return out;
  const front = rest.slice(0, end);
  const map = [];
  let parent = null;
  let listKey = null;
  // Rust's str::lines splits on \n and drops one trailing \r.
  for (const rawLine of front.split('\n')) {
    const line = rawLine.replace(/\r$/, '').trimEnd();
    if (!line.trim() || line.trimStart().startsWith('#')) continue;
    const indent = line.length - line.trimStart().length;
    const t = line.trimStart();
    if (t.startsWith('- ')) {
      if (listKey !== null) {
        for (let i = map.length - 1; i >= 0; i--) {
          if (map[i][0] === listKey) { if (Array.isArray(map[i][1])) map[i][1].push(unquote(t.slice(2))); break; }
        }
      }
      continue;
    }
    const colon = t.indexOf(':');
    if (colon < 0) continue;
    const k = t.slice(0, colon).trim();
    const v = t.slice(colon + 1).trim();
    if (indent === 0) parent = null;
    const key = parent !== null && indent > 0 ? `${parent}.${k}` : k;
    if (!v) {
      if (indent === 0) parent = k;
      map.push([key, []]);
      listKey = key;
    } else {
      const list = inlineList(v);
      map.push([key, list ?? unquote(v)]);
      listKey = null;
    }
  }
  for (const [k, v] of map) {
    if (Array.isArray(v) && !v.length) continue;
    const last = k.split('.').pop();
    if (k === 'name') out.name = typeof v === 'string' ? v : null;
    else if (k === 'description') out.description = typeof v === 'string' ? v : null;
    else if (last === 'triggers' || last === 'tags') {
      const items = Array.isArray(v) ? v : v.split(',').map(x => x.trim()).filter(Boolean);
      for (const t of items) if (!out.triggers.includes(t)) out.triggers.push(t);
    }
  }
  return out;
}

// ---------- scalars ----------

/** Read one scalar the way the server does; null when the server would not read a string. */
function readScalar(v) {
  const s = v.trim();
  if (!s) return '';
  if (inlineList(s)) return null; // `[...]` is a list to the server
  if (/^[|>][+-]?\d*$/.test(s)) return null; // a YAML block scalar the server can't read
  const q = s[0];
  if ((q === '"' || q === "'") && !(s.length >= 2 && s.endsWith(q))) return null; // unclosed quote
  if (q === '{' || q === '&' || q === '*' || q === '!') return null; // flow map, anchor, alias, tag
  return unquote(s);
}

const NEEDS_QUOTES = /[:#"'[\]{},\n\\]/;

/**
 * Encode `v` as a one-line scalar that the server reads back as exactly `v`
 * and that is valid YAML. Plain when safe, else quoted.
 */
export function yamlScalar(value) {
  const v = String(value ?? '');
  if (v === '') return '""';
  const plain = !NEEDS_QUOTES.test(v) && !/^[\s\-*&!|>%@?`]/.test(v) && !/\s$/.test(v) && !/^(true|false|null|yes|no|on|off|~)$/i.test(v);
  if (plain) return v;
  const single = () => `'${v.replaceAll("'", "''")}'`;
  const double = () => `"${v.replaceAll('"', '\\"')}"`;
  // The server undoes `\"` and `''` in either quote style, and no other escape.
  if (v.includes('\\') && !v.includes('\\"')) return single();
  if (!v.includes("''")) return double();
  if (!v.includes('\\"')) return single();
  return v; // contains both `''` and `\"`: plain is the only form the server reads back verbatim
}

function oneLine(s) {
  return String(s ?? '').replace(/\s*[\r\n]+\s*/g, ' ').trim();
}

/** Tags as the form keeps them: trimmed, no commas (the server splits on them), no duplicates. */
export function cleanTags(tags) {
  const out = [];
  for (const raw of tags || []) {
    for (const part of String(raw).split(',')) {
      const t = oneLine(part);
      if (t && !out.includes(t)) out.push(t);
    }
  }
  return out;
}

// ---------- parse ----------

const CORE = new Set(['name', 'description']);
const TAG_KEYS = ['tags', 'triggers'];

function fail(error, text) {
  return { ok: false, error, name: '', description: '', tags: [], extra: {}, body: String(text ?? ''), layout: null };
}

/**
 * Split SKILL.md into form fields.
 * Returns { ok, error?, name, description, tags, extra, body, layout }:
 *  - extra: { key: original text of that key's lines } for every other frontmatter key
 *  - layout: what buildSkillMd needs to put the file back together unchanged
 */
export function parseSkillMd(text) {
  text = String(text ?? '');
  const bom = text.startsWith('﻿') ? '﻿' : '';
  const src = text.slice(bom.length);
  const firstNl = src.indexOf('\n');
  const firstLine = firstNl < 0 ? src : src.slice(0, firstNl);
  if (firstLine.replace(/\r$/, '') !== '---' || firstNl < 0) {
    if (src.startsWith('---') && /^---\s*$/.test(firstLine)) return fail('The frontmatter starts with "---" but never ends; add a closing "---" line.', text);
    // No frontmatter: the whole file is instructions.
    return { ok: true, name: '', description: '', tags: [], extra: {}, body: src, layout: { bom, eol: '\n', noFront: true } };
  }
  const eol = firstLine.endsWith('\r') ? '\r\n' : '\n';
  const lines = [];
  let pos = firstNl + 1;
  let close = -1;
  while (pos <= src.length) {
    const nl = src.indexOf('\n', pos);
    const line = nl < 0 ? src.slice(pos) : src.slice(pos, nl + 1); // keeps its line ending
    if (line === '' && nl < 0) break;
    if (line.startsWith('---')) {
      if (!/^---[ \t]*\r?\n?$/.test(line)) return fail(`The frontmatter's closing line should be just "---", not "${line.trim()}".`, text);
      close = pos;
      lines.push(line);
      pos = nl < 0 ? src.length : nl + 1;
      break;
    }
    lines.push(line);
    pos = nl < 0 ? src.length + 1 : nl + 1;
  }
  if (close < 0) return fail('The frontmatter starts with "---" but never ends; add a closing "---" line.', text);
  const closing = lines.pop();
  const after = src.slice(Math.min(pos, src.length));
  const sep = after.match(/^(?:\r?\n)*/)[0];
  const body = after.slice(sep.length);

  // Group frontmatter lines into key blocks and loose (blank/comment) lines.
  const segments = [];
  const seen = new Set();
  for (const line of lines) {
    const bare = line.replace(/\r?\n$/, '');
    const trimmed = bare.trim();
    const indent = bare.length - bare.trimStart().length;
    if (!trimmed || (indent === 0 && trimmed.startsWith('#'))) {
      segments.push({ type: 'other', lines: [line] });
      continue;
    }
    if (indent === 0 && !trimmed.startsWith('- ') && trimmed !== '-') {
      const colon = bare.indexOf(':');
      if (colon <= 0) return fail(`Line "${trimmed}" in the frontmatter isn't "key: value".`, text);
      const key = bare.slice(0, colon).trim();
      if (seen.has(key)) return fail(`"${key}" appears twice in the frontmatter.`, text);
      seen.add(key);
      segments.push({ type: 'key', key, value: bare.slice(colon + 1), lines: [line] });
      continue;
    }
    // A continuation line (indented, or a "- item"): it belongs to the last key,
    // along with any blank/comment lines in between.
    let lastKey = segments.length - 1;
    while (lastKey >= 0 && segments[lastKey].type !== 'key') lastKey--;
    if (lastKey < 0) return fail(`Line "${trimmed}" in the frontmatter doesn't belong to any key.`, text);
    const moved = segments.splice(lastKey + 1);
    for (const m of moved) segments[lastKey].lines.push(...m.lines);
    segments[lastKey].lines.push(line);
  }

  const has = k => seen.has(k);
  if (has('tags') && has('triggers')) return fail('The frontmatter has both "tags" and "triggers"; keep one.', text);
  const tagsKey = TAG_KEYS.find(has) || null;

  const result = { ok: true, name: '', description: '', tags: [], extra: {}, body, layout: null };
  for (const seg of segments) {
    if (seg.type !== 'key') continue;
    const k = seg.key;
    const meaningful = seg.lines.slice(1).filter(l => l.trim() && !l.trim().startsWith('#'));
    if (CORE.has(k)) {
      if (meaningful.length) return fail(`The ${k} spans several lines, which Burrow can't read; put it on one line.`, text);
      const v = readScalar(seg.value);
      if (v === null) return fail(`The ${k} isn't a plain line of text${/^\s*[|>]/.test(seg.value) ? ' (Burrow reads only one-line values, not "|" or ">" blocks)' : ''}.`, text);
      result[k] = v;
    } else if (k === tagsKey) {
      const v = seg.value.trim();
      if (v) {
        if (meaningful.length) return fail(`The ${k} list continues past its first line; edit it as a file.`, text);
        const list = inlineList(v);
        if (list) {
          // A quoted tag with a comma inside would be split by the server.
          const pieces = v.slice(1, -1).split(',').map(x => x.trim());
          if (pieces.some(x => /^["']/.test(x) && !(x.length >= 2 && x.endsWith(x[0])))) return fail(`A ${k} entry contains a comma; edit it as a file.`, text);
          seg.tagStyle = 'inline';
          result.tags = list;
        } else {
          if (readScalar(v) === null) return fail(`The ${k} line isn't a list Burrow can read.`, text);
          seg.tagStyle = 'scalar';
          result.tags = unquote(v).split(',').map(x => x.trim()).filter(Boolean);
        }
      } else {
        const items = [];
        for (const l of meaningful) {
          const m = l.replace(/\r?\n$/, '').match(/^(\s*)- (.*)$/);
          if (!m || readScalar(m[2]) === null) return fail(`The ${k} list has a line Burrow can't read: "${l.trim()}".`, text);
          if (!seg.itemPrefix) seg.itemPrefix = `${m[1]}- `;
          items.push(unquote(m[2]));
        }
        seg.tagStyle = 'block';
        result.tags = items.filter(Boolean);
      }
      result.tags = cleanTagsLoose(result.tags);
    } else {
      result.extra[k] = joinBlock(seg.lines);
    }
  }

  // Burrow's own reading must agree with what the form would show.
  const server = serverReading(text);
  if ((server.name ?? '') !== result.name) return fail('Burrow reads the name in this file differently than it looks; edit it as a file.', text);
  if ((server.description ?? '') !== result.description) return fail('Burrow reads the description in this file differently than it looks; edit it as a file.', text);

  result.layout = { bom, eol, segments, closing, sep, tagsKey, orig: { name: result.name, description: result.description, tags: [...result.tags], body } };
  return result;
}

// Dedupe like the server, keep commas as they are (only for comparing).
function cleanTagsLoose(tags) {
  const out = [];
  for (const t of tags) if (t !== '' && !out.includes(t)) out.push(t);
  return out;
}

/** A block's text without its final line ending. */
function joinBlock(lines) {
  return lines.join('').replace(/\r?\n$/, '');
}

const sameList = (a, b) => a.length === b.length && a.every((x, i) => x === b[i]);

// ---------- build ----------

/**
 * Put form fields back into a SKILL.md. `fields` is what parseSkillMd returned,
 * possibly edited; fields without a layout produce a fresh file.
 */
export function buildSkillMd(fields) {
  const f = fields || {};
  const name = oneLine(f.name);
  const description = oneLine(f.description);
  // Tags exactly as given (trimmed, deduped); commas are split only where the server would split them.
  const looseTags = cleanTagsLoose((f.tags || []).map(t => oneLine(t)));
  const tags = cleanTags(looseTags);
  const extra = f.extra || {};
  const body = String(f.body ?? '');
  const L = f.layout;

  if (!L || L.noFront) {
    const bom = L?.bom || '';
    if (L?.noFront && !name && !description && !tags.length && !Object.keys(extra).length) return bom + body;
    const out = ['---', `name: ${name ? yamlScalar(name) : ''}`.trimEnd(), `description: ${description ? yamlScalar(description) : ''}`.trimEnd()];
    if (tags.length) out.push(`tags: [${tags.map(yamlScalar).join(', ')}]`);
    for (const v of Object.values(extra)) if (v) out.push(String(v).replace(/\r?\n$/, ''));
    out.push('---');
    return `${bom}${out.join('\n')}\n${body ? `\n${body}` : ''}`;
  }

  const eol = L.eol;
  const o = L.orig;
  const blocks = []; // [{ key?, text }] each text without trailing line ending, or a raw string ending in eol
  const keyLine = (k, v) => (v === '' ? `${k}:` : `${k}: ${yamlScalar(v)}`);
  const lineEnding = lines => (lines[lines.length - 1].match(/\r?\n$/)?.[0] ?? eol);
  const emitted = new Set();

  for (const seg of L.segments) {
    if (seg.type === 'other') { blocks.push({ raw: seg.lines.join('') }); continue; }
    const k = seg.key;
    const end = lineEnding(seg.lines);
    if (k === 'name' || k === 'description') {
      emitted.add(k);
      const given = String(f[k] ?? '');
      blocks.push({ key: k, raw: given === o[k] ? seg.lines.join('') : keyLine(k, oneLine(given)) + end });
    } else if (k === L.tagsKey) {
      emitted.add('tags');
      if (sameList(looseTags, o.tags)) { blocks.push({ key: 'tags', raw: seg.lines.join('') }); continue; }
      if (seg.tagStyle === 'block' && looseTags.length) {
        blocks.push({ key: 'tags', raw: `${k}:${eol}${looseTags.map(t => `${seg.itemPrefix || '  - '}${yamlScalar(t)}`).join(eol)}${end}` });
      } else {
        blocks.push({ key: 'tags', raw: `${k}: [${tags.map(yamlScalar).join(', ')}]${end}` });
      }
    } else if (Object.hasOwn(extra, k)) {
      emitted.add(`extra:${k}`);
      const v = extra[k];
      // Unchanged text keeps its own line ending; edited text gets the file's.
      blocks.push({ raw: v === joinBlock(seg.lines) ? seg.lines.join('') : String(v).replace(/\r?\n$/, '') + end });
    }
  }

  // Fields the file didn't have yet.
  const insertAfter = (keys, raw) => {
    let at = 0;
    for (let i = 0; i < blocks.length; i++) if (keys.includes(blocks[i].key)) at = i + 1;
    blocks.splice(at, 0, { key: raw.key, raw: raw.text });
  };
  if (!emitted.has('name') && name) insertAfter([], { key: 'name', text: keyLine('name', name) + eol });
  if (!emitted.has('description') && description) insertAfter(['name'], { key: 'description', text: keyLine('description', description) + eol });
  if (!emitted.has('tags') && tags.length) insertAfter(['name', 'description'], { key: 'tags', text: `${L.tagsKey || 'tags'}: [${tags.map(yamlScalar).join(', ')}]${eol}` });
  for (const [k, v] of Object.entries(extra)) {
    if (!emitted.has(`extra:${k}`) && v) blocks.push({ raw: String(v).replace(/\r?\n$/, '') + eol });
  }

  // A file whose last frontmatter line had no line ending can't be followed directly by "---".
  let front = blocks.map(b => b.raw).join('');
  if (front && !front.endsWith('\n')) front += eol;
  const sep = body === o.body ? L.sep : (L.sep || (body ? eol : ''));
  return `${L.bom}---${eol}${front}${L.closing}${sep}${body}`;
}

/** The template for a new skill's instructions. */
export const NEW_SKILL_BODY = '## When to use\n\n## Steps\n1. \n';
