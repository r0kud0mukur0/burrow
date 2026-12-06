//! Cloud API connections (`burrow api`), roles (`burrow roles`) and the admin
//! switch for cloud APIs (`burrow admin cloud-apis`).
//!
//! API keys are read from a hidden prompt or from stdin (`--key-stdin`), never
//! from the command line, so they stay out of shell history. The server never
//! returns a key; only its last characters (`key_hint`) are shown.

use std::io::{IsTerminal, Read};

use clap::Subcommand;
use reqwest::Method;
use serde_json::{Value, json};

use crate::client::Client;
use crate::output;
use crate::resolve::{self, Source};
use crate::{chats, s};

pub const SERVICES: [&str; 6] = ["openrouter", "openai", "anthropic", "google", "groq", "custom"];

#[derive(Subcommand)]
pub enum ApiCmd {
    /// List your API connections, their key hints and kept models.
    #[command(alias = "ls")]
    List,
    /// Connect a cloud API with your own key (asked hidden, or --key-stdin).
    Add {
        /// Which service: openrouter, openai, anthropic, google, groq or custom (any OpenAI-compatible API)
        #[arg(long, value_parser = SERVICES)]
        service: String,
        /// Name shown in pickers (default: the service's name)
        #[arg(long)]
        name: Option<String>,
        /// Base URL, e.g. https://api.example.com/v1 (required for custom)
        #[arg(long, required_if_eq("service", "custom"))]
        url: Option<String>,
        /// Read the API key from stdin instead of asking
        #[arg(long)]
        key_stdin: bool,
        /// Model to keep right away (repeat); see `burrow api models` afterwards
        #[arg(long = "keep", value_name = "MODEL")]
        keep: Vec<String>,
    },
    /// List the models the service offers (* = kept).
    Models {
        /// Connection slug, name or id
        connection: String,
        /// Only models whose id contains this text (case-insensitive)
        #[arg(short, long)]
        search: Option<String>,
    },
    /// Choose models to keep; kept models appear in pickers as api:<slug>/<model>.
    Keep {
        /// Connection slug, name or id
        connection: String,
        /// Model ids as `burrow api models` lists them
        #[arg(required = true, num_args = 1..)]
        models: Vec<String>,
        /// Keep only these models (default: add them to the ones already kept)
        #[arg(long)]
        replace: bool,
    },
    /// Rename a connection (its slug stays the same).
    Rename {
        /// Connection slug, name or id
        connection: String,
        /// New name
        #[arg(required = true, num_args = 1..)]
        name: Vec<String>,
    },
    /// Replace a connection's API key (asked hidden, or --key-stdin).
    Key {
        /// Connection slug, name or id
        connection: String,
        /// Read the API key from stdin instead of asking
        #[arg(long)]
        key_stdin: bool,
    },
    /// Delete a connection and its key.
    #[command(alias = "delete")]
    Rm {
        /// Connection slug, name or id
        connection: String,
        #[arg(long)]
        yes: bool,
    },
}

#[derive(Subcommand)]
pub enum RolesCmd {
    /// List your roles (the starting set is created on first use).
    #[command(alias = "ls")]
    List,
    /// Create a role you can call as @name in a message or in your instructions.
    Add {
        /// Lowercase name: letters, digits, - or _ (used as @name)
        name: String,
        #[command(flatten)]
        fields: RoleFields,
    },
    /// Change a role; options you leave out stay as they are.
    Edit {
        /// Role name or id
        role: String,
        /// New name
        #[arg(long)]
        rename: Option<String>,
        #[command(flatten)]
        fields: RoleFields,
    },
    /// Delete a role.
    #[command(alias = "delete")]
    Rm {
        /// Role name or id
        role: String,
        #[arg(long)]
        yes: bool,
    },
}

#[derive(clap::Args, Debug, Default)]
pub struct RoleFields {
    /// Model to answer, in order (repeat, 1-4; the first answers, the rest are backups).
    /// Forms: local, an id from `burrow model list`, claude[:model][@effort], codex[:model][@effort], api:<slug>/<model>[@low|medium|high]
    #[arg(long = "model", value_name = "ENTRY")]
    pub models: Vec<String>,
    /// One line on what the role is for (up to 200 characters)
    #[arg(long)]
    pub about: Option<String>,
    /// Instructions for the role (up to 4000 characters; "" clears)
    #[arg(long, conflicts_with = "instructions_file")]
    pub instructions: Option<String>,
    /// Read the instructions from a file (- for stdin)
    #[arg(long, value_name = "PATH")]
    pub instructions_file: Option<std::path::PathBuf>,
    /// consult (gives advice) or work (edits the current project; Claude, Codex or local only)
    #[arg(long, value_parser = ["consult", "work"])]
    pub mode: Option<String>,
}

#[derive(Subcommand)]
pub enum CloudApisCmd {
    /// Show whether people may connect cloud APIs.
    Status,
    /// Let people connect cloud APIs with their own keys.
    On,
    /// Switch cloud APIs off for everyone.
    Off,
}

const CONNECTION: Source<'static> = Source { what: "API connection", path: "/v1/api-connections", list_keys: &["connections"], id_key: "id", name_keys: &["slug", "name"] };

// ---------- helpers (pure, tested) ----------

/// The kept list after `keep`: the new models alone, or appended to the current ones.
fn merged_models(current: &[String], new: &[String], replace: bool) -> Vec<String> {
    let mut out: Vec<String> = if replace { Vec::new() } else { current.to_vec() };
    for m in new.iter().map(|m| m.trim()).filter(|m| !m.is_empty()) {
        if !out.iter().any(|x| x == m) {
            out.push(m.to_string());
        }
    }
    out
}

/// Case-insensitive substring filter over model ids.
fn filter_models<'a>(models: &'a [String], search: Option<&str>) -> Vec<&'a String> {
    let needle = search.map(|s| s.trim().to_lowercase()).filter(|s| !s.is_empty());
    models.iter().filter(|m| needle.as_ref().is_none_or(|n| m.to_lowercase().contains(n))).collect()
}

fn strings(v: &Value) -> Vec<String> {
    v.as_array().into_iter().flatten().filter_map(|x| x.as_str().map(str::to_string)).collect()
}

/// A role by full id or by name (case-insensitive, optional leading @). Exact
/// matches only: role names are short, and a prefix could hit the wrong one.
fn pick_role<'a>(roles: &'a [Value], input: &str) -> anyhow::Result<&'a Value> {
    let input = input.trim();
    let name = input.trim_start_matches('@').to_lowercase();
    roles.iter().find(|r| r["id"].as_str() == Some(input) || r["name"].as_str().is_some_and(|n| n.to_lowercase() == name)).ok_or_else(|| {
        let names: Vec<String> = roles.iter().map(|r| s(&r["name"])).collect();
        output::not_found(format!("no role called {input} (you have: {})", if names.is_empty() { "none".into() } else { names.join(", ") }))
    })
}

fn check_model_count(models: &[String]) -> anyhow::Result<()> {
    if models.len() > 4 {
        return Err(output::usage("give at most 4 --model entries (the first answers, the rest are backups)"));
    }
    if models.iter().any(|m| m.trim().is_empty()) {
        return Err(output::usage("--model must not be empty"));
    }
    Ok(())
}

/// The role body from the flags; `None` fields are left out (kept on edit).
fn role_body(fields: &RoleFields, instructions: Option<String>) -> anyhow::Result<Value> {
    check_model_count(&fields.models)?;
    let mut b = json!({});
    if !fields.models.is_empty() {
        b["models"] = json!(fields.models.iter().map(|m| m.trim()).collect::<Vec<_>>());
    }
    if let Some(a) = &fields.about {
        b["description"] = json!(a);
    }
    if let Some(i) = instructions {
        b["instructions"] = json!(i);
    }
    if let Some(m) = &fields.mode {
        b["mode"] = json!(m);
    }
    Ok(b)
}

fn read_instructions(fields: &RoleFields) -> anyhow::Result<Option<String>> {
    if let Some(t) = &fields.instructions {
        return Ok(Some(t.clone()));
    }
    let Some(path) = &fields.instructions_file else { return Ok(None) };
    let mut text = String::new();
    if path.as_os_str() == "-" {
        std::io::stdin().take(64 * 1024).read_to_string(&mut text)?;
    } else {
        let f = std::fs::File::open(path).map_err(|e| output::usage(format!("can't read {}: {e}", path.display())))?;
        f.take(64 * 1024).read_to_string(&mut text)?;
    }
    Ok(Some(text.trim().to_string()))
}

/// The API key, from stdin or a hidden prompt. Never from an argument.
fn read_key(from_stdin: bool, label: &str) -> anyhow::Result<String> {
    let key = if from_stdin {
        let mut v = String::new();
        std::io::stdin().take(4096).read_to_string(&mut v)?;
        v
    } else if std::io::stdin().is_terminal() {
        rpassword::prompt_password(format!("API key for {label} (hidden): "))?
    } else {
        return Err(output::usage("pass --key-stdin to read the API key from a pipe"));
    };
    let key = key.trim().to_string();
    if key.is_empty() {
        return Err(output::usage("the API key is empty"));
    }
    Ok(key)
}

fn warn(v: &Value) {
    if output::json() {
        return;
    }
    for w in v["warnings"].as_array().into_iter().flatten() {
        eprintln!("Warning: {}", crate::terminal::visible(&s(w)));
    }
}

fn segment(id: &str) -> String {
    crate::urlencode(id)
}

/// Find a connection (slug, name, id or unique prefix) and return it.
async fn find_conn(c: &Client, input: &str) -> anyhow::Result<Value> {
    let v = c.get(CONNECTION.path).await?;
    let list: Vec<&Value> = v["connections"].as_array().into_iter().flatten().collect();
    let id = resolve::pick(&list, &CONNECTION, input)?;
    list.into_iter().find(|x| x["id"].as_str() == Some(id.as_str())).cloned().ok_or_else(|| output::not_found(format!("no API connection matches {input}")))
}

fn conn_line(v: &Value) -> String {
    format!("{} ({}, key {})", s(&v["name"]), s(&v["slug"]), s(&v["key_hint"]))
}

// ---------- api ----------

pub async fn api(c: &Client, cmd: ApiCmd) -> anyhow::Result<()> {
    let json_out = output::json();
    match cmd {
        ApiCmd::List => {
            let v = c.get(CONNECTION.path).await?;
            if json_out {
                output::print_json(&v);
                return Ok(());
            }
            if v["enabled"] == json!(false) {
                eprintln!("Cloud APIs are switched off on this server (an admin can turn them on).");
            } else if v["keys_supported"] == json!(false) {
                eprintln!("This server can't store API keys yet (no secrets key is set up).");
            }
            let rows: Vec<Vec<String>> = v["connections"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|x| {
                    let models = strings(&x["models"]);
                    let kept = if models.is_empty() { "(none kept)".to_string() } else { output::truncate(&models.join(", "), 50) };
                    vec![s(&x["slug"]), s(&x["name"]), s(&x["preset"]), s(&x["base_url"]), s(&x["key_hint"]), kept]
                })
                .collect();
            if rows.is_empty() {
                output::done("No API connections yet. Add one: burrow api add --service openrouter");
                return Ok(());
            }
            output::table(&["SLUG", "NAME", "SERVICE", "URL", "KEY", "MODELS"], rows);
            Ok(())
        }
        ApiCmd::Add { service, name, url, key_stdin, keep } => {
            let label = name.clone().unwrap_or_else(|| service.clone());
            let key = read_key(key_stdin, &label)?;
            let mut body = json!({ "preset": service, "api_key": key });
            if let Some(n) = name {
                body["name"] = json!(n);
            }
            if let Some(u) = url {
                body["base_url"] = json!(u);
            }
            if !keep.is_empty() {
                body["models"] = json!(merged_models(&[], &keep, true));
            }
            let v = c.post(CONNECTION.path, &body).await?;
            output::done_or_json(&v, format!("Connected {}. Choose models: burrow api models {} --search <text>", conn_line(&v), s(&v["slug"])));
            Ok(())
        }
        ApiCmd::Models { connection, search } => {
            let conn = find_conn(c, &connection).await?;
            let v = c.post(&format!("{}/{}/models", CONNECTION.path, segment(&s(&conn["id"]))), &json!({})).await?;
            let all = strings(&v["models"]);
            let kept = strings(&v["kept"]);
            let shown = filter_models(&all, search.as_deref());
            if json_out {
                output::print_json(&json!({ "models": shown, "kept": kept, "total": all.len() }));
                return Ok(());
            }
            for m in &shown {
                println!("{}{m}", if kept.contains(m) { "* " } else { "  " });
            }
            output::done(format!(
                "{} of {} models{}. Keep some: burrow api keep {} <model>…",
                shown.len(),
                all.len(),
                if kept.is_empty() { String::new() } else { format!(", {} kept (*)", kept.len()) },
                s(&conn["slug"])
            ));
            Ok(())
        }
        ApiCmd::Keep { connection, models, replace } => {
            let conn = find_conn(c, &connection).await?;
            let next = merged_models(&strings(&conn["models"]), &models, replace);
            let v = c.call(Method::PATCH, &format!("{}/{}", CONNECTION.path, segment(&s(&conn["id"]))), Some(&json!({ "models": next }))).await?;
            let slug = s(&v["slug"]);
            let kept = strings(&v["models"]);
            let list = kept.iter().map(|m| format!("api:{slug}/{m}")).collect::<Vec<_>>().join(", ");
            output::done_or_json(&v, format!("Keeping {} model(s) on {slug}: {}", kept.len(), if list.is_empty() { "none".into() } else { list }));
            Ok(())
        }
        ApiCmd::Rename { connection, name } => {
            let conn = find_conn(c, &connection).await?;
            let name = name.join(" ");
            let v = c.call(Method::PATCH, &format!("{}/{}", CONNECTION.path, segment(&s(&conn["id"]))), Some(&json!({ "name": name.trim() }))).await?;
            output::done_or_json(&v, format!("Renamed to {}.", conn_line(&v)));
            Ok(())
        }
        ApiCmd::Key { connection, key_stdin } => {
            let conn = find_conn(c, &connection).await?;
            let key = read_key(key_stdin, &s(&conn["name"]))?;
            let v = c.call(Method::PATCH, &format!("{}/{}", CONNECTION.path, segment(&s(&conn["id"]))), Some(&json!({ "api_key": key }))).await?;
            output::done_or_json(&v, format!("Replaced the key for {}.", conn_line(&v)));
            Ok(())
        }
        ApiCmd::Rm { connection, yes } => {
            let conn = find_conn(c, &connection).await?;
            chats::confirm(yes, &format!("Delete API connection {} and its key?", s(&conn["name"])))?;
            let v = c.delete(&format!("{}/{}", CONNECTION.path, segment(&s(&conn["id"]))), None).await?;
            warn(&v);
            output::done_or_json(&v, format!("Deleted {}.", s(&conn["name"])));
            Ok(())
        }
    }
}

// ---------- roles ----------

async fn find_role(c: &Client, input: &str) -> anyhow::Result<Value> {
    let v = c.get("/v1/roles").await?;
    let roles = v["roles"].as_array().cloned().unwrap_or_default();
    pick_role(&roles, input).cloned()
}

fn role_summary(r: &Value) -> String {
    format!("@{} ({}): {}", s(&r["name"]), s(&r["mode"]), strings(&r["models"]).join(" → "))
}

pub async fn roles(c: &Client, cmd: RolesCmd) -> anyhow::Result<()> {
    let json_out = output::json();
    match cmd {
        RolesCmd::List => {
            let v = c.get("/v1/roles").await?;
            if json_out {
                output::print_json(&v);
                return Ok(());
            }
            warn(&v);
            let rows: Vec<Vec<String>> = v["roles"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|r| vec![s(&r["name"]), s(&r["mode"]), strings(&r["models"]).join(" → "), output::truncate(&s(&r["description"]), 60)])
                .collect();
            output::table(&["NAME", "MODE", "MODELS (FIRST ANSWERS)", "FOR"], rows);
            output::done("Call one in a message as @name, or name it in your instructions.");
            Ok(())
        }
        RolesCmd::Add { name, fields } => {
            if fields.models.is_empty() {
                return Err(output::usage("give at least one --model (e.g. --model local)"));
            }
            let mut body = role_body(&fields, read_instructions(&fields)?)?;
            body["name"] = json!(name.trim().trim_start_matches('@').to_lowercase());
            let v = c.post("/v1/roles", &body).await?;
            warn(&v);
            output::done_or_json(&v, format!("Added {}", role_summary(&v["role"])));
            Ok(())
        }
        RolesCmd::Edit { role, rename, fields } => {
            let cur = find_role(c, &role).await?;
            let mut body = role_body(&fields, read_instructions(&fields)?)?;
            if let Some(n) = rename {
                body["name"] = json!(n.trim().trim_start_matches('@').to_lowercase());
            }
            if body.as_object().is_none_or(|o| o.is_empty()) {
                return Err(output::usage("nothing to change: give --model, --about, --instructions, --instructions-file, --mode or --rename"));
            }
            let v = c.call(Method::PATCH, &format!("/v1/roles/{}", segment(&s(&cur["id"]))), Some(&body)).await?;
            warn(&v);
            output::done_or_json(&v, format!("Saved {}", role_summary(&v["role"])));
            Ok(())
        }
        RolesCmd::Rm { role, yes } => {
            let cur = find_role(c, &role).await?;
            chats::confirm(yes, &format!("Delete the {} role?", s(&cur["name"])))?;
            let v = c.delete(&format!("/v1/roles/{}", segment(&s(&cur["id"]))), None).await?;
            warn(&v);
            output::done_or_json(&v, format!("Deleted the {} role.", s(&cur["name"])));
            Ok(())
        }
    }
}

// ---------- admin ----------

pub async fn admin_cloud_apis(c: &Client, cmd: CloudApisCmd) -> anyhow::Result<()> {
    const PATH: &str = "/v1/admin/settings/cloud-apis";
    let v = match cmd {
        CloudApisCmd::Status => c.get(PATH).await?,
        CloudApisCmd::On => c.call(Method::PUT, PATH, Some(&json!({ "enabled": true }))).await?,
        CloudApisCmd::Off => c.call(Method::PUT, PATH, Some(&json!({ "enabled": false }))).await?,
    };
    if output::json() {
        output::print_json(&v);
    } else {
        println!("Cloud APIs: {}", if v["enabled"] == json!(true) { "on (people may connect their own API keys)" } else { "off" });
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::Parser;

    #[derive(Parser)]
    struct Api {
        #[command(subcommand)]
        cmd: ApiCmd,
    }
    #[derive(Parser)]
    struct Roles {
        #[command(subcommand)]
        cmd: RolesCmd,
    }

    #[test]
    fn keep_appends_or_replaces_without_duplicates() {
        let cur = vec!["a".to_string(), "b".to_string()];
        assert_eq!(merged_models(&cur, &["b".into(), " c ".into()], false), vec!["a", "b", "c"]);
        assert_eq!(merged_models(&cur, &["c".into(), "c".into()], true), vec!["c"]);
    }

    #[test]
    fn search_filters_case_insensitively() {
        let all = vec!["openai/gpt-5".to_string(), "anthropic/claude-x".to_string(), "OpenAI/o4".to_string()];
        assert_eq!(filter_models(&all, Some("OPENAI")).len(), 2);
        assert_eq!(filter_models(&all, Some("  ")).len(), 3);
        assert_eq!(filter_models(&all, None).len(), 3);
    }

    #[test]
    fn connection_resolves_by_slug_name_or_id() {
        let list = json!([
            {"id": "0190a1b2-0000-7000-8000-00000000aaaa", "slug": "openrouter", "name": "OpenRouter"},
            {"id": "0190a1b2-0000-7000-8000-00000000bbbb", "slug": "lab-box", "name": "Lab Box"},
        ]);
        let items: Vec<&Value> = list.as_array().unwrap().iter().collect();
        assert_eq!(resolve::pick(&items, &CONNECTION, "lab-box").unwrap(), "0190a1b2-0000-7000-8000-00000000bbbb");
        assert_eq!(resolve::pick(&items, &CONNECTION, "lab box").unwrap(), "0190a1b2-0000-7000-8000-00000000bbbb");
        assert_eq!(resolve::pick(&items, &CONNECTION, "0190a1b2-0000-7000-8000-00000000aaaa").unwrap(), "0190a1b2-0000-7000-8000-00000000aaaa");
        assert!(resolve::pick(&items, &CONNECTION, "nothing").is_err());
    }

    #[test]
    fn roles_match_exact_name_or_id_only() {
        let roles = vec![json!({"id": "r1", "name": "coder"}), json!({"id": "r2", "name": "consultant"})];
        assert_eq!(pick_role(&roles, "@Coder").unwrap()["id"], "r1");
        assert_eq!(pick_role(&roles, "r2").unwrap()["name"], "consultant");
        let e = pick_role(&roles, "co").unwrap_err();
        assert_eq!(output::classify(&e).0, output::EXIT_NOT_FOUND);
    }

    #[test]
    fn add_requires_url_for_custom_and_has_no_key_argument() {
        assert!(Api::try_parse_from(["api", "add", "--service", "custom"]).is_err());
        assert!(Api::try_parse_from(["api", "add", "--service", "custom", "--url", "https://x.test/v1"]).is_ok());
        assert!(Api::try_parse_from(["api", "add", "--service", "openrouter", "--key", "sk-123"]).is_err());
        assert!(Api::try_parse_from(["api", "add", "--service", "nope"]).is_err());
        let Api { cmd: ApiCmd::Keep { models, replace, .. } } = Api::try_parse_from(["api", "keep", "or", "a", "b", "--replace"]).unwrap() else { panic!() };
        assert_eq!(models, vec!["a", "b"]);
        assert!(replace);
    }

    #[test]
    fn role_flags_build_the_body_in_order() {
        let Roles { cmd: RolesCmd::Add { name, fields } } =
            Roles::try_parse_from(["roles", "add", "advisor", "--model", "api:or/x@low", "--model", "local", "--about", "Money", "--mode", "consult"]).unwrap()
        else {
            panic!()
        };
        assert_eq!(name, "advisor");
        let b = role_body(&fields, None).unwrap();
        assert_eq!(b, json!({ "models": ["api:or/x@low", "local"], "description": "Money", "mode": "consult" }));
        assert!(Roles::try_parse_from(["roles", "add", "x", "--model", "local", "--mode", "boss"]).is_err());
        assert!(Roles::try_parse_from(["roles", "edit", "x", "--instructions", "a", "--instructions-file", "f"]).is_err());
        let five = RoleFields { models: vec!["local".into(); 5], ..Default::default() };
        assert!(role_body(&five, None).is_err());
        let empty = role_body(&RoleFields::default(), Some(String::new())).unwrap();
        assert_eq!(empty, json!({ "instructions": "" }));
    }
}
