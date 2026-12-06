//! Explicit blocked outcomes, independent of provider prose or transport success.
use serde::Deserialize;
use serde_json::{json, Value};

pub const TOOL: &str = "task_blocked";
pub const PREFIX: &str = "Task blocked: ";

pub fn definition() -> Value {
    json!({"type":"function","function":{"name":TOOL,
        "description":"Stop an unfinished task that cannot continue. Give the verified blocker and the next action needed, without secrets. Burrow saves a failed/needs-attention outcome and notifies the user through configured channels including WhatsApp. Use ask_user instead when you need an answer and can continue. Do not use this for a recoverable tool error you can fix yourself.",
        "parameters":{"type":"object","properties":{"reason":{"type":"string","minLength":1,"maxLength":1200}},"required":["reason"],"additionalProperties":false}}})
}

pub fn reason(args: &Value) -> anyhow::Result<String> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Input { reason: String }
    let input: Input=serde_json::from_value(args.clone())?;
    let reason=input.reason.trim();
    anyhow::ensure!(!reason.is_empty() && reason.chars().count()<=1200,"Give a blocker of 1–1200 characters");
    Ok(format!("{PREFIX}{reason}"))
}

pub fn consult_tool(name: &str) -> bool {
    matches!(name,"read_file"|"list_files"|"kb_search"|"read_document"|TOOL)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn blocker_is_explicit_bounded_and_consultants_cannot_write() {
        assert_eq!(reason(&json!({"reason":"  Workspace unavailable. Restore it. "})).unwrap(),"Task blocked: Workspace unavailable. Restore it.");
        for args in [json!({"reason":""}),json!({"reason":"x".repeat(1201)}),json!({"reason":"x","owner":"other"})] { assert!(reason(&args).is_err()); }
        assert!(consult_tool("read_file") && consult_tool("list_files"));
        for name in ["run_shell","write_file","code_mode","delegate_agent","project_secret","browser","schedule","project_map"] { assert!(!consult_tool(name)); }
    }
}
