//! `burrow import`: Share to Burrow from the terminal.
//!
//! The CLI can start an import, show what it found and stage a candidate, but
//! it can never approve one: approval happens in the Burrow app.

use std::{io::Read, path::PathBuf, time::Duration};

use anyhow::{Context, bail};
use clap::{Args, Subcommand};
use serde_json::{Value, json};

use crate::client::Client;

#[derive(Args)]
#[command(args_conflicts_with_subcommands = true, subcommand_value_name = "ACTION")]
pub struct Import {
    #[command(subcommand)]
    pub action: Option<Action>,
    /// A link to a post or repo, or - to read the post's text from stdin
    pub url: Option<String>,
    /// A screenshot, video or audio file from the post (repeatable)
    #[arg(long = "file", value_name = "PATH")]
    pub files: Vec<PathBuf>,
    /// The project you have in mind (name, id or prefix); the recommendation favours it
    #[arg(long)]
    pub project: Option<String>,
    /// Start the import and print its id without waiting
    #[arg(long)]
    pub no_wait: bool,
}

#[derive(Subcommand)]
pub enum Action {
    /// Your recent imports
    List,
    /// One import: what the post said and every candidate
    Show { id: String },
    /// Queue a candidate for your approval in the Burrow app
    Stage {
        /// Import id
        id: String,
        /// Candidate id, unique prefix or name
        candidate: String,
        /// Where it goes: all (every project; also `library`), project:<name-or-id>, later (a skill saved archived), or mcp
        #[arg(long, default_value = "recommended")]
        to: String,
    },
    /// Hide a candidate you don't want
    Dismiss { id: String, candidate: String },
    /// Bring back a candidate you dismissed
    Restore { id: String, candidate: String },
    /// Set an added skill aside: archived, so no chat uses it (turn it back on in the app)
    Later { id: String, candidate: String },
}

const STAGED: &str = "Staged. Approve it in the Burrow app (Library → Imports, or the Learning inbox).";

/// Text from the server, made safe for a terminal: post text is untrusted, so
/// control characters (escape sequences included) are dropped. Newlines and tabs stay.
fn s(v: &Value) -> String {
    let raw = match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        o => o.to_string(),
    };
    raw.chars().filter(|c| !c.is_control() || *c == '\n' || *c == '\t').collect()
}

fn mime_for(path: &std::path::Path) -> anyhow::Result<&'static str> {
    let ext = path.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase();
    Ok(match ext.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "webp" => "image/webp",
        "heic" => "image/heic",
        "gif" => "image/gif",
        "mp4" => "video/mp4",
        "mov" => "video/quicktime",
        "webm" => "video/webm",
        "mp3" => "audio/mpeg",
        "m4a" => "audio/mp4",
        "wav" => "audio/wav",
        _ => bail!("{}: share a png, jpg, webp, heic, gif, mp4, mov, webm, mp3, m4a or wav file", path.display()),
    })
}

pub async fn run(c: &Client, cmd: Import, json_out: bool) -> anyhow::Result<()> {
    match cmd.action {
        Some(Action::List) => {
            let v = c.get("/v1/imports").await?;
            if json_out {
                println!("{}", serde_json::to_string_pretty(&v)?);
                return Ok(());
            }
            let rows = v["data"].as_array().cloned().unwrap_or_default();
            if rows.is_empty() {
                println!("No imports yet. Try: burrow import <link>");
            }
            for r in rows {
                let title = if s(&r["title"]).is_empty() { s(&r["url"]) } else { s(&r["title"]) };
                println!("{}  {:<12} {:>2} found  {}", s(&r["id"]).chars().take(8).collect::<String>(), s(&r["status"]), s(&r["candidates"]), title);
            }
            Ok(())
        }
        Some(Action::Show { id }) => {
            let id = import_id(c, &id).await?;
            let v = c.get(&format!("/v1/imports/{id}")).await?;
            print_import(&v, json_out)
        }
        Some(Action::Stage { id, candidate, to }) => {
            let id = import_id(c, &id).await?;
            let v = c.get(&format!("/v1/imports/{id}")).await?;
            let cand = pick_candidate(&v, &candidate)?;
            let body = target_body(c, &cand, &to).await?;
            let r = c.post(&format!("/v1/imports/{id}/candidates/{}/stage", s(&cand["id"])), &body).await?;
            if json_out {
                println!("{}", serde_json::to_string_pretty(&r)?);
            } else {
                println!("{STAGED}");
            }
            Ok(())
        }
        Some(Action::Dismiss { id, candidate }) => {
            let id = import_id(c, &id).await?;
            let v = c.get(&format!("/v1/imports/{id}")).await?;
            let cand = pick_candidate(&v, &candidate)?;
            c.post(&format!("/v1/imports/{id}/candidates/{}/dismiss", s(&cand["id"])), &json!({})).await?;
            println!("Dismissed {}.", s(&cand["name"]));
            Ok(())
        }
        Some(Action::Restore { id, candidate }) => {
            let id = import_id(c, &id).await?;
            let v = c.get(&format!("/v1/imports/{id}")).await?;
            let cand = pick_candidate(&v, &candidate)?;
            c.post(&format!("/v1/imports/{id}/candidates/{}/restore", s(&cand["id"])), &json!({})).await?;
            println!("Brought back {}.", s(&cand["name"]));
            Ok(())
        }
        Some(Action::Later { id, candidate }) => {
            let id = import_id(c, &id).await?;
            let v = c.get(&format!("/v1/imports/{id}")).await?;
            let cand = pick_candidate(&v, &candidate)?;
            c.post(&format!("/v1/imports/{id}/candidates/{}/later", s(&cand["id"])), &json!({})).await?;
            println!("Saved {} for later. Turn it back on in the Burrow app.", s(&cand["name"]));
            Ok(())
        }
        None => start(c, cmd, json_out).await,
    }
}

async fn start(c: &Client, cmd: Import, json_out: bool) -> anyhow::Result<()> {
    let mut body = json!({});
    match cmd.url.as_deref() {
        Some("-") => {
            let mut t = String::new();
            std::io::stdin().take(200_000).read_to_string(&mut t)?;
            body["text"] = json!(t);
        }
        Some(u) => body["url"] = json!(u),
        None if cmd.files.is_empty() => bail!("Give a link, - for text on stdin, or --file with a screenshot."),
        None => {}
    }
    let mut media = vec![];
    for f in &cmd.files {
        let mime = mime_for(f)?;
        let bytes = std::fs::read(f).with_context(|| format!("reading {}", f.display()))?;
        let v = c.post_raw("/v1/imports/media", mime.into(), bytes).await?;
        media.push(v["media_id"].clone());
    }
    body["media_ids"] = Value::Array(media);
    if let Some(p) = &cmd.project {
        body["project_id"] = json!(crate::resolve::project(c, p).await?);
    }
    let v = c.post("/v1/imports", &body).await?;
    let id = s(&v["id"]);
    if cmd.no_wait {
        if json_out { println!("{}", serde_json::to_string_pretty(&v)?) } else { println!("{id}") }
        return Ok(());
    }
    let mut last = String::new();
    let mut v = v;
    for _ in 0..400 {
        let status = s(&v["status"]);
        if status != last && !json_out && !crate::output::quiet() {
            let note = s(&v["stage_note"]);
            eprintln!("· {}", if note.is_empty() { status.clone() } else { note });
            last = status.clone();
        }
        if matches!(status.as_str(), "ready" | "needs_input" | "failed") {
            return print_import(&v, json_out);
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
        v = c.get(&format!("/v1/imports/{id}")).await?;
    }
    bail!("The import is still running. Check later with: burrow import show {id}")
}

async fn import_id(c: &Client, input: &str) -> anyhow::Result<String> {
    if input.len() == 36 {
        return Ok(input.to_string());
    }
    let v = c.get("/v1/imports").await?;
    let hits: Vec<String> = v["data"].as_array().into_iter().flatten().map(|r| s(&r["id"])).filter(|i| i.starts_with(input)).collect();
    match hits.as_slice() {
        [one] => Ok(one.clone()),
        [] => bail!("No import starts with {input:?}."),
        _ => bail!("{input:?} matches several imports; use more characters."),
    }
}

pub fn pick_candidate(v: &Value, input: &str) -> anyhow::Result<Value> {
    let all = v["candidates"].as_array().cloned().unwrap_or_default();
    // The number shown in the listing, the name, or the start of the id.
    if let Ok(n) = input.parse::<usize>() {
        if (1..=all.len()).contains(&n) {
            return Ok(all[n - 1].clone());
        }
    }
    let hits: Vec<&Value> = all.iter().filter(|c| s(&c["id"]).starts_with(input) || s(&c["name"]).eq_ignore_ascii_case(input)).collect();
    match hits.as_slice() {
        [one] => Ok((*one).clone()),
        [] => bail!("No candidate matches {input:?}."),
        _ => bail!("{input:?} matches several candidates; use its id."),
    }
}

async fn target_body(c: &Client, cand: &Value, to: &str) -> anyhow::Result<Value> {
    let rec = &cand["recommendation"];
    Ok(match to {
        "recommended" => match s(&rec["target"]).as_str() {
            "" | "none" => bail!("Burrow has no recommendation for this one; pass --to."),
            t => json!({ "target": t, "project_id": rec["project_id"] }),
        },
        "all" | "library" => json!({ "target": "library" }),
        "mcp" => json!({ "target": "mcp" }),
        "later" => json!({ "target": "later" }),
        p if p.starts_with("project:") => {
            let id = crate::resolve::project(c, &p["project:".len()..]).await?;
            json!({ "target": "project", "project_id": id })
        }
        _ => bail!("--to is all, project:<name>, later, mcp or recommended"),
    })
}

pub fn render(v: &Value) -> String {
    let mut out = String::new();
    let title = if s(&v["decoded"]["title"]).is_empty() { s(&v["url"]) } else { s(&v["decoded"]["title"]) };
    out.push_str(&format!("{}  {}\n", s(&v["status"]), title));
    if let Some(via) = v["decoded"]["via"].as_array().filter(|a| !a.is_empty()) {
        out.push_str(&format!("read from: {}\n", via.iter().map(s).collect::<Vec<_>>().join(", ")));
    }
    for n in v["decoded"]["notes"].as_array().into_iter().flatten() {
        out.push_str(&format!("note: {}\n", s(n)));
    }
    match s(&v["status"]).as_str() {
        "needs_input" => out.push_str(&format!(
            "{}\nAdd it with: burrow import - < post.txt   or   burrow import --file screenshot.png\n",
            s(&v["stage_note"])
        )),
        "failed" => out.push_str(&format!("failed: {}\n", s(&v["error"]))),
        _ => {}
    }
    let cands = v["candidates"].as_array().cloned().unwrap_or_default();
    if cands.is_empty() && s(&v["status"]) == "ready" {
        let note = s(&v["stage_note"]);
        out.push_str(&format!("{}\n", if note.is_empty() || note == "Ready" { "Nothing to add was mentioned in this post.".to_string() } else { note }));
    }
    for (i, c) in cands.into_iter().enumerate() {
        let verdict = s(&c["scan"]["verdict"]);
        // Ids are time-ordered, so their first characters collide; number the list instead.
        out.push_str(&format!(
            "\n[{}] {} ({}){}{}\n",
            i + 1,
            s(&c["name"]),
            s(&c["kind"]),
            if verdict.is_empty() { String::new() } else { format!("  scan: {verdict}") },
            match s(&c["state"]).as_str() {
                "found" => String::new(),
                st => format!("  [{st}]"),
            }
        ));
        if let Some(u) = c["source"]["url"].as_str().or(c["source"]["repo"].as_str()) {
            let sha = s(&c["source"]["sha"]);
            out.push_str(&format!("  source: {u}{}\n", if sha.is_empty() || sha == "HEAD" { String::new() } else { format!(" @ {}", sha.chars().take(12).collect::<String>()) }));
        }
        if c["source"]["generated"] == true {
            out.push_str("  written by Burrow from this post; read it before adding:\n");
            for line in s(&c["source"]["preview"]).lines() {
                out.push_str(&format!("    | {line}\n"));
            }
        }
        for f in c["scan"]["flags"].as_array().into_iter().flatten().take(6) {
            out.push_str(&format!("  ! {}\n", s(f)));
        }
        let reason = s(&c["recommendation"]["reason"]);
        if !reason.is_empty() {
            out.push_str(&format!("  → {reason}\n"));
        }
    }
    if v["candidates"].as_array().is_some_and(|a| a.iter().any(|c| c["state"] == "found")) {
        out.push_str(&format!("\nStage one with: burrow import stage {} <number|name> [--to all|project:<name>|mcp]\n", &s(&v["id"])[..8.min(s(&v["id"]).len())]));
    }
    out
}

fn print_import(v: &Value, json_out: bool) -> anyhow::Result<()> {
    if json_out {
        println!("{}", serde_json::to_string_pretty(v)?);
    } else {
        print!("{}", render(v));
    }
    if s(&v["status"]) == "failed" {
        bail!("the import failed");
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::Parser;

    #[derive(Parser)]
    struct Cli {
        #[command(flatten)]
        import: Import,
    }

    #[test]
    fn import_parses_url_project_files() {
        let c = Cli::try_parse_from(["x", "https://github.com/a/b", "--project", "Media", "--file", "a.png", "--file", "b.mp4"]).unwrap();
        assert_eq!(c.import.url.as_deref(), Some("https://github.com/a/b"));
        assert_eq!(c.import.files.len(), 2);
        assert_eq!(c.import.project.as_deref(), Some("Media"));
        let c = Cli::try_parse_from(["x", "stage", "abc", "pdf-tools", "--to", "project:Media"]).unwrap();
        assert!(matches!(c.import.action, Some(Action::Stage { ref to, .. }) if to == "project:Media"));
    }

    #[test]
    fn import_has_no_approve() {
        assert!(Cli::try_parse_from(["x", "approve", "abc", "def"]).map(|c| c.import.action.is_none()).unwrap_or(true));
        // "approve" is taken as a URL, never as an action that installs.
        let c = Cli::try_parse_from(["x", "approve"]).unwrap();
        assert!(c.import.action.is_none());
    }

    #[test]
    fn server_text_loses_terminal_escapes() {
        assert_eq!(s(&serde_json::json!("ok\u{1b}[2J\u{7}\nnext")), "ok[2J\nnext");
    }

    #[test]
    fn render_shows_verdicts_reasons_and_next_step() {
        let v = json!({
            "id": "0190aaaa-bbbb-7ccc-8ddd-eeeeffff0000", "status": "ready", "url": "https://github.com/acme/s",
            "decoded": { "title": "acme/s", "via": ["api.github.com"], "notes": [] },
            "candidates": [
                { "id": "0190cccc-0000-7000-8000-000000000001", "name": "pdf-tools", "kind": "skill", "state": "found",
                  "source": { "url": "https://github.com/acme/s", "sha": "abc123def4567890" },
                  "scan": { "verdict": "clean", "flags": [] }, "recommendation": { "target": "project", "reason": "Fits Taxes: both are about pdf." } },
                { "id": "0190cccc-0000-7000-8000-000000000002", "name": "weather", "kind": "mcp", "state": "staged",
                  "source": { "repo": "acme/weather" }, "scan": { "verdict": "warn", "flags": ["runs a script on install (package.json)"] }, "recommendation": {} },
            ]
        });
        let out = render(&v);
        assert!(out.contains("pdf-tools (skill)  scan: clean"));
        assert!(out.contains("@ abc123def456"));
        assert!(out.contains("→ Fits Taxes"));
        assert!(out.contains("! runs a script on install"));
        assert!(out.contains("[staged]"));
        assert!(out.contains("burrow import stage 0190aaaa"));
        assert_eq!(s(&pick_candidate(&v, "weather").unwrap()["kind"]), "mcp");
        assert!(pick_candidate(&v, "0190cccc").is_err());
        assert_eq!(s(&pick_candidate(&v, "2").unwrap()["name"]), "weather");
        assert!(out.contains("[1] pdf-tools (skill)"));
    }

    #[test]
    fn render_prints_a_written_skill() {
        let v = json!({
            "id": "0190aaaa-bbbb-7ccc-8ddd-eeeeffff0000", "status": "ready", "stage_note": "Ready. Burrow wrote a skill.",
            "decoded": { "title": "Filip & Philip", "via": ["instagram.com"], "notes": [] },
            "candidates": [{ "id": "0190cccc-0000-7000-8000-000000000003", "name": "colour-60-30-10", "kind": "skill", "state": "found",
                "source": { "generated": true, "preview": "---\nname: colour-60-30-10\n---\n1. 60% main colour" },
                "scan": { "verdict": "clean", "flags": [] }, "recommendation": { "target": "library" } }]
        });
        let out = render(&v);
        assert!(out.contains("written by Burrow from this post"));
        assert!(out.contains("    | 1. 60% main colour"));
        assert!(out.contains("--to all|project"));
    }
}
