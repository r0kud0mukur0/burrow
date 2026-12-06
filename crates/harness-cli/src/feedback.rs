//! `burrow feedback send|mine` (app feedback to the admins) and
//! `burrow admin feedback list|show|set` (read and triage it, pictures included).
//!
//! `burrow feedback list|add|improve` (rating replies) live in `lifeos.rs` and
//! are flattened into the same `feedback` command.

use std::path::{Path, PathBuf};

use anyhow::Context;
use clap::Subcommand;
use reqwest::Method;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::client::Client;
use crate::lifeos;
use crate::output;
use crate::terminal::visible;

const IMAGE_LIMIT: usize = 25 * 1024 * 1024;

#[derive(Subcommand)]
pub enum FeedbackCmd {
    /// Send feedback about the app to your server's admins.
    ///
    /// Attach screenshots with --image (repeat for more, up to 6). Admins read it
    /// in Settings → Feedback or with `burrow admin feedback list`.
    Send {
        /// What should change (several words are joined)
        #[arg(required = true, num_args = 1..)]
        message: Vec<String>,
        /// The page or screen it is about (for example /#/settings or "Chat screen")
        #[arg(long)]
        page: Option<String>,
        /// A picture to attach (repeat for more)
        #[arg(long = "image", value_name = "FILE")]
        images: Vec<PathBuf>,
    },
    /// App feedback you sent, with its status and the admin's note.
    Mine {
        #[arg(long, default_value_t = 50, value_parser = clap::value_parser!(u32).range(1..=500))]
        limit: u32,
    },
    #[command(flatten)]
    Reply(lifeos::Feedback),
}

#[derive(Subcommand)]
pub enum AdminFeedbackCmd {
    /// Feedback from everyone, newest first.
    #[command(alias = "ls")]
    List {
        /// new, seen, resolved or all
        #[arg(long, default_value = "all", value_parser = ["new", "seen", "resolved", "all"])]
        status: String,
        #[arg(long, default_value_t = 100, value_parser = clap::value_parser!(u32).range(1..=500))]
        limit: u32,
        /// Print every item in full (message, page, section, pictures) instead of a table
        #[arg(long)]
        full: bool,
        /// Also download every attached picture into DIR (implies --full)
        #[arg(long, value_name = "DIR")]
        save_images: Option<PathBuf>,
    },
    /// One item in full: message, page, selected section (selector, text, HTML) and pictures.
    Show {
        /// Feedback id (or the short id from the list)
        id: String,
        /// Download its pictures into DIR
        #[arg(long, value_name = "DIR")]
        save_images: Option<PathBuf>,
    },
    /// Mark an item new, seen or resolved, and/or set the note its author sees.
    Set {
        id: String,
        #[arg(long, value_parser = ["new", "seen", "resolved"])]
        status: Option<String>,
        #[arg(long)]
        note: Option<String>,
    },
}

fn s(v: &Value) -> String {
    v.as_str().map(str::to_string).unwrap_or_else(|| if v.is_null() { String::new() } else { v.to_string() })
}

fn short(id: &str) -> &str {
    &id[id.len().saturating_sub(8)..]
}

fn one_line(text: &str, max: usize) -> String {
    let t: String = text.split_whitespace().collect::<Vec<_>>().join(" ");
    if t.chars().count() > max { format!("{}…", t.chars().take(max.saturating_sub(1)).collect::<String>()) } else { t }
}

pub async fn run(c: &Client, cmd: FeedbackCmd, json_out: bool) -> anyhow::Result<()> {
    match cmd {
        FeedbackCmd::Reply(command) => lifeos::run(c, lifeos::Command::Feedback(command), json_out).await,
        FeedbackCmd::Send { message, page, images } => {
            let message = message.join(" ");
            if message.trim().is_empty() {
                return Err(output::usage("write a message"));
            }
            if images.len() > 6 {
                return Err(output::usage("attach at most 6 pictures"));
            }
            let mut ids = Vec::new();
            for path in &images {
                let f = crate::files::upload_for_chat(c, path).await.with_context(|| format!("uploading {}", path.display()))?;
                if s(&f["kind"]) != "image" {
                    anyhow::bail!("{} is not a picture the server recognises (png, jpeg, gif or webp)", path.display());
                }
                ids.push(f["id"].clone());
            }
            let body = json!({
                "message": message,
                "page": page.unwrap_or_default(),
                "client": "cli",
                "app_version": concat!("cli-", env!("CARGO_PKG_VERSION")),
                "image_ids": ids,
            });
            let v = c.post("/v1/feedback", &body).await?;
            output::done_or_json(&v, format!("Sent feedback {} to the admins.", short(&s(&v["id"]))));
            Ok(())
        }
        FeedbackCmd::Mine { limit } => {
            let v = c.get(&format!("/v1/feedback/mine?limit={limit}")).await?;
            if json_out {
                output::print_json(&v);
                return Ok(());
            }
            let rows = v["data"].as_array().cloned().unwrap_or_default();
            if rows.is_empty() {
                println!("No feedback sent yet.");
                return Ok(());
            }
            for f in &rows {
                println!("{}  {}  {}  {}", short(&s(&f["id"])), s(&f["status"]), output::cell(&f["created_at"]), visible(&s(&f["page"])));
                println!("  {}", visible(&one_line(&s(&f["message"]), 200)));
                if !s(&f["admin_note"]).is_empty() {
                    println!("  Admin: {}", visible(&one_line(&s(&f["admin_note"]), 200)));
                }
            }
            Ok(())
        }
    }
}

pub async fn run_admin(c: &Client, cmd: AdminFeedbackCmd, json_out: bool) -> anyhow::Result<()> {
    match cmd {
        AdminFeedbackCmd::List { status, limit, full, save_images } => {
            let v = c.get(&format!("/v1/admin/feedback?status={status}&limit={limit}")).await?;
            let rows = v["data"].as_array().cloned().unwrap_or_default();
            if let Some(dir) = &save_images {
                for f in &rows {
                    save_pictures(c, f, dir).await?;
                }
            }
            if json_out {
                output::print_json(&v);
                return Ok(());
            }
            if rows.is_empty() {
                println!("No feedback{}.", if status == "all" { String::new() } else { format!(" marked {status}") });
                return Ok(());
            }
            if full || save_images.is_some() {
                for (i, f) in rows.iter().enumerate() {
                    if i > 0 {
                        println!("\n{}\n", "-".repeat(60));
                    }
                    print_item(f, save_images.as_deref());
                }
                return Ok(());
            }
            let table: Vec<Vec<String>> = rows
                .iter()
                .map(|f| {
                    vec![
                        short(&s(&f["id"])).to_string(),
                        s(&f["status"]),
                        output::cell(&f["created_at"]),
                        visible(&author(f)),
                        visible(&one_line(&s(&f["page"]), 30)),
                        f["images"].as_array().map_or(0, Vec::len).to_string(),
                        visible(&one_line(&s(&f["message"]), 60)),
                    ]
                })
                .collect();
            output::table(&["ID", "STATUS", "CREATED", "FROM", "PAGE", "PICS", "MESSAGE"], table);
            let counts = &v["counts"];
            eprintln!("new {} · seen {} · resolved {}. Details: burrow admin feedback show ID", s(&counts["new"]), s(&counts["seen"]), s(&counts["resolved"]));
            Ok(())
        }
        AdminFeedbackCmd::Show { id, save_images } => {
            let id = resolve(c, &id).await?;
            let f = c.get(&format!("/v1/admin/feedback/{id}")).await?;
            if let Some(dir) = &save_images {
                save_pictures(c, &f, dir).await?;
            }
            if json_out {
                output::print_json(&f);
            } else {
                print_item(&f, save_images.as_deref());
            }
            Ok(())
        }
        AdminFeedbackCmd::Set { id, status, note } => {
            if status.is_none() && note.is_none() {
                return Err(output::usage("give --status or --note"));
            }
            let id = resolve(c, &id).await?;
            let mut body = json!({});
            if let Some(st) = status {
                body["status"] = json!(st);
            }
            if let Some(n) = note {
                body["admin_note"] = json!(n);
            }
            let v = c.call(Method::PATCH, &format!("/v1/admin/feedback/{id}"), Some(&body)).await?;
            output::done_or_json(&v, format!("Feedback {} is {}.", short(&id.to_string()), s(&v["status"])));
            Ok(())
        }
    }
}

fn author(f: &Value) -> String {
    let (name, email) = (s(&f["author"]["name"]), s(&f["author"]["email"]));
    match (name.is_empty(), email.is_empty()) {
        (false, false) => format!("{name} <{email}>"),
        (false, true) => name,
        _ => email,
    }
}

/// A full id, or a unique prefix or suffix of one among the latest 500 items.
async fn resolve(c: &Client, id: &str) -> anyhow::Result<Uuid> {
    let id = id.trim();
    if let Ok(u) = Uuid::parse_str(id) {
        return Ok(u);
    }
    if id.len() < 4 {
        return Err(output::usage("give at least 4 characters of the feedback id"));
    }
    let v = c.get("/v1/admin/feedback?status=all&limit=500").await?;
    let lower = id.to_ascii_lowercase();
    let hits: Vec<String> = v["data"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|f| s(&f["id"]))
        .filter(|full| full.ends_with(&lower) || full.starts_with(&lower))
        .collect();
    match hits.as_slice() {
        [one] => Ok(Uuid::parse_str(one)?),
        [] => Err(output::not_found(format!("no feedback with id {id}"))),
        _ => Err(output::usage(format!("{id} matches {} items; give more of the id", hits.len()))),
    }
}

/// The file name a picture is saved under: `<short id>-<n>-<safe name>`.
fn picture_file(feedback_id: &str, n: usize, name: &str) -> String {
    let safe: String = name
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_') { c } else { '_' })
        .collect::<String>()
        .trim_matches('.')
        .chars()
        .take(80)
        .collect();
    let safe = if safe.is_empty() { "picture".to_string() } else { safe };
    format!("{}-{}-{}", short(feedback_id), n, safe)
}

async fn save_pictures(c: &Client, f: &Value, dir: &Path) -> anyhow::Result<()> {
    let images = f["images"].as_array().cloned().unwrap_or_default();
    if images.is_empty() {
        return Ok(());
    }
    std::fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
    let fid = s(&f["id"]);
    for (i, img) in images.iter().enumerate() {
        if img["missing"].as_bool() == Some(true) {
            continue;
        }
        let path = dir.join(picture_file(&fid, i + 1, &s(&img["name"])));
        if path.exists() {
            continue; // already saved by an earlier run
        }
        let url = s(&img["url"]);
        anyhow::ensure!(url.starts_with("/v1/admin/feedback/"), "unexpected picture link from the server");
        let bytes = c.download(&url, IMAGE_LIMIT).await?;
        let mut file = std::fs::OpenOptions::new().write(true).create_new(true).open(&path).with_context(|| format!("creating {}", path.display()))?;
        std::io::Write::write_all(&mut file, &bytes)?;
    }
    Ok(())
}

/// Everything a later fix needs, as plain text (user content made terminal-safe).
fn print_item(f: &Value, saved_to: Option<&Path>) {
    let id = s(&f["id"]);
    println!("Feedback {id}  [{}]", s(&f["status"]));
    println!("From:     {}", visible(&author(f)));
    println!("When:     {}", s(&f["created_at"]));
    let mut client = vec![s(&f["client"]), s(&f["app_version"])];
    if let (Some(w), Some(h)) = (f["viewport"]["width"].as_f64(), f["viewport"]["height"].as_f64()) {
        client.push(format!("{w}×{h}"));
    }
    println!("Client:   {}", visible(&client.into_iter().filter(|x| !x.is_empty()).collect::<Vec<_>>().join(" · ")));
    if !s(&f["page"]).is_empty() {
        println!("Page:     {}", visible(&s(&f["page"])));
    }
    println!("Message:");
    for line in s(&f["message"]).lines() {
        println!("  {}", visible(line));
    }
    let sec = &f["section"];
    if sec.is_object() {
        println!("Section:  {}", visible(&s(&sec["selector"])));
        if !s(&sec["text"]).is_empty() {
            println!("  Text:   {}", visible(&one_line(&s(&sec["text"]), 400)));
        }
        let r = &sec["rect"];
        if r.is_object() {
            let n = |k: &str| r[k].as_f64().unwrap_or(0.0).round();
            println!("  Rect:   {}×{} at {},{}", n("width"), n("height"), n("x"), n("y"));
        }
        if !s(&sec["html"]).is_empty() {
            println!("  HTML:   {}", visible(&s(&sec["html"])));
        }
    }
    let images = f["images"].as_array().cloned().unwrap_or_default();
    if !images.is_empty() {
        println!("Pictures: {}", images.len());
        for (i, img) in images.iter().enumerate() {
            let name = s(&img["name"]);
            let mut line = format!("  {}. {} ({}, {} bytes)", i + 1, visible(&name), s(&img["mime"]), s(&img["size_bytes"]));
            if img["missing"].as_bool() == Some(true) {
                line = format!("  {}. (deleted by its author)", i + 1);
            } else if let Some(dir) = saved_to {
                line.push_str(&format!("  saved: {}", dir.join(picture_file(&id, i + 1, &name)).display()));
            } else {
                line.push_str("  (save with --save-images DIR)");
            }
            println!("{line}");
        }
    }
    if !s(&f["admin_note"]).is_empty() {
        println!("Note:     {}", visible(&s(&f["admin_note"])));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::Parser;

    #[derive(Parser)]
    struct User {
        #[command(subcommand)]
        cmd: FeedbackCmd,
    }
    #[derive(Parser)]
    struct Admin {
        #[command(subcommand)]
        cmd: AdminFeedbackCmd,
    }

    #[test]
    fn feedback_send_and_mine_parse_next_to_reply_ratings() {
        match User::try_parse_from(["x", "send", "the", "button", "--page", "/#/chats", "--image", "a.png", "--image", "b.png"]).unwrap().cmd {
            FeedbackCmd::Send { message, page, images } => {
                assert_eq!(message.join(" "), "the button");
                assert_eq!(page.as_deref(), Some("/#/chats"));
                assert_eq!(images.len(), 2);
            }
            _ => panic!("expected send"),
        }
        assert!(matches!(User::try_parse_from(["x", "mine"]).unwrap().cmd, FeedbackCmd::Mine { limit: 50 }));
        assert!(User::try_parse_from(["x", "send"]).is_err(), "a message is required");
        // The older reply-rating commands still parse under the same noun.
        assert!(matches!(User::try_parse_from(["x", "list"]).unwrap().cmd, FeedbackCmd::Reply(_)));
        assert!(matches!(User::try_parse_from(["x", "add", "m1", "--rating", "-1"]).unwrap().cmd, FeedbackCmd::Reply(_)));
    }

    #[test]
    fn feedback_admin_commands_parse() {
        match Admin::try_parse_from(["x", "list", "--status", "new"]).unwrap().cmd {
            AdminFeedbackCmd::List { status, limit, full, save_images } => {
                assert_eq!((status.as_str(), limit, full, save_images), ("new", 100, false, None));
            }
            _ => panic!("expected list"),
        }
        assert!(Admin::try_parse_from(["x", "list", "--status", "done"]).is_err());
        match Admin::try_parse_from(["x", "show", "1234abcd", "--save-images", "shots"]).unwrap().cmd {
            AdminFeedbackCmd::Show { id, save_images } => assert_eq!((id.as_str(), save_images), ("1234abcd", Some(PathBuf::from("shots")))),
            _ => panic!("expected show"),
        }
        match Admin::try_parse_from(["x", "set", "1234abcd", "--status", "resolved", "--note", "fixed"]).unwrap().cmd {
            AdminFeedbackCmd::Set { status, note, .. } => assert_eq!((status.as_deref(), note.as_deref()), (Some("resolved"), Some("fixed"))),
            _ => panic!("expected set"),
        }
        assert!(Admin::try_parse_from(["x", "set", "1234abcd", "--status", "closed"]).is_err());
    }

    #[test]
    fn feedback_picture_names_are_safe() {
        let id = "01a2414d-2af9-72a5-9956-3dc3371f830a";
        assert_eq!(picture_file(id, 1, "shot.png"), "371f830a-1-shot.png");
        assert_eq!(picture_file(id, 2, "../../etc/passwd"), "371f830a-2-_.._etc_passwd");
        assert_eq!(picture_file(id, 3, ""), "371f830a-3-picture");
        assert_eq!(picture_file(id, 4, "my shot (1).png"), "371f830a-4-my_shot__1_.png");
    }

    #[test]
    fn feedback_one_line_collapses_and_clips() {
        assert_eq!(one_line("  a\n\nb  ", 10), "a b");
        assert_eq!(one_line("abcdefghij", 5), "abcd…");
    }
}
