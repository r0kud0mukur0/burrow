//! Turn mentions into real, pinned sources.
//!
//! A repo is pinned to a commit so what is scanned is what gets installed.
//! Names only ever resolve against registries and catalogs; nothing here
//! runs code.

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::extract::{Mention, MentionKind};
use super::fetch::{Fetcher, Resp};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CandidateKind {
    Skill,
    Mcp,
    Connector,
    Repo,
    Npm,
    Pypi,
    Unknown,
}

impl CandidateKind {
    pub fn as_str(self) -> &'static str {
        match self {
            CandidateKind::Skill => "skill",
            CandidateKind::Mcp => "mcp",
            CandidateKind::Connector => "connector",
            CandidateKind::Repo => "repo",
            CandidateKind::Npm => "npm",
            CandidateKind::Pypi => "pypi",
            CandidateKind::Unknown => "unknown",
        }
    }
}

/// One resolved candidate. `source` keys:
/// `repo` (owner/name), `sha`, `path` (folder in the repo), `url`,
/// `registry` (npm|pypi|mcp_registry|skill_catalog|connector_catalog),
/// `description`, `launch` ({transport, command|url}), `catalog_id`.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Resolved {
    pub kind: CandidateKind,
    pub name: String,
    pub source: Value,
    pub evidence: String,
}

const MAX_SKILLS_PER_REPO: usize = 20;

async fn json_of(f: &dyn Fetcher, url: &str) -> Option<Value> {
    f.get(url, &[("accept", "application/json".into())]).await.ok()?.json()
}

async fn text_of(f: &dyn Fetcher, url: &str) -> Option<String> {
    f.get(url, &[]).await.ok().filter(Resp::ok).map(|r| r.text())
}

/// The tree of a repo at a pinned commit: (sha, paths, default branch, description).
#[derive(Clone)]
pub struct RepoTree {
    pub sha: String,
    pub paths: Vec<String>,
    pub description: String,
    /// The whole tree came from the API at a resolved commit; false = rate-limited
    /// fallback (paths guessed) or a failed listing.
    pub listed: bool,
    /// GitHub cut the listing short (very large repo).
    pub truncated: bool,
}

pub async fn repo_tree(f: &dyn Fetcher, repo: &str) -> Option<RepoTree> {
    if let Some(meta) = json_of(f, &format!("https://api.github.com/repos/{repo}")).await {
        let branch = meta["default_branch"].as_str().unwrap_or("main").to_string();
        let commit = json_of(f, &format!("https://api.github.com/repos/{repo}/commits/{branch}")).await;
        let pinned = commit.as_ref().and_then(|c| c["sha"].as_str()).map(str::to_string);
        let sha = pinned.clone().unwrap_or(branch);
        let tree = json_of(f, &format!("https://api.github.com/repos/{repo}/git/trees/{sha}?recursive=1")).await;
        let entries = tree.as_ref().and_then(|t| t["tree"].as_array());
        let paths = entries
            .map(|a| a.iter().filter(|e| e["type"] == "blob").filter_map(|e| e["path"].as_str().map(str::to_string)).collect())
            .unwrap_or_default();
        let truncated = tree.as_ref().is_some_and(|t| t["truncated"] == true);
        return Some(RepoTree {
            sha,
            paths,
            description: meta["description"].as_str().unwrap_or("").to_string(),
            listed: pinned.is_some() && entries.is_some(),
            truncated,
        });
    }
    // API unavailable: probe the usual files over raw.githubusercontent.com.
    let mut paths = vec![];
    for p in ["SKILL.md", "package.json", "pyproject.toml", "server.json", "smithery.yaml", "README.md"] {
        if f.get(&format!("https://raw.githubusercontent.com/{repo}/HEAD/{p}"), &[]).await.ok().is_some_and(|r| r.ok()) {
            paths.push(p.to_string());
        }
    }
    (!paths.is_empty()).then(|| RepoTree { sha: "HEAD".into(), paths, description: String::new(), listed: false, truncated: false })
}

pub fn raw_url(repo: &str, sha: &str, path: &str) -> String {
    let enc = |s: &str| url::form_urlencoded::byte_serialize(s.as_bytes()).collect::<String>().replace('+', "%20");
    let path = path.split('/').map(enc).collect::<Vec<_>>().join("/");
    format!("https://raw.githubusercontent.com/{repo}/{}/{path}", enc(sha))
}

/// Is this package.json / pyproject an MCP server?
pub fn is_mcp_manifest(text: &str) -> bool {
    let t = text.to_ascii_lowercase();
    t.contains("@modelcontextprotocol/sdk") || t.contains("\"mcp\"") || t.contains("fastmcp") || t.contains("\nmcp") || t.contains("\"mcp>") || t.contains("'mcp")
        || t.contains("mcp[cli]") || t.contains("mcp>=") || t.contains("\"mcp-")
}

/// The package name in a pyproject.toml `[project]` table.
pub fn pyproject_name(text: &str) -> Option<String> {
    let mut in_project = false;
    for line in text.lines() {
        let l = line.trim();
        if l.starts_with('[') {
            in_project = l == "[project]" || l == "[tool.poetry]";
            continue;
        }
        if in_project {
            if let Some(rest) = l.strip_prefix("name") {
                let v = rest.trim_start().strip_prefix('=')?.trim().trim_matches(['"', '\'']);
                return Some(v.to_string());
            }
        }
    }
    None
}

/// Candidates inside one GitHub repo (pure, given its tree and manifests).
pub fn repo_candidates(repo: &str, tree: &RepoTree, hint_path: Option<&str>, package_json: Option<&str>, pyproject: Option<&str>, evidence: &str) -> Vec<Resolved> {
    let mut out = vec![];
    let within = |p: &str| hint_path.is_none_or(|h| p.starts_with(h.trim_end_matches('/')));
    let mut skill_dirs: Vec<String> = tree
        .paths
        .iter()
        .filter(|p| p.ends_with("SKILL.md") && within(p))
        .map(|p| p.trim_end_matches("SKILL.md").trim_end_matches('/').to_string())
        .collect();
    skill_dirs.sort();
    skill_dirs.dedup();
    for dir in skill_dirs.into_iter().take(MAX_SKILLS_PER_REPO) {
        let name = if dir.is_empty() { repo.rsplit('/').next().unwrap_or(repo).to_string() } else { dir.rsplit('/').next().unwrap_or(&dir).to_string() };
        out.push(Resolved {
            kind: CandidateKind::Skill,
            name,
            source: json!({ "repo": repo, "sha": tree.sha, "path": dir, "url": format!("https://github.com/{repo}"), "registry": "github", "description": tree.description }),
            evidence: evidence.to_string(),
        });
    }
    let mcp_extra = tree.paths.iter().any(|p| p == "server.json" || p == "smithery.yaml");
    let launch = match (package_json, pyproject) {
        (Some(pj), _) if is_mcp_manifest(pj) || mcp_extra => serde_json::from_str::<Value>(pj)
            .ok()
            .and_then(|v| v["name"].as_str().map(|n| json!({ "transport": "stdio", "command": format!("npx -y {n}") }))),
        (_, Some(py)) if is_mcp_manifest(py) || mcp_extra => pyproject_name(py).map(|n| json!({ "transport": "stdio", "command": format!("uvx {n}") })),
        _ => None,
    };
    if let Some(launch) = launch {
        out.push(Resolved {
            kind: CandidateKind::Mcp,
            name: repo.rsplit('/').next().unwrap_or(repo).to_string(),
            source: json!({ "repo": repo, "sha": tree.sha, "path": "", "url": format!("https://github.com/{repo}"), "registry": "github", "description": tree.description, "launch": launch }),
            evidence: evidence.to_string(),
        });
    }
    if out.is_empty() {
        out.push(Resolved {
            kind: CandidateKind::Repo,
            name: repo.to_string(),
            source: json!({ "repo": repo, "sha": tree.sha, "url": format!("https://github.com/{repo}"), "registry": "github", "description": tree.description }),
            evidence: evidence.to_string(),
        });
    }
    out
}

fn github_of(url: &str) -> Option<String> {
    let u = url.trim_start_matches("git+").trim_end_matches(".git");
    let i = u.find("github.com")?;
    let rest = u[i + "github.com".len()..].trim_start_matches([':', '/']);
    let mut segs = rest.split('/');
    Some(format!("{}/{}", segs.next()?, segs.next()?))
}

fn text_says_mcp(name: &str, desc: &str, keywords: &Value) -> bool {
    let k = keywords.as_array().map(|a| a.iter().filter_map(Value::as_str).any(|s| s.eq_ignore_ascii_case("mcp") || s.contains("model-context-protocol"))).unwrap_or(false);
    k || name.to_ascii_lowercase().contains("mcp") || desc.to_ascii_lowercase().contains("mcp server") || desc.contains("Model Context Protocol")
}

pub async fn resolve(f: &dyn Fetcher, m: &Mention) -> Vec<Resolved> {
    resolve_with(f, m, &mut Trees::new()).await
}

/// Repo trees listed during one import, so each repo costs its API calls once.
pub type Trees = std::collections::HashMap<String, Option<RepoTree>>;

pub async fn resolve_with(f: &dyn Fetcher, m: &Mention, trees: &mut Trees) -> Vec<Resolved> {
    match m.kind {
        MentionKind::GithubRepo => {
            if !trees.contains_key(&m.name) {
                trees.insert(m.name.clone(), repo_tree(f, &m.name).await);
            }
            let Some(tree) = trees[&m.name].clone() else {
                return vec![unknown(m, "That repository could not be read. It may be private or deleted.")];
            };
            let pj = if tree.paths.iter().any(|p| p == "package.json") { text_of(f, &raw_url(&m.name, &tree.sha, "package.json")).await } else { None };
            let py = if tree.paths.iter().any(|p| p == "pyproject.toml") { text_of(f, &raw_url(&m.name, &tree.sha, "pyproject.toml")).await } else { None };
            repo_candidates(&m.name, &tree, m.path.as_deref(), pj.as_deref(), py.as_deref(), &m.evidence)
        }
        MentionKind::Npm => {
            let enc = m.name.replace('/', "%2F");
            let Some(v) = json_of(f, &format!("https://registry.npmjs.org/{enc}")).await else { return vec![unknown(m, "Not found on npm.")] };
            let latest = v["dist-tags"]["latest"].as_str().unwrap_or("");
            let desc = v["description"].as_str().unwrap_or("").to_string();
            let repo = v["repository"]["url"].as_str().and_then(github_of);
            let scripts = v["versions"][latest]["scripts"].clone();
            let mcp = text_says_mcp(&m.name, &desc, &v["keywords"]) || v["versions"][latest]["dependencies"].get("@modelcontextprotocol/sdk").is_some();
            vec![Resolved {
                kind: if mcp { CandidateKind::Mcp } else { CandidateKind::Npm },
                name: m.name.clone(),
                source: json!({ "registry": "npm", "url": format!("https://www.npmjs.com/package/{}", m.name), "version": latest, "repo": repo,
                                "description": desc, "scripts": scripts,
                                "launch": mcp.then(|| json!({ "transport": "stdio", "command": if latest.is_empty() { format!("npx -y {}", m.name) } else { format!("npx -y {}@{latest}", m.name) } })) }),
                evidence: m.evidence.clone(),
            }]
        }
        MentionKind::Pypi => {
            let Some(v) = json_of(f, &format!("https://pypi.org/pypi/{}/json", m.name)).await else { return vec![unknown(m, "Not found on PyPI.")] };
            let info = &v["info"];
            let desc = info["summary"].as_str().unwrap_or("").to_string();
            let repo = info["project_urls"].as_object().and_then(|o| o.values().filter_map(Value::as_str).find_map(github_of));
            let kw = Value::Array(info["keywords"].as_str().unwrap_or("").split([',', ' ']).map(|s| json!(s)).collect());
            let mcp = text_says_mcp(&m.name, &desc, &kw);
            vec![Resolved {
                kind: if mcp { CandidateKind::Mcp } else { CandidateKind::Pypi },
                name: m.name.clone(),
                source: json!({ "registry": "pypi", "url": format!("https://pypi.org/project/{}/", m.name), "version": info["version"], "repo": repo,
                                "description": desc, "launch": mcp.then(|| json!({ "transport": "stdio", "command": match info["version"].as_str() {
                                    Some(v) => format!("uvx {}@{v}", m.name),
                                    None => format!("uvx {}", m.name),
                                } })) }),
                evidence: m.evidence.clone(),
            }]
        }
        MentionKind::Connector | MentionKind::McpServer | MentionKind::Skill | MentionKind::Unknown => {
            if let Some(c) = connector_match(&m.name) {
                return vec![c.with_evidence(&m.evidence)];
            }
            if m.kind == MentionKind::Skill {
                if let Some(s) = catalog_skill(&m.name) {
                    return vec![s.with_evidence(&m.evidence)];
                }
            }
            if matches!(m.kind, MentionKind::McpServer | MentionKind::Connector) {
                if let Some(r) = mcp_registry(f, &m.name).await {
                    return vec![r.with_evidence(&m.evidence)];
                }
            }
            vec![unknown(m, "Mentioned, but no matching source was found.")]
        }
    }
}

impl Resolved {
    fn with_evidence(mut self, e: &str) -> Self {
        self.evidence = e.to_string();
        self
    }
}

fn unknown(m: &Mention, why: &str) -> Resolved {
    Resolved { kind: CandidateKind::Unknown, name: m.name.clone(), source: json!({ "note": why }), evidence: m.evidence.clone() }
}

fn norm(s: &str) -> String {
    s.to_ascii_lowercase().chars().filter(|c| c.is_ascii_alphanumeric()).collect()
}

/// A hosted connector from the built-in catalog.
pub fn connector_match(name: &str) -> Option<Resolved> {
    let n = norm(name.trim_end_matches(" connector").trim_end_matches(" mcp"));
    crate::mcp_oauth::catalog().as_array()?.iter().find(|e| norm(e["name"].as_str().unwrap_or("")) == n || norm(e["id"].as_str().unwrap_or("")) == n).map(|e| Resolved {
        kind: CandidateKind::Connector,
        name: e["name"].as_str().unwrap_or(name).to_string(),
        source: json!({ "registry": "connector_catalog", "catalog_id": e["id"], "url": e["url"], "description": e["description"], "auth": e["auth"],
                        "launch": { "transport": "http", "url": e["url"] } }),
        evidence: String::new(),
    })
}

/// A skill in this server's own catalog.
pub fn catalog_skill(name: &str) -> Option<Resolved> {
    let n = norm(name);
    let idx = crate::api::learning::catalog_index().ok()?;
    idx.iter().find(|e| norm(e["name"].as_str().unwrap_or("")) == n).map(|e| Resolved {
        kind: CandidateKind::Skill,
        name: e["name"].as_str().unwrap_or(name).to_string(),
        source: json!({ "registry": "skill_catalog", "catalog_id": e["id"], "description": e["description"], "license": e["license"] }),
        evidence: String::new(),
    })
}

/// Best match in the public MCP registry.
pub async fn mcp_registry(f: &dyn Fetcher, name: &str) -> Option<Resolved> {
    let q: String = url::form_urlencoded::byte_serialize(name.as_bytes()).collect();
    let v = json_of(f, &format!("https://registry.modelcontextprotocol.io/v0/servers?search={q}&limit=5")).await?;
    let n = norm(name);
    let servers = v["servers"].as_array()?;
    if n.len() < 3 {
        return None;
    }
    let pick = servers.iter().map(|s| if s.get("server").is_some() { &s["server"] } else { s }).find(|s| {
        let sn = norm(s["name"].as_str().unwrap_or(""));
        sn == n || sn.ends_with(&n)
    })?;
    let launch = if let Some(p) = pick["packages"].as_array().and_then(|a| a.first()) {
        let id = p["identifier"].as_str().or(p["name"].as_str()).unwrap_or("");
        let at = p["version"].as_str().map(|v| format!("@{v}")).unwrap_or_default();
        match p["registryType"].as_str().or(p["registry_type"].as_str()).unwrap_or("") {
            "npm" => json!({ "transport": "stdio", "command": format!("npx -y {id}{at}") }),
            "pypi" => json!({ "transport": "stdio", "command": format!("uvx {id}{at}") }),
            _ => Value::Null,
        }
    } else if let Some(r) = pick["remotes"].as_array().and_then(|a| a.first()) {
        json!({ "transport": "http", "url": r["url"] })
    } else {
        Value::Null
    };
    let repo = pick["repository"]["url"].as_str().and_then(github_of);
    Some(Resolved {
        kind: CandidateKind::Mcp,
        name: pick["name"].as_str().unwrap_or(name).rsplit('/').next().unwrap_or(name).to_string(),
        source: json!({ "registry": "mcp_registry", "registry_name": pick["name"], "description": pick["description"], "repo": repo, "launch": launch }),
        evidence: String::new(),
    })
}
