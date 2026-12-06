//! A project's document set: the documents Burrow keeps current in that
//! project. "standard" is Burrow's small default set, "custom" a list the
//! person writes, "off" means Burrow manages no documents there (for example
//! when the project's own instructions already define them).
//!
//! Only that project's chats get the rule, so projects stay separate.
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::error::{ApiError, ApiResult};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Document {
    pub path: String,
    #[serde(default)]
    pub purpose: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct DocumentSet {
    pub mode: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub documents: Vec<Document>,
}

impl Default for DocumentSet {
    fn default() -> Self {
        Self { mode: "off".into(), documents: vec![] }
    }
}

pub const MODES: &[&str] = &["standard", "custom", "off"];
pub const MAX_DOCUMENTS: usize = 30;

/// Burrow's standard set.
pub const STANDARD: &[(&str, &str)] = &[
    ("README.md", "What it is, who it's for, the current status, and links to the documents below."),
    ("docs/PRD.md", "Product requirements: the problem, the users, goals and non-goals, features with acceptance criteria."),
    ("docs/TRD.md", "Technical requirements: architecture, stack, data model, APIs and integrations, security, performance and hosting constraints."),
    ("docs/APP_FLOW.md", "App flow: every screen or step and how the user moves between them, including errors and empty states."),
    ("docs/DECISIONS.md", "Decisions log: one dated entry per decision with the context, the choice, the options rejected and why. Add entries, never rewrite old ones; mark a replaced decision as superseded."),
    ("docs/BUILD.md", "Build and continue: setup, how to build, run, test and deploy, and a short \"where we left off / next steps\" section."),
];

pub fn standard_documents() -> Vec<Document> {
    STANDARD.iter().map(|(p, w)| Document { path: (*p).into(), purpose: (*w).into() }).collect()
}

/// Clean and check a set from a client.
pub fn validate(mut set: DocumentSet) -> ApiResult<DocumentSet> {
    let bad = |m: &str| ApiError::BadRequest(m.into());
    if !MODES.contains(&set.mode.as_str()) {
        return Err(bad("mode must be standard, custom or off"));
    }
    if set.mode != "custom" {
        set.documents.clear();
        return Ok(set);
    }
    if set.documents.is_empty() || set.documents.len() > MAX_DOCUMENTS {
        return Err(bad("a custom set lists 1 to 30 documents"));
    }
    let mut seen = std::collections::HashSet::new();
    for d in &mut set.documents {
        d.path = d.path.trim().trim_start_matches("./").to_string();
        d.purpose = d.purpose.trim().to_string();
        let p = &d.path;
        if p.is_empty() || p.len() > 200 || p.starts_with('/') || p.contains('\\') || p.split('/').any(|s| s.is_empty() || s == "." || s == "..") || p.chars().any(char::is_control) {
            return Err(bad("document paths are relative to the project, such as docs/PRD.md (up to 200 characters)"));
        }
        if d.purpose.chars().count() > 300 || d.purpose.chars().any(|c| c.is_control() && c != '\n') {
            return Err(bad("a document's description is at most 300 characters"));
        }
        if !seen.insert(p.to_lowercase()) {
            return Err(bad("each document is listed once"));
        }
    }
    Ok(set)
}

pub fn parse(value: &Value) -> DocumentSet {
    serde_json::from_value(value.clone()).unwrap_or_default()
}

pub fn default_for(mode: &str) -> Value {
    json!({ "mode": if mode == "standard" { "standard" } else { "off" } })
}

/// The rule added to this project's chats, or `None` when off.
pub fn prompt(set: &DocumentSet) -> Option<String> {
    let docs = match set.mode.as_str() {
        "standard" => standard_documents(),
        "custom" => set.documents.clone(),
        _ => return None,
    };
    if docs.is_empty() {
        return None;
    }
    let mut s = String::from(
        "# This project's documents\nThis project keeps exactly these documents, no more. Create any that are missing when you start or continue work in this project, and keep them current as part of every change:\n",
    );
    for d in &docs {
        if d.purpose.is_empty() {
            s.push_str(&format!("- {}\n", d.path));
        } else {
            s.push_str(&format!("- {}: {}\n", d.path, d.purpose));
        }
    }
    s.push_str(
        "Rules: put new information into the document it belongs in. Don't create other documents (notes, plans, summaries, reports, extra specs); if something truly doesn't fit, ask before adding a file. Keep each document short and current: replace outdated text instead of adding to it; only a decisions log grows over time. These rules apply only in this project.",
    );
    Some(s)
}

#[cfg(test)]
mod unit {
    use super::*;

    #[test]
    fn modes_and_paths_are_checked() {
        assert!(validate(DocumentSet { mode: "bogus".into(), documents: vec![] }).is_err());
        let s = validate(DocumentSet { mode: "standard".into(), documents: vec![Document { path: "x".into(), purpose: String::new() }] }).unwrap();
        assert!(s.documents.is_empty());
        assert!(validate(DocumentSet { mode: "custom".into(), documents: vec![] }).is_err());
        for bad in ["/etc/passwd", "../x.md", "docs//a.md", "a\\b.md"] {
            assert!(validate(DocumentSet { mode: "custom".into(), documents: vec![Document { path: bad.into(), purpose: String::new() }] }).is_err(), "{bad}");
        }
        let dup = vec![Document { path: "A.md".into(), purpose: String::new() }, Document { path: "./a.md".into(), purpose: String::new() }];
        assert!(validate(DocumentSet { mode: "custom".into(), documents: dup }).is_err());
        let ok = validate(DocumentSet { mode: "custom".into(), documents: vec![Document { path: " ./docs/INDEX.md ".into(), purpose: " Map ".into() }] }).unwrap();
        assert_eq!(ok.documents[0], Document { path: "docs/INDEX.md".into(), purpose: "Map".into() });
    }

    #[test]
    fn prompt_follows_the_mode() {
        assert!(prompt(&DocumentSet::default()).is_none());
        let std = prompt(&DocumentSet { mode: "standard".into(), documents: vec![] }).unwrap();
        assert!(std.contains("docs/PRD.md") && std.contains("only in this project"));
        let custom = prompt(&DocumentSet { mode: "custom".into(), documents: vec![Document { path: "docs/INDEX.md".into(), purpose: String::new() }] }).unwrap();
        assert!(custom.contains("- docs/INDEX.md\n") && !custom.contains("PRD"));
    }
}
