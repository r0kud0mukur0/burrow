//! Context compaction for long conversations and tool-heavy runs.
//!
//! Displayed messages are never changed. What changes is the prompt sent to
//! the engine:
//!
//! 1. At run start, the newest stored summary checkpoint on the current branch
//!    replaces the messages it covers.
//! 2. When the prompt is still estimated above `compact_at` of the context
//!    window, old tool outputs are pruned first (in-run only), then the older
//!    part of the conversation is summarised with a small model and stored as a
//!    new checkpoint (`conversation_summaries`), keeping the most recent turns
//!    verbatim. The run emits `context.compacted`.
//! 3. The same summarising call lists details that matter later but not to
//!    the current thread ("for later"). When the user keeps memory on, those
//!    are saved as memories (origin `compact`), scoped to the chat's project,
//!    so they stay findable after the messages leave the prompt.
//!
//! Each user picks when this happens (`learning_settings.compact_at`, a share
//! of the context); otherwise the server's `compact_at` applies.
//!
//! Token counts are estimated (about 3.5 characters per token), which is
//! enough to decide *when*; the engine's own limit stays the hard stop.

use serde_json::json;
use uuid::Uuid;

use crate::{AppState, db, engine::ChatMessage, store::Message};

/// Most recent messages always kept verbatim.
const KEEP_RECENT: usize = 6;
/// At most this many "for later" memories per compaction.
const MAX_LATER: usize = 5;
/// Tool results newer than this many stay whole when pruning.
const KEEP_TOOL_RESULTS: usize = 4;
const SUMMARY_PREFIX: &str = "Summary of the earlier part of this conversation (older messages were compacted to save context):\n\n";

/// Ids of the branch messages that `chat::history` turns into prompt messages, in order.
pub fn branch_ids(branch: &[Message]) -> Vec<Uuid> {
    branch.iter().filter(|m| (m.role == "user" || m.role == "assistant") && !m.content.is_empty()).map(|m| m.id).collect()
}

pub fn estimate_tokens(history: &[ChatMessage]) -> usize {
    let chars: usize = history
        .iter()
        .map(|m| m.content.chars().count() + m.tool_calls.as_ref().map(|t| t.to_string().len()).unwrap_or(0) + 16)
        .sum();
    chars * 2 / 7
}

/// The user's own compaction choices, read once per run.
#[derive(Debug, Clone, Copy, Default)]
pub struct Prefs {
    /// Share of the context at which to compact; None = the server's default.
    pub at: Option<f32>,
    /// Save "for later" details as memories.
    pub memories: bool,
}

pub async fn prefs(st: &AppState, owner: Uuid) -> Prefs {
    let read = async {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        let s = crate::learning::settings(&mut tx).await?;
        tx.commit().await?;
        Ok::<_, sqlx::Error>(s)
    };
    match read.await {
        Ok(s) => Prefs { at: s.compact_at, memories: s.compact_memories && s.memory_enabled },
        Err(e) => {
            tracing::warn!(error = %e, "reading compaction settings failed; using the server default");
            Prefs { at: None, memories: false }
        }
    }
}

fn budget(st: &AppState, prefs: Prefs) -> usize {
    let at = prefs.at.map(f64::from).unwrap_or(st.sbx.settings.compact_at);
    (st.sbx.settings.context_tokens as f64 * at) as usize
}

/// Split the summariser's answer into the summary and the "for later" items.
pub fn split_later(answer: &str) -> (String, Vec<String>) {
    let lower = answer.to_lowercase();
    let Some(at) = ["\nfor later:", "\n## for later", "\n**for later**", "\nfor later"].iter().filter_map(|m| lower.find(m)).min() else {
        return (strip_heading(answer), vec![]);
    };
    let (summary, rest) = answer.split_at(at);
    let rest = rest.trim_start();
    let body = rest.split_once('\n').map(|(_, b)| b).unwrap_or("");
    let items = body
        .lines()
        .map(|l| l.trim().trim_start_matches(['-', '*', '•']).trim())
        .filter(|l| !l.is_empty() && !l.eq_ignore_ascii_case("none") && !l.eq_ignore_ascii_case("(none)"))
        .map(|l| l.chars().take(crate::learning::memory::MAX_ENTRY_CHARS).collect::<String>())
        .take(MAX_LATER)
        .collect();
    (strip_heading(summary), items)
}

fn strip_heading(s: &str) -> String {
    let t = s.trim();
    let t = t.strip_prefix("SUMMARY:").or_else(|| t.strip_prefix("Summary:")).unwrap_or(t);
    t.trim().to_string()
}

/// Save "for later" items as memories in the chat's project (or everywhere when
/// the chat has none). Returns how many were new.
async fn save_later(st: &AppState, owner: Uuid, conversation_id: Uuid, items: &[String]) -> sqlx::Result<usize> {
    use crate::learning::memory;
    let mut tx = db::tenant_tx(&st.db, owner).await?;
    let project: Option<Uuid> = sqlx::query_scalar("SELECT project_id FROM conversations WHERE id = $1")
        .bind(conversation_id).fetch_optional(&mut *tx).await?.flatten();
    let reasons = crate::learning::conversation_taint(&mut tx, conversation_id).await?;
    let prov = memory::Provenance {
        origin: "compact",
        conversation_id: Some(conversation_id),
        project_id: project,
        tainted: !reasons.is_empty(),
        taint_reasons: reasons,
        ..Default::default()
    };
    let mut saved = 0;
    for item in items {
        let Ok(content) = memory::clean(item) else { continue };
        if memory::find_duplicate(&mut tx, "memory", &content).await?.is_some() {
            continue;
        }
        memory::insert(&mut tx, owner, "memory", &content, &prov).await?;
        saved += 1;
    }
    tx.commit().await?;
    Ok(saved)
}

/// Replace old tool outputs with a short stub. Returns how many were pruned.
pub fn prune_tool_outputs(history: &mut [ChatMessage]) -> usize {
    let tool_idx: Vec<usize> = history.iter().enumerate().filter(|(_, m)| m.role == "tool").map(|(i, _)| i).collect();
    let mut n = 0;
    for &i in tool_idx.iter().rev().skip(KEEP_TOOL_RESULTS) {
        let m = &mut history[i];
        let len = m.content.chars().count();
        if len > 600 {
            let head: String = m.content.chars().take(300).collect();
            m.content = format!("{head}\n…[older tool output pruned to save context; {len} characters originally]");
            n += 1;
        }
    }
    n
}

/// Index of the first non-system message.
fn first_conv(history: &[ChatMessage]) -> usize {
    history.iter().take_while(|m| m.role == "system").count()
}

/// Run-start compaction. `ids[k]` is the id of the k-th non-system message of `history`.
/// Returns the event payload when a new summary was written.
pub async fn prepare(
    st: &AppState,
    owner: Uuid,
    conversation_id: Uuid,
    history: &mut Vec<ChatMessage>,
    ids: &[Uuid],
    priority: crate::engine_sched::Priority,
    cancel: &tokio_util::sync::CancellationToken,
    deadline: Option<tokio::time::Instant>,
    prefs: Prefs,
) -> Option<serde_json::Value> {
    let base = first_conv(history);
    if ids.len() != history.len() - base {
        tracing::warn!(%conversation_id, "compaction skipped: history and ids differ");
        return None;
    }
    // 1. Apply the newest checkpoint on this branch.
    let mut covered = 0; // number of conversation messages replaced by the summary
    let checkpoint = async {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        let r: Option<(Uuid, String)> = sqlx::query_as(
            "SELECT through_message_id, summary FROM conversation_summaries
             WHERE conversation_id = $1 AND through_message_id = ANY($2) ORDER BY created_at DESC LIMIT 1",
        )
        .bind(conversation_id)
        .bind(ids)
        .fetch_optional(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok::<_, sqlx::Error>(r)
    }
    .await;
    let mut summary_text: Option<String> = None;
    match checkpoint {
        Ok(Some((through, summary))) => {
            if let Some(k) = ids.iter().position(|i| *i == through) {
                covered = k + 1;
                history.splice(base..base + covered, [ChatMessage::new("system", format!("{SUMMARY_PREFIX}{summary}"))]);
                summary_text = Some(summary);
            }
        }
        Ok(None) => {}
        Err(e) => tracing::warn!(error = %e, "loading summary checkpoint failed"),
    }

    // 2. Summarise further if still too big.
    if estimate_tokens(history) <= budget(st, prefs) {
        return None;
    }
    // After step 1 the history is: system…, [summary], ids[covered..] messages.
    let summary_slot = usize::from(summary_text.is_some());
    let remaining = ids.len() - covered;
    if remaining <= KEEP_RECENT {
        return None;
    }
    // Summarise everything except the last KEEP_RECENT messages; end on an assistant
    // message where possible so the kept part starts with a user turn.
    let mut take = remaining - KEEP_RECENT;
    let start = base + summary_slot;
    while take > 1 && history[start + take - 1].role != "assistant" {
        take -= 1;
    }
    let through = ids[covered + take - 1];
    let mut transcript = String::new();
    if let Some(prev) = &summary_text {
        transcript.push_str(&format!("EARLIER SUMMARY:\n{prev}\n\n"));
    }
    for m in &history[start..start + take] {
        let c: String = m.content.chars().take(6000).collect();
        transcript.push_str(&format!("{}: {c}\n\n", m.role.to_uppercase()));
    }
    // Keep the request itself within budget.
    let max_chars = budget(st, prefs) * 3;
    if transcript.chars().count() > max_chars {
        transcript = transcript.chars().skip(transcript.chars().count() - max_chars).collect();
    }
    let prompt = [
        ChatMessage::new(
            "system",
            "You compress chat history. Write a faithful, dense summary of the conversation below for the assistant to continue from: \
             the user's goals and preferences, decisions made, facts and numbers established, files, commands and code that matter, \
             and open questions. Use short bullet points. Do not invent anything. Write in the language of the conversation.\n\n\
             Then add a section that starts with the line FOR LATER: and list, one per line starting with \"- \", up to five \
             self-contained facts that are not needed to continue this thread but would matter in a later conversation \
             (decisions, names, numbers, preferences, where something lives). Write each so it makes sense on its own. \
             If there are none, write \"- none\". Never put passwords, keys or tokens there.",
        ),
        ChatMessage::new("user", transcript),
    ];
    let model = if st.sbx.settings.compact_model.trim().is_empty() {
        match st.engine.title_model().await {
            Ok(model) => model,
            Err(e) => {
                tracing::warn!(error = %e, "no model for compaction; sending the full history");
                return None;
            }
        }
    } else {
        st.sbx.settings.compact_model.clone()
    };
    let wait = |deadline| async move {
        match deadline {
            Some(d) => tokio::time::sleep_until(d).await,
            None => std::future::pending().await,
        }
    };
    let permit = tokio::select! {
        p = st.engine_slots.acquire(priority) => p,
        _ = cancel.cancelled() => return None,
        _ = wait(deadline) => return None,
    };
    let preempted = permit.preempted();
    let result = tokio::select! {
        r = st.engine.complete(&model, &prompt, 1500) => r,
        _ = preempted.cancelled() => return None,
        _ = cancel.cancelled() => return None,
        _ = wait(deadline) => return None,
    };
    drop(permit);
    let answer = match result {
        Ok(s) if !s.trim().is_empty() => s.trim().to_string(),
        Ok(_) => return None,
        Err(e) => {
            tracing::warn!(error = %e, "compaction summary failed; sending the full history");
            return None;
        }
    };
    let (summary, later) = split_later(&answer);
    let summary = if summary.is_empty() { answer.clone() } else { summary };
    let saved = async {
        let mut tx = db::tenant_tx(&st.db, owner).await?;
        sqlx::query(
            "INSERT INTO conversation_summaries (id, owner_id, conversation_id, through_message_id, summary) VALUES ($1, $2, $3, $4, $5)",
        )
        .bind(db::new_id())
        .bind(owner)
        .bind(conversation_id)
        .bind(through)
        .bind(&summary)
        .execute(&mut *tx)
        .await?;
        tx.commit().await
    }
    .await;
    if let Err(e) = saved {
        tracing::warn!(error = %e, "saving summary checkpoint failed");
    }
    let mut memories_saved = 0;
    if prefs.memories && !later.is_empty() {
        match save_later(st, owner, conversation_id, &later).await {
            Ok(n) => memories_saved = n,
            Err(e) => tracing::warn!(error = %e, "saving details for later failed"),
        }
    }
    let before = estimate_tokens(history);
    history.splice(base..start + take, [ChatMessage::new("system", format!("{SUMMARY_PREFIX}{summary}"))]);
    Some(json!({
        "reason": "conversation", "messages_summarized": covered + take,
        "tokens_before": before, "tokens_after": estimate_tokens(history),
        "memories_saved": memories_saved,
    }))
}

/// Between tool steps: prune old tool output when the prompt grows past the budget.
pub fn trim_for_step(st: &AppState, history: &mut [ChatMessage], prefs: Prefs) -> Option<serde_json::Value> {
    let before = estimate_tokens(history);
    if before <= budget(st, prefs) {
        return None;
    }
    let n = prune_tool_outputs(history);
    (n > 0).then(|| json!({ "reason": "tool_output", "pruned": n, "tokens_before": before, "tokens_after": estimate_tokens(history) }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn prunes_only_old_large_tool_outputs() {
        let mut h = vec![ChatMessage::new("system", "s")];
        for i in 0..7 {
            h.push(ChatMessage::new("tool", "x".repeat(if i == 0 { 10 } else { 2000 })));
        }
        let n = prune_tool_outputs(&mut h);
        // 7 tool results, newest 4 kept, of the 3 older ones the tiny one is left alone.
        assert_eq!(n, 2);
        assert!(h[2].content.contains("pruned"));
        assert_eq!(h[1].content.len(), 10);
        assert_eq!(h[7].content.len(), 2000);
    }

    #[test]
    fn later_items_are_split_from_the_summary() {
        let (s, later) = split_later("SUMMARY:\n- user is planning a trip\n\nFOR LATER:\n- The cabin booking is under the name Rivera\n- Budget is 2,000 KWD\n");
        assert_eq!(s, "- user is planning a trip");
        assert_eq!(later, vec!["The cabin booking is under the name Rivera", "Budget is 2,000 KWD"]);
        let (s, later) = split_later("- only a summary");
        assert_eq!(s, "- only a summary");
        assert!(later.is_empty());
        let (_, later) = split_later("- a\n\nFor later:\n- none");
        assert!(later.is_empty());
        let many = (0..9).map(|i| format!("- fact {i}")).collect::<Vec<_>>().join("\n");
        assert_eq!(split_later(&format!("- s\nFOR LATER:\n{many}")).1.len(), MAX_LATER);
    }

    #[test]
    fn estimate_is_monotonic() {
        let a = vec![ChatMessage::new("user", "hello")];
        let b = vec![ChatMessage::new("user", "hello".repeat(100))];
        assert!(estimate_tokens(&b) > estimate_tokens(&a));
    }
}
