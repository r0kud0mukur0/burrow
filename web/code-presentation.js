// Presentation only: never interpret a quoted request as an executable tool call.
const recordedTools = '[Previously requested tools: ';

function fenced(text, language) {
  const longest = Math.max(2, ...(text.match(/`+/g) || []).map(s => s.length));
  const fence = '`'.repeat(longest + 1);
  return `${fence}${language}\n${text}\n${fence}`;
}

function structured(text) {
  try {
    const value = JSON.parse(text);
    if (value && typeof value === 'object') return JSON.stringify(value, null, 2);
  } catch { /* Incomplete streamed JSON remains literal. */ }
  return null;
}

export function presentCode(source) {
  const lines = String(source ?? '').replace(/\r\n?/g, '\n').split('\n');
  const out = [];
  let fence = null;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i], trimmed = line.trim();
    const marker = trimmed.match(/^(`{3,}|~{3,})(.*)$/);
    if (fence) {
      out.push(line);
      if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length && !marker[2].trim()) fence = null;
      continue;
    }
    if (marker) { fence = marker[1]; out.push(line); continue; }
    if (trimmed.startsWith(recordedTools)) {
      const raw = trimmed.slice(recordedTools.length);
      const json = raw.endsWith(']') ? structured(raw.slice(0, -1)) : null;
      out.push('', '**Recorded tool request · display only**', '', fenced(json ?? raw, json ? 'json' : 'text'), '');
      continue;
    }
    // Only complete JSON objects/arrays at a block boundary; never guess at prose.
    if (/^[{[]/.test(trimmed) && (i === 0 || !lines[i - 1].trim())) {
      let end = i;
      while (end + 1 < lines.length && lines[end + 1].trim()) end++;
      const json = structured(lines.slice(i, end + 1).join('\n'));
      if (json) { out.push(fenced(json, 'json')); i = end; continue; }
    }
    out.push(line);
  }
  return out.join('\n');
}
