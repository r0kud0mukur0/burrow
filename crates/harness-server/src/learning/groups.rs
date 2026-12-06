//! Skills grouped by the tool they are for (Stripe, Twilio, Django ...).
//!
//! A group is on everywhere, or off with a list of projects it is on for.
//! The group's choice is copied onto every member's project assignment
//! (`integration_scopes`), which chat skill selection already obeys, so a
//! skill in an "off" group is never offered outside its projects.
//!
//! When a project chat mentions a tool whose group is off there, Burrow
//! suggests turning the group on for that project (once per project/group).
use crate::db::Tx;
use serde::Serialize;
use uuid::Uuid;

/// key, display name, skill-name prefixes, words that show the tool is in use.
pub struct Tool {
    pub key: &'static str,
    pub name: &'static str,
    pub prefixes: &'static [&'static str],
    pub keywords: &'static [&'static str],
}

macro_rules! tool {
    ($key:literal, $name:literal, [$($p:literal),*], [$($k:literal),*]) => {
        Tool { key: $key, name: $name, prefixes: &[$($p),*], keywords: &[$($k),*] }
    };
}

/// Built-in catalog. A skill joins the first tool whose prefix matches its
/// name (`stripe` or `stripe-...`) or whose key equals its category.
pub const CATALOG: &[Tool] = &[
    tool!("twilio", "Twilio", ["twilio", "sendgrid"], ["twilio", "sendgrid"]),
    tool!("zoom", "Zoom", ["zoom"], ["zoom api", "zoom sdk", "zoom app", "zoom meeting sdk"]),
    tool!("shopify", "Shopify", ["shopify", "liquid"], ["shopify", "liquid theme"]),
    tool!("vercel", "Vercel", ["vercel"], ["vercel"]),
    tool!("nextjs", "Next.js", ["nextjs", "next"], ["next.js", "nextjs"]),
    tool!("remotion", "Remotion", ["remotion"], ["remotion"]),
    tool!("figma", "Figma", ["figma"], ["figma"]),
    tool!("huggingface", "Hugging Face", ["huggingface", "hf"], ["hugging face", "huggingface", "hf hub"]),
    tool!("azure", "Azure", ["azure", "aks"], ["azure", "aks"]),
    tool!("canva", "Canva", ["canva"], ["canva"]),
    tool!("expo", "Expo and React Native", ["expo", "react-native"], ["expo", "react native"]),
    tool!("revenuecat", "RevenueCat", ["revenuecat", "rc"], ["revenuecat", "paywall", "in-app purchase"]),
    tool!("stripe", "Stripe", ["stripe"], ["stripe"]),
    tool!("adobe", "Adobe", ["adobe"], ["adobe", "photoshop", "illustrator"]),
    tool!("cloudflare", "Cloudflare", ["cloudflare", "workers", "wrangler"], ["cloudflare", "wrangler", "workers kv"]),
    tool!("django", "Django", ["django"], ["django"]),
    tool!("laravel", "Laravel", ["laravel"], ["laravel", "php artisan"]),
    tool!("android", "Android and Kotlin", ["kotlin", "android", "compose"], ["kotlin", "android", "jetpack compose"]),
    tool!("java", "Java and Spring", ["java", "springboot", "spring", "quarkus"], ["java", "spring boot", "quarkus", "maven", "gradle"]),
    tool!("dotnet", ".NET and C#", ["dotnet", "csharp"], [".net", "c#", "dotnet", "asp.net"]),
    tool!("notion", "Notion", ["notion"], ["notion"]),
    tool!("gemini", "Gemini", ["gemini"], ["gemini"]),
    tool!("openai", "OpenAI", ["openai"], ["openai", "chatgpt app"]),
    tool!("airtable", "Airtable", ["airtable"], ["airtable"]),
    tool!("circleci", "CircleCI", ["circleci"], ["circleci"]),
    tool!("temporal", "Temporal", ["temporal"], ["temporal workflow", "temporal.io"]),
    tool!("omniverse", "NVIDIA Omniverse", ["omniverse", "isaac"], ["omniverse", "isaac sim", "usd stage"]),
    tool!("golang", "Go", ["golang", "go"], ["golang", "go.mod"]),
    tool!("perl", "Perl", ["perl"], ["perl"]),
    tool!("cpp", "C and C++", ["cpp", "cmake"], ["c++", "cmake"]),
    tool!("python", "Python", ["python", "pytorch"], ["python", "pytest", "pytorch"]),
    tool!("react", "React", ["react"], ["react", "jsx"]),
    tool!("vue", "Vue", ["vue", "nuxt"], ["vue", "nuxt"]),
    tool!("angular", "Angular", ["angular"], ["angular"]),
    tool!("flutter", "Flutter", ["flutter", "dart"], ["flutter", "dart"]),
    tool!("supabase", "Supabase", ["supabase"], ["supabase"]),
    tool!("databases", "Databases", ["postgres", "redis", "mongodb", "mysql"], ["postgres", "postgresql", "redis", "mongodb", "mysql"]),
    tool!("containers", "Docker and Kubernetes", ["docker", "kubernetes", "k8s", "helm"], ["docker", "dockerfile", "kubernetes", "k8s", "helm chart"]),
    tool!("bio", "Bioinformatics", ["ngs", "ncbi", "boltz", "bio"], ["genome", "rna-seq", "sequencing", "ncbi", "protein design"]),
    tool!("healthcare", "Healthcare", ["healthcare", "fhir", "hipaa"], ["fhir", "hipaa", "healthcare"]),
    tool!("google-workspace", "Google Workspace", ["google"], ["google docs", "google sheets", "google slides", "gmail"]),
    tool!("trailmark", "Trailmark", ["trailmark"], ["trailmark"]),
    tool!("hyperframes", "HyperFrames", ["hyperframes"], ["hyperframes"]),
    tool!("ito", "Itô markets", ["ito"], ["itô", "ito basket"]),
    tool!("homelab", "Home lab", ["homelab", "pihole", "wireguard"], ["pihole", "pi-hole", "wireguard", "vlan", "proxmox"]),
    tool!("threejs", "Three.js", ["threejs", "three"], ["three.js", "threejs", "webgl"]),
    tool!("jira", "Jira", ["jira"], ["jira"]),
    tool!("linear", "Linear", ["linear"], ["linear issue", "linear.app"]),
    tool!("sentry", "Sentry", ["sentry"], ["sentry"]),
    tool!("artifact-templates", "Artifact templates", ["artifact-template"], ["artifact template"]),
];

pub fn tool(key: &str) -> Option<&'static Tool> {
    CATALOG.iter().find(|t| t.key == key)
}

/// The catalog tool a skill belongs to, by its name or category.
pub fn classify(name: &str, category: &str) -> Option<&'static Tool> {
    let prefixed = |p: &str| name == p || name.strip_prefix(p).is_some_and(|rest| rest.starts_with('-'));
    CATALOG.iter().find(|t| t.prefixes.iter().any(|p| prefixed(p))).or_else(|| CATALOG.iter().find(|t| t.key == category))
}

/// Does `keyword` appear in `text` as a whole word (both already lowercase)?
pub fn mentions(text: &str, keyword: &str) -> bool {
    if keyword.len() < 2 {
        return false;
    }
    let edge = |c: Option<char>| c.is_none_or(|c| !c.is_alphanumeric());
    let mut from = 0;
    while let Some(i) = text[from..].find(keyword) {
        let at = from + i;
        let end = at + keyword.len();
        if edge(text[..at].chars().next_back()) && edge(text[end..].chars().next()) {
            return true;
        }
        from = at + keyword.chars().next().map_or(1, char::len_utf8);
    }
    false
}

#[derive(Clone, Debug, Serialize, sqlx::FromRow)]
pub struct Group {
    pub key: String,
    pub name: String,
    pub keywords: Vec<String>,
    pub everywhere: bool,
    pub project_ids: Vec<Uuid>,
    pub skills: i64,
    pub skill_names: Vec<String>,
}

pub async fn list(tx: &mut Tx) -> sqlx::Result<Vec<Group>> {
    sqlx::query_as(
        "SELECT g.key, g.name, g.keywords, g.everywhere, g.project_ids,
                count(s.id) AS skills, COALESCE(array_agg(s.name ORDER BY s.name) FILTER (WHERE s.id IS NOT NULL), '{}') AS skill_names
         FROM skill_groups g LEFT JOIN skills s ON s.tool_group = g.key AND s.state <> 'archived'
         GROUP BY g.key, g.name, g.keywords, g.everywhere, g.project_ids ORDER BY g.name",
    )
    .fetch_all(&mut **tx)
    .await
}

pub async fn get(tx: &mut Tx, key: &str) -> sqlx::Result<Option<Group>> {
    Ok(list(tx).await?.into_iter().find(|g| g.key == key))
}

/// Make sure a group row exists (catalog name and keywords for catalog keys).
async fn ensure(tx: &mut Tx, owner: Uuid, key: &str, name: Option<&str>) -> sqlx::Result<()> {
    let t = tool(key);
    let name = name.map(str::to_string).or(t.map(|t| t.name.to_string())).unwrap_or_else(|| key.to_string());
    let keywords: Vec<String> = t.map(|t| t.keywords.iter().map(|k| k.to_string()).collect()).unwrap_or_else(|| vec![key.replace('-', " ")]);
    sqlx::query("INSERT INTO skill_groups (owner_id, key, name, keywords) VALUES ($1, $2, $3, $4) ON CONFLICT DO NOTHING")
        .bind(owner)
        .bind(key)
        .bind(name)
        .bind(keywords)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

/// Copy the group's on/off choice onto each member skill's project assignment.
async fn apply(tx: &mut Tx, owner: Uuid, key: &str) -> sqlx::Result<()> {
    sqlx::query(
        "INSERT INTO integration_scopes (owner_id, kind, resource_id, all_projects, project_ids)
         SELECT $1, 'skill', s.id, g.everywhere,
                CASE WHEN g.everywhere THEN '{}'::uuid[]
                     ELSE ARRAY(SELECT p FROM unnest(g.project_ids) p WHERE EXISTS (SELECT 1 FROM projects WHERE id = p)) END
         FROM skills s JOIN skill_groups g ON g.key = s.tool_group AND g.owner_id = $1
         WHERE s.tool_group = $2
         ON CONFLICT (owner_id, kind, resource_id) DO UPDATE SET all_projects = EXCLUDED.all_projects, project_ids = EXCLUDED.project_ids",
    )
    .bind(owner)
    .bind(key)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

/// Put every ungrouped skill that matches the catalog into its group.
/// New groups start on everywhere, so grouping alone changes nothing.
/// Skills joining a group that is off take on its project choice.
pub async fn auto_group(tx: &mut Tx, owner: Uuid) -> sqlx::Result<usize> {
    let rows: Vec<(Uuid, String, String)> =
        sqlx::query_as("SELECT id, name, category FROM skills WHERE tool_group IS NULL").fetch_all(&mut **tx).await?;
    let mut touched = std::collections::BTreeSet::new();
    let mut n = 0;
    for (id, name, category) in rows {
        let Some(t) = classify(&name, &category) else { continue };
        ensure(tx, owner, t.key, None).await?;
        sqlx::query("UPDATE skills SET tool_group = $2 WHERE id = $1").bind(id).bind(t.key).execute(&mut **tx).await?;
        touched.insert(t.key);
        n += 1;
    }
    for key in touched {
        let on: bool = sqlx::query_scalar("SELECT everywhere FROM skill_groups WHERE key = $1").bind(key).fetch_one(&mut **tx).await?;
        if !on {
            apply(tx, owner, key).await?;
        }
    }
    Ok(n)
}

/// Move one skill into a group (created if new) or out of any group (`None`).
/// Leaving a group puts the skill back on everywhere; it is marked with an
/// empty group so automatic grouping leaves it alone.
pub async fn assign(tx: &mut Tx, owner: Uuid, skill: Uuid, key: Option<&str>) -> sqlx::Result<()> {
    if let Some(key) = key {
        ensure(tx, owner, key, None).await?;
    }
    sqlx::query("UPDATE skills SET tool_group = $2 WHERE id = $1").bind(skill).bind(key.unwrap_or("")).execute(&mut **tx).await?;
    match key {
        Some(key) => apply(tx, owner, key).await,
        None => {
            sqlx::query("DELETE FROM integration_scopes WHERE kind = 'skill' AND resource_id = $1").bind(skill).execute(&mut **tx).await?;
            Ok(())
        }
    }
}

/// Turn a group on everywhere, or off except for `projects`.
pub async fn set(tx: &mut Tx, owner: Uuid, key: &str, everywhere: bool, mut projects: Vec<Uuid>, name: Option<&str>, keywords: Option<Vec<String>>) -> sqlx::Result<()> {
    if everywhere {
        projects.clear();
    }
    projects.sort_unstable();
    projects.dedup();
    ensure(tx, owner, key, name).await?;
    sqlx::query(
        "UPDATE skill_groups SET everywhere = $2, project_ids = $3, name = COALESCE($4, name), keywords = COALESCE($5, keywords), updated_at = now() WHERE key = $1",
    )
    .bind(key)
    .bind(everywhere)
    .bind(&projects)
    .bind(name)
    .bind(keywords)
    .execute(&mut **tx)
    .await?;
    apply(tx, owner, key).await
}

#[derive(Clone, Debug, Serialize, sqlx::FromRow)]
pub struct Suggestion {
    pub id: Uuid,
    pub project_id: Uuid,
    pub project_name: String,
    pub tool_group: String,
    pub group_name: String,
    pub skills: i64,
    pub conversation_id: Option<Uuid>,
    pub reason: String,
    pub status: String,
    pub created_at: chrono::DateTime<chrono::Utc>,
}

const SUGGESTION_SELECT: &str = "SELECT x.id, x.project_id, p.name AS project_name, x.tool_group, g.name AS group_name,
        (SELECT count(*) FROM skills s WHERE s.tool_group = x.tool_group AND s.state <> 'archived') AS skills,
        x.conversation_id, x.reason, x.status, x.created_at
     FROM skill_group_suggestions x JOIN projects p ON p.id = x.project_id JOIN skill_groups g ON g.key = x.tool_group";

pub async fn suggestions(tx: &mut Tx, status: Option<&str>, project: Option<Uuid>) -> sqlx::Result<Vec<Suggestion>> {
    sqlx::query_as(&format!(
        "{SUGGESTION_SELECT} WHERE ($1::text IS NULL OR x.status = $1) AND ($2::uuid IS NULL OR x.project_id = $2) ORDER BY x.created_at DESC LIMIT 200"
    ))
    .bind(status)
    .bind(project)
    .fetch_all(&mut **tx)
    .await
}

pub async fn suggestion(tx: &mut Tx, id: Uuid) -> sqlx::Result<Option<Suggestion>> {
    sqlx::query_as(&format!("{SUGGESTION_SELECT} WHERE x.id = $1")).bind(id).fetch_optional(&mut **tx).await
}

/// Groups that are off in this conversation's project and that `text`
/// mentions get a pending suggestion, unless one was ever made for that
/// project and group. Returns the new suggestions.
pub async fn detect(tx: &mut Tx, owner: Uuid, conversation: Uuid, text: &str) -> sqlx::Result<Vec<Suggestion>> {
    let project: Option<Uuid> =
        sqlx::query_scalar("SELECT project_id FROM conversations WHERE id = $1 AND deleted_at IS NULL").bind(conversation).fetch_optional(&mut **tx).await?.flatten();
    let Some(project) = project else { return Ok(vec![]) };
    let candidates: Vec<(String, String, Vec<String>)> = sqlx::query_as(
        "SELECT g.key, g.name, g.keywords FROM skill_groups g
         WHERE NOT g.everywhere AND NOT ($1 = ANY(g.project_ids))
           AND EXISTS (SELECT 1 FROM skills s WHERE s.tool_group = g.key AND s.state <> 'archived')
           AND NOT EXISTS (SELECT 1 FROM skill_group_suggestions x WHERE x.project_id = $1 AND x.tool_group = g.key)",
    )
    .bind(project)
    .fetch_all(&mut **tx)
    .await?;
    if candidates.is_empty() {
        return Ok(vec![]);
    }
    let text = text.chars().take(20_000).collect::<String>().to_lowercase();
    let mut out = vec![];
    for (key, name, keywords) in candidates {
        let Some(hit) = keywords.iter().map(|k| k.to_lowercase()).find(|k| mentions(&text, k)) else { continue };
        let id = Uuid::now_v7();
        let reason = format!("This chat mentioned “{hit}”, and the {name} skills are off in this project.");
        sqlx::query(
            "INSERT INTO skill_group_suggestions (id, owner_id, project_id, tool_group, conversation_id, reason) VALUES ($1, $2, $3, $4, $5, $6) ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(owner)
        .bind(project)
        .bind(&key)
        .bind(conversation)
        .bind(&reason)
        .execute(&mut **tx)
        .await?;
        if let Some(s) = suggestion(tx, id).await? {
            out.push(s);
        }
    }
    Ok(out)
}

/// Accept (turn the group on for the project) or dismiss a suggestion.
pub async fn decide(tx: &mut Tx, owner: Uuid, id: Uuid, accept: bool) -> sqlx::Result<Option<Suggestion>> {
    let Some(s) = suggestion(tx, id).await? else { return Ok(None) };
    if accept {
        let g: Option<(bool, Vec<Uuid>)> =
            sqlx::query_as("SELECT everywhere, project_ids FROM skill_groups WHERE key = $1").bind(&s.tool_group).fetch_optional(&mut **tx).await?;
        if let Some((everywhere, mut projects)) = g
            && !everywhere
            && !projects.contains(&s.project_id)
        {
            projects.push(s.project_id);
            set(tx, owner, &s.tool_group, false, projects, None, None).await?;
        }
    }
    sqlx::query("UPDATE skill_group_suggestions SET status = $2, decided_at = now() WHERE id = $1")
        .bind(id)
        .bind(if accept { "accepted" } else { "dismissed" })
        .execute(&mut **tx)
        .await?;
    suggestion(tx, id).await
}

#[cfg(test)]
mod unit {
    use super::*;

    #[test]
    fn classifies_by_prefix_then_category() {
        assert_eq!(classify("stripe", "general").map(|t| t.key), Some("stripe"));
        assert_eq!(classify("stripe-webhooks", "general").map(|t| t.key), Some("stripe"));
        assert_eq!(classify("stripes", "general").map(|t| t.key), None);
        assert_eq!(classify("rc-backend", "general").map(|t| t.key), Some("revenuecat"));
        assert_eq!(classify("paywall-help", "revenuecat").map(|t| t.key), Some("revenuecat"));
        assert_eq!(classify("brainstorming", "superpowers").map(|t| t.key), None);
    }

    #[test]
    fn mentions_whole_words_only() {
        assert!(mentions("set up stripe checkout", "stripe"));
        assert!(mentions("use next.js 15", "next.js"));
        assert!(mentions("write it in c++.", "c++"));
        assert!(!mentions("pinstripes everywhere", "stripe"));
        assert!(!mentions("reactive streams", "react"));
        assert!(mentions("é stripe", "stripe"));
    }
}

/// Look for tools mentioned in a live chat turn and notify about new
/// suggestions. Runs beside the chat; failures only log.
pub fn suggest_in_background(state: &crate::AppState, owner: Uuid, conversation: Uuid, text: String) {
    let st = state.clone();
    tokio::spawn(async move {
        let r: anyhow::Result<()> = async {
            let mut tx = crate::db::tenant_tx(&st.db, owner).await?;
            let found = detect(&mut tx, owner, conversation, &text).await?;
            tx.commit().await?;
            for s in found {
                let title = format!("Turn on {} skills for {}?", s.group_name, s.project_name);
                let body = format!("{} {} skills are waiting. Open Skills → Groups to turn them on for this project.", s.reason, s.skills);
                crate::autonomy::inbox::deliver(
                    &st,
                    owner,
                    crate::autonomy::inbox::NewItem {
                        kind: "skill_suggestion",
                        title: &title,
                        body: &body,
                        conversation_id: s.conversation_id,
                        run_id: None,
                        schedule_id: None,
                        import_id: None,
                    },
                    true,
                )
                .await?;
            }
            Ok(())
        }
        .await;
        if let Err(e) = r {
            tracing::warn!(error = format!("{e:#}"), "skill group suggestion failed");
        }
    });
}

/// Decisions are scoped to the executing project, never a model-supplied project id.
pub fn tool_definition()->serde_json::Value {serde_json::json!({"type":"function","function":{"name":"skill_group","description":"List pending skill-group suggestions for this project, or accept/dismiss one when the user requests it (including a reply to a quoted skill notification). Accept enables that group only in this project.","parameters":{"type":"object","properties":{"action":{"type":"string","enum":["list","accept","dismiss"]},"suggestion_id":{"type":"string"}},"required":["action"],"additionalProperties":false}}})}
pub async fn run_tool(st:&crate::AppState,owner:Uuid,project:&crate::projects::execution::Context,args:&serde_json::Value)->anyhow::Result<crate::tools::ToolOutput> {
    let _lease=crate::projects::execution::lease(&st.db,owner,project).await?;
    let mut tx=crate::db::tenant_tx(&st.db,owner).await?;
    crate::project_sharing::owner(&mut tx,project.id,owner).await?;
    let result=match args["action"].as_str().unwrap_or("") {
        "list"=>serde_json::json!({"data":suggestions(&mut tx,Some("pending"),Some(project.id)).await?}),
        action @ ("accept"|"dismiss")=>{
            let id:Uuid=args["suggestion_id"].as_str().ok_or_else(||anyhow::anyhow!("Choose a suggestion id from list"))?.parse()?;
            let s=suggestion(&mut tx,id).await?.ok_or_else(||anyhow::anyhow!("Suggestion not found"))?;
            anyhow::ensure!(s.project_id==project.id,"Suggestion belongs to another project");
            serde_json::json!(decide(&mut tx,owner,id,action=="accept").await?)
        }
        _=>anyhow::bail!("Use list, accept or dismiss"),
    };
    tx.commit().await?;
    st.events.publish(owner,"learning.updated",serde_json::json!({"project_id":project.id}));
    Ok(crate::tools::ToolOutput{text:result.to_string(),sources:vec![]})
}

#[cfg(test)] mod tool_tests {
    use super::*;
    use crate::{autonomy::tests as at,db};
    use serde_json::json;
    #[tokio::test] async fn quoted_suggestion_action_cannot_enable_another_projects_skills() {
        let Some(db)=at::pool().await else{return};let owner=at::user(&db,"skill-action").await;
        let st=at::test_state(db.clone(),"127.0.0.1:1".parse().unwrap()).await;
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();
        let a=crate::projects::create(&mut tx,owner,serde_json::from_value(json!({"name":"A","kind":"sandbox"})).unwrap()).await.unwrap();
        let b=crate::projects::create(&mut tx,owner,serde_json::from_value(json!({"name":"B","kind":"sandbox"})).unwrap()).await.unwrap();
        set(&mut tx,owner,"containers",false,vec![],None,None).await.unwrap();let id=Uuid::now_v7();
        sqlx::query("INSERT INTO skill_group_suggestions(id,owner_id,project_id,tool_group,reason) VALUES($1,$2,$3,'containers','Docker requested')").bind(id).bind(owner).bind(a.id).execute(&mut *tx).await.unwrap();tx.commit().await.unwrap();
        let args=json!({"action":"accept","suggestion_id":id});
        assert!(run_tool(&st,owner,&(&b).into(),&args).await.is_err());
        let result=run_tool(&st,owner,&(&a).into(),&args).await.unwrap();assert!(result.text.contains("accepted"));
        let mut tx=db::tenant_tx(&db,owner).await.unwrap();let group=get(&mut tx,"containers").await.unwrap().unwrap();assert!(!group.everywhere);assert_eq!(group.project_ids,vec![a.id]);tx.commit().await.unwrap();
    }
}
