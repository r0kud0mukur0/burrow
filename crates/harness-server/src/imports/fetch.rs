//! Site adapters: turn a shared link into readable text.
//!
//! Each site has a chain: its official source first, then a public mirror,
//! and when everything fails the import asks the user for a screenshot or the
//! pasted text. Every fetch goes through the SSRF-guarded fetcher in `tools`.
//! The parsers are pure so they can be tested on recorded responses.

use std::{future::Future, pin::Pin};

use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::tools::html_to_text;

pub type BoxFut<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// One HTTP response, after redirects.
#[derive(Debug, Clone)]
pub struct Resp {
    pub status: u16,
    pub ctype: String,
    pub body: Vec<u8>,
    pub url: String,
}

impl Resp {
    pub fn ok(&self) -> bool {
        (200..300).contains(&self.status)
    }
    pub fn text(&self) -> String {
        String::from_utf8_lossy(&self.body).into_owned()
    }
    pub fn json(&self) -> Option<Value> {
        if !self.ok() {
            return None;
        }
        serde_json::from_slice(&self.body).ok()
    }
}

/// How adapters reach the network (a fake in tests).
pub trait Fetcher: Send + Sync {
    fn get<'a>(&'a self, url: &'a str, headers: &'a [(&'static str, String)]) -> BoxFut<'a, anyhow::Result<Resp>>;
}

/// The real network, through `tools::fetch_bytes`.
pub struct Net {
    pub github_token: Option<String>,
}

const MAX_BYTES: usize = 3 * 1024 * 1024;

impl Net {
    pub fn from_env() -> Self {
        Net { github_token: std::env::var("GITHUB_TOKEN").ok().filter(|s| !s.trim().is_empty()) }
    }
}

impl Fetcher for Net {
    fn get<'a>(&'a self, url: &'a str, headers: &'a [(&'static str, String)]) -> BoxFut<'a, anyhow::Result<Resp>> {
        Box::pin(async move {
            let mut h: Vec<(&str, String)> = headers.iter().map(|(k, v)| (*k, v.clone())).collect();
            if url.starts_with("https://api.github.com/") {
                if let Some(t) = &self.github_token {
                    h.push(("authorization", format!("Bearer {t}")));
                }
                h.push(("x-github-api-version", "2022-11-28".into()));
            }
            if !h.iter().any(|(k, _)| k.eq_ignore_ascii_case("user-agent")) {
                h.push(("user-agent", "burrow-import/0.1".into()));
            }
            let f = crate::tools::fetch_bytes(url, MAX_BYTES, &h).await?;
            Ok(Resp { status: f.status.as_u16(), ctype: f.ctype, body: f.body, url: f.url.to_string() })
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Site {
    Github,
    Reddit,
    Youtube,
    X,
    Tiktok,
    Instagram,
    Other,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Need {
    Screenshot,
    PasteText,
}

impl Need {
    pub fn as_str(self) -> &'static str {
        match self {
            Need::Screenshot => "screenshot",
            Need::PasteText => "paste_text",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MediaRef {
    pub url: String,
    /// video | image | audio
    pub kind: String,
}

/// What a post said, and where each part came from.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct Decoded {
    pub title: String,
    pub text: String,
    pub comments: Vec<String>,
    pub media: Vec<MediaRef>,
    /// Outbound links found in the post (they often hold the repo).
    pub links: Vec<String>,
    /// The sources that answered, in order (e.g. "reddit.com", "rxddit.com mirror").
    pub via: Vec<String>,
    pub needs: Option<Need>,
}

impl Decoded {
    fn has_content(&self) -> bool {
        self.text.trim().chars().count() >= 3 || !self.title.trim().is_empty() && self.title.trim() != "Instagram"
    }
    /// Everything the extractor should read.
    pub fn all_text(&self) -> String {
        let mut s = String::new();
        for part in [&self.title, &self.text] {
            if !part.trim().is_empty() {
                s.push_str(part.trim());
                s.push('\n');
            }
        }
        for l in &self.links {
            s.push_str(l);
            s.push('\n');
        }
        for c in &self.comments {
            s.push_str(c.trim());
            s.push('\n');
        }
        s
    }
}

/// Mirror hosts per site. `HARNESS_IMPORT_MIRRORS` overrides them, e.g.
/// `x=api.fxtwitter.com;instagram=ddinstagram.com,kkinstagram.com;reddit=rxddit.com`.
#[derive(Debug, Clone)]
pub struct Mirrors {
    pub x: Vec<String>,
    pub instagram: Vec<String>,
    pub reddit: Vec<String>,
}

impl Default for Mirrors {
    fn default() -> Self {
        Mirrors {
            x: vec!["api.fxtwitter.com".into()],
            instagram: vec!["ddinstagram.com".into(), "kkinstagram.com".into()],
            reddit: vec!["rxddit.com".into()],
        }
    }
}

impl Mirrors {
    pub fn from_env() -> Self {
        let mut m = Mirrors::default();
        if let Ok(raw) = std::env::var("HARNESS_IMPORT_MIRRORS") {
            for part in raw.split(';') {
                let Some((site, hosts)) = part.split_once('=') else { continue };
                let hosts: Vec<String> = hosts.split(',').map(|h| h.trim().to_string()).filter(|h| !h.is_empty()).collect();
                match site.trim() {
                    "x" => m.x = hosts,
                    "instagram" => m.instagram = hosts,
                    "reddit" => m.reddit = hosts,
                    _ => {}
                }
            }
        }
        m
    }
}

pub fn site_of(url: &str) -> Site {
    let Ok(u) = url::Url::parse(url) else { return Site::Other };
    let host = u.host_str().unwrap_or("").trim_start_matches("www.").trim_start_matches("m.").to_ascii_lowercase();
    match host.as_str() {
        "github.com" => Site::Github,
        "reddit.com" | "old.reddit.com" | "new.reddit.com" | "redd.it" => Site::Reddit,
        "youtube.com" | "youtu.be" | "music.youtube.com" => Site::Youtube,
        "x.com" | "twitter.com" | "mobile.twitter.com" | "mobile.x.com" => Site::X,
        "tiktok.com" | "vm.tiktok.com" | "vt.tiktok.com" => Site::Tiktok,
        "instagram.com" => Site::Instagram,
        _ => Site::Other,
    }
}

fn enc(s: &str) -> String {
    url::form_urlencoded::byte_serialize(s.as_bytes()).collect()
}

/// Replace the host of `url` with `host` (for InstaFix/FixReddit-style mirrors).
pub fn swap_host(url: &str, host: &str) -> Option<String> {
    let mut u = url::Url::parse(url).ok()?;
    u.set_host(Some(host)).ok()?;
    u.set_query(None);
    Some(u.to_string())
}

/// Decode a shared link. Never fails: when every source refuses, the result
/// says what to ask the user for.
pub async fn fetch(f: &dyn Fetcher, mirrors: &Mirrors, url: &str) -> Decoded {
    let d = match site_of(url) {
        Site::Github => github(f, url).await,
        Site::Reddit => reddit(f, mirrors, url).await,
        Site::Youtube => youtube(f, url).await,
        Site::X => x(f, mirrors, url).await,
        Site::Tiktok => tiktok(f, url).await,
        Site::Instagram => instagram(f, mirrors, url).await,
        Site::Other => other(f, url).await,
    };
    match d {
        Some(d) if d.has_content() => d,
        Some(mut d) => {
            d.needs = Some(Need::Screenshot);
            d
        }
        None => Decoded { needs: Some(Need::Screenshot), ..Default::default() },
    }
}

async fn get_json(f: &dyn Fetcher, url: &str) -> Option<Value> {
    f.get(url, &[("accept", "application/json".into())]).await.ok()?.json()
}

async fn get_html(f: &dyn Fetcher, url: &str) -> Option<String> {
    let r = f.get(url, &[("accept", "text/html".into())]).await.ok()?;
    r.ok().then(|| r.text())
}

// ---------- GitHub ----------

/// `owner/repo` from a github.com URL, ignoring site pages like /features.
pub fn github_repo(url: &str) -> Option<(String, String)> {
    let u = url::Url::parse(url).ok()?;
    let mut segs = u.path_segments()?.filter(|s| !s.is_empty());
    let owner = segs.next()?.to_string();
    let repo = segs.next()?.trim_end_matches(".git").to_string();
    (!super::extract::RESERVED_GITHUB.contains(&owner.to_ascii_lowercase().as_str()) && !repo.is_empty()).then_some((owner, repo))
}

pub fn parse_github_repo(meta: &Value, readme: &str) -> Decoded {
    let mut text = String::new();
    if let Some(d) = meta["description"].as_str() {
        text.push_str(d);
        text.push_str("\n\n");
    }
    text.push_str(readme);
    Decoded {
        title: meta["full_name"].as_str().unwrap_or_default().to_string(),
        text,
        links: meta["html_url"].as_str().map(|s| vec![s.to_string()]).unwrap_or_default(),
        ..Default::default()
    }
}

async fn github(f: &dyn Fetcher, url: &str) -> Option<Decoded> {
    let Some((o, r)) = github_repo(url) else { return other(f, url).await };
    if let Some(meta) = get_json(f, &format!("https://api.github.com/repos/{o}/{r}")).await {
        let readme = f
            .get(&format!("https://api.github.com/repos/{o}/{r}/readme"), &[("accept", "application/vnd.github.raw".into())])
            .await
            .ok()
            .filter(Resp::ok)
            .map(|r| r.text())
            .unwrap_or_default();
        let mut d = parse_github_repo(&meta, &readme);
        // Keep the shared link itself: it may point into one folder.
        d.links = vec![url.to_string()];
        d.via.push("api.github.com".into());
        return Some(d);
    }
    // Rate-limited or blocked: the HTML page plus the raw README.
    let page = get_html(f, &format!("https://github.com/{o}/{r}")).await;
    let readme = f.get(&format!("https://raw.githubusercontent.com/{o}/{r}/HEAD/README.md"), &[]).await.ok().filter(Resp::ok).map(|r| r.text());
    if page.is_none() && readme.is_none() {
        return None;
    }
    let og = page.as_deref().map(og_tags).unwrap_or_default();
    let mut d = Decoded {
        title: format!("{o}/{r}"),
        text: format!("{}\n\n{}", og.description, readme.unwrap_or_default()),
        links: vec![format!("https://github.com/{o}/{r}")],
        ..Default::default()
    };
    d.via.push("github.com page + raw.githubusercontent.com".into());
    Some(d)
}

// ---------- Reddit ----------

pub fn parse_reddit(v: &Value) -> Option<Decoded> {
    let post = &v.get(0)?["data"]["children"][0]["data"];
    let title = post["title"].as_str()?.to_string();
    let mut d = Decoded { title, text: post["selftext"].as_str().unwrap_or_default().to_string(), ..Default::default() };
    if let Some(link) = post["url_overridden_by_dest"].as_str().or(post["url"].as_str()) {
        if !link.contains("reddit.com/r/") {
            d.links.push(link.to_string());
        }
    }
    if post["is_video"].as_bool() == Some(true) {
        if let Some(u) = post["url"].as_str() {
            d.media.push(MediaRef { url: u.to_string(), kind: "video".into() });
        }
    }
    let mut comments: Vec<(i64, String)> = v
        .get(1)
        .and_then(|c| c["data"]["children"].as_array())
        .map(|a| {
            a.iter()
                .filter(|c| c["kind"] == "t1")
                .filter_map(|c| Some((c["data"]["score"].as_i64().unwrap_or(0), c["data"]["body"].as_str()?.to_string())))
                .collect()
        })
        .unwrap_or_default();
    comments.sort_by(|a, b| b.0.cmp(&a.0));
    d.comments = comments.into_iter().take(10).map(|(_, b)| b).collect();
    Some(d)
}

fn reddit_json_url(url: &str, host: &str) -> Option<String> {
    let mut u = url::Url::parse(url).ok()?;
    u.set_host(Some(host)).ok()?;
    u.set_query(None);
    let path = u.path().trim_end_matches('/').to_string();
    u.set_path(&format!("{path}.json"));
    Some(u.to_string())
}

async fn reddit(f: &dyn Fetcher, mirrors: &Mirrors, url: &str) -> Option<Decoded> {
    for host in ["www.reddit.com", "old.reddit.com"] {
        let Some(j) = reddit_json_url(url, host) else { continue };
        if let Some(mut d) = get_json(f, &j).await.as_ref().and_then(parse_reddit) {
            d.via.push(host.into());
            return Some(d);
        }
    }
    for m in &mirrors.reddit {
        let Some(mu) = swap_host(url, m) else { continue };
        if let Some(html) = get_html(f, &mu).await {
            let og = og_tags(&html);
            if !og.description.trim().is_empty() || !og.title.trim().is_empty() {
                let mut d = og.into_decoded();
                d.via.push(format!("{m} mirror"));
                return Some(d);
            }
        }
    }
    None
}

// ---------- YouTube ----------

/// `shortDescription` from the watch page's player response.
pub fn youtube_description(html: &str) -> Option<String> {
    let i = html.find("\"shortDescription\":\"")? + "\"shortDescription\":".len();
    // Read one JSON string literal.
    let rest = &html[i..];
    let mut end = 1;
    let b = rest.as_bytes();
    while end < b.len() {
        match b[end] {
            b'\\' => end += 2,
            b'"' => break,
            _ => end += 1,
        }
    }
    serde_json::from_str::<String>(rest.get(..=end)?).ok()
}

async fn youtube(f: &dyn Fetcher, url: &str) -> Option<Decoded> {
    let oe = get_json(f, &format!("https://www.youtube.com/oembed?format=json&url={}", enc(url))).await;
    let desc = get_html(f, url).await.as_deref().and_then(youtube_description);
    if oe.is_none() && desc.is_none() {
        return None;
    }
    let mut d = Decoded {
        title: oe.as_ref().and_then(|v| v["title"].as_str()).unwrap_or_default().to_string(),
        text: desc.unwrap_or_default(),
        media: vec![MediaRef { url: url.to_string(), kind: "video".into() }],
        ..Default::default()
    };
    d.via.push("youtube.com".into());
    Some(d)
}

// ---------- X / Twitter ----------

pub fn parse_x_oembed(v: &Value) -> Option<Decoded> {
    let html = v["html"].as_str()?;
    let (_, text) = html_to_text(html);
    Some(Decoded { title: v["author_name"].as_str().unwrap_or_default().to_string(), text, links: hrefs(html), ..Default::default() })
}

pub fn parse_fxtwitter(v: &Value) -> Option<Decoded> {
    let t = &v["tweet"];
    let text = t["text"].as_str()?.to_string();
    let mut d = Decoded { title: t["author"]["name"].as_str().unwrap_or_default().to_string(), text, ..Default::default() };
    for p in t["media"]["photos"].as_array().into_iter().flatten() {
        if let Some(u) = p["url"].as_str() {
            d.media.push(MediaRef { url: u.into(), kind: "image".into() });
        }
    }
    for p in t["media"]["videos"].as_array().into_iter().flatten() {
        if let Some(u) = p["url"].as_str() {
            d.media.push(MediaRef { url: u.into(), kind: "video".into() });
        }
    }
    for u in t["raw_text"]["facets"].as_array().into_iter().flatten() {
        if let Some(r) = u["replacement"].as_str() {
            d.links.push(r.into());
        }
    }
    Some(d)
}

async fn x(f: &dyn Fetcher, mirrors: &Mirrors, url: &str) -> Option<Decoded> {
    if let Some(mut d) = get_json(f, &format!("https://publish.twitter.com/oembed?omit_script=1&url={}", enc(url))).await.as_ref().and_then(parse_x_oembed) {
        d.via.push("publish.twitter.com".into());
        return Some(d);
    }
    let path = url::Url::parse(url).ok()?.path().to_string();
    for m in &mirrors.x {
        if let Some(mut d) = get_json(f, &format!("https://{m}{path}")).await.as_ref().and_then(parse_fxtwitter) {
            d.via.push(format!("{m} mirror"));
            return Some(d);
        }
    }
    None
}

// ---------- TikTok ----------

async fn tiktok(f: &dyn Fetcher, url: &str) -> Option<Decoded> {
    let v = get_json(f, &format!("https://www.tiktok.com/oembed?url={}", enc(url))).await?;
    let mut d = Decoded {
        title: v["author_name"].as_str().unwrap_or_default().to_string(),
        text: v["title"].as_str().unwrap_or_default().to_string(),
        media: vec![MediaRef { url: url.to_string(), kind: "video".into() }],
        ..Default::default()
    };
    d.via.push("tiktok.com".into());
    Some(d)
}

// ---------- Instagram ----------

/// The caption block of `/embed/captioned/`.
pub fn instagram_embed_caption(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let i = lower.find("class=\"caption\"")?;
    let start = lower[i..].find('>')? + i + 1;
    let end = lower[start..].find("<div class=\"captioncomments").or_else(|| lower[start..].find("</div>"))? + start;
    let (_, t) = html_to_text(&format!("<div>{}</div>", &html[start..end]));
    let t = t.trim().to_string();
    (!t.is_empty()).then_some(t)
}

/// A reel or video post. Instagram's page lists only a cover image, so the
/// post itself is handed to the downloader to read its speech and frames.
pub fn instagram_is_video(url: &str, title: &str) -> bool {
    let path = url::Url::parse(url).map(|u| u.path().to_ascii_lowercase()).unwrap_or_default();
    ["/reel/", "/reels/", "/tv/"].iter().any(|p| path.contains(p)) || title.to_ascii_lowercase().contains("instagram reel")
}

/// Swap a cover image for the post's own video.
fn with_post_video(mut d: Decoded, url: &str) -> Decoded {
    if instagram_is_video(url, &d.title) && !d.media.iter().any(|m| m.kind == "video") {
        d.media.retain(|m| m.kind != "image");
        d.media.push(MediaRef { url: url.split('?').next().unwrap_or(url).to_string(), kind: "video".into() });
    }
    d
}

async fn instagram(f: &dyn Fetcher, mirrors: &Mirrors, url: &str) -> Option<Decoded> {
    if let Some(html) = get_html(f, url).await {
        let og = og_tags(&html);
        if og.description.contains(':') || og.description.len() > 40 {
            let mut d = with_post_video(og.into_decoded(), url);
            d.via.push("instagram.com".into());
            return Some(d);
        }
    }
    let base = url.split('?').next().unwrap_or(url).trim_end_matches('/');
    if let Some(html) = get_html(f, &format!("{base}/embed/captioned/")).await {
        if let Some(caption) = instagram_embed_caption(&html) {
            let mut d = Decoded { text: caption, links: hrefs(&html), ..Default::default() };
            d.media.push(MediaRef { url: url.to_string(), kind: "video".into() });
            d.via.push("instagram.com embed".into());
            return Some(d);
        }
    }
    for m in &mirrors.instagram {
        let Some(mu) = swap_host(url, m) else { continue };
        if let Some(html) = get_html(f, &mu).await {
            let og = og_tags(&html);
            if !og.description.trim().is_empty() {
                let mut d = with_post_video(og.into_decoded(), url);
                d.via.push(format!("{m} mirror"));
                return Some(d);
            }
        }
    }
    None
}

// ---------- Everything else ----------

async fn other(f: &dyn Fetcher, url: &str) -> Option<Decoded> {
    let html = get_html(f, url).await?;
    let og = og_tags(&html);
    let (title, text) = html_to_text(&html);
    let mut d = Decoded {
        title: if og.title.is_empty() { title } else { og.title.clone() },
        text: if text.trim().is_empty() { og.description.clone() } else { text },
        links: hrefs(&html),
        ..Default::default()
    };
    d.media.extend(og.media());
    d.via.push(url::Url::parse(url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default());
    Some(d)
}

// ---------- HTML helpers ----------

#[derive(Debug, Default, Clone)]
pub struct Og {
    pub title: String,
    pub description: String,
    pub image: Option<String>,
    pub video: Option<String>,
}

impl Og {
    fn media(&self) -> Vec<MediaRef> {
        let mut m = vec![];
        if let Some(v) = &self.video {
            m.push(MediaRef { url: v.clone(), kind: "video".into() });
        } else if let Some(i) = &self.image {
            m.push(MediaRef { url: i.clone(), kind: "image".into() });
        }
        m
    }
    fn into_decoded(self) -> Decoded {
        let media = self.media();
        Decoded { title: self.title, text: self.description, media, ..Default::default() }
    }
}

fn attr(tag: &str, name: &str) -> Option<String> {
    let lower = tag.to_ascii_lowercase();
    for q in ['"', '\''] {
        let pat = format!("{name}={q}");
        if let Some(i) = lower.find(&pat) {
            let s = i + pat.len();
            let e = tag[s..].find(q)? + s;
            return Some(decode_entities(&tag[s..e]));
        }
    }
    None
}

/// HTML character references: numeric (`&#064;`, `&#x2022;`) and the common
/// named ones. Anything else is left as written.
pub fn decode_entities(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(i) = rest.find('&') {
        out.push_str(&rest[..i]);
        let tail = &rest[i..];
        let end = tail[1..].find(';').map(|e| e + 1).filter(|e| *e <= 12);
        let decoded = end.and_then(|e| {
            let name = &tail[1..e];
            let num = |n: &str, radix| u32::from_str_radix(n, radix).ok().and_then(char::from_u32).filter(|c| *c != '\0');
            match name {
                "amp" => Some('&'),
                "quot" => Some('"'),
                "apos" => Some('\''),
                "lt" => Some('<'),
                "gt" => Some('>'),
                "nbsp" => Some(' '),
                n if n.starts_with("#x") || n.starts_with("#X") => num(&n[2..], 16),
                n if n.starts_with('#') => num(&n[1..], 10),
                _ => None,
            }
            .map(|c| (c, e + 1))
        });
        match decoded {
            Some((c, len)) => {
                out.push(c);
                rest = &tail[len..];
            }
            None => {
                out.push('&');
                rest = &tail[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

pub fn og_tags(html: &str) -> Og {
    let mut og = Og::default();
    let lower = html.to_ascii_lowercase();
    let mut i = 0;
    while let Some(p) = lower[i..].find("<meta") {
        let s = i + p;
        let Some(e) = lower[s..].find('>') else { break };
        let tag = &html[s..s + e];
        let key = attr(tag, "property").or_else(|| attr(tag, "name")).unwrap_or_default().to_ascii_lowercase();
        if let Some(content) = attr(tag, "content") {
            match key.as_str() {
                "og:title" | "twitter:title" if og.title.is_empty() => og.title = content,
                "og:description" | "twitter:description" | "description" if og.description.is_empty() => og.description = content,
                "og:image" if og.image.is_none() => og.image = Some(content),
                "og:video" | "og:video:url" | "og:video:secure_url" if og.video.is_none() => og.video = Some(content),
                _ => {}
            }
        }
        i = s + e;
    }
    og
}

/// Absolute http(s) links in anchors, deduplicated, at most 50.
pub fn hrefs(html: &str) -> Vec<String> {
    let lower = html.to_ascii_lowercase();
    let mut out: Vec<String> = vec![];
    let mut i = 0;
    while let Some(p) = lower[i..].find("<a ") {
        let s = i + p;
        let Some(e) = lower[s..].find('>') else { break };
        if let Some(h) = attr(&html[s..s + e], "href") {
            if (h.starts_with("https://") || h.starts_with("http://")) && !out.contains(&h) {
                out.push(h);
                if out.len() >= 50 {
                    break;
                }
            }
        }
        i = s + e;
    }
    out
}

#[cfg(test)]
mod entity_tests {
    use super::decode_entities;

    #[test]
    fn reels_hand_their_video_to_the_downloader() {
        use super::{Og, instagram_is_video, with_post_video};
        assert!(instagram_is_video("https://www.instagram.com/reel/DgFOWdeAi0e/?lqvp=x", ""));
        assert!(instagram_is_video("https://www.instagram.com/p/abc/", "Filip (@f) \u{2022} Instagram reel"));
        assert!(!instagram_is_video("https://www.instagram.com/p/abc/", "Cindy \u{2022} Instagram photo"));
        let og = Og { title: "x".into(), description: "a caption that is long enough".into(), image: Some("https://cdn/x.jpg".into()), video: None };
        let d = with_post_video(og.into_decoded(), "https://www.instagram.com/reel/DgFOWdeAi0e/?lqvp=x");
        assert_eq!(d.media.len(), 1);
        assert_eq!(d.media[0].kind, "video");
        assert_eq!(d.media[0].url, "https://www.instagram.com/reel/DgFOWdeAi0e/");
    }

    #[test]
    fn decodes_numeric_and_named_references() {
        assert_eq!(
            decode_entities("Filip &amp; Philip (&#064;filipnphilip) &#x2022; Instagram reel &#x1f331;"),
            "Filip & Philip (@filipnphilip) \u{2022} Instagram reel \u{1f331}"
        );
        assert_eq!(decode_entities("a &unknown; b & c &#0; &#xZZ;"), "a &unknown; b & c &#0; &#xZZ;");
        assert_eq!(decode_entities("&lt;b&gt;&quot;x&quot;&nbsp;&apos;"), "<b>\"x\" '");
    }
}
