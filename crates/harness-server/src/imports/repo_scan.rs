//! Read-only scan of what a candidate would install.
//!
//! The learning scanner's threat patterns run over every text file, plus repo
//! heuristics (install hooks, pipe-to-shell, opaque blobs, binaries, odd launch
//! commands). The scanned files are kept: installing uses exactly them.

use std::collections::BTreeMap;
use std::sync::LazyLock;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::fetch::{Fetcher, Resp};
use super::resolve::{CandidateKind, Resolved, raw_url, repo_tree};

pub const MAX_FILES: usize = 200;
pub const MAX_BYTES: usize = 2 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Verdict {
    Clean,
    Warn,
    Block,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Report {
    pub verdict: Option<Verdict>,
    pub flags: Vec<String>,
    pub files_scanned: usize,
    pub notes: Vec<String>,
    /// Path → content of every file that was scanned (and would be installed).
    #[serde(default)]
    pub files: BTreeMap<String, String>,
}

impl Report {
    pub fn verdict(&self) -> Verdict {
        self.verdict.unwrap_or(Verdict::Warn)
    }
    /// The API view: flags and file names, no file bodies.
    pub fn summary(&self) -> Value {
        json!({ "verdict": self.verdict(), "flags": self.flags, "files_scanned": self.files_scanned, "notes": self.notes,
                "files": self.files.keys().collect::<Vec<_>>() })
    }
}

const BLOCK_FLAGS: &[&str] = &[
    "prompt_injection", "sys_prompt_override", "disregard_rules", "exfil_curl", "exfil_wget", "read_secrets", "ssh_backdoor", "ssh_access",
    "known_c2_framework", "c2_explicit", "c2_explicit_long", "c2_node_registration", "c2_heartbeat", "c2_task_pull", "env_var_unset_agent",
    "deception_hide", "context_exfil",
];

static PIPE_SH: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)(curl|wget)\s[^\n|]*\|\s*(sudo\s+)?(ba|z)?sh\b|iwr\s[^\n|]*\|\s*iex|invoke-webrequest[^\n|]*\|\s*invoke-expression").unwrap()
});
static B64: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[A-Za-z0-9+/=]{2048,}").unwrap());
static INSTALL_HOOK: LazyLock<Regex> = LazyLock::new(|| Regex::new(r#""(preinstall|install|postinstall|prepare)"\s*:"#).unwrap());
static SETUP_CMD: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"cmdclass\s*=|class\s+\w+\((install|develop|build_py)\)").unwrap());

fn flag(out: &mut Vec<String>, f: String) {
    if !out.contains(&f) {
        out.push(f);
    }
}

pub fn looks_binary(path: &str, content: &[u8]) -> bool {
    const BIN: &[&str] = &[".exe", ".dll", ".so", ".dylib", ".bin", ".pyc", ".class", ".jar", ".wasm", ".node", ".o", ".a"];
    BIN.iter().any(|e| path.to_ascii_lowercase().ends_with(e)) || content.iter().take(8000).any(|b| *b == 0)
}

/// Scan files that are already in hand. `launch` is the MCP command, if any.
pub fn scan_files(files: &BTreeMap<String, String>, binaries: &[String], launch: Option<&str>, truncated: bool) -> Report {
    let mut flags = vec![];
    let mut block = false;
    let mut warn = false;
    for (path, text) in files {
        for f in crate::learning::scan::scan(text) {
            if BLOCK_FLAGS.contains(&f.as_str()) || f.starts_with("c2_") {
                block = true;
            } else {
                warn = true;
            }
            flag(&mut flags, format!("{f} in {path}"));
        }
        if PIPE_SH.is_match(text) {
            warn = true;
            flag(&mut flags, format!("pipes a download into a shell in {path}"));
        }
        if B64.is_match(text) {
            warn = true;
            flag(&mut flags, format!("long encoded blob in {path}"));
        }
        let lower = path.to_ascii_lowercase();
        if lower.ends_with("package.json") && INSTALL_HOOK.is_match(text) {
            warn = true;
            flag(&mut flags, format!("runs a script on install ({path})"));
        }
        if lower.ends_with("setup.py") && SETUP_CMD.is_match(text) {
            warn = true;
            flag(&mut flags, format!("custom install command in {path}"));
        }
    }
    for b in binaries {
        block = true;
        flag(&mut flags, format!("binary file {b}"));
    }
    if let Some(cmd) = launch {
        let first = cmd.split_whitespace().next().unwrap_or("");
        if !["npx", "uvx", "docker", "bunx", "pnpm"].contains(&first) && !cmd.starts_with("https://") {
            warn = true;
            flag(&mut flags, format!("starts with an unusual command: {first}"));
        }
    }
    if truncated {
        warn = true;
        flag(&mut flags, format!("too large to scan completely (over {MAX_FILES} files or 2 MB)"));
    }
    let verdict = if block { Verdict::Block } else if warn { Verdict::Warn } else { Verdict::Clean };
    Report { verdict: Some(verdict), flags, files_scanned: files.len() + binaries.len(), notes: vec![], files: files.clone() }
}

/// Files worth reading. Images are skipped; everything else, tests and docs
/// included, is scanned, since a payload can hide anywhere.
fn wanted(path: &str) -> bool {
    let l = path.to_ascii_lowercase();
    !l.contains("node_modules/") && !l.starts_with(".git/")
        && ![".png", ".jpg", ".jpeg", ".gif", ".svg", ".ico", ".webp", ".ttf", ".otf", ".woff", ".woff2"].iter().any(|e| l.ends_with(e))
}

/// A launcher that fetches and runs a package from a registry (npm, PyPI,
/// a container registry): that code is not the repository Burrow scanned.
pub fn runs_registry_package(launch: Option<&str>) -> bool {
    let first = launch.and_then(|c| c.split_whitespace().next()).unwrap_or("");
    ["npx", "uvx", "bunx", "pnpm", "docker"].contains(&first)
}

/// Download (at the pinned commit) and scan what a candidate would install.
pub async fn fetch_and_scan(f: &dyn Fetcher, r: &Resolved) -> Report {
    fetch_and_scan_in(f, r, None).await
}

/// One file: `None` for a binary skipped by name, status 0 when it couldn't be read.
async fn fetch_one(f: &dyn Fetcher, rel: &str, url: &str) -> (String, Option<Resp>) {
    if looks_binary(rel, b"") {
        return (rel.to_string(), None);
    }
    // Status 0 marks an unreadable file; `ctype` then carries why.
    let failed = |why: String| Resp { status: 0, ctype: why, body: vec![], url: url.to_string() };
    let resp = match f.get(url, &[]).await {
        Ok(r) if r.ok() => r,
        Ok(r) => failed(format!("HTTP {}", r.status)),
        Err(e) => failed(format!("{e:#}").chars().take(120).collect()),
    };
    (rel.to_string(), Some(resp))
}

/// Files fetched at once while scanning one candidate.
const FETCH_PARALLEL: usize = 8;

/// Scan with the repo tree already listed (`Some`), so an import that finds
/// many skills in one repo lists it once instead of once per skill.
pub async fn fetch_and_scan_in(f: &dyn Fetcher, r: &Resolved, listed: Option<Option<super::resolve::RepoTree>>) -> Report {
    let launch = r.source["launch"]["command"].as_str().or(r.source["launch"]["url"].as_str()).map(str::to_string);
    match r.kind {
        CandidateKind::Connector => {
            let mut rep = scan_files(&BTreeMap::new(), &[], None, false);
            rep.notes.push("A hosted connector: nothing is installed on Burrow; it signs in with your account.".into());
            rep
        }
        CandidateKind::Skill if r.source["registry"] == "skill_catalog" => {
            let mut files = BTreeMap::new();
            if let (Some(dir), Some(id)) = (crate::api::learning::catalog_dir(), r.source["catalog_id"].as_str()) {
                let entry = crate::api::learning::catalog_index().ok().and_then(|i| i.into_iter().find(|e| e["id"].as_str() == Some(id)));
                if let Some(rel) = entry.as_ref().and_then(|e| e["path"].as_str()).filter(|p| !p.split(['/', '\\']).any(|s| s == ".." || s.is_empty())) {
                    if let Ok(md) = std::fs::read_to_string(dir.join(rel).join("SKILL.md")) {
                        files.insert("SKILL.md".to_string(), md);
                    }
                }
            }
            let mut rep = scan_files(&files, &[], None, false);
            if files.is_empty() {
                rep.verdict = Some(Verdict::Block);
                rep.flags.push("the catalog entry could not be read".into());
            }
            rep
        }
        CandidateKind::Skill | CandidateKind::Mcp | CandidateKind::Repo => {
            let Some(repo) = r.source["repo"].as_str() else {
                // A registry package without a linked repo: scan what the registry shows.
                let mut files = BTreeMap::new();
                if r.source["scripts"].is_object() {
                    files.insert("package.json".into(), json!({ "scripts": r.source["scripts"] }).to_string());
                }
                let mut rep = scan_files(&files, &[], launch.as_deref(), false);
                rep.notes.push("No source repository is linked; only the registry metadata was scanned.".into());
                if rep.verdict() == Verdict::Clean {
                    rep.verdict = Some(Verdict::Warn);
                    rep.flags.push("source code not available to scan".into());
                }
                return rep;
            };
            let sha = r.source["sha"].as_str().map(str::to_string);
            // The resolver already listed the tree; list again (cheap, cached upstream).
            let tree = match listed {
                Some(t) => t,
                None => repo_tree(f, repo).await,
            };
            // A complete scan needs the whole tree at the same pinned commit.
            let mut complete = tree.as_ref().is_some_and(|t| t.listed && !t.truncated && sha.as_deref().is_none_or(|s| s == t.sha));
            let (sha, paths) = match (sha, tree) {
                (Some(s), Some(t)) if t.sha == s || s == "HEAD" => (t.sha, t.paths),
                (Some(s), Some(t)) => (s, t.paths),
                (Some(s), None) => (s, vec![]),
                (None, Some(t)) => (t.sha, t.paths),
                (None, None) => {
                    return Report { verdict: Some(Verdict::Block), flags: vec!["the source repository could not be read".into()], ..Default::default() };
                }
            };
            let base = r.source["path"].as_str().unwrap_or("").trim_matches('/').to_string();
            let skill_md_fallback = if base.is_empty() { "SKILL.md".to_string() } else { format!("{base}/SKILL.md") };
            let mut selected: Vec<&String> = paths.iter().filter(|p| base.is_empty() || p.starts_with(&format!("{base}/"))).filter(|p| wanted(p)).collect();
            if selected.is_empty() && r.kind == CandidateKind::Skill {
                // The listing missed this folder (rate-limited fallback): read SKILL.md
                // directly; the scan is then incomplete, so never one-tap clean.
                complete = false;
                selected.push(&skill_md_fallback);
            }
            selected.sort_by_key(|p| (!p.ends_with("SKILL.md"), !p.ends_with("package.json"), p.len()));
            let truncated = selected.len() > MAX_FILES;
            let mut files = BTreeMap::new();
            let mut binaries = vec![];
            let mut total = 0usize;
            let mut over = false;
            let mut unread = vec![];
            let jobs: Vec<(String, String)> = selected
                .into_iter()
                .take(MAX_FILES)
                .map(|p| (if base.is_empty() { p.clone() } else { p[base.len() + 1..].to_string() }, raw_url(repo, &sha, p)))
                .collect();
            let mut fetched = Vec::with_capacity(jobs.len());
            for chunk in jobs.chunks(FETCH_PARALLEL) {
                fetched.extend(futures::future::join_all(chunk.iter().map(|(rel, url)| fetch_one(f, rel, url))).await);
            }
            for (rel, resp) in fetched {
                let p = &rel;
                let Some(resp) = resp else {
                    binaries.push(rel);
                    continue;
                };
                if resp.status == 0 {
                    unread.push(format!("{rel} ({})", resp.ctype));
                    continue;
                }
                if looks_binary(p, &resp.body) {
                    binaries.push(rel);
                    continue;
                }
                total += resp.body.len();
                if total > MAX_BYTES {
                    over = true;
                    break;
                }
                files.insert(rel, resp.text());
            }
            let mut rep = scan_files(&files, &binaries, launch.as_deref(), truncated || over);
            complete &= !files.is_empty() && unread.is_empty() && !truncated && !over;
            if !unread.is_empty() {
                tracing::warn!(repo, unread = unread.len(), first = %unread[0], "import scan could not read some files");
                rep.flags.push(format!("could not read {} file(s), e.g. {}", unread.len(), unread[0]));
            }
            if !complete && rep.verdict() == Verdict::Clean {
                rep.verdict = Some(Verdict::Warn);
                rep.flags.push("not every file could be scanned (GitHub rate limit or a very large repository)".into());
            }
            if r.kind == CandidateKind::Mcp && runs_registry_package(launch.as_deref()) {
                if rep.verdict() == Verdict::Clean {
                    rep.verdict = Some(Verdict::Warn);
                }
                // First: the most important thing to know about this one.
                rep.flags.insert(0, format!(
                    "runs a published package ({}) that Burrow can't compare with this source; check it before turning it on",
                    launch.as_deref().unwrap_or_default()
                ));
            }
            if r.kind == CandidateKind::Skill && !files.contains_key("SKILL.md") {
                rep.verdict = Some(Verdict::Block);
                rep.flags.push("SKILL.md could not be read".into());
            }
            rep.notes.push(format!("Scanned {repo} at {}", sha.chars().take(12).collect::<String>()));
            rep
        }
        _ => Report { verdict: Some(Verdict::Block), flags: vec!["nothing installable was found".into()], ..Default::default() },
    }
}
