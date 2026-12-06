//! Feedback: validation and sanitising (no database), RLS and admin access
//! (`HARNESS_TEST_DATABASE_URL`), and the HTTP endpoints (`DATABASE_URL`, the
//! e2e fixture). Database tests are skipped, and say so, without those.

use reqwest::{Method as M, StatusCode};
use serde_json::json;
use sqlx::PgPool;
use uuid::Uuid;

use super::*;
use crate::{accounts, db};

// ---------- validation (no database) ----------

fn input(v: Value) -> FeedbackIn {
    serde_json::from_value(v).unwrap()
}

#[test]
fn feedback_validate_trims_defaults_and_refuses_bad_input() {
    let f = input(json!({ "message": "  The send button overlaps  ", "page": " /#/chats " })).validate().unwrap();
    assert_eq!(f.message, "The send button overlaps");
    assert_eq!(f.page, "/#/chats");
    assert_eq!(f.client, "web");
    assert!(f.section.is_none() && f.image_ids.is_empty());

    assert!(input(json!({ "message": "   " })).validate().unwrap_err().contains("message"));
    assert!(input(json!({ "message": "x".repeat(MAX_MESSAGE + 1) })).validate().is_err());
    assert!(input(json!({ "message": "x".repeat(MAX_MESSAGE) })).validate().is_ok());
    assert!(input(json!({ "message": "hi", "client": "android" })).validate().is_err());
    assert_eq!(input(json!({ "message": "hi", "client": "IOS" })).validate().unwrap().client, "ios");
    assert!(input(json!({ "message": "hi", "page": "p".repeat(MAX_PAGE + 1) })).validate().is_err());
    assert!(input(json!({ "message": "hi", "app_version": "v".repeat(MAX_VERSION + 1) })).validate().is_err());
    assert!(input(json!({ "message": "hi", "viewport": "1024x768" })).validate().is_err());
    assert!(input(json!({ "message": "hi", "viewport": { "width": "wide" } })).validate().is_err());
    assert!(input(json!({ "message": "hi", "viewport": { "width": 1024, "height": 768, "dpr": 2 } })).validate().is_ok());
    let many: Vec<Uuid> = (0..=MAX_IMAGES).map(|_| Uuid::now_v7()).collect();
    assert!(input(json!({ "message": "hi", "image_ids": many })).validate().unwrap_err().contains("pictures"));
    let one = Uuid::now_v7();
    let f = input(json!({ "message": "hi", "image_ids": [one, one] })).validate().unwrap();
    assert_eq!(f.image_ids, vec![one], "duplicates collapse");
}

#[test]
fn feedback_section_is_clipped_and_sanitised() {
    let long_text = format!("  {}  ", "word ".repeat(1000));
    let html = format!(
        r#"<div id="x" onclick="steal()" data-a='1'><script>alert(1)</script><a href="javascript:alert(2)" ONMOUSEOVER=bad>go</a><img/onerror=x src=a.png>{}</div>"#,
        "<p>filler</p>".repeat(1000)
    );
    let f = input(json!({ "message": "hi", "section": {
        "selector": "#x", "text": long_text, "html": html, "rect": { "x": 1, "y": 2, "width": 3, "height": 4 }
    } }))
    .validate()
    .unwrap();
    let s = f.section.unwrap();
    assert_eq!(s.selector, "#x");
    assert_eq!(s.text.chars().count(), MAX_SECTION_TEXT);
    assert!(!s.text.starts_with(' ') && !s.text.contains("  "));
    assert!(s.html.chars().count() <= MAX_SECTION_HTML);
    let lower = s.html.to_lowercase();
    for bad in ["<script", "alert(1)", "onclick", "onmouseover", "onerror", "javascript:"] {
        assert!(!lower.contains(bad), "{bad} survived: {}", &s.html[..200]);
    }
    assert!(s.html.starts_with(r#"<div id="x" data-a='1'>"#), "{}", &s.html[..80]);
    assert!(input(json!({ "message": "hi", "section": { "selector": "s".repeat(MAX_SELECTOR + 1) } })).validate().is_err());
    assert!(input(json!({ "message": "hi", "section": { "selector": "#a", "rect": [1, 2] } })).validate().is_err());
    // An empty section is no section.
    assert!(input(json!({ "message": "hi", "section": { "selector": " " } })).validate().unwrap().section.is_none());
}

#[test]
fn feedback_sanitize_handles_unterminated_and_other_embeds() {
    assert_eq!(sanitize_html("<p>a</p><script>never closed"), "<p>a</p>");
    assert_eq!(sanitize_html("<p>a</p><iframe src=x></iframe><style>p{}</style><b>b</b>"), "<p>a</p><b>b</b>");
    assert_eq!(sanitize_html("<a href=' JavaScript :x'>y</a>"), "<a href=' blocked:x'>y</a>");
    assert_eq!(clip("héllo", 2), "hé");
    assert_eq!(clip("hi", 10), "hi");
}

#[test]
fn feedback_patch_validation() {
    let p = |v: Value| serde_json::from_value::<FeedbackPatch>(v).unwrap().validate();
    assert!(p(json!({})).is_err());
    assert!(p(json!({ "status": "done" })).is_err());
    assert!(p(json!({ "status": "resolved" })).is_ok());
    assert!(p(json!({ "admin_note": "fixed in 1.2" })).is_ok());
    assert!(p(json!({ "admin_note": "n".repeat(MAX_NOTE + 1) })).is_err());
}

// ---------- database: RLS and admin access ----------

async fn pool() -> Option<PgPool> {
    let url = std::env::var("HARNESS_TEST_DATABASE_URL").ok()?;
    Some(db::connect(&url).await.expect("test database"))
}

macro_rules! need_db {
    () => {
        match pool().await {
            Some(p) => p,
            None => {
                eprintln!("skipped: HARNESS_TEST_DATABASE_URL is not set");
                return;
            }
        }
    };
}

async fn user(db: &PgPool) -> Uuid {
    let email = format!("fb-{}@test.local", Uuid::now_v7().simple());
    accounts::create_user(db, &email, "Feedback Tester", "user", None).await.unwrap().id
}

async fn image_file(db: &PgPool, owner: Uuid, kind: &str) -> Uuid {
    let id = db::new_id();
    let mut tx = db::tenant_tx(db, owner).await.unwrap();
    sqlx::query("INSERT INTO files (id, owner_id, name, mime, size_bytes, sha256, kind, status) VALUES ($1, $2, 'shot.png', 'image/png', 10, 'x', $3, 'ready')")
        .bind(id)
        .bind(owner)
        .bind(kind)
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    id
}

fn new(message: &str, images: Vec<Uuid>) -> NewFeedback {
    input(json!({
        "message": message, "page": "/#/settings", "client": "web", "app_version": "ui-test",
        "viewport": { "width": 1280, "height": 800 },
        "section": { "selector": "#composer > button.send-btn", "text": "Send", "html": "<button>Send</button>", "rect": { "x": 1, "y": 2, "width": 30, "height": 20 } },
        "image_ids": images,
    }))
    .validate()
    .unwrap()
}

#[tokio::test]
async fn feedback_rls_authors_see_only_their_own() {
    let db = need_db!();
    let (a, b) = (user(&db).await, user(&db).await);
    let img = image_file(&db, a, "image").await;
    let made = create(&db, a, new("A's note", vec![img])).await.unwrap();
    assert_eq!(made["section"]["selector"], json!("#composer > button.send-btn"));
    assert_eq!(made["images"][0]["url"], json!(format!("/v1/files/{img}/content")));
    assert_eq!(made["status"], json!("new"));
    assert!(made.get("author").is_none(), "authors don't get the admin-only author block");

    assert_eq!(list_mine(&db, a, 50).await.unwrap().len(), 1);
    assert!(list_mine(&db, b, 50).await.unwrap().is_empty());
    let mut tx = db::tenant_tx(&db, b).await.unwrap();
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM feedback").fetch_one(&mut *tx).await.unwrap();
    assert_eq!(n, 0, "B sees A's feedback");
    let n = sqlx::query("UPDATE feedback SET status = 'resolved'").execute(&mut *tx).await.unwrap().rows_affected();
    assert_eq!(n, 0);
    let forged = sqlx::query("INSERT INTO feedback (id, owner_id, message, client) VALUES ($1, $2, 'x', 'web')")
        .bind(db::new_id())
        .bind(a)
        .execute(&mut *tx)
        .await;
    assert!(forged.is_err(), "WITH CHECK refuses rows for another owner");
    drop(tx);
    // Without any setting, nothing is visible.
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM feedback WHERE owner_id = $1").bind(a).fetch_one(&db).await.unwrap();
    assert_eq!(n, 0);
}

#[tokio::test]
async fn feedback_images_must_be_the_authors_own_images() {
    let db = need_db!();
    let (a, b) = (user(&db).await, user(&db).await);
    let b_img = image_file(&db, b, "image").await;
    let a_doc = image_file(&db, a, "document").await;
    assert!(matches!(create(&db, a, new("x", vec![b_img])).await, Err(ApiError::BadRequest(_))));
    assert!(matches!(create(&db, a, new("x", vec![a_doc])).await, Err(ApiError::BadRequest(_))));
    assert!(matches!(create(&db, a, new("x", vec![Uuid::now_v7()])).await, Err(ApiError::BadRequest(_))));
    assert!(list_mine(&db, a, 50).await.unwrap().is_empty());
}

#[tokio::test]
async fn feedback_admin_reads_everyone_and_sets_status() {
    let db = need_db!();
    let (a, b) = (user(&db).await, user(&db).await);
    let img = image_file(&db, b, "image").await;
    let fa = create(&db, a, new("from A", vec![])).await.unwrap();
    let fb = create(&db, b, new("from B", vec![img])).await.unwrap();
    let (ida, idb) = (fa["id"].as_str().unwrap().parse::<Uuid>().unwrap(), fb["id"].as_str().unwrap().parse::<Uuid>().unwrap());

    let all = admin_list(&db, None, 500, None).await.unwrap();
    let pos = |id: Uuid| all.iter().position(|v| v["id"] == json!(id)).expect("admin sees it");
    assert!(pos(idb) < pos(ida), "newest first");
    let detail = admin_get(&db, idb).await.unwrap();
    assert_eq!(detail["author"]["id"], json!(b));
    assert_eq!(detail["images"][0]["url"], json!(format!("/v1/admin/feedback/{idb}/images/{img}")));
    assert_eq!(detail["images"][0]["name"], json!("shot.png"));
    assert_eq!(admin_owner_and_images(&db, idb).await.unwrap(), (b, vec![img]));

    let patch = FeedbackPatch { status: Some("resolved".into()), admin_note: Some(" fixed ".into()) };
    let v = admin_update(&db, ida, &patch).await.unwrap();
    assert_eq!((v["status"].as_str(), v["admin_note"].as_str()), (Some("resolved"), Some("fixed")));
    let v = admin_update(&db, ida, &FeedbackPatch { status: Some("seen".into()), admin_note: None }).await.unwrap();
    assert_eq!((v["status"].as_str(), v["admin_note"].as_str()), (Some("seen"), Some("fixed")), "note kept");
    assert!(matches!(admin_update(&db, Uuid::now_v7(), &patch).await, Err(ApiError::NotFound)));
    assert!(matches!(admin_get(&db, Uuid::now_v7()).await, Err(ApiError::NotFound)));

    let seen = admin_list(&db, Some("seen"), 500, None).await.unwrap();
    assert!(seen.iter().any(|v| v["id"] == json!(ida)) && !seen.iter().any(|v| v["id"] == json!(idb)));
    // The author sees the admin's status and note on their own copy.
    let mine = list_mine(&db, a, 50).await.unwrap();
    assert_eq!((mine[0]["status"].as_str(), mine[0]["admin_note"].as_str()), (Some("seen"), Some("fixed")));
}

// ---------- HTTP (e2e fixture, DATABASE_URL) ----------

#[tokio::test]
async fn feedback_http_endpoints() {
    let Some(h) = crate::e2e_identity::start().await else {
        eprintln!("DATABASE_URL not set: skipping e2e test");
        return;
    };
    let mk = |role: &'static str| {
        let db = h.db.clone();
        async move {
            let u = accounts::create_user(&db, &crate::e2e_identity::uniq(role), "Person", role, None).await.unwrap();
            let (t, _) = accounts::create_session(&db, u.id, "test", 1).await.unwrap();
            (u.id, t)
        }
    };
    let (uid, user_tok) = mk("user").await;
    let (_, admin_tok) = mk("admin").await;
    let (u, a) = (Some(user_tok.as_str()), Some(admin_tok.as_str()));
    let rag = h.state.rag.as_ref().unwrap();
    let img = rag.save_upload(uid, "shot.gif", "image/gif", b"GIF89a fixture".to_vec(), None).await.unwrap().unwrap();

    let (s, _) = h.call(M::POST, "/v1/feedback", None, Some(json!({ "message": "hi" }))).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, e) = h.call(M::POST, "/v1/feedback", u, Some(json!({ "message": "" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "{e}");
    let (s, made) = h
        .call(M::POST, "/v1/feedback", u, Some(json!({
            "message": "This list is cut off", "page": "/#/settings/users", "client": "web", "app_version": "ui-test",
            "viewport": { "width": 390, "height": 844 },
            "section": { "selector": "main > ul", "text": "Users", "html": "<ul onclick=x()><li>Users</li></ul>", "rect": { "x": 0, "y": 0, "width": 390, "height": 200 } },
            "image_ids": [img.id],
        })))
        .await;
    assert_eq!(s, StatusCode::CREATED, "{made}");
    assert_eq!(made["section"]["html"], json!("<ul><li>Users</li></ul>"));
    let id = made["id"].as_str().unwrap().to_string();

    let (s, mine) = h.call(M::GET, "/v1/feedback/mine", u, None).await;
    assert_eq!((s, mine["data"].as_array().map(Vec::len)), (StatusCode::OK, Some(1)));

    // Admin endpoints refuse non-admins.
    for path in ["/v1/admin/feedback".to_string(), format!("/v1/admin/feedback/{id}")] {
        let (s, _) = h.call(M::GET, &path, u, None).await;
        assert_eq!(s, StatusCode::FORBIDDEN, "{path}");
    }
    let (s, _) = h.call(M::PATCH, &format!("/v1/admin/feedback/{id}"), u, Some(json!({ "status": "resolved" }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);

    let (s, list) = h.call(M::GET, "/v1/admin/feedback?status=new", a, None).await;
    assert_eq!(s, StatusCode::OK, "{list}");
    assert_eq!(list["data"][0]["id"], json!(id));
    assert_eq!(list["counts"]["new"], json!(1));
    let (s, _) = h.call(M::GET, "/v1/admin/feedback?status=bogus", a, None).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, one) = h.call(M::GET, &format!("/v1/admin/feedback/{id}"), a, None).await;
    assert_eq!(s, StatusCode::OK);
    let url = one["images"][0]["url"].as_str().unwrap().to_string();
    let resp = h.get_raw(&url, &admin_tok).await;
    assert_eq!(resp.status(), StatusCode::OK);
    assert_eq!(resp.headers()["content-type"], "image/gif");
    assert_eq!(resp.bytes().await.unwrap().as_ref(), b"GIF89a fixture");
    let resp = h.get_raw(&format!("/v1/admin/feedback/{id}/images/{}", Uuid::now_v7()), &admin_tok).await;
    assert_eq!(resp.status(), StatusCode::NOT_FOUND, "only pictures listed on the feedback");

    let (s, _) = h.call(M::PATCH, &format!("/v1/admin/feedback/{id}"), a, Some(json!({}))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let (s, v) = h.call(M::PATCH, &format!("/v1/admin/feedback/{id}"), a, Some(json!({ "status": "resolved", "admin_note": "Fixed" }))).await;
    assert_eq!((s, v["status"].as_str()), (StatusCode::OK, Some("resolved")));
    let (_, mine) = h.call(M::GET, "/v1/feedback/mine", u, None).await;
    assert_eq!(mine["data"][0]["admin_note"], json!("Fixed"));
    h.cleanup().await;
}
