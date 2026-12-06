//! Owner-bound workspaces over the OpenShell gateway's authenticated exec stream.
//! Only the gateway has Docker access; neither Burrow nor user commands do.
use std::{path::{Path, PathBuf}, process::Stdio, time::Duration};
use anyhow::{Context, ensure};
use harness_provisioner::{ControlHub, SandboxHandle};
use serde::Deserialize;
use tokio::{io::AsyncReadExt, process::Command};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct OpenShell {
    pub endpoint: String,
    pub config_home: PathBuf,
    pub cli: PathBuf,
    pub image: String,
    pub policy: PathBuf,
    pub cpu: u32,
    pub memory: String,
}

impl OpenShell {
    pub fn load(path: &Path) -> anyhow::Result<Self> {
        let cfg: Self = toml::from_str(&std::fs::read_to_string(path)?)?;
        let url = url::Url::parse(&cfg.endpoint)?;
        ensure!(url.scheme()=="https" && url.username().is_empty() && url.password().is_none(), "OpenShell requires an authenticated HTTPS gateway");
        ensure!(cfg.cli.is_absolute() && cfg.config_home.is_absolute() && cfg.policy.is_absolute(), "OpenShell paths must be absolute");
        ensure!(cfg.cpu>0 && cfg.cpu<=64 && !cfg.memory.is_empty(), "invalid workspace resources");
        Ok(cfg)
    }

    fn command(&self) -> Command {
        let mut cmd = Command::new(&self.cli);
        cmd.env_clear().env("PATH", "/usr/local/bin:/usr/bin:/bin")
            .env("HOME", &self.config_home).env("XDG_CONFIG_HOME", &self.config_home)
            .args(["--color", "never", "--gateway-endpoint", &self.endpoint, "sandbox"])
            .kill_on_drop(true);
        cmd
    }

    pub fn name(vmid: u32) -> String { format!("burrow-{vmid}") }

    async fn call(&self, args: &[&str]) -> anyhow::Result<serde_json::Value> {
        let mut cmd = self.command();
        cmd.args(args).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
        let mut child = cmd.spawn().context("starting OpenShell CLI")?;
        let mut stdout = child.stdout.take().unwrap().take(1024*1024+1);
        let mut stderr = child.stderr.take().unwrap().take(64*1024+1);
        let task = async {
            let mut out=Vec::new(); let mut err=Vec::new();
            let (a,b,status)=tokio::join!(stdout.read_to_end(&mut out),stderr.read_to_end(&mut err),child.wait());
            a?; b?;
            ensure!(out.len()<=1024*1024 && err.len()<=64*1024,"OpenShell output exceeded its limit");
            ensure!(status?.success(),"OpenShell {} failed: {}", args[0],String::from_utf8_lossy(&err));
            Ok(serde_json::from_slice(&out).unwrap_or(serde_json::Value::Null))
        };
        tokio::time::timeout(Duration::from_secs(180),task).await.context("OpenShell operation timed out")?
    }

    pub async fn create(&self,vmid:u32) -> anyhow::Result<()> {
        let name=Self::name(vmid);
        let mut page=String::new();
        for count in 0..100 {
            let list=self.call(&["list","--output","json","--page-size","100","--page-token",&page]).await?;
            let items=list["sandboxes"].as_array().context("OpenShell returned an invalid sandbox list")?;
            if items.iter().any(|s|s["name"].as_str()==Some(&name)) {return Ok(());}
            page=list["next_page_token"].as_str().unwrap_or_default().to_owned();
            if page.is_empty() {break;}
            ensure!(count<99,"OpenShell sandbox list exceeded the supported page limit");
        }
        self.call(&["create","--name",&name,"--from",&self.image,"--cpu",&self.cpu.to_string(),"--memory",&self.memory,
            "--policy",self.policy.to_str().context("policy path")?,"--detach","--output","json",
            "--","/usr/local/bin/burrow-workspace"]).await?;
        Ok(())
    }

    pub async fn action(&self,vmid:u32,action:&str)->anyhow::Result<()> {
        ensure!(matches!(action,"start"|"stop"|"delete"),"invalid workspace operation");
        self.call(&[action,&Self::name(vmid)]).await?;
        Ok(())
    }

    pub async fn connect(&self,vmid:u32,hub:&ControlHub)->anyhow::Result<SandboxHandle> {
        self.create(vmid).await?;
        // start is idempotent for a ready sandbox; the gateway owns lifecycle state.
        self.action(vmid,"start").await?;
        let mut cmd=self.command();
        cmd.args(["exec",&Self::name(vmid),"--no-tty","--no-login-shell","--timeout","0","--",
            "/usr/local/bin/sandboxd","--config","/etc/sandboxd/config.toml","--vmid",&vmid.to_string(),"stdio"])
            .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null());
        let mut child=cmd.spawn()?;
        let io=tokio::io::join(child.stdout.take().unwrap(),child.stdin.take().unwrap());
        let handle=hub.attach_process(vmid,io).await.context("connecting workspace daemon over OpenShell")?;
        let h=handle.clone();
        tokio::spawn(async move {
            tokio::select! { _=child.wait()=>{h.disconnect();}, _=h.disconnected()=>{let _=child.kill().await;} }
        });
        Ok(handle)
    }
}

#[cfg(test)] mod tests {
    #[test] fn names_are_unique_for_database_ids() {
        let a=2001;let b=u32::MAX;
        assert!(super::OpenShell::name(b).len()<=19);
        assert_ne!(super::OpenShell::name(a),super::OpenShell::name(b));
        assert!(super::OpenShell::name(a).bytes().all(|c|c.is_ascii_alphanumeric()||c==b'-'));
    }
}
