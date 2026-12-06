//! `burrow whatsapp …`: link a WhatsApp number to your account (WhatsApp's
//! linked-device feature, like WhatsApp Web), verify your personal number,
//! choose which notifications go there, send a test, unlink.

use std::time::{Duration, Instant};

use clap::Subcommand;
use qrcode::{EcLevel, QrCode, render::unicode::Dense1x2};
use reqwest::Method;
use serde_json::{Value, json};

use crate::{client::Client, output, terminal::visible};

const KINDS: [&str; 6] = ["job_result", "job_failed", "notice", "ship_update", "import_ready", "skill_suggestion"];

#[derive(Subcommand)]
pub enum WhatsappCmd {
    /// Link state, linked number, owner numbers and notification settings.
    Status,
    /// Link a WhatsApp number: scan the QR code with WhatsApp (Settings → Linked
    /// devices → Link a device), or use --code to get an 8-character code instead.
    Link {
        /// Link with a code instead of the QR: the WhatsApp number to link, with country code
        #[arg(long, value_name = "PHONE")]
        code: Option<String>,
        /// Start linking and return without waiting (show it with `burrow whatsapp status`)
        #[arg(long)]
        no_wait: bool,
    },
    /// Remove the linked device from WhatsApp and forget it.
    Unlink,
    /// Your personal numbers: only verified ones can give Burrow instructions.
    #[command(subcommand)]
    Owner(OwnerCmd),
    /// Turn notifications and chat replies on WhatsApp on or off.
    Settings {
        /// All notifications on WhatsApp
        #[arg(long, value_parser = on_off)]
        notify: Option<bool>,
        /// Send the reply when a chat you started on WhatsApp finishes
        #[arg(long, value_parser = on_off)]
        replies: Option<bool>,
        /// One kind on or off, e.g. --kind notice=off (repeat). Kinds: job_result,
        /// job_failed, notice, ship_update, import_ready, skill_suggestion
        #[arg(long = "kind", value_name = "KIND=on|off")]
        kinds: Vec<String>,
    },
    /// Send a test message to your verified numbers.
    Test,
    /// A Burrow phone: an Android phone the server runs for your account with
    /// the official WhatsApp app, for registering your dedicated number.
    #[command(subcommand)]
    Phone(PhoneCmd),
}

#[derive(Subcommand)]
pub enum PhoneCmd {
    /// Whether the phone exists, is awake and has WhatsApp installed.
    Status,
    /// Create the phone if needed and wake it; it installs WhatsApp by itself.
    #[command(alias = "wake")]
    Setup,
    /// Put the phone to sleep (Burrow wakes it about weekly).
    Sleep,
    /// Delete the phone and the WhatsApp registration on it.
    Delete {
        #[arg(long)]
        yes: bool,
    },
    /// Save a screenshot of the phone's screen as a PNG (a new file).
    Screen {
        #[arg(long, short)]
        output: std::path::PathBuf,
    },
    /// Tap the screen at X,Y (the phone's pixels; see `screen`).
    Tap { x: u32, y: u32 },
    /// Swipe from X1,Y1 to X2,Y2.
    Swipe { x1: u32, y1: u32, x2: u32, y2: u32 },
    /// Type text (letters, numbers, spaces and + - . @ _ , : /).
    Type { text: String },
    /// Press a key: back, home, enter, delete or app_switch.
    Key {
        #[arg(value_parser = ["back", "home", "enter", "delete", "app_switch"])]
        key: String,
    },
}

#[derive(Subcommand)]
pub enum OwnerCmd {
    /// Add your personal number; Burrow sends it a confirmation code on WhatsApp.
    Add { number: String },
    /// Confirm a number with the code it received (or just reply with the code in WhatsApp).
    Verify {
        /// The number or its id
        number: String,
        code: String,
    },
    /// Send a new code.
    Resend { number: String },
    /// Stop taking instructions from a number.
    #[command(alias = "rm")]
    Remove { number: String },
}

fn on_off(s: &str) -> Result<bool, String> {
    match s.to_ascii_lowercase().as_str() {
        "on" | "true" | "yes" | "1" => Ok(true),
        "off" | "false" | "no" | "0" => Ok(false),
        _ => Err("use on or off".into()),
    }
}

/// `notice=off` → ("notice", false).
fn parse_kind(s: &str) -> anyhow::Result<(String, bool)> {
    let (k, v) = s.split_once('=').ok_or_else(|| output::usage("write --kind KIND=on or KIND=off"))?;
    let k = k.trim().to_ascii_lowercase();
    if !KINDS.contains(&k.as_str()) {
        return Err(output::usage(format!("unknown kind {k:?}; kinds: {}", KINDS.join(", "))));
    }
    Ok((k, on_off(v.trim()).map_err(output::usage)?))
}

fn s(v: &Value) -> String {
    v.as_str().map(str::to_string).unwrap_or_default()
}

/// The QR as text for a terminal (two rows per line), with a quiet zone.
pub fn qr_text(payload: &str) -> String {
    match QrCode::with_error_correction_level(payload.as_bytes(), EcLevel::L) {
        Ok(code) => code.render::<Dense1x2>().dark_color(Dense1x2::Light).light_color(Dense1x2::Dark).quiet_zone(true).build(),
        Err(_) => "(the QR code could not be drawn)".into(),
    }
}

fn digits(s: &str) -> String {
    s.chars().filter(char::is_ascii_digit).collect()
}

/// An owner entry by id, id suffix or number.
fn find_owner<'a>(status: &'a Value, key: &str) -> anyhow::Result<&'a Value> {
    let owners = status["owners"].as_array().map(Vec::as_slice).unwrap_or_default();
    let d = digits(key);
    owners
        .iter()
        .find(|o| {
            let id = s(&o["id"]);
            id == key || (key.len() >= 6 && id.ends_with(key)) || (!d.is_empty() && digits(&s(&o["number"])) == d)
        })
        .ok_or_else(|| output::not_found(format!("no owner number {key:?}; see `burrow whatsapp status`")))
}

fn print_status(v: &Value) {
    if output::json() {
        output::print_json(v);
        return;
    }
    let status = s(&v["status"]);
    let mut pairs = vec![("Status", status.clone())];
    if !v["available"].as_bool().unwrap_or(false) {
        pairs.push(("Note", "this server has no secrets key, so WhatsApp can't be linked".into()));
    }
    if let Some(n) = v["linked_number"].as_str() {
        pairs.push(("Linked number", n.into()));
    }
    if let Some(e) = v["last_error"].as_str().filter(|e| !e.is_empty()) {
        pairs.push(("Last problem", e.into()));
    }
    let owners: Vec<String> = v["owners"]
        .as_array()
        .map(|a| {
            a.iter()
                .map(|o| format!("{} ({})  id {}", s(&o["number"]), if o["verified"] == json!(true) { "verified" } else { "waiting for code" }, s(&o["id"])))
                .collect()
        })
        .unwrap_or_default();
    pairs.push(("Owner numbers", if owners.is_empty() { "none".into() } else { owners.join("\n") }));
    let st = &v["settings"];
    let kinds: Vec<String> = KINDS.iter().map(|k| format!("{k} {}", if st["kinds"][k] == json!(false) { "off" } else { "on" })).collect();
    pairs.push(("Notifications", if st["notify"] == json!(false) { "off".into() } else { format!("on: {}", kinds.join(", ")) }));
    pairs.push(("Chat replies", if st["replies"] == json!(false) { "off".into() } else { "on".into() }));
    if let Some(t) = v["current_chat"]["title"].as_str() {
        pairs.push(("Current chat", t.into()));
    }
    output::kv_pairs(&pairs);
}

pub async fn run(c: &Client, cmd: WhatsappCmd) -> anyhow::Result<()> {
    match cmd {
        WhatsappCmd::Status => {
            print_status(&c.get("/v1/whatsapp").await?);
            Ok(())
        }
        WhatsappCmd::Link { code, no_wait } => {
            let body = match &code {
                Some(p) => json!({ "phone": p }),
                None => json!({}),
            };
            let v = c.post("/v1/whatsapp/link", &body).await?;
            if no_wait || output::json() {
                print_status(&v);
                return Ok(());
            }
            wait_for_link(c, v, code.is_some()).await
        }
        WhatsappCmd::Unlink => {
            let v = c.post("/v1/whatsapp/unlink", &json!({})).await?;
            output::done_or_json(&v, "Unlinked. The device is removed from WhatsApp and Burrow forgot it.");
            Ok(())
        }
        WhatsappCmd::Owner(OwnerCmd::Add { number }) => {
            let v = c.post("/v1/whatsapp/owners", &json!({ "number": number })).await?;
            output::done_or_json(
                &v,
                format!("Sent a code to {} on WhatsApp. Reply there with it, or run `burrow whatsapp owner verify {} CODE`.", s(&v["number"]), s(&v["number"])),
            );
            Ok(())
        }
        WhatsappCmd::Owner(OwnerCmd::Verify { number, code }) => {
            let st = c.get("/v1/whatsapp").await?;
            let o = find_owner(&st, &number)?;
            let v = c.post(&format!("/v1/whatsapp/owners/{}/verify", s(&o["id"])), &json!({ "code": code })).await?;
            output::done_or_json(&v, format!("{} is verified. Send /help to Burrow on WhatsApp to see what you can do.", s(&o["number"])));
            Ok(())
        }
        WhatsappCmd::Owner(OwnerCmd::Resend { number }) => {
            let st = c.get("/v1/whatsapp").await?;
            let o = find_owner(&st, &number)?;
            c.post(&format!("/v1/whatsapp/owners/{}/resend", s(&o["id"])), &json!({})).await?;
            output::done(format!("Sent a new code to {}.", s(&o["number"])));
            Ok(())
        }
        WhatsappCmd::Owner(OwnerCmd::Remove { number }) => {
            let st = c.get("/v1/whatsapp").await?;
            let o = find_owner(&st, &number)?;
            c.delete(&format!("/v1/whatsapp/owners/{}", s(&o["id"])), None).await?;
            output::done(format!("{} can no longer give Burrow instructions.", s(&o["number"])));
            Ok(())
        }
        WhatsappCmd::Settings { notify, replies, kinds } => {
            let mut body = serde_json::Map::new();
            if let Some(n) = notify {
                body.insert("notify".into(), json!(n));
            }
            if let Some(r) = replies {
                body.insert("replies".into(), json!(r));
            }
            if !kinds.is_empty() {
                let mut k = serde_json::Map::new();
                for item in &kinds {
                    let (name, on) = parse_kind(item)?;
                    k.insert(name, json!(on));
                }
                body.insert("kinds".into(), Value::Object(k));
            }
            let v = if body.is_empty() {
                c.get("/v1/whatsapp").await?
            } else {
                c.call(Method::PATCH, "/v1/whatsapp/settings", Some(&Value::Object(body))).await?
            };
            print_status(&v);
            Ok(())
        }
        WhatsappCmd::Phone(cmd) => phone(c, cmd).await,
        WhatsappCmd::Test => {
            let v = c.post("/v1/whatsapp/test", &json!({})).await?;
            output::done_or_json(&v, format!("Sent a test message to {} number(s).", v["sent"]));
            Ok(())
        }
    }
}

fn phone_line(p: &Value) -> String {
    if p.is_null() {
        return "No phone yet. Run `burrow whatsapp phone setup`.".into();
    }
    if let Some(e) = p["error"].as_str() {
        return format!("The phone had a problem: {e}");
    }
    if p["state"] != "running" {
        return "Asleep. Burrow wakes it about once a week so WhatsApp keeps working.".into();
    }
    if p["booted"] != true || p["preparing"] == true {
        return "Starting the phone and installing WhatsApp (a minute or two).".into();
    }
    if p["whatsapp_installed"] != true {
        return "WhatsApp isn't installed yet.".into();
    }
    format!("Awake, screen {}x{}. Use `screen`, `tap`, `type` and `key` to set up WhatsApp.", p["width"], p["height"])
}

async fn phone(c: &Client, cmd: PhoneCmd) -> anyhow::Result<()> {
    let input = |body: Value| async move { c.post("/v1/whatsapp/phone/input", &body).await.map(|_| ()) };
    match cmd {
        PhoneCmd::Status => {
            let v = c.get("/v1/whatsapp/phone").await?;
            if v["available"] != true {
                output::done_or_json(&v, "This server doesn't run Burrow phones.");
            } else {
                output::done_or_json(&v, phone_line(&v["phone"]));
            }
        }
        PhoneCmd::Setup => {
            let v = c.post("/v1/whatsapp/phone", &json!({})).await?;
            output::done_or_json(&v, phone_line(&v["phone"]));
        }
        PhoneCmd::Sleep => {
            c.post("/v1/whatsapp/phone/stop", &json!({})).await?;
            output::done("The phone is asleep.");
        }
        PhoneCmd::Delete { yes } => {
            crate::chats::confirm(yes, "Delete the phone and the WhatsApp registration on it?")?;
            c.delete("/v1/whatsapp/phone", None).await?;
            output::done("Phone deleted.");
        }
        PhoneCmd::Screen { output: path } => {
            let bytes = c.get_raw("/v1/whatsapp/phone/screen").await?.bytes().await?;
            use std::io::Write;
            let mut file = std::fs::OpenOptions::new().write(true).create_new(true).open(&path)?;
            file.write_all(&bytes)?;
            output::done(format!("Saved the screen to {}.", path.display()));
        }
        PhoneCmd::Tap { x, y } => input(json!({ "kind": "tap", "x": x, "y": y })).await?,
        PhoneCmd::Swipe { x1, y1, x2, y2 } => input(json!({ "kind": "swipe", "x1": x1, "y1": y1, "x2": x2, "y2": y2 })).await?,
        PhoneCmd::Type { text } => input(json!({ "kind": "text", "text": text })).await?,
        PhoneCmd::Key { key } => input(json!({ "kind": "key", "key": key })).await?,
    }
    Ok(())
}

async fn wait_for_link(c: &Client, mut v: Value, by_code: bool) -> anyhow::Result<()> {
    let deadline = Instant::now() + Duration::from_secs(5 * 60);
    let (mut shown_qr, mut shown_code) = (String::new(), String::new());
    eprintln!("Waiting for WhatsApp… (Ctrl-C stops waiting; linking goes on for a few minutes)");
    loop {
        match s(&v["status"]).as_str() {
            "connected" => {
                output::done(format!(
                    "Linked {}. Next: `burrow whatsapp owner add +<your personal number>` so Burrow knows who may give it instructions.",
                    s(&v["linked_number"])
                ));
                return Ok(());
            }
            "pairing" => {}
            other => {
                let why = v["last_error"].as_str().unwrap_or("linking stopped");
                anyhow::bail!("not linked ({other}): {}", visible(why));
            }
        }
        let p = &v["pairing"];
        if let Some(code) = p["code"].as_str().filter(|c| *c != shown_code) {
            shown_code = code.to_string();
            println!(
                "\nOn the phone with that number: WhatsApp → Settings → Linked devices → Link a device → Link with phone number instead, and enter:\n\n    {}\n",
                visible(code)
            );
        }
        if !by_code && let Some(qr) = p["qr"].as_str().filter(|q| *q != shown_qr) {
            shown_qr = qr.to_string();
            println!("\nScan with WhatsApp → Settings → Linked devices → Link a device:\n\n{}", qr_text(qr));
        }
        if Instant::now() > deadline {
            anyhow::bail!("linking timed out; run `burrow whatsapp link` again");
        }
        tokio::time::sleep(Duration::from_secs(2)).await;
        v = c.get("/v1/whatsapp").await?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use clap::Parser;

    #[derive(Parser)]
    struct Cli {
        #[command(subcommand)]
        cmd: WhatsappCmd,
    }

    #[test]
    fn whatsapp_commands_parse() {
        assert!(matches!(Cli::try_parse_from(["x", "status"]).unwrap().cmd, WhatsappCmd::Status));
        match Cli::try_parse_from(["x", "link", "--code", "+965 5000 0001"]).unwrap().cmd {
            WhatsappCmd::Link { code, no_wait } => {
                assert_eq!(code.as_deref(), Some("+965 5000 0001"));
                assert!(!no_wait);
            }
            _ => panic!("expected link"),
        }
        assert!(matches!(Cli::try_parse_from(["x", "link"]).unwrap().cmd, WhatsappCmd::Link { code: None, .. }));
        assert!(matches!(Cli::try_parse_from(["x", "owner", "add", "+96550000002"]).unwrap().cmd, WhatsappCmd::Owner(OwnerCmd::Add { .. })));
        assert!(matches!(Cli::try_parse_from(["x", "owner", "verify", "+96550000002", "123456"]).unwrap().cmd, WhatsappCmd::Owner(OwnerCmd::Verify { .. })));
        assert!(matches!(Cli::try_parse_from(["x", "owner", "rm", "abc"]).unwrap().cmd, WhatsappCmd::Owner(OwnerCmd::Remove { .. })));
        match Cli::try_parse_from(["x", "settings", "--notify", "off", "--kind", "notice=off", "--kind", "job_result=on"]).unwrap().cmd {
            WhatsappCmd::Settings { notify, replies, kinds } => {
                assert_eq!(notify, Some(false));
                assert_eq!(replies, None);
                assert_eq!(kinds.len(), 2);
            }
            _ => panic!("expected settings"),
        }
        assert!(Cli::try_parse_from(["x", "settings", "--notify", "maybe"]).is_err());
        assert_eq!(parse_kind("notice=off").unwrap(), ("notice".into(), false));
        assert_eq!(parse_kind("JOB_FAILED=on").unwrap(), ("job_failed".into(), true));
        assert!(parse_kind("spam=on").is_err());
        assert!(parse_kind("notice").is_err());
    }

    #[test]
    fn owners_are_found_by_id_suffix_or_number() {
        let st = json!({ "owners": [
            { "id": "0190aaaa-0000-7000-8000-000000000001", "number": "+96550000002", "verified": true },
            { "id": "0190aaaa-0000-7000-8000-000000000002", "number": "+96550000003", "verified": false },
        ] });
        assert_eq!(s(&find_owner(&st, "+965 5000 0003").unwrap()["number"]), "+96550000003");
        assert_eq!(s(&find_owner(&st, "000000000001").unwrap()["number"]), "+96550000002");
        assert_eq!(s(&find_owner(&st, "0190aaaa-0000-7000-8000-000000000002").unwrap()["number"]), "+96550000003");
        assert!(find_owner(&st, "+96550000009").is_err());
    }

    #[test]
    fn qr_renders_in_the_terminal() {
        let t = qr_text("2@abc,def,ghi,1");
        assert!(t.lines().count() > 10);
        assert!(t.contains('█') || t.contains('▀') || t.contains('▄'));
    }

    /// The web QR encoder (web/qr.js) is checked against these matrices; this
    /// test proves they are what the `qrcode` crate makes for the same input,
    /// version, level and mask. `UPDATE_QR_FIXTURE=1` rewrites the file.
    #[test]
    fn qr_fixture_matches_the_qrcode_crate() {
        use qrcode::{bits::Bits, canvas::{Canvas, MaskPattern}, ec::construct_codewords, types::Version};
        let masks = [
            MaskPattern::Checkerboard,
            MaskPattern::HorizontalLines,
            MaskPattern::VerticalLines,
            MaskPattern::DiagonalLines,
            MaskPattern::LargeCheckerboard,
            MaskPattern::Fields,
            MaskPattern::Diamonds,
            MaskPattern::Meadow,
        ];
        let long = format!("2@{},{},{},1", "A1b2C3d4".repeat(12), "x/y+z=".repeat(7), "Q".repeat(44));
        let cases: Vec<(String, i16, &str, usize)> = vec![
            ("hello".into(), 1, "L", 0),
            ("Burrow on WhatsApp".into(), 2, "M", 3),
            ("https://example.com/burrow?link=1".into(), 3, "L", 5),
            ("مرحبا بك في Burrow".into(), 4, "M", 6),
            (long.clone(), 9, "L", 2),
            (long.clone(), 10, "L", 7),
            (long.clone(), 12, "M", 4),
            (long, 14, "M", 1),
        ];
        let mut out = Vec::new();
        for (text, ver, ecl, mask) in cases {
            let ec = if ecl == "L" { EcLevel::L } else { EcLevel::M };
            let version = Version::Normal(ver);
            let mut bits = Bits::new(version);
            bits.push_byte_data(text.as_bytes()).unwrap();
            bits.push_terminator(ec).unwrap();
            let (data, ecc) = construct_codewords(&bits.into_bytes(), version, ec).unwrap();
            let mut canvas = Canvas::new(version, ec);
            canvas.draw_all_functional_patterns();
            canvas.draw_data(&data, &ecc);
            canvas.apply_mask(masks[mask]);
            let width = (ver * 4 + 17) as usize;
            let bools: Vec<bool> = canvas.into_colors().into_iter().map(|c| c == qrcode::Color::Dark).collect();
            let rows: Vec<String> = (0..width).map(|y| (0..width).map(|x| if bools[y * width + x] { '1' } else { '0' }).collect()).collect();
            out.push(json!({ "text": text, "version": ver, "ecl": ecl, "mask": mask, "rows": rows }));
        }
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/web/fixtures/qr-crate.json");
        let want = serde_json::to_string_pretty(&out).unwrap() + "\n";
        if std::env::var_os("UPDATE_QR_FIXTURE").is_some() {
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, &want).unwrap();
        }
        let have = std::fs::read_to_string(&path).expect("tests/web/fixtures/qr-crate.json (run with UPDATE_QR_FIXTURE=1)");
        assert_eq!(have.replace("\r\n", "\n"), want, "the fixture no longer matches the qrcode crate");
    }
}
