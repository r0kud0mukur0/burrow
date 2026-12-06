//! `/v1/models` and the admin "models offered" list over HTTP: the automatic
//! list, admin-only editing, the offered list with names, groups and efforts,
//! `?all=1`, and going back to automatic. Skipped without `DATABASE_URL`.

use reqwest::{Method as M, StatusCode};
use serde_json::json;

use crate::{accounts, e2e_identity::{start, uniq}};

async fn token(h: &crate::e2e_identity::H, role: &str) -> String {
    let hash = accounts::hash_password("model-password-123".into()).await.unwrap();
    let u = accounts::create_user(&h.db, &uniq(role), "Person", role, Some(&hash)).await.unwrap();
    accounts::create_session(&h.db, u.id, "test", 1).await.unwrap().0
}

#[tokio::test]
async fn models_offered_list() {
    let Some(h) = start().await else {
        eprintln!("DATABASE_URL not set: skipping e2e test");
        return;
    };
    let admin = token(&h, "admin").await;
    let user = token(&h, "user").await;
    let (a, u) = (Some(admin.as_str()), Some(user.as_str()));

    // Nothing configured: the engine's (small) list, with friendly fields.
    let (s, v) = h.call(M::GET, "/v1/models", u, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["source"], json!("auto"));
    assert_eq!(v["default"], json!("fixture-model"));
    assert_eq!(v["data"][0]["id"], json!("fixture-model"));
    assert_eq!(v["data"][0]["name"], json!("Fixture Model"));

    // Only admins see or change the list.
    let (s, _) = h.call(M::GET, "/v1/admin/settings/models", u, None).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, _) = h.call(M::PUT, "/v1/admin/settings/models", u, Some(json!({ "models": [{ "id": "x" }] }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    let (s, v) = h.call(M::GET, "/v1/admin/settings/models", a, None).await;
    assert_eq!((s, v), (StatusCode::OK, json!({ "models": [] })));

    let (s, _) = h.call(M::PUT, "/v1/admin/settings/models", a, Some(json!({ "models": [{ "id": "x", "name": "n".repeat(81) }] }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    let list = json!({ "models": [
        { "id": " deepseek-low " }, { "id": "deepseek-max" },
        { "id": "fixture-model", "name": "Fixture", "group": "Test" }, { "id": "deepseek-low" },
    ] });
    let (s, v) = h.call(M::PUT, "/v1/admin/settings/models", a, Some(list)).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["models"].as_array().unwrap().len(), 3, "trimmed and de-duplicated: {v}");

    let (s, v) = h.call(M::GET, "/v1/models", u, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["source"], json!("offered"));
    let ids: Vec<&str> = v["data"].as_array().unwrap().iter().map(|m| m["id"].as_str().unwrap()).collect();
    assert_eq!(ids, ["deepseek-low", "deepseek-max", "fixture-model"]);
    assert_eq!(v["data"][0]["efforts"], json!(["deepseek-low", "deepseek-max"]));
    assert_eq!(v["data"][0]["group"], json!("DeepSeek"));
    assert_eq!((&v["data"][2]["name"], &v["data"][2]["group"]), (&json!("Fixture"), &json!("Test")));
    assert_eq!(v["default"], json!("fixture-model"), "the engine default is offered");

    // "More models…": everything the engine lists, with the admin's names.
    let (s, v) = h.call(M::GET, "/v1/models?all=1", u, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["source"], json!("all"));
    assert_eq!(v["data"].as_array().unwrap().len(), 1);
    assert_eq!(v["data"][0]["name"], json!("Fixture"));

    // An empty list goes back to the automatic one.
    let (s, _) = h.call(M::PUT, "/v1/admin/settings/models", a, Some(json!({ "models": [] }))).await;
    assert_eq!(s, StatusCode::OK);
    let (_, v) = h.call(M::GET, "/v1/models", u, None).await;
    assert_eq!(v["source"], json!("auto"));
    h.cleanup().await;
}
