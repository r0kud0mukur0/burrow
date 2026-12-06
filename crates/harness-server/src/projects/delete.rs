//! Permanent deletion of an archived project.
//!
//! Everything runs in the caller's tenant transaction, so a failure anywhere
//! leaves the project, its chats and its goals exactly as they were. Rows
//! that reference the project without a cascading foreign key are handled
//! here explicitly; the rest cascade or are cleared by the schema:
//! members and their chat grants, map nodes/edges, pinned knowledge, the
//! code graph and learning experiments are deleted; artifacts and import
//! hints keep their row with `project_id` cleared.
use serde::{Deserialize, Serialize};
use uuid::Uuid;
use crate::{accounts, db::Tx, error::{ApiError, ApiResult}, lifeos, project_sharing, store};
use super::{Project, execution};

pub const NOT_ARCHIVED: &str = "Archive the project before deleting it";
pub const ACTIVE_RUNS: &str = "A chat in this project has a reply in progress. Stop it, or wait for it to finish, before deleting the project";

/// What happens to the project's chats.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Chats {
    /// Keep the chats as ordinary chats outside any project.
    #[default]
    Move,
    /// Delete the chats the same way deleting a single chat does.
    Delete,
}

/// Counts shown before deletion so a client can describe what will be lost.
#[derive(Debug, Serialize, sqlx::FromRow)]
pub struct Preview {
    pub project_id: Uuid,
    pub name: String,
    pub archived: bool,
    pub chats: i64,
    pub artifacts: i64,
    pub goals: i64,
    pub knowledge: i64,
    pub members: i64,
    pub active_runs: i64,
}

#[derive(Debug)]
pub struct Deleted {
    pub project: Project,
    pub chats_moved: i64,
    pub chats_deleted: i64,
    pub goals_deleted: i64,
    pub artifacts_detached: i64,
    /// Integration assignments that listed this project, as (kind, resource id, remaining project count).
    pub scopes: Vec<(String, Uuid, i32)>,
    pub conversations: Vec<Uuid>,
    pub members: Vec<Uuid>,
}

async fn active_runs(tx: &mut Tx, id: Uuid) -> sqlx::Result<i64> {
    sqlx::query_scalar(
        "SELECT count(*) FROM runs r JOIN conversations c ON c.id = r.conversation_id
         WHERE c.project_id = $1 AND r.status IN ('queued', 'running')",
    )
    .bind(id)
    .fetch_one(&mut **tx)
    .await
}

/// Owner-only preview. Members and strangers get 404, as for other owner-only project actions.
pub async fn preview(tx: &mut Tx, owner: Uuid, id: Uuid) -> ApiResult<Preview> {
    project_sharing::owner(tx, id, owner).await?;
    Ok(sqlx::query_as(
        "SELECT p.id AS project_id, p.name, p.archived,
           (SELECT count(*) FROM conversations c WHERE c.project_id = p.id AND c.deleted_at IS NULL) AS chats,
           (SELECT count(*) FROM artifacts a WHERE a.project_id = p.id) AS artifacts,
           (SELECT count(*) FROM lifeos_items i WHERE i.project_id = p.id) AS goals,
           (SELECT count(*) FROM context_knowledge k WHERE k.project_id = p.id) AS knowledge,
           (SELECT count(*) FROM project_members m WHERE m.project_id = p.id) AS members,
           (SELECT count(*) FROM runs r JOIN conversations c ON c.id = r.conversation_id
              WHERE c.project_id = p.id AND r.status IN ('queued', 'running')) AS active_runs
         FROM projects p WHERE p.id = $1",
    )
    .bind(id)
    .fetch_one(&mut **tx)
    .await?)
}

/// Delete an archived project the caller owns. The caller commits.
pub async fn delete(tx: &mut Tx, owner: Uuid, id: Uuid, chats: Chats) -> ApiResult<Deleted> {
    project_sharing::owner(tx, id, owner).await?;
    // The exclusive lease waits for admitted tool calls, like archive does.
    execution::lock(tx, id, false).await?;
    let project = super::locked(tx, id).await?;
    if !project.archived {
        return Err(ApiError::Conflict(NOT_ARCHIVED.into()));
    }
    // Archived projects admit no new replies, so this check cannot be raced by a new run.
    if active_runs(tx, id).await? > 0 {
        return Err(ApiError::Conflict(ACTIVE_RUNS.into()));
    }
    let members: Vec<Uuid> = sqlx::query_scalar("SELECT user_id FROM project_members WHERE project_id = $1")
        .bind(id)
        .fetch_all(&mut **tx)
        .await?;
    let conversations: Vec<Uuid> = sqlx::query_scalar(
        "SELECT id FROM conversations WHERE project_id = $1 AND deleted_at IS NULL ORDER BY id FOR UPDATE",
    )
    .bind(id)
    .fetch_all(&mut **tx)
    .await?;
    let (mut chats_moved, mut chats_deleted) = (0, 0);
    if chats == Chats::Delete {
        for chat in &conversations {
            if store::delete_conversation(tx, *chat).await? {
                chats_deleted += 1;
            }
        }
    } else {
        chats_moved = conversations.len() as i64;
    }
    // conversations -> projects has no ON DELETE rule. Detach every chat,
    // including ones deleted earlier (soft-deleted rows still hold the key).
    sqlx::query("UPDATE conversations SET project_id = NULL WHERE project_id = $1")
        .bind(id)
        .execute(&mut **tx)
        .await?;

    // Goals belong to the project. Their children cascade through parent_id and
    // their criteria through item_id. A routed capture keeps its row as source
    // evidence, but its RESTRICT link to the deleted goal is cleared.
    lifeos::lock_plan(tx).await?;
    let goals_deleted: i64 = sqlx::query_scalar(
        "WITH RECURSIVE doomed AS (
             SELECT id FROM lifeos_items WHERE project_id = $1
             UNION SELECT i.id FROM lifeos_items i JOIN doomed d ON i.parent_id = d.id
         ), cleared AS (
             UPDATE lifeos_captures SET routed_item_id = NULL, updated_at = now()
             WHERE routed_item_id IN (SELECT id FROM doomed) RETURNING 1
         )
         SELECT count(*) FROM doomed",
    )
    .bind(id)
    .fetch_one(&mut **tx)
    .await?;
    sqlx::query("DELETE FROM lifeos_items WHERE project_id = $1").bind(id).execute(&mut **tx).await?;

    // Integration assignments narrow: an empty selected list means "no
    // project", never "all projects" (a missing row would mean all).
    let scopes: Vec<(String, Uuid, i32)> = sqlx::query_as(
        "UPDATE integration_scopes SET project_ids = array_remove(project_ids, $1)
         WHERE $1 = ANY(project_ids) RETURNING kind, resource_id, cardinality(project_ids)",
    )
    .bind(id)
    .fetch_all(&mut **tx)
    .await?;

    let artifacts_detached: i64 = sqlx::query_scalar("SELECT count(*) FROM artifacts WHERE project_id = $1")
        .bind(id)
        .fetch_one(&mut **tx)
        .await?;
    sqlx::query("DELETE FROM projects WHERE id = $1").bind(id).execute(&mut **tx).await?;

    accounts::audit(
        &mut **tx,
        owner,
        "project.delete",
        Some(owner),
        None,
        serde_json::json!({
            "project_id": id, "name": project.name, "kind": project.kind, "chats": chats,
            "chats_moved": chats_moved, "chats_deleted": chats_deleted, "goals_deleted": goals_deleted,
            "artifacts_detached": artifacts_detached, "members_removed": members.len(),
            "integration_scopes": scopes.iter().map(|(kind, resource, left)| serde_json::json!({"kind": kind, "resource_id": resource, "remaining_projects": left})).collect::<Vec<_>>(),
        }),
    )
    .await?;
    Ok(Deleted { project, chats_moved, chats_deleted, goals_deleted, artifacts_detached, scopes, conversations, members })
}

/// The folder a sandbox project owns inside the user's VM, as (scope root, entry).
/// Only the server-assigned `/workspace/projects/<id>` layout qualifies; agent
/// projects point at a user's own directory and are never removed.
pub fn sandbox_folder(project: &Project) -> Option<(&'static str, String)> {
    let name = project.id.to_string();
    (project.kind == "sandbox" && project.workspace_root == format!("/workspace/projects/{name}")).then_some(("/workspace/projects", name))
}

#[cfg(test)]
mod unit {
    use super::*;
    fn project(kind: &str, root: String) -> Project {
        let now = chrono::Utc::now();
        Project { id: Uuid::now_v7(), name: "P".into(), kind: kind.into(), workspace_root: root, agent_session_id: None, agent_host: None, archived: true, revision: 1, map_freshness: "unobserved".into(), instructions: String::new(), created_at: now, updated_at: now, document_set: serde_json::json!({"mode":"off"}), github_account_id: None, github_repository: None }
    }
    #[test]
    fn only_server_assigned_sandbox_folders_are_removed() {
        let mut p = project("sandbox", String::new());
        p.workspace_root = format!("/workspace/projects/{}", p.id);
        assert_eq!(sandbox_folder(&p), Some(("/workspace/projects", p.id.to_string())));
        for root in ["/workspace", "/workspace/projects", "/workspace/projects/../etc", "C:/repo"] {
            assert_eq!(sandbox_folder(&project("sandbox", root.into())), None, "{root}");
        }
        // Another project's folder never matches this project's id.
        let other = format!("/workspace/projects/{}", Uuid::now_v7());
        assert_eq!(sandbox_folder(&project("sandbox", other)), None);
        let mut agent = project("agent", String::new());
        agent.workspace_root = format!("/workspace/projects/{}", agent.id);
        assert_eq!(sandbox_folder(&agent), None);
    }
    #[test]
    fn chats_mode_parses_and_defaults_to_move() {
        assert_eq!(Chats::default(), Chats::Move);
        assert_eq!(serde_json::from_value::<Chats>(serde_json::json!("delete")).unwrap(), Chats::Delete);
        assert_eq!(serde_json::from_value::<Chats>(serde_json::json!("move")).unwrap(), Chats::Move);
        assert!(serde_json::from_value::<Chats>(serde_json::json!("purge")).is_err());
    }
}
