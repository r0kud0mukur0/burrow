//! Turn a candidate into a pending learning card.
//!
//! The change is always tainted with origin `import`, so `apply_or_stage`
//! never applies it on its own: the user approves it in the app. `accept`
//! is the one-tap path: stage, then approve as the user, and only when the
//! scan is clean.

use serde::Deserialize;
use serde_json::json;
use uuid::Uuid;

use super::{Candidate, repo_scan::Verdict, resolve::{CandidateKind, Resolved}};
use crate::{
    db::Tx,
    integration_scopes::Scope,
    learning::{
        changes::{self, Card, Change, McpSpec, Source},
        skills,
    },
};

#[derive(Debug, Clone, Deserialize)]
pub struct StageRequest {
    /// library | project | later | mcp | connector
    /// (`later` saves a skill archived: kept in the Library, used by no chat)
    pub target: String,
    pub project_id: Option<Uuid>,
}

/// A valid MCP server name from anything ("GitHub MCP" → "github_mcp").
pub fn mcp_name(s: &str) -> String {
    let mut out = String::new();
    for c in s.to_ascii_lowercase().chars() {
        if c.is_ascii_alphanumeric() {
            out.push(c);
        } else if !out.ends_with('_') && !out.is_empty() {
            out.push('_');
        }
    }
    out.trim_matches('_').chars().take(32).collect::<String>().trim_end_matches('_').to_string()
}

pub async fn already_installed(tx: &mut Tx, r: &Resolved) -> sqlx::Result<bool> {
    match r.kind {
        CandidateKind::Skill => Ok(skills::get_by_name(tx, &skills::slugify(&r.name)).await?.is_some()),
        CandidateKind::Mcp | CandidateKind::Connector => {
            sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM mcp_servers WHERE name = $1)").bind(mcp_name(&r.name)).fetch_one(&mut **tx).await
        }
        _ => Ok(false),
    }
}

/// Move a file into the folders a skill may hold (`references/` by default).
pub fn skill_file_path(p: &str) -> Option<String> {
    let p = p.trim_start_matches("./");
    let mapped = if skills::valid_file_path(p) { p.to_string() } else { format!("references/{p}") };
    skills::valid_file_path(&mapped).then_some(mapped)
}

fn scope_for(req: &StageRequest) -> anyhow::Result<Option<Scope>> {
    match (req.target.as_str(), req.project_id) {
        ("project", Some(p)) => Ok(Some(Scope { all_projects: false, project_ids: vec![p] })),
        ("project", None) => anyhow::bail!("Choose a project."),
        ("later", _) => Ok(None),
        (_, Some(p)) => Ok(Some(Scope { all_projects: false, project_ids: vec![p] })),
        _ => Ok(None),
    }
}

/// The change a candidate would make (pure, given its scan report).
pub fn build_change(c: &Candidate, req: &StageRequest, source_url: &str) -> anyhow::Result<Change> {
    let report = c.report();
    let scope = scope_for(req)?;
    match c.kind.as_str() {
        "skill" => {
            if !matches!(req.target.as_str(), "library" | "project" | "later") {
                anyhow::bail!("A skill goes in your Library or a project, or is saved for later.");
            }
            let md = report.files.get("SKILL.md").ok_or_else(|| anyhow::anyhow!("This skill has no SKILL.md to install."))?;
            let doc = skills::parse_skill_md(md);
            let name = skills::slugify(doc.name.as_deref().unwrap_or(&c.name));
            if !skills::valid_name(&name) {
                anyhow::bail!("This skill's name can't be used.");
            }
            let description = doc.description.clone().or_else(|| c.source["description"].as_str().map(str::to_string)).unwrap_or_default();
            let snapshot = skills::Snapshot {
                name,
                category: doc.category.as_deref().map(skills::slugify).unwrap_or_default(),
                description: description.chars().take(1024).collect(),
                triggers: doc.triggers.clone(),
                body: doc.body.clone(),
                license: doc.license.clone(),
                metadata: json!({ "imported_from": source_url, "source": c.source }),
                files: Default::default(),
                state: if req.target == "later" { "archived".into() } else { "active".into() },
            };
            let files: Vec<(String, String)> =
                report.files.iter().filter(|(p, _)| p.as_str() != "SKILL.md").filter_map(|(p, t)| skill_file_path(p).map(|p| (p, t.clone()))).collect();
            Ok(Change::SkillImport { snapshot, files, scope, source_url: source_url.to_string() })
        }
        "mcp" | "connector" => {
            if req.target == "later" {
                anyhow::bail!("Only a skill can be saved for later.");
            }
            if !matches!(req.target.as_str(), "mcp" | "connector" | "project") {
                anyhow::bail!("An MCP server is added to your integrations.");
            }
            let launch = &c.source["launch"];
            let transport = launch["transport"].as_str().unwrap_or("").to_string();
            if transport.is_empty() {
                anyhow::bail!("Burrow couldn't tell how to run this server. Add it by hand from Integrations.");
            }
            let server = McpSpec {
                name: mcp_name(&c.name),
                transport,
                url: launch["url"].as_str().map(str::to_string),
                command: launch["command"].as_str().map(str::to_string),
                description: c.source["description"].as_str().unwrap_or("").chars().take(300).collect(),
            };
            Ok(Change::McpAdd { server, scope, source_url: source_url.to_string() })
        }
        _ => anyhow::bail!("There is nothing to install for this one."),
    }
}

/// Stage one candidate as a pending card. Returns the card.
pub async fn stage(tx: &mut Tx, owner: Uuid, import_url: &str, c: &Candidate, req: &StageRequest) -> anyhow::Result<Card> {
    Ok(stage_with_flags(tx, owner, import_url, c, req).await?.0)
}

/// Stage, also returning what the learning scanner flagged in the change itself.
async fn stage_with_flags(tx: &mut Tx, owner: Uuid, import_url: &str, c: &Candidate, req: &StageRequest) -> anyhow::Result<(Card, Vec<String>)> {
    match c.state.as_str() {
        "found" => {}
        "installed" => anyhow::bail!("You already have this."),
        "staged" => anyhow::bail!("This is already waiting for your approval."),
        "approved" => anyhow::bail!("This is already installed."),
        "saved" => anyhow::bail!("This is saved for later. Restore it from your Library's archived skills."),
        _ => anyhow::bail!("This can't be added."),
    }
    if c.report().verdict() == Verdict::Block {
        anyhow::bail!("The scan found something unsafe, so this can't be added.");
    }
    let change = build_change(c, req, import_url)?;
    let mut taint_reasons = vec![format!("imported from {import_url}")];
    taint_reasons.extend(c.report().flags.iter().take(10).map(|f| format!("import scan: {f}")));
    let src = Source {
        origin: "import",
        tainted: true,
        taint_reasons,
        require_approval: true,
        ..Default::default()
    };
    let out = changes::apply_or_stage(tx, owner, change, &src).await?;
    // Defence in depth: an import must never go live without the user.
    anyhow::ensure!(!out.applied && out.card.status == "pending", "an imported change was applied without approval");
    sqlx::query("UPDATE import_candidates SET state = 'staged', card_id = $2, target = $3 WHERE id = $1")
        .bind(c.id)
        .bind(out.card.id)
        .bind(&req.target)
        .execute(&mut **tx)
        .await?;
    Ok((out.card, out.flags))
}

/// One-tap accept: stage and approve as the user. Clean scans only.
pub async fn accept(tx: &mut Tx, owner: Uuid, import_url: &str, c: &Candidate, req: &StageRequest) -> anyhow::Result<Card> {
    if c.report().verdict() != Verdict::Clean {
        anyhow::bail!("The scan flagged this one. Review the details and approve it from its card.");
    }
    let (card, flags) = stage_with_flags(tx, owner, import_url, c, req).await?;
    if !flags.is_empty() {
        // The caller's transaction rolls back, so nothing stays staged.
        anyhow::bail!("The scan flagged this one ({}). Review the details and approve it from its card.", flags[0]);
    }
    let card = changes::approve(tx, owner, card.id).await?;
    sqlx::query("UPDATE import_candidates SET state = CASE WHEN target = 'later' THEN 'saved' ELSE 'approved' END WHERE id = $1")
        .bind(c.id)
        .execute(&mut **tx)
        .await?;
    Ok(card)
}

/// Keep candidate states in step with their cards (approved or rejected elsewhere).
pub async fn sync_states(tx: &mut Tx, import_id: Uuid) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE import_candidates c SET state = CASE e.status WHEN 'applied' THEN (CASE WHEN c.target = 'later' THEN 'saved' ELSE 'approved' END) WHEN 'rejected' THEN 'rejected'
                                                             WHEN 'expired' THEN 'found' WHEN 'undone' THEN 'found' ELSE c.state END,
                card_id = CASE WHEN e.status IN ('expired','undone') THEN NULL ELSE c.card_id END
         FROM learning_events e WHERE c.import_id = $1 AND e.id = c.card_id AND (c.state = 'staged' OR e.status = 'undone')",
    )
    .bind(import_id)
    .execute(&mut **tx)
    .await?;
    Ok(())
}
