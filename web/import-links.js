// Pure helpers for Share to Burrow (no DOM), shared by imports.js and tests.

const HOSTS = [
  'github.com', 'reddit.com', 'redd.it', 'x.com', 'twitter.com', 'instagram.com', 'youtube.com', 'youtu.be',
  'tiktok.com', 'npmjs.com', 'pypi.org', 'smithery.ai', 'glama.ai', 'mcp.so', 'threads.net', 'linkedin.com',
];
export const MEDIA_TYPES = 'image/png,image/jpeg,image/webp,image/heic,image/gif,video/mp4,video/quicktime,video/webm,audio/mpeg,audio/mp4,audio/wav';

/** The URL when `text` is a single link to a site people share tools on, else null. */
export function isImportableLink(text) {
  const value = String(text || '').trim();
  if (!value || /\s/.test(value)) return null;
  let url;
  try { url = new URL(value); } catch { return null; }
  if (url.protocol !== 'https:' && url.protocol !== 'http:') return null;
  const host = url.hostname.toLowerCase().replace(/^(www|m|old|mobile|vm)\./, '');
  return HOSTS.some((h) => host === h || host.endsWith(`.${h}`)) ? url.href : null;
}

export function verdictLabel(verdict) {
  return { clean: 'Scan: clean', warn: 'Scan: check first', block: 'Scan: blocked' }[verdict] || '';
}

export function targetLabel(rec) {
  if (!rec) return '';
  if (rec.target === 'project' && rec.project_name) return `project ${rec.project_name}`;
  return { library: 'all projects', mcp: 'MCP servers', connector: 'Connectors', project: 'a project' }[rec.target] || '';
}

/** Clean, found and with somewhere to go: one tap adds it. */
export function canOneTap(c) {
  return c?.state === 'found' && c?.scan?.verdict === 'clean' && !!targetLabel(c.recommendation);
}
