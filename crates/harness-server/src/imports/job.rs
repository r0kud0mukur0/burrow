//! The import job: fetch → decode media → extract → resolve → scan → recommend.
//! Each stage records its status so every client can show progress.

use std::time::Duration;

use serde_json::{Value, json};
use uuid::Uuid;

use super::{
    Status,
    extract::{self, Mention},
    fetch::{self, Decoded, Fetcher, Mirrors, Net},
    generate, media, recommend, repo_scan,
    resolve::{self, CandidateKind, Resolved},
    set_stage, stage,
};
use crate::{AppState, db};

pub const BUDGET: Duration = Duration::from_secs(300);
const MAX_MENTIONS: usize = 15;
const MAX_CANDIDATES: usize = 20;
const MAX_STORED_TEXT: usize = 20_000;

/// The network the job uses (tests register a fake per account).
pub fn fetcher(owner: Uuid) -> std::sync::Arc<dyn Fetcher> {
    #[cfg(test)]
    if let Some(f) = super::tests::fake_net(owner) {
        return f;
    }
    let _ = owner;
    std::sync::Arc::new(Net::from_env())
}

fn clip(s: &str, n: usize) -> String {
    s.chars().take(n).collect()
}

pub async fn run(st: &AppState, owner: Uuid, id: Uuid) -> anyhow::Result<()> {
    let net = fetcher(owner);
    run_with(st, owner, id, net.as_ref()).await
}

pub async fn run_with(st: &AppState, owner: Uuid, id: Uuid, net: &dyn Fetcher) -> anyhow::Result<()> {
    let imp = {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        let i = super::get(&mut tx, id).await?;
        tx.commit().await?;
        i
    };

    // ---- Fetch ----
    let mut decoded = Decoded::default();
    if let Some(url) = &imp.url {
        set_stage(st, owner, id, Status::Fetching, "Reading the post").await?;
        decoded = fetch::fetch(net, &Mirrors::from_env(), url).await;
        decoded.links.insert(0, url.clone());
    }
    if !imp.input_text.trim().is_empty() {
        decoded.text = format!("{}\n\n{}", decoded.text, imp.input_text).trim().to_string();
        decoded.via.push("text you shared".into());
        decoded.needs = None;
    }

    // ---- Decode media ----
    let wants_media = decoded.media.iter().any(|m| m.kind == "video" || m.kind == "audio") || !imp.media_ids.is_empty();
    let mut notes: Vec<String> = vec![];
    let mut media_text = media::MediaText::default();
    if wants_media {
        set_stage(st, owner, id, Status::Decoding, "Reading images and listening to audio").await?;
        media_text = media::decode(st, owner, id, &decoded.media, &imp.media_ids).await;
        notes.extend(media_text.notes.clone());
        if !media_text.ocr.is_empty() || !media_text.transcript.trim().is_empty() {
            decoded.needs = None;
            let spoke = media_text.transcript.trim().chars().filter(|c| c.is_alphabetic()).count() > 20;
            notes.push(match (spoke, media_text.ocr.is_empty()) {
                (true, false) => "Burrow watched the video: it read the text on screen and transcribed the speech.",
                (true, true) => "Burrow transcribed the speech in the video.",
                (false, _) => "Burrow read the text on screen in the video.",
            }.to_string());
        }
    }

    let mut all = decoded.all_text();
    for o in &media_text.ocr {
        all.push_str(o);
        all.push('\n');
    }
    all.push_str(&media_text.transcript);
    store_decoded(st, owner, id, &decoded, &media_text, &notes).await?;

    if all.trim().chars().count() < 3 {
        let need = decoded.needs.unwrap_or(fetch::Need::Screenshot);
        return needs_input(st, owner, id, need, "This site didn't let Burrow read the post. Paste its text or add a screenshot.").await;
    }

    // ---- Extract ----
    set_stage(st, owner, id, Status::Extracting, "Finding what the post mentions").await?;
    let found = extract::regex_mentions(&all);
    let mut model_down = false;
    let mut local_down = false;
    let from_model = match extract::model_mentions(st, &all, &found).await {
        Ok(m) => m,
        Err(e) => {
            tracing::warn!(import = %id, "model extraction failed: {e:#}");
            local_down = true;
            set_stage(st, owner, id, Status::Extracting, "Your local model isn't answering; asking Claude or Codex instead").await?;
            match extract::cloud_mentions(st, owner, &all, &found).await {
                Ok((m, who)) => {
                    notes.push(format!("Your local model wasn't answering, so {who} picked out the names, using your linked account."));
                    store_decoded(st, owner, id, &decoded, &media_text, &notes).await?;
                    m
                }
                Err(e) => {
                    tracing::warn!(import = %id, "cloud extraction failed: {e:#}");
                    // Without a model only links and install commands are found; a post
                    // that names things in plain words would wrongly look empty.
                    if found.is_empty() {
                        anyhow::bail!(MODEL_DOWN);
                    }
                    model_down = true;
                    vec![]
                }
            }
        }
    };
    let mentions: Vec<Mention> = extract::merge(found, from_model).into_iter().take(MAX_MENTIONS).collect();

    // ---- Resolve ----
    set_stage(st, owner, id, Status::Resolving, "Looking up each one").await?;
    let mut resolved: Vec<Resolved> = vec![];
    let mut trees = resolve::Trees::new();
    for m in &mentions {
        for r in resolve::resolve_with(net, m, &mut trees).await {
            let dup = resolved.iter().any(|o| o.kind == r.kind && o.name.eq_ignore_ascii_case(&r.name) && o.source["path"] == r.source["path"]);
            // A package that only restates a repo already found adds nothing.
            let restated = matches!(r.kind, CandidateKind::Mcp | CandidateKind::Npm | CandidateKind::Pypi)
                && r.source["repo"].as_str().is_some_and(|repo| resolved.iter().any(|o| o.source["repo"].as_str() == Some(repo) && o.kind == CandidateKind::Mcp));
            if !dup && !restated {
                resolved.push(r);
            }
        }
        if resolved.len() >= MAX_CANDIDATES {
            break;
        }
    }
    resolved.truncate(MAX_CANDIDATES);

    // ---- Scan ----
    set_stage(st, owner, id, Status::Scanning, "Checking each one for anything unsafe").await?;
    // List each GitHub repo once (the unauthenticated API allows 60 calls an hour;
    // the resolver already listed the linked ones), then scan a few at a time.
    for r in &resolved {
        if let Some(repo) = r.source["repo"].as_str().filter(|_| matches!(r.kind, CandidateKind::Skill | CandidateKind::Mcp | CandidateKind::Repo)) {
            if !trees.contains_key(repo) {
                trees.insert(repo.to_string(), resolve::repo_tree(net, repo).await);
            }
        }
    }
    let mut reports = Vec::with_capacity(resolved.len());
    for chunk in resolved.chunks(4) {
        reports.extend(futures::future::join_all(chunk.iter().map(|r| scan_one(net, r, &trees))).await);
    }

    // ---- Nothing to install: write a skill from what the post teaches ----
    let mut wrote_skill = false;
    if !model_down && !resolved.iter().any(|r| matches!(r.kind, CandidateKind::Skill | CandidateKind::Mcp | CandidateKind::Connector)) {
        set_stage(st, owner, id, Status::Recommending, "Nothing to install was linked; checking whether the post teaches something worth keeping as a skill").await?;
        match generate::draft(st, owner, &all, imp.url.as_deref(), local_down).await {
            Ok((Some(d), who)) => {
                let quote = clip(decoded.text.trim(), 300);
                let (r, rep) = generate::candidate(&d, &quote);
                notes.push(match who {
                    Some(who) => format!("Nothing in this post links to a skill or tool, so {who} wrote a skill from what it teaches, using your linked account."),
                    None => "Nothing in this post links to a skill or tool, so Burrow wrote a skill from what it teaches.".to_string(),
                });
                store_decoded(st, owner, id, &decoded, &media_text, &notes).await?;
                resolved.push(r);
                reports.push(rep);
                wrote_skill = true;
            }
            Ok((None, _)) => {}
            Err(e) => {
                tracing::warn!(import = %id, "skill draft failed: {e:#}");
                // Never report "teaches nothing" when nothing could check.
                if resolved.is_empty() {
                    anyhow::bail!(SKILL_DOWN);
                }
            }
        }
    }

    // ---- Recommend ----
    set_stage(st, owner, id, Status::Recommending, "Working out where each one fits").await?;
    let profiles = recommend::profiles(st, owner).await.unwrap_or_default();
    let mut recs = Vec::with_capacity(resolved.len());
    for chunk in resolved.chunks(4) {
        recs.extend(futures::future::join_all(chunk.iter().map(|r| recommend_one(st, &profiles, r, imp.project_hint))).await);
    }

    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("DELETE FROM import_candidates WHERE import_id = $1").bind(id).execute(&mut *tx).await?;
    for ((r, rep), rec) in resolved.iter().zip(reports).zip(recs) {
        let installed = stage::already_installed(&mut tx, r).await?;
        let state = if installed {
            "installed"
        } else if matches!(r.kind, CandidateKind::Unknown) {
            "unresolved"
        } else {
            "found"
        };
        let scan = if rep.verdict.is_some() { serde_json::to_value(&rep)? } else { json!({}) };
        sqlx::query(
            "INSERT INTO import_candidates (id, import_id, owner_id, kind, name, source, evidence, scan, recommendation, state)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10)",
        )
        .bind(db::new_id())
        .bind(id)
        .bind(owner)
        .bind(r.kind.as_str())
        .bind(&r.name)
        .bind(&r.source)
        .bind(json!({ "quote": clip(&r.evidence, 300) }))
        .bind(scan)
        .bind(serde_json::to_value(&rec)?)
        .bind(state)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await?;

    if resolved.is_empty() && decoded.needs.is_some() {
        return needs_input(st, owner, id, decoded.needs.unwrap(), "Burrow could only read part of this post and found nothing to add. Paste the text or add a screenshot.").await;
    }
    let note = match (resolved.is_empty(), model_down) {
        _ if wrote_skill && resolved.len() == 1 => "Ready. Burrow wrote a skill from what this post teaches. Read it before adding it.",
        (true, _) => "Nothing to add was mentioned in this post, and it doesn't teach anything Burrow could keep as a skill.",
        (false, true) => "Ready. Burrow's AI model wasn't answering, so only linked items were found. Try again later to catch names mentioned in words.",
        (false, false) => "Ready",
    };
    set_stage(st, owner, id, Status::Ready, note).await
}

async fn store_decoded(st: &AppState, owner: Uuid, id: Uuid, d: &Decoded, m: &media::MediaText, notes: &[String]) -> anyhow::Result<()> {
    let v: Value = json!({
        "title": d.title, "text": clip(&d.text, MAX_STORED_TEXT), "comments": d.comments, "links": d.links, "via": d.via,
        "media": d.media, "ocr": m.ocr, "transcript": clip(&m.transcript, MAX_STORED_TEXT), "notes": notes,
        "site": d.links.first().map(|u| fetch::site_of(u)),
    });
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("UPDATE imports SET decoded = $2, updated_at = now() WHERE id = $1").bind(id).bind(v).execute(&mut *tx).await?;
    tx.commit().await?;
    Ok(())
}

async fn needs_input(st: &AppState, owner: Uuid, id: Uuid, need: fetch::Need, note: &str) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    sqlx::query("UPDATE imports SET status = 'needs_input', needs = $2, stage_note = $3, updated_at = now() WHERE id = $1")
        .bind(id)
        .bind(need.as_str())
        .bind(note)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    super::publish(st, owner, id).await;
    Ok(())
}

/// No model could check whether a post with no links teaches something.
pub const SKILL_DOWN: &str = "Nothing in this post links to a tool, and Burrow couldn't reach an AI model to check whether it teaches something worth keeping as a skill: your local model isn't answering, and Claude or Codex weren't available as a backup. Try again in a few minutes.";

/// The user supplied what the import asked for: add it and run again.
pub const MODEL_DOWN: &str = "Burrow couldn't reach an AI model to pick out what this post mentions: your local model isn't answering, and Claude or Codex weren't available as a backup. Try again in a few minutes.";

/// Runs a failed import again from the start, with the same link, text and files.
pub async fn retry(st: &AppState, owner: Uuid, id: Uuid) -> anyhow::Result<()> {
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let imp = super::get(&mut tx, id).await?;
    if imp.status != "failed" {
        anyhow::bail!("Only a failed import can be tried again.");
    }
    sqlx::query("UPDATE imports SET status = 'queued', needs = NULL, error = NULL, stage_note = '', updated_at = now() WHERE id = $1")
        .bind(id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    super::publish(st, owner, id).await;
    super::spawn(st.clone(), owner, id);
    Ok(())
}

pub async fn resume(st: &AppState, owner: Uuid, id: Uuid, text: Option<String>, media_ids: Vec<Uuid>) -> anyhow::Result<()> {
    let text = text.map(|t| t.trim().to_string()).filter(|t| !t.is_empty());
    if text.is_none() && media_ids.is_empty() {
        anyhow::bail!("Paste the post's text or add a screenshot.");
    }
    for m in &media_ids {
        if !media::upload_path(st, owner, *m).exists() {
            anyhow::bail!("An uploaded file is missing; add it again.");
        }
    }
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let imp = super::get(&mut tx, id).await?;
    match imp.status.as_str() {
        "needs_input" | "failed" => {}
        "ready" => anyhow::bail!("This import is finished; start a new one to add more."),
        _ => anyhow::bail!("This import is still running."),
    }
    let new_text = match text {
        Some(t) if imp.input_text.is_empty() => t,
        Some(t) => format!("{}\n\n{t}", imp.input_text),
        None => imp.input_text.clone(),
    };
    if new_text.chars().count() > super::MAX_TEXT {
        anyhow::bail!("That text is too long.");
    }
    let mut ids = imp.media_ids.clone();
    ids.extend(media_ids);
    if ids.len() > 5 {
        anyhow::bail!("Add at most 4 screenshots and 1 video.");
    }
    sqlx::query("UPDATE imports SET input_text = $2, media_ids = $3, status = 'queued', needs = NULL, error = NULL, stage_note = '', updated_at = now() WHERE id = $1")
        .bind(id)
        .bind(new_text)
        .bind(&ids)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    super::spawn(st.clone(), owner, id);
    Ok(())
}

async fn scan_one(net: &dyn Fetcher, r: &Resolved, trees: &std::collections::HashMap<String, Option<resolve::RepoTree>>) -> repo_scan::Report {
    match r.kind {
        CandidateKind::Unknown | CandidateKind::Npm | CandidateKind::Pypi => repo_scan::Report::default(),
        _ => repo_scan::fetch_and_scan_in(net, r, r.source["repo"].as_str().and_then(|repo| trees.get(repo).cloned())).await,
    }
}

async fn recommend_one(st: &AppState, profiles: &[recommend::ProjectProfile], r: &Resolved, hint: Option<Uuid>) -> recommend::Recommendation {
    if matches!(r.kind, CandidateKind::Skill | CandidateKind::Mcp | CandidateKind::Connector) {
        recommend::recommend(st, profiles, r, hint).await
    } else {
        recommend::Recommendation { target: "none".into(), reason: recommend::template_reason(r, &Default::default(), None), ..Default::default() }
    }
}
