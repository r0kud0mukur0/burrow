//! Cloud API connections and roles over HTTP: the sealed key, address rules,
//! model discovery, picker entries, starting roles, role edits with
//! instruction warnings, the advisor role, and a role answered by a cloud model.
//! Skipped without `DATABASE_URL`.

use reqwest::{Method as M, StatusCode};
use serde_json::json;

use crate::{accounts, e2e_identity::{start, uniq}};

async fn person(h: &crate::e2e_identity::H, role: &str) -> (uuid::Uuid, String) {
    let u = accounts::create_user(&h.db, &uniq(role), "Person", role, None).await.unwrap();
    (u.id, accounts::create_session(&h.db, u.id, "test", 1).await.unwrap().0)
}

#[tokio::test]
async fn cloud_connections_and_roles() {
    let Some(h) = start().await else {
        eprintln!("DATABASE_URL not set: skipping e2e test");
        return;
    };
    let (admin_id, admin) = person(&h, "admin").await;
    let (_, user) = person(&h, "user").await;
    let (a, u) = (Some(admin.as_str()), Some(user.as_str()));
    let mock = format!("{}/v1", h.mock_base());

    // A non-admin can't point a connection at the local network.
    let (s, v) = h.call(M::POST, "/v1/api-connections", u, Some(json!({ "preset": "custom", "base_url": mock, "api_key": "sk-test-123456789" }))).await;
    assert_eq!(s, StatusCode::BAD_REQUEST, "{v}");

    // An admin can (a LAN inference box); the key never comes back.
    let (s, v) = h.call(M::GET, "/v1/api-connections", a, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["enabled"], true);
    assert_eq!(v["presets"][0]["id"], "openrouter");
    let (s, c) = h.call(M::POST, "/v1/api-connections", a, Some(json!({ "name": "Lab Box", "preset": "custom", "base_url": mock, "api_key": "sk-test-123456789" }))).await;
    assert_eq!(s, StatusCode::OK, "{c}");
    assert_eq!(c["slug"], "lab-box");
    assert_eq!(c["key_hint"], "…6789");
    assert!(!c.to_string().contains("sk-test-123456789"));
    let id = c["id"].as_str().unwrap().to_string();

    // Discovery asks the service; keeping a model puts it in the picker with efforts.
    let (s, v) = h.call(M::POST, &format!("/v1/api-connections/{id}/models"), a, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert!(v["models"].as_array().unwrap().iter().any(|m| m == "fixture-model"), "{v}");
    let (s, v) = h.call(M::PATCH, &format!("/v1/api-connections/{id}"), a, Some(json!({ "models": ["fixture-model"] }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let (s, v) = h.call(M::GET, "/v1/models", a, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let ids: Vec<&str> = v["data"].as_array().unwrap().iter().filter_map(|m| m["id"].as_str()).collect();
    assert!(ids.contains(&"api:lab-box/fixture-model") && ids.contains(&"api:lab-box/fixture-model@high"), "{ids:?}");

    // The admin switch hides them.
    let (s, _) = h.call(M::PUT, "/v1/admin/settings/cloud-apis", u, Some(json!({ "enabled": false }))).await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert_eq!(h.call(M::PUT, "/v1/admin/settings/cloud-apis", a, Some(json!({ "enabled": false }))).await.0, StatusCode::OK);
    let (_, v) = h.call(M::GET, "/v1/models", a, None).await;
    assert!(!v.to_string().contains("api:lab-box"), "{v}");
    assert_eq!(h.call(M::PUT, "/v1/admin/settings/cloud-apis", a, Some(json!({ "enabled": true }))).await.0, StatusCode::OK);

    // Starting roles appear once.
    let (s, v) = h.call(M::GET, "/v1/roles", a, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let names: Vec<&str> = v["roles"].as_array().unwrap().iter().map(|r| r["name"].as_str().unwrap()).collect();
    assert_eq!(names, ["consultant", "planner", "coder", "reviewer", "qa"]);
    assert_eq!(v["roles"][0]["models"], json!(["local"]));

    // A role with a cloud model first and the local model as backup.
    let (s, v) = h.call(M::POST, "/v1/roles", a, Some(json!({ "name": "advisor", "description": "Money second opinion", "instructions": "Point out risks first.", "models": ["api:lab-box/fixture-model@low", "local"] }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    let rid = v["role"]["id"].as_str().unwrap().to_string();
    for bad in [json!({ "name": "Bad Name", "models": ["local"] }), json!({ "name": "x", "models": [] }), json!({ "name": "y", "models": ["api:nope/m"] }), json!({ "name": "z", "models": ["api:lab-box/not-kept"] })] {
        assert_eq!(h.call(M::POST, "/v1/roles", a, Some(bad.clone())).await.0, StatusCode::BAD_REQUEST, "{bad}");
    }
    assert_eq!(h.call(M::POST, "/v1/roles", a, Some(json!({ "name": "advisor", "models": ["local"] }))).await.0, StatusCode::CONFLICT);

    // The Review button's list follows the advisor role.
    let (_, v) = h.call(M::GET, "/v1/advisor/settings", a, None).await;
    assert_eq!(v["models"], json!(["api:lab-box/fixture-model@low", "local"]), "{v}");

    // A role answers through its cloud model, with its instructions.
    h.set_completion("Careful: fees.");
    let mut tx = crate::db::tenant_tx(&h.db, admin_id).await.unwrap();
    let role = crate::roles::by_name(&mut tx, admin_id, "advisor").await.unwrap().unwrap();
    tx.commit().await.unwrap();
    let text = crate::roles::answer_direct(&h.state, admin_id, &role.models[0], &crate::roles::system_for(Some(&role)), "Should I buy?", 256).await.unwrap();
    assert_eq!(text, "Careful: fees.");
    let call = h.last_chat_call().unwrap();
    assert_eq!(call["model"], "fixture-model");
    assert_eq!(call["reasoning_effort"], "low");
    assert!(call["messages"][0]["content"].as_str().unwrap().contains("Point out risks first."));

    // Renaming a role that the instructions name warns about it.
    assert_eq!(h.call(M::PUT, "/v1/me/instructions", a, Some(json!({ "instructions": "Before money advice, ask @advisor." }))).await.0, StatusCode::OK);
    let (s, v) = h.call(M::PATCH, &format!("/v1/roles/{rid}"), a, Some(json!({ "name": "critic" }))).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert!(v["warnings"].to_string().contains("advisor role, which no longer exists"), "{v}");
    let (_, v) = h.call(M::GET, "/v1/roles", a, None).await;
    assert!(v["warnings"].to_string().contains("advisor role, which no longer exists"), "the warning stays until fixed: {v}");
    // Other @words in instructions (code notes, handles) aren't roles.
    assert_eq!(h.call(M::PUT, "/v1/me/instructions", a, Some(json!({ "instructions": "Never add @ts-ignore. Ask @critic." }))).await.0, StatusCode::OK);
    let (_, v) = h.call(M::GET, "/v1/roles", a, None).await;
    assert_eq!(v["warnings"], json!([]), "{v}");

    // Deleting the connection names the roles still using it.
    let (s, v) = h.call(M::DELETE, &format!("/v1/api-connections/{id}"), a, None).await;
    assert_eq!(s, StatusCode::OK, "{v}");
    assert_eq!(v["roles_using"], json!(["critic"]));

    // Deleting every role doesn't bring the starting ones back.
    let (_, v) = h.call(M::GET, "/v1/roles", u, None).await;
    for r in v["roles"].as_array().unwrap() {
        assert_eq!(h.call(M::DELETE, &format!("/v1/roles/{}", r["id"].as_str().unwrap()), u, None).await.0, StatusCode::OK);
    }
    let (_, v) = h.call(M::GET, "/v1/roles", u, None).await;
    assert_eq!(v["roles"], json!([]));
}
