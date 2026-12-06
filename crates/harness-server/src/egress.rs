//! The egress proxy as part of the server: policies and audit log in Postgres.
//!
//! A connecting address is mapped to a VMID through the sandbox address plan
//! (Proxmox ipfilter pins each container to its address), the VMID to its user
//! through `user_sandboxes`, and the user to admin rules + their own rules +
//! their secrets. Policies are cached for a few seconds per address.

use std::{
    collections::HashMap,
    net::IpAddr,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use harness_egress::{Action, ClientPolicy, LogEntry, Mode, PolicySource, Proxy, ProxyConfig, Rule};
use harness_provisioner::proto::AddressPlan;
use sqlx::PgPool;
use tokio::sync::mpsc;
use uuid::Uuid;

use crate::{db, sandbox_cfg::SandboxSettings, secrets::Sealer};

const CACHE_TTL: Duration = Duration::from_secs(10);

pub struct DbPolicy {
    db: PgPool,
    plan: AddressPlan,
    mode: Mode,
    ports: Vec<u16>,
    user_rules: bool,
    sealer: Option<Arc<Sealer>>,
    cache: Mutex<HashMap<IpAddr, (Instant, Option<ClientPolicy>)>>,
    log_tx: mpsc::Sender<LogEntry>,
    authenticated: bool,
}

impl DbPolicy {
    /// Forget cached policies (after a rule or secret change).
    pub fn invalidate(&self) {
        self.cache.lock().unwrap().clear();
    }

    async fn owner_of(&self, ip: IpAddr) -> Option<Uuid> {
        let IpAddr::V4(v4) = ip else { return None };
        let vmid = self.plan.vmid_for_ip(v4)?;
        match sqlx::query_scalar("SELECT user_id FROM user_sandboxes WHERE vmid = $1").bind(vmid as i32).fetch_optional(&self.db).await {
            Ok(v) => v,
            Err(e) => {
                tracing::warn!(error = %e, "egress: sandbox owner lookup failed");
                None
            }
        }
    }
}

/// Rules and secrets that apply to `owner`'s sandbox.
pub async fn load_policy(
    db: &PgPool,
    owner: Uuid,
    mode: Mode,
    ports: &[u16],
    user_rules: bool,
    sealer: Option<&Sealer>,
) -> anyhow::Result<ClientPolicy> {
    let mut tx = db::tenant_tx(db, owner).await?;
    let rows: Vec<(String, String, bool)> =
        sqlx::query_as("SELECT pattern, action, owner_id IS NULL FROM egress_rules ORDER BY created_at").fetch_all(&mut *tx).await?;
    let rules = rows
        .into_iter()
        .filter_map(|(pattern, action, admin)| {
            let action = Action::parse(&action)?;
            // With user rules off, a user's own rules can still only narrow access.
            (admin || user_rules || action == Action::Deny).then_some(Rule { pattern, action, admin })
        })
        .collect();
    let secrets = match sealer {
        Some(s) => crate::secrets::bindings(&mut tx, s, owner).await?,
        None => Vec::new(),
    };
    tx.commit().await?;
    let mut p = ClientPolicy::new(owner.to_string(), mode, rules);
    p.ports = ports.to_vec();
    p.secrets = secrets;
    Ok(p)
}

impl PolicySource for DbPolicy {
    fn requires_authentication(&self)->bool {self.authenticated}
    async fn policy_for_authenticated(&self, client: IpAddr, authorization: Option<&str>) -> Option<ClientPolicy> {
        use base64::Engine;
        if !self.authenticated {
            return self.policy_for(client).await;
        }
        let value = authorization?.strip_prefix("Basic ")?;
        let decoded = base64::engine::general_purpose::STANDARD.decode(value).ok()?;
        let decoded = std::str::from_utf8(&decoded).ok()?;
        let (owner, token) = decoded.split_once(':')?;
        let owner: Uuid = owner.parse().ok()?;
        if !self.sealer.as_ref()?.verify_proxy_token(owner, token) { return None; }
        let exists: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM user_sandboxes WHERE user_id=$1 AND backend='openshell')")
            .bind(owner).fetch_one(&self.db).await.ok()?;
        if !exists { return None; }
        // Do not reuse the legacy IP cache: all workspaces share the gateway IP.
        load_policy(&self.db, owner, self.mode, &self.ports, self.user_rules, self.sealer.as_deref()).await.ok()
    }

    async fn policy_for(&self, client: IpAddr) -> Option<ClientPolicy> {
        if self.authenticated { return None; }
        if let Some((t, p)) = self.cache.lock().unwrap().get(&client) {
            if t.elapsed() < CACHE_TTL {
                return p.clone();
            }
        }
        let p = match self.owner_of(client).await {
            Some(owner) => match load_policy(&self.db, owner, self.mode, &self.ports, self.user_rules, self.sealer.as_deref()).await {
                Ok(p) => Some(p),
                Err(e) => {
                    tracing::warn!(%owner, error = format!("{e:#}"), "egress: loading policy failed");
                    return None; // not cached: try again next time
                }
            },
            None => None,
        };
        self.cache.lock().unwrap().insert(client, (Instant::now(), p.clone()));
        p
    }

    fn record(&self, entry: LogEntry) {
        if self.log_tx.try_send(entry).is_err() {
            tracing::warn!("egress log queue full; dropping an entry");
        }
    }
}

/// Start the proxy listener and the log writer. Returns the policy (for cache invalidation).
pub async fn start(
    db: PgPool,
    plan: AddressPlan,
    settings: &SandboxSettings,
    sealer: Option<Arc<Sealer>>,
) -> anyhow::Result<Arc<DbPolicy>> {
    let listen = settings.egress_listen.ok_or_else(|| anyhow::anyhow!("HARNESS_EGRESS_LISTEN is not set"))?;
    let (log_tx, log_rx) = mpsc::channel(10_000);
    let policy = Arc::new(DbPolicy {
        db: db.clone(),
        plan,
        mode: settings.egress_mode,
        ports: settings.egress_ports.clone(),
        user_rules: settings.egress_user_rules,
        sealer,
        cache: Mutex::new(HashMap::new()),
        log_tx,
        authenticated: std::env::var("HARNESS_WORKSPACE_BACKEND").as_deref() == Ok("openshell"),
    });
    let listener = tokio::net::TcpListener::bind(listen).await.map_err(|e| anyhow::anyhow!("binding egress proxy {listen}: {e}"))?;
    tracing::info!(%listen, mode = settings.egress_mode.as_str(), "egress proxy listening");
    let mut proxy=ProxyConfig::default();
    if let (Ok(url),Ok(address))=(std::env::var("HARNESS_PROVIDER_BRIDGE_URL"),std::env::var("HARNESS_PROVIDER_BRIDGE_UPSTREAM")) {
        let url=reqwest::Url::parse(&url)?;
        anyhow::ensure!(url.scheme()=="https" && url.username().is_empty() && url.password().is_none(),"bridge origin must be HTTPS without credentials");
        proxy.provider_bridge=Some((url.host_str().ok_or_else(||anyhow::anyhow!("bridge origin has no host"))?.to_owned(),address.parse()?));
    }
    tokio::spawn(Proxy::new(proxy, policy.clone()).serve(listener));
    tokio::spawn(write_log(db, log_rx, settings.egress_log_days));
    Ok(policy)
}

#[cfg(test)] mod tests {
    use super::*;
    use base64::Engine;
    #[tokio::test] async fn openshell_proxy_auth_is_owner_bound_and_fails_closed() {
        let _guard=db::TEST_FIXTURES.write().await;
        let Some(pool)=crate::autonomy::tests::pool().await else {return};
        let a=crate::autonomy::tests::user(&pool,"openshell-egress-a").await;
        let b=crate::autonomy::tests::user(&pool,"openshell-egress-b").await;
        for user in [a,b] {
            sqlx::query("INSERT INTO user_sandboxes(user_id,vmid,backend) VALUES($1,nextval('openshell_workspace_id'),'openshell')")
                .bind(user).execute(&pool).await.unwrap();
        }
        let dir=std::env::temp_dir().join(format!("burrow-egress-{}",Uuid::now_v7()));
        let sealer=Arc::new(Sealer::load_or_create(&dir.join("key")).unwrap());
        let (log_tx,_)=mpsc::channel(4);
        let policy=DbPolicy{db:pool.clone(),plan:Default::default(),mode:Mode::Allowlist,ports:vec![443],user_rules:true,
            sealer:Some(sealer.clone()),cache:Mutex::new(HashMap::new()),log_tx,authenticated:true};
        let auth=|owner,token:String|format!("Basic {}",base64::engine::general_purpose::STANDARD.encode(format!("{owner}:{token}")));
        let ip="127.0.0.1".parse().unwrap();
        for owner in [a,b] {
            let header=auth(owner,sealer.proxy_token(owner));
            assert_eq!(policy.policy_for_authenticated(ip,Some(&header)).await.unwrap().subject,owner.to_string());
        }
        let forged=auth(b,sealer.proxy_token(a));
        assert!(policy.policy_for_authenticated(ip,Some(&forged)).await.is_none());
        assert!(policy.policy_for_authenticated(ip,None).await.is_none());
        assert!(policy.policy_for(ip).await.is_none());
        sqlx::query("DELETE FROM user_sandboxes WHERE user_id=$1").bind(a).execute(&pool).await.unwrap();
        let revoked=auth(a,sealer.proxy_token(a));
        assert!(policy.policy_for_authenticated(ip,Some(&revoked)).await.is_none());
        let _=std::fs::remove_dir_all(dir);
    }
}

/// Batch log entries into Postgres (per owner, under RLS) and prune old ones daily.
async fn write_log(db: PgPool, mut rx: mpsc::Receiver<LogEntry>, keep_days: i64) {
    let mut last_prune = Instant::now() - Duration::from_secs(86_400);
    let mut batch: Vec<LogEntry> = Vec::new();
    loop {
        let first = tokio::time::timeout(Duration::from_secs(60), rx.recv()).await;
        match first {
            Ok(Some(e)) => batch.push(e),
            Ok(None) => return,
            Err(_) => {}
        }
        // Collect what else arrives in the next moment.
        let until = Instant::now() + Duration::from_secs(2);
        while batch.len() < 500 {
            match tokio::time::timeout_at(until.into(), rx.recv()).await {
                Ok(Some(e)) => batch.push(e),
                _ => break,
            }
        }
        let mut by_owner: HashMap<Uuid, Vec<LogEntry>> = HashMap::new();
        for e in batch.drain(..) {
            match e.subject.as_deref().and_then(|s| s.parse::<Uuid>().ok()) {
                Some(o) => by_owner.entry(o).or_default().push(e),
                None => tracing::info!(client = %e.client, host = %e.host, port = e.port, decision = e.decision.as_str(), reason = %e.reason, "egress from an unknown client"),
            }
        }
        for (owner, entries) in by_owner {
            if let Err(e) = insert(&db, owner, &entries).await {
                tracing::warn!(%owner, error = %e, "writing egress log failed");
            }
        }
        if last_prune.elapsed() > Duration::from_secs(86_400) {
            last_prune = Instant::now();
            let pruned = async {
                let mut tx = db::system_tx(&db).await?;
                let n = sqlx::query("DELETE FROM egress_log WHERE at < now() - make_interval(days => $1)")
                    .bind(keep_days as i32)
                    .execute(&mut *tx)
                    .await?
                    .rows_affected();
                tx.commit().await?;
                Ok::<_, sqlx::Error>(n)
            }
            .await;
            match pruned {
                Ok(n) if n > 0 => tracing::info!(rows = n, "pruned old egress log entries"),
                Ok(_) => {}
                Err(e) => tracing::warn!(error = %e, "pruning egress log failed"),
            }
        }
    }
}

async fn insert(db: &PgPool, owner: Uuid, entries: &[LogEntry]) -> sqlx::Result<()> {
    let mut tx = db::tenant_tx(db, owner).await?;
    for e in entries {
        let at: chrono::DateTime<chrono::Utc> = e.at.into();
        sqlx::query(
            "INSERT INTO egress_log (owner_id, at, method, host, port, decision, reason, bytes_up, bytes_down, duration_ms, secrets)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)",
        )
        .bind(owner)
        .bind(at)
        .bind(&e.method)
        .bind(&e.host)
        .bind(e.port as i32)
        .bind(e.decision.as_str())
        .bind(&e.reason)
        .bind(e.bytes_up as i64)
        .bind(e.bytes_down as i64)
        .bind(e.duration_ms as i64)
        .bind(&e.secrets)
        .execute(&mut *tx)
        .await?;
    }
    tx.commit().await
}
