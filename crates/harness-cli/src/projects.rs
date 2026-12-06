use anyhow::{anyhow, bail, Context, Result};
use clap::Subcommand;
use reqwest::Url;
use serde_json::{json, Value};
use std::fs;
use std::io::Read;
use std::path::PathBuf;
use uuid::Uuid;

use crate::client::Client;
use crate::terminal::visible;

#[derive(Subcommand)]
pub enum Projects {
    /// List projects
    List {
        #[arg(long)] archived: bool,
        #[arg(long)] before: Option<Uuid>,
        #[arg(long, default_value_t = 50)] limit: u16,
    },
    /// Create a project
    Create {
        name: String,
        #[arg(long, conflicts_with = "private")] agent: Option<Uuid>,
        #[arg(long)] private: bool,
    },
    /// Get a project
    Get { id: String },
    /// Rename a project
    Rename {
        id: String,
        name: String,
        /// Expected revision (default: the current one)
        #[arg(long)] revision: Option<i64>,
    },
    /// Archive a project
    Archive {
        id: String,
        /// Expected revision (default: the current one)
        #[arg(long)] revision: Option<i64>,
    },
    /// Restore a project
    Restore {
        id: String,
        /// Expected revision (default: the current one)
        #[arg(long)] revision: Option<i64>,
    },
    /// Permanently delete an archived project (its chats move out unless --delete-chats)
    Delete {
        id: String,
        /// Delete the project's chats too, instead of keeping them as ordinary chats
        #[arg(long)] delete_chats: bool,
        /// Skip the confirmation question
        #[arg(long, short)] yes: bool,
    },
    /// List project conversations
    Chats {
        id: String,
        #[arg(long)] before: Option<String>,
        #[arg(long)] archived: bool,
        #[arg(long, default_value_t = 50)] limit: u16,
    },
    /// Create a conversation bound to a project
    NewChat {
        id: String,
        #[arg(long)] model: Option<String>,
    },
    /// List project members and chat visibility
    Members { id: String },
    /// Share with an existing Burrow account (updates an existing grant)
    Share {
        id: String,
        email: String,
        /// Share every current and future project chat
        #[arg(long, conflicts_with="chat", required_unless_present="chat")] all: bool,
        /// Share only these chats; repeat for multiple chats
        #[arg(long, required_unless_present="all")] chat: Vec<Uuid>,
    },
    /// Remove a member's project access
    Unshare { id: String, member: Uuid },
    /// Show the project map
    Map { id: String },
    /// Apply a map edit from a JSON file
    MapEdit {
        id: String,
        #[arg(long)] revision: i64,
        #[arg(long)] file: PathBuf,
    },
    /// Show impact for a node
    Impact {
        id: String,
        node: Uuid,
        #[arg(long, default_value_t = 100)] limit: u16,
    },
}

fn check_limit(limit: u16) -> Result<u16> {
    if !(1..=200).contains(&limit) {
        bail!("limit must be between 1 and 200");
    }
    Ok(limit)
}

fn check_revision(revision: i64) -> Result<i64> {
    if revision <= 0 {
        bail!("revision must be positive");
    }
    Ok(revision)
}

fn q(base: &str, pairs: &[(&str, String)]) -> String {
    let mut url = Url::parse("http://fixture.invalid").expect("fixture base");
    url.set_path(base);
    {
        let mut qp = url.query_pairs_mut();
        for (k, v) in pairs {
            qp.append_pair(k, v);
        }
    }
    let mut s = url.path().to_string();
    if let Some(query) = url.query() {
        s.push('?');
        s.push_str(query);
    }
    s
}

fn parse_map_edit(bytes: &[u8], revision: i64) -> Result<Value> {
    if bytes.len() > 1024 * 1024 {
        bail!("map edit file exceeds 1 MiB");
    }
    let mut v: Value = serde_json::from_slice(bytes).context("invalid map edit JSON")?;
    let obj = v
        .as_object_mut()
        .ok_or_else(|| anyhow!("map edit must be a JSON object"))?;
    if obj.contains_key("expected_revision") {
        bail!("map edit must not supply expected_revision");
    }
    for key in [
        "upsert_nodes",
        "delete_node_ids",
        "upsert_edges",
        "delete_edge_ids",
    ] {
        if let Some(arr) = obj.get(key) {
            if !arr.is_array() {
                bail!("{key} must be an array");
            }
        }
    }
    obj.insert("expected_revision".into(), json!(revision));
    Ok(v)
}

fn s(v: &Value, k: &str) -> String {
    v.get(k)
        .and_then(Value::as_str)
        .map(visible)
        .unwrap_or_default()
}

fn project_line(p: &Value) -> String {
    let exec = p.get("execution").cloned().unwrap_or(Value::Null);
    let state = s(&exec, "state");
    let reason = exec
        .get("reason")
        .and_then(Value::as_str)
        .map(visible)
        .unwrap_or_default();
    let avail = if reason.is_empty() {
        state
    } else {
        format!("{state} ({reason})")
    };
    format!(
        "{}  {}  root={}  avail={}  rev={}",
        s(p, "id"),
        s(p, "name"),
        s(p, "workspace_root"),
        avail,
        p.get("revision").and_then(Value::as_i64).unwrap_or(0)
    )
}

fn n(v: &Value, k: &str) -> i64 {
    v.get(k).and_then(Value::as_i64).unwrap_or(0)
}

fn plural(count: i64, one: &str) -> String {
    if count == 1 { format!("1 {one}") } else { format!("{count} {one}s") }
}

/// The confirmation question, built from the server's delete preview.
fn delete_question(p: &Value, delete_chats: bool) -> String {
    let chats = plural(n(p, "chats"), "chat");
    let fate = if delete_chats { format!("{chats} will be deleted") } else { format!("{chats} will move out of the project and be kept") };
    let mut lines = vec![
        format!("Permanently delete project \"{}\"? This cannot be undone.", s(p, "name")),
        format!("  {fate}"),
        format!("  {} will be deleted", plural(n(p, "goals"), "goal")),
        format!("  {} will be unpinned", plural(n(p, "knowledge"), "knowledge item")),
        format!("  {} will be kept without the project", plural(n(p, "artifacts"), "artifact")),
    ];
    if n(p, "members") > 0 {
        lines.push(format!("  {} will lose access", plural(n(p, "members"), "member")));
    }
    lines.push("Delete it?".into());
    lines.join("\n")
}

fn print_map(v: &Value) {
    if let Some(p) = v.get("project") {
        println!("{}", project_line(p));
    }
    let fresh = v
        .get("project")
        .and_then(|p| p.get("map_freshness"))
        .and_then(Value::as_str)
        .map(visible)
        .unwrap_or_else(|| "unknown".into());
    println!("Known project map (incomplete) freshness={fresh}");
    if let Some(nodes) = v.get("nodes").and_then(Value::as_array) {
        for n in nodes {
            println!(
                "node {} {} {} path={} basis={} fresh={}",
                s(n, "id"),
                s(n, "kind"),
                s(n, "label"),
                s(n, "path"),
                s(n, "basis"),
                s(n, "freshness")
            );
        }
    }
    if let Some(edges) = v.get("edges").and_then(Value::as_array) {
        for e in edges {
            println!(
                "edge {} {} -> {} kind={} basis={} note={}",
                s(e, "id"),
                s(e, "from_id"),
                s(e, "to_id"),
                s(e, "kind"),
                s(e, "basis"),
                s(e, "note")
            );
        }
    }
}

fn project_ref(c: &mut Projects) -> Option<&mut String> {
    match c {
        Projects::Get { id }
        | Projects::Rename { id, .. }
        | Projects::Archive { id, .. }
        | Projects::Restore { id, .. }
        | Projects::Delete { id, .. }
        | Projects::Chats { id, .. }
        | Projects::NewChat { id, .. }
        | Projects::Members { id }
        | Projects::Share { id, .. }
        | Projects::Unshare { id, .. }
        | Projects::Map { id }
        | Projects::MapEdit { id, .. }
        | Projects::Impact { id, .. } => Some(id),
        Projects::List { .. } | Projects::Create { .. } => None,
    }
}

async fn current_revision(client: &Client, id: &str, given: Option<i64>) -> Result<i64> {
    match given {
        Some(r) => check_revision(r),
        None => Ok(client.get(&format!("/v1/projects/{id}")).await?["revision"].as_i64().unwrap_or(0)),
    }
}

pub async fn run(client: &Client, mut command: Projects, json: bool) -> Result<()> {
    if let Some(id) = project_ref(&mut command) {
        *id = crate::resolve::project(client, id).await?.to_string();
    }
    match command {
        Projects::Members { id } => {
            let v=client.get(&format!("/v1/projects/{id}/members")).await?;
            if json {println!("{}",serde_json::to_string(&v)?);} else {
                if let Some(members)=v["data"].as_array() {
                    if members.is_empty(){println!("This project is private.");}
                    for m in members {println!("{}  {}  {}  {}",s(m,"user_id"),s(m,"name"),s(m,"email"),s(m,"visibility"));}
                }
            }
        },
        Projects::Share { id,email,all,chat } => {
            let v=client.post(&format!("/v1/projects/{id}/members"),&json!({"email":email,"visibility":if all{"all"}else{"selected"},"conversation_ids":chat})).await?;
            if json {println!("{}",serde_json::to_string(&v)?);} else {println!("Project shared. Members can collaborate in the shared chats; workspace execution stays with the owner.");}
        },
        Projects::Unshare { id,member } => {
            let v=client.delete(&format!("/v1/projects/{id}/members/{member}"),None).await?;
            if json {println!("{}",serde_json::to_string(&v)?);} else {crate::output::done("Project access removed.");}
        },
        Projects::List {
            archived,
            before,
            limit,
        } => {
            let limit = check_limit(limit)?;
            let mut pairs = vec![
                ("limit", limit.to_string()),
                ("archived", archived.to_string()),
            ];
            if let Some(b) = before {
                pairs.push(("before", b.to_string()));
            }
            let v = client.get(&q("/v1/projects", &pairs)).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                match v.get("data").and_then(Value::as_array) {
                    Some(data) if !data.is_empty() => {
                        for p in data {
                            println!("{}", project_line(p));
                        }
                    }
                    _ => crate::output::done("No projects found."),
                }
                if let Some(nb) = v.get("next_before").and_then(Value::as_str) {
                    println!("next_before={}", visible(nb));
                }
            }
        }
        Projects::Create {
            name,
            agent,
            private,
        } => {
            let body = if let Some(a) = agent {
                json!({"name": name, "kind": "agent", "agent_session_id": a})
            } else {
                let _ = private;
                json!({"name": name, "kind": "sandbox"})
            };
            let v = client.post("/v1/projects", &body).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                println!("{}", project_line(&v));
            }
        }
        Projects::Get { id } => {
            let v = client.get(&format!("/v1/projects/{id}")).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                println!("{}", project_line(&v));
            }
        }
        Projects::Rename { id, name, revision } => {
            let rev = current_revision(client, &id, revision).await?;
            let body = json!({"expected_revision": rev, "name": name});
            let v = client
                .call(reqwest::Method::PATCH, &format!("/v1/projects/{id}"), Some(&body))
                .await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                println!("{}", project_line(&v));
            }
        }
        Projects::Archive { ref id, revision } | Projects::Restore { ref id, revision } => {
            let rev = current_revision(client, id, revision).await?;
            let archived = matches!(command, Projects::Archive { .. });
            let body = json!({"expected_revision": rev, "archived": archived});
            let v = client
                .call(reqwest::Method::PATCH, &format!("/v1/projects/{id}"), Some(&body))
                .await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                println!("{}", project_line(&v));
            }
        }
        Projects::Delete { id, delete_chats, yes } => {
            let preview = client.get(&format!("/v1/projects/{id}/delete-preview")).await?;
            if preview.get("archived").and_then(Value::as_bool) == Some(false) {
                return Err(crate::output::usage(format!(
                    "Archive the project before deleting it: burrow project archive {id}"
                )));
            }
            if n(&preview, "active_runs") > 0 {
                bail!("A chat in this project has a reply in progress. Stop it, or wait for it to finish, before deleting the project");
            }
            crate::chats::confirm(yes, &delete_question(&preview, delete_chats))?;
            let mode = if delete_chats { "delete" } else { "move" };
            let v = client.delete(&q(&format!("/v1/projects/{id}"), &[("chats", mode.into())]), None).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else if delete_chats {
                crate::output::done(&format!("Project deleted. {} deleted.", plural(n(&v, "chats_deleted"), "chat")));
            } else {
                crate::output::done(&format!("Project deleted. {} kept outside any project.", plural(n(&v, "chats_moved"), "chat")));
            }
        }
        Projects::Chats {
            id,
            before,
            archived,
            limit,
        } => {
            let limit = check_limit(limit)?;
            let mut pairs = vec![
                ("limit", limit.to_string()),
                ("archived", archived.to_string()),
            ];
            if let Some(b) = before {
                pairs.push(("before", b));
            }
            let v = client
                .get(&q(&format!("/v1/projects/{id}/conversations"), &pairs))
                .await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                match v.get("data").and_then(Value::as_array) {
                    Some(data) if !data.is_empty() => {
                        for c in data {
                            println!("{}  {}", s(c, "id"), s(c, "title"));
                        }
                    }
                    _ => crate::output::done("No chats yet."),
                }
                if let Some(nb) = v.get("next_before").and_then(Value::as_str) {
                    println!("next_before={}", visible(nb));
                }
            }
        }
        Projects::NewChat { id, model } => {
            let mut body = json!({"project_id": id});
            if let Some(m) = model {
                body["model"] = json!(m);
            }
            let v = client.post("/v1/conversations", &body).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                println!("{}  {}", s(&v, "id"), s(&v, "title"));
            }
        }
        Projects::Map { id } => {
            let v = client.get(&format!("/v1/projects/{id}/map")).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                print_map(&v);
            }
        }
        Projects::MapEdit { id, revision, file } => {
            let rev = check_revision(revision)?;
            let mut f = fs::File::open(&file).context("map edit file")?;
            let meta = f.metadata().context("map edit file")?;
            if !meta.is_file() {
                bail!("map edit path is not a regular file");
            }
            let mut bytes = Vec::new();
            std::io::Read::take(&mut f, 1024 * 1024 + 1)
                .read_to_end(&mut bytes)
                .context("read map edit file")?;
            let body = parse_map_edit(&bytes, rev)?;
            let v = client
                .call(reqwest::Method::PATCH, &format!("/v1/projects/{id}/map"), Some(&body))
                .await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                print_map(&v);
            }
        }
        Projects::Impact { id, node, limit } => {
            let limit = check_limit(limit)?;
            let path = q(
                &format!("/v1/projects/{id}/impact"),
                &[("node_id", node.to_string()), ("limit", limit.to_string())],
            );
            let v = client.get(&path).await?;
            if json {
                println!("{}", serde_json::to_string(&v)?);
            } else {
                println!(
                    "revision={} truncated={} incomplete={} freshness={}",
                    v.get("revision").and_then(Value::as_i64).unwrap_or(0),
                    v.get("truncated").and_then(Value::as_bool).unwrap_or(false),
                    v.get("incomplete").and_then(Value::as_bool).unwrap_or(true),
                    s(&v, "freshness")
                );
                if let Some(ids) = v.get("node_ids").and_then(Value::as_array) {
                    for n in ids {
                        println!("node {}", visible(n.as_str().unwrap_or("")));
                    }
                }
                if let Some(edges) = v.get("edges").and_then(Value::as_array) {
                    for e in edges {
                        println!(
                            "edge {} {} -> {} kind={}",
                            s(e, "id"),
                            s(e, "from_id"),
                            s(e, "to_id"),
                            s(e, "kind")
                        );
                    }
                }
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_oversize() {
        let big = vec![b' '; 1024 * 1024 + 1];
        assert!(parse_map_edit(&big, 1).is_err());
    }

    #[test]
    fn rejects_non_object_and_injected_revision() {
        assert!(parse_map_edit(b"[]", 1).is_err());
        assert!(parse_map_edit(br#"{"expected_revision":9}"#, 1).is_err());
        let v = parse_map_edit(br#"{"upsert_nodes":[]}"#, 7).unwrap();
        assert_eq!(v["expected_revision"], json!(7));
    }

    #[test]
    fn delete_question_lists_what_is_lost() {
        let p = json!({"name":"Site","chats":3,"goals":1,"knowledge":0,"artifacts":2,"members":1});
        let moved = delete_question(&p, false);
        assert!(moved.contains("\"Site\"") && moved.contains("cannot be undone"));
        assert!(moved.contains("3 chats will move out of the project and be kept"));
        assert!(moved.contains("1 goal will be deleted") && moved.contains("0 knowledge items") && moved.contains("2 artifacts") && moved.contains("1 member will lose access"));
        assert!(delete_question(&p, true).contains("3 chats will be deleted"));
        assert!(!delete_question(&json!({"name":"Solo","members":0}), false).contains("lose access"));
    }

    #[test]
    fn delete_parses_flags() {
        use clap::Parser;
        #[derive(Parser)]
        struct T { #[command(subcommand)] c: Projects }
        match T::try_parse_from(["t", "delete", "Site", "--delete-chats", "--yes"]).unwrap().c {
            Projects::Delete { id, delete_chats, yes } => assert!(id == "Site" && delete_chats && yes),
            _ => panic!("wrong command"),
        }
        match T::try_parse_from(["t", "delete", "Site"]).unwrap().c {
            Projects::Delete { delete_chats, yes, .. } => assert!(!delete_chats && !yes),
            _ => panic!("wrong command"),
        }
    }

    #[test]
    fn encodes_query() {
        let p = q("/v1/projects/x/conversations", &[("before", "a b&c".into())]);
        assert_eq!(p, "/v1/projects/x/conversations?before=a+b%26c");
    }
}
