//! Exercise the actual OpenShell exec transport. Run only against a disposable workspace.
use anyhow::{ensure, Context};
use harness_provisioner::{ControlHub, proto::{ExecRequest,PtyOpenRequest}};
use std::{process::Stdio,time::Duration};
#[tokio::main]
async fn main()->anyhow::Result<()> {
    let args:Vec<String>=std::env::args().collect();
    ensure!(args.len()==5,"usage: openshell-smoke CLI CONFIG_HOME ENDPOINT SANDBOX");
    let mut child=tokio::process::Command::new(&args[1]).env("XDG_CONFIG_HOME",&args[2])
        .args(["--gateway-endpoint",&args[3],"sandbox","exec",&args[4],"--no-tty","--no-login-shell","--",
            "/usr/local/bin/sandboxd","--config","/etc/sandboxd/config.toml","--vmid","1000001","stdio"])
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::inherit()).kill_on_drop(true).spawn()?;
    let hub=ControlHub::processes()?;
    let h=hub.attach_process(1000001,tokio::io::join(child.stdout.take().unwrap(),child.stdin.take().unwrap())).await?;
    h.ping().await?;
    let out=h.exec_collect(ExecRequest::shell("id -u; printf '\nstdin:'; cat").stdin("round-trip").timeout_ms(5000)).await?;
    ensure!(out.status.code==Some(0) && out.stdout_lossy().contains("1000") && out.stdout_lossy().contains("stdin:round-trip"),"exec/stdin failed: {out:?}");
    h.files().write(".openshell-smoke/a.txt",b"persist me",true).await?;
    ensure!(h.scoped_files("/workspace/.openshell-smoke")?.read("a.txt",1024).await?==b"persist me","file round-trip failed");
    ensure!(h.scoped_files("/workspace/.openshell-smoke")?.read("../other",1024).await.is_err(),"project escape allowed");
    let timed=h.exec_collect(ExecRequest::shell("sleep 20").timeout_ms(100)).await?;
    ensure!(timed.status.timed_out,"exec timeout failed");
    let mut request=PtyOpenRequest::default();
    request.argv=Some(vec!["/bin/sh".into(),"-c".into(),"printf 'pty-ready'; sleep 1".into()]);
    let mut pty=h.pty(request).await?;
    tokio::time::timeout(Duration::from_secs(5),pty.next()).await?.context("PTY closed")??;
    pty.close().await?;
    let out=h.exec_collect(ExecRequest::shell("test ! -S /var/run/docker.sock && ! touch /etc/burrow-escape 2>/dev/null && pg_isready -h 127.0.0.1 -p 55432").timeout_ms(5000)).await?;
    ensure!(out.status.code==Some(0),"isolation or local PostgreSQL failed: {}",out.stderr_lossy());
    hub.disconnect(1000001);child.kill().await?;
    println!("PASS: authenticated control, exec/stdin, scoped files, timeout, PTY, non-root isolation and PostgreSQL");
    Ok(())
}
