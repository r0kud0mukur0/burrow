//! What `/v1/models` offers: the admin's "models offered" list, or a short
//! automatic list, with friendly names, groups and effort variants. Pure
//! functions over the engine's raw `/models` response so they are easy to test.

use std::collections::HashSet;

use serde_json::{Value, json};

use crate::settings::{ModelsOffered, OfferedModel};

/// How many picker rows the automatic list shows (an effort family is one row).
pub const AUTO_LIMIT: usize = 10;

/// Models served as effort variants of one model, lowest effort first.
pub struct Family {
    pub name: &'static str,
    pub variants: &'static [(&'static str, &'static str)],
}

pub const FAMILIES: &[Family] = &[Family {
    name: "DeepSeek",
    variants: &[("deepseek-instant", "Instant"), ("deepseek-low", "Fast"), ("deepseek-deep", "Deep"), ("deepseek-max", "Max")],
}];

pub fn family(id: &str) -> Option<&'static Family> {
    FAMILIES.iter().find(|f| f.variants.iter().any(|(v, _)| *v == id))
}

fn effort_label(id: &str) -> Option<&'static str> {
    family(id)?.variants.iter().find(|(v, _)| *v == id).map(|(_, l)| *l)
}

/// The vendor slug: `meta-llama` in `meta-llama/llama-3.3-70b-instruct`.
fn vendor_slug(id: &str) -> Option<&str> {
    id.split_once('/').map(|(v, _)| v).filter(|v| !v.is_empty())
}

/// A heading for a vendor slug.
pub fn vendor_label(slug: &str) -> String {
    let known = [
        ("openai", "OpenAI"), ("meta-llama", "Meta"), ("google", "Google"), ("anthropic", "Anthropic"),
        ("mistralai", "Mistral"), ("deepseek", "DeepSeek"), ("qwen", "Qwen"), ("x-ai", "xAI"),
        ("microsoft", "Microsoft"), ("nvidia", "NVIDIA"), ("cohere", "Cohere"), ("moonshotai", "Moonshot AI"),
        ("z-ai", "Z.ai"), ("amazon", "Amazon"), ("perplexity", "Perplexity"), ("nousresearch", "Nous Research"),
    ];
    if let Some((_, l)) = known.iter().find(|(s, _)| s.eq_ignore_ascii_case(slug)) {
        return (*l).to_string();
    }
    slug.split(['-', '_']).filter(|w| !w.is_empty()).map(title_word).collect::<Vec<_>>().join(" ")
}

fn title_word(w: &str) -> String {
    let lower = w.to_ascii_lowercase();
    if ["gpt", "ai", "vl", "moe", "oss", "it", "r1", "qwq"].contains(&lower.as_str()) {
        return w.to_ascii_uppercase();
    }
    // Sizes and context lengths: 70b -> 70B, 8x7b -> 8x7B, 128k -> 128K.
    let first_digit = w.starts_with(|c: char| c.is_ascii_digit());
    if first_digit && w.ends_with(['b', 'k', 'm', 't']) && w[..w.len() - 1].chars().all(|c| c.is_ascii_digit() || c == '.' || c == 'x') {
        return format!("{}{}", &w[..w.len() - 1], w[w.len() - 1..].to_ascii_uppercase());
    }
    if first_digit {
        return w.to_string();
    }
    let mut c = w.chars();
    c.next().map(|f| f.to_uppercase().chain(c).collect()).unwrap_or_default()
}

/// `meta-llama/llama-3.3-70b-instruct:free` -> `Llama 3.3 70B Instruct (free)`.
pub fn clean_name(id: &str) -> String {
    let base = id.rsplit_once('/').map(|(_, b)| b).unwrap_or(id);
    let (base, tag) = match base.split_once(':') {
        Some((b, t)) if !t.is_empty() => (b, Some(t)),
        _ => (base, None),
    };
    let mut name = base.split(['-', '_', ' ']).filter(|w| !w.is_empty()).map(title_word).collect::<Vec<_>>().join(" ");
    if name.is_empty() {
        name = id.to_string();
    }
    match tag {
        Some(t) => format!("{name} ({t})"),
        None => name,
    }
}

/// The engine's own display name, without OpenRouter's "Vendor: " prefix.
fn listed_name(entry: &Value) -> Option<String> {
    let n = entry["name"].as_str()?.trim();
    let n = n.split_once(": ").map(|(_, rest)| rest).unwrap_or(n).trim();
    (!n.is_empty()).then(|| n.to_string())
}

/// The engine's raw model entries that have an id.
fn listed(provider: &Value) -> Vec<&Value> {
    provider["data"].as_array().into_iter().flatten().filter(|m| m["id"].as_str().is_some_and(|s| !s.is_empty())).collect()
}

/// Which list `/v1/models` returned.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    /// The admin's list.
    Offered,
    /// No list configured: default, recent and local models.
    Auto,
    /// `?all=1`: everything the engine lists.
    All,
}

impl Source {
    pub fn as_str(self) -> &'static str {
        match self {
            Source::Offered => "offered",
            Source::Auto => "auto",
            Source::All => "all",
        }
    }
}

/// Build the `data` array for `/v1/models`.
pub fn build(provider: &Value, offered: &ModelsOffered, default: Option<&str>, recent: &[String], all: bool) -> (Vec<Value>, Source) {
    let raw = listed(provider);
    let raw_id = |m: &&Value| m["id"].as_str().unwrap_or_default().to_string();
    let listed_ids: Vec<String> = raw.iter().map(raw_id).collect();
    let (ids, source) = if all {
        (listed_ids.clone(), Source::All)
    } else if !offered.models.is_empty() {
        (offered.models.iter().map(|m| m.id.clone()).collect(), Source::Offered)
    } else {
        (auto_ids(&listed_ids, default, recent), Source::Auto)
    };
    let present: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let admin = |id: &str| offered.models.iter().find(|m| m.id == id);
    let mut out: Vec<Value> = ids
        .iter()
        .map(|id| {
            let entry = raw.iter().find(|m| m["id"].as_str() == Some(id.as_str())).copied();
            entry_json(id, admin(id), entry, &present, offered)
        })
        .collect();
    if source == Source::All {
        let key = |v: &Value| (v["group"].as_str().unwrap_or("~").to_lowercase(), v["name"].as_str().unwrap_or_default().to_lowercase());
        out.sort_by_key(key);
    }
    (out, source)
}

fn entry_json(id: &str, admin: Option<&OfferedModel>, entry: Option<&Value>, present: &HashSet<&str>, offered: &ModelsOffered) -> Value {
    let fam = family(id);
    let efforts: Vec<&str> = fam
        .map(|f| f.variants.iter().map(|(v, _)| *v).filter(|v| present.contains(v)).collect())
        .unwrap_or_default();
    let admin_name = admin.and_then(|a| a.name.clone());
    let name = match fam {
        // One name for the whole family: the first one the admin set, else the family's.
        Some(f) => {
            let set = f.variants.iter().find_map(|(v, _)| offered.models.iter().find(|m| m.id == *v).and_then(|m| m.name.clone()));
            let active_name = entry.filter(|e| e["active_model"].is_string()).and_then(listed_name);
            let base = active_name.or(set).unwrap_or_else(|| f.name.to_string());
            match (efforts.len() < 2, admin_name.is_none(), effort_label(id)) {
                (true, true, Some(l)) => format!("{base} {l}"),
                _ => base,
            }
        }
        None => admin_name.or_else(|| entry.and_then(listed_name)).unwrap_or_else(|| clean_name(id)),
    };
    let admin_group = |id: &str| offered.models.iter().find(|m| m.id == id).and_then(|m| m.group.clone());
    let group = entry.filter(|e| e["active_model"].is_string())
        .and_then(|e| e["group"].as_str()).map(str::to_string).or_else(|| admin_group(id))
        .or_else(|| fam.and_then(|f| f.variants.iter().find_map(|(v, _)| admin_group(v))))
        .or_else(|| fam.map(|f| f.name.to_string()))
        .or_else(|| vendor_slug(id).map(vendor_label));
    let owned_by = entry.and_then(|e| e["owned_by"].as_str()).filter(|s| !s.is_empty());
    let provider = vendor_slug(id).or(owned_by);
    let mut v = json!({
        "id": id,
        "object": "model",
        "name": name,
        "provider": provider,
        "group": group,
        "efforts": if efforts.len() >= 2 { json!(efforts) } else { Value::Null },
        "effort": if efforts.len() >= 2 { json!(effort_label(id)) } else { Value::Null },
    });
    if let Some(o) = owned_by {
        v["owned_by"] = json!(o);
    }
    if let Some(c) = entry.and_then(|e| e["context_length"].as_u64()) {
        v["context_length"] = json!(c);
    }
    if let Some(active) = entry.and_then(|e| e["active_model"].as_str()) {
        v["active_model"] = json!(active);
    }
    v
}

/// No list configured: the default model, recently used models the engine
/// still lists, effort families, and on a small (local) engine everything it
/// lists, capped at [`AUTO_LIMIT`] picker rows.
fn auto_ids(listed: &[String], default: Option<&str>, recent: &[String]) -> Vec<String> {
    let is_listed = |id: &str| listed.is_empty() || listed.iter().any(|l| l == id);
    let mut candidates: Vec<&str> = Vec::new();
    candidates.extend(default.filter(|d| !d.is_empty()));
    candidates.extend(recent.iter().map(String::as_str).filter(|r| is_listed(r)));
    candidates.extend(listed.iter().map(String::as_str).filter(|id| family(id).is_some()));
    if listed.len() <= AUTO_LIMIT {
        candidates.extend(listed.iter().map(String::as_str));
    }
    let row = |id: &str| family(id).map(|f| f.name.to_string()).unwrap_or_else(|| id.to_string());
    let mut rows: Vec<String> = Vec::new();
    let mut out: Vec<String> = Vec::new();
    for id in candidates {
        if out.iter().any(|o| o == id) {
            continue;
        }
        let r = row(id);
        if !rows.contains(&r) {
            if rows.len() >= AUTO_LIMIT {
                continue;
            }
            rows.push(r);
        }
        out.push(id.to_string());
        // Keep an effort family together: its other listed variants follow.
        if let Some(f) = family(id) {
            for (v, _) in f.variants {
                if *v != id && listed.iter().any(|l| l == v) && !out.iter().any(|o| o == v) {
                    out.push((*v).to_string());
                }
            }
        }
    }
    out
}

/// The default model to report: the engine's when it is on the list, else the
/// first entry (so clients that send `default` pick something offered).
pub fn pick_default(data: &[Value], engine_default: Option<&str>, source: Source) -> Option<String> {
    let on_list = |d: &str| data.iter().any(|m| m["id"].as_str() == Some(d));
    match engine_default {
        Some(d) if source != Source::Offered || on_list(d) => Some(d.to_string()),
        _ => data.first().and_then(|m| m["id"].as_str()).map(str::to_string).or(engine_default.map(str::to_string)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn local_effort_aliases_show_the_loaded_model() {
        for (id, name) in [("qwen4", "Qwen4 (local)"), ("deepseek", "DeepSeek V4.1 Flash (local)")] {
            let entries = ["deepseek-instant", "deepseek-deep"].map(|alias| json!({
                "id":alias, "name":name, "group":"Local", "owned_by":"local", "active_model":id
            }));
            let p = json!({"data": entries});
            let (data, _) = build(&p, &ModelsOffered::default(), Some("deepseek-deep"), &[], false);
            assert!(data.iter().all(|m| m["name"] == name && m["group"] == "Local" && m["active_model"] == id));
            assert_eq!(data[0]["efforts"], json!(["deepseek-instant", "deepseek-deep"]));
        }
    }

    fn provider(ids: &[&str]) -> Value {
        json!({ "object": "list", "data": ids.iter().map(|id| json!({ "id": id })).collect::<Vec<_>>() })
    }

    fn ids(data: &[Value]) -> Vec<&str> {
        data.iter().map(|m| m["id"].as_str().unwrap()).collect()
    }

    #[test]
    fn clean_names() {
        assert_eq!(clean_name("meta-llama/llama-3.3-70b-instruct:free"), "Llama 3.3 70B Instruct (free)");
        assert_eq!(clean_name("openai/gpt-4o-mini"), "GPT 4o Mini");
        assert_eq!(clean_name("mistralai/mixtral-8x7b-instruct"), "Mixtral 8x7B Instruct");
        assert_eq!(clean_name("qwen3"), "Qwen3");
        assert_eq!(clean_name("google/gemma-3-27b-it:free"), "Gemma 3 27B IT (free)");
        assert_eq!(clean_name("x/"), "x/");
        assert_eq!(vendor_label("meta-llama"), "Meta");
        assert_eq!(vendor_label("some-lab"), "Some Lab");
    }

    #[test]
    fn offered_list_wins() {
        let p = json!({ "data": [
            { "id": "meta-llama/llama-3.3-70b-instruct:free", "name": "Meta: Llama 3.3 70B Instruct (free)", "context_length": 131072 },
            { "id": "openai/gpt-4o" }, { "id": "deepseek-low" }, { "id": "deepseek-max" }, { "id": "deepseek-deep" },
        ] });
        let offered = ModelsOffered { models: vec![
            OfferedModel { id: "deepseek-max".into(), name: None, group: None },
            OfferedModel { id: "deepseek-low".into(), name: None, group: None },
            OfferedModel { id: "meta-llama/llama-3.3-70b-instruct:free".into(), name: None, group: Some("Free".into()) },
            OfferedModel { id: "openai/gpt-4o".into(), name: Some("GPT-4o".into()), group: None },
        ] };
        let (data, source) = build(&p, &offered, Some("deepseek-low"), &["something/else".into()], false);
        assert_eq!(source, Source::Offered);
        assert_eq!(ids(&data), ["deepseek-max", "deepseek-low", "meta-llama/llama-3.3-70b-instruct:free", "openai/gpt-4o"]);
        // Efforts only list the offered variants, lowest first.
        assert_eq!(data[0]["efforts"], json!(["deepseek-low", "deepseek-max"]));
        assert_eq!((data[0]["name"].as_str(), data[0]["group"].as_str(), data[0]["effort"].as_str()), (Some("DeepSeek"), Some("DeepSeek"), Some("Max")));
        assert_eq!(data[2]["name"], json!("Llama 3.3 70B Instruct (free)"));
        assert_eq!(data[2]["group"], json!("Free"));
        assert_eq!(data[2]["provider"], json!("meta-llama"));
        assert_eq!(data[2]["context_length"], json!(131072));
        assert_eq!(data[2]["efforts"], Value::Null);
        assert_eq!((data[3]["name"].as_str(), data[3]["group"].as_str()), (Some("GPT-4o"), Some("OpenAI")));
        assert_eq!(pick_default(&data, Some("deepseek-low"), source).as_deref(), Some("deepseek-low"));
        assert_eq!(pick_default(&data, Some("not/offered"), source).as_deref(), Some("deepseek-max"));
    }

    #[test]
    fn auto_list_is_short() {
        let mut many: Vec<String> = (0..300).map(|i| format!("lab/model-{i}")).collect();
        many.push("deepseek-deep".into());
        many.push("deepseek-instant".into());
        let refs: Vec<&str> = many.iter().map(String::as_str).collect();
        let p = provider(&refs);
        let recent = vec!["lab/model-7".to_string(), "gone/model".to_string(), "lab/model-0".to_string()];
        let (data, source) = build(&p, &ModelsOffered::default(), Some("lab/model-0"), &recent, false);
        assert_eq!(source, Source::Auto);
        assert_eq!(ids(&data), ["lab/model-0", "lab/model-7", "deepseek-deep", "deepseek-instant"]);
        assert_eq!(data[2]["efforts"], json!(["deepseek-instant", "deepseek-deep"]));

        // Never more than AUTO_LIMIT rows, an effort family counting once.
        let recent: Vec<String> = (0..20).map(|i| format!("lab/model-{i}")).collect();
        let (data, _) = build(&p, &ModelsOffered::default(), None, &recent, false);
        assert_eq!(data.len(), AUTO_LIMIT);

        // A small local engine shows everything it serves.
        let p = provider(&["deepseek-instant", "deepseek-low", "deepseek-deep", "deepseek-max", "qwen3"]);
        let (data, _) = build(&p, &ModelsOffered::default(), Some("deepseek-low"), &[], false);
        assert_eq!(ids(&data), ["deepseek-low", "deepseek-instant", "deepseek-deep", "deepseek-max", "qwen3"]);
        assert!(data[..4].iter().all(|m| m["efforts"] == json!(["deepseek-instant", "deepseek-low", "deepseek-deep", "deepseek-max"])));
        assert_eq!(data[4]["group"], Value::Null);
    }

    #[test]
    fn all_models_sorted_and_named() {
        let p = provider(&["openai/gpt-4o", "meta-llama/llama-3.3-70b-instruct:free", "deepseek-low", "local"]);
        let offered = ModelsOffered { models: vec![OfferedModel { id: "openai/gpt-4o".into(), name: Some("GPT-4o".into()), group: None }] };
        let (data, source) = build(&p, &offered, None, &[], true);
        assert_eq!(source, Source::All);
        assert_eq!(ids(&data), ["deepseek-low", "meta-llama/llama-3.3-70b-instruct:free", "openai/gpt-4o", "local"]);
        assert_eq!(data[0]["name"], json!("DeepSeek Fast"), "a lone effort variant keeps its effort in the name");
        assert_eq!(data[2]["name"], json!("GPT-4o"), "admin names apply to the full list too");
        assert_eq!(data[3]["name"], json!("Local"));
    }
}
