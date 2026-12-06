use anyhow::{Context, ensure};
use serde_json::Value;
use std::{net::SocketAddr, path::PathBuf, process::Stdio, time::Duration};
use tokio::{io::AsyncReadExt, process::Command};

pub(super) async fn resolve(host:&str,port:u16)->anyhow::Result<SocketAddr> {
    let addresses:Vec<_>=tokio::time::timeout(Duration::from_secs(10),tokio::net::lookup_host((host,port))).await??.collect();
    ensure!(!addresses.is_empty() && addresses.iter().all(|a|public_address(a.ip())),"Credential tools can only reach public addresses. Private and local networks are blocked.");
    Ok(addresses[0])
}
fn public_address(ip:std::net::IpAddr)->bool {
    if !crate::tools::is_public(ip) {return false;}
    match ip {
        std::net::IpAddr::V4(_)=>true,
        std::net::IpAddr::V6(v)=>{
            if let Some(v4)=v.to_ipv4_mapped() {return crate::tools::is_public(v4.into());}
            let s=v.segments();
            s[0]&0xe000==0x2000 && !(s[0]==0x2001 && s[1]<0x200) && !(s[0]==0x3fff && s[1]<0x1000)
        }
    }
}
struct Files { dir:PathBuf }
impl Files {
    fn new(value:&str)->anyhow::Result<Self> {
        #[cfg(not(unix))] {let _=value; anyhow::bail!("SSH credential execution requires the Linux server.");}
        #[cfg(unix)] {
            use std::{io::Write,os::unix::fs::{DirBuilderExt,OpenOptionsExt}};
            let dir=std::env::temp_dir().join(format!("burrow-credential-{}",uuid::Uuid::now_v7()));
            std::fs::DirBuilder::new().mode(0o700).create(&dir)?;
            let files=Self{dir};
            let mut file=std::fs::OpenOptions::new().create_new(true).write(true).mode(0o600).open(files.dir.join("key"))?;
            file.write_all(value.as_bytes())?;if !value.ends_with('\n') {file.write_all(b"\n")?;} Ok(files)
        }
    }
}
impl Drop for Files { fn drop(&mut self) {for name in ["key","known_hosts","askpass"] {let _=std::fs::remove_file(self.dir.join(name));}let _=std::fs::remove_dir(&self.dir);} }
async fn collect(mut command:Command,seconds:u64)->anyhow::Result<(bool,String)> {
    command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
    let mut child=command.spawn().context("OpenSSH is unavailable on the Burrow server")?;
    let mut stdout=child.stdout.take().unwrap().take(65536);let mut stderr=child.stderr.take().unwrap().take(65536);
    let mut out=Vec::new();let mut err=Vec::new();
    let result=tokio::time::timeout(Duration::from_secs(seconds),async {tokio::try_join!(child.wait(),stdout.read_to_end(&mut out),stderr.read_to_end(&mut err))}).await;
    match result {
        Ok(result)=>{let (status,_,_)=result?;Ok((status.success(),format!("{}\n{}",String::from_utf8_lossy(&out),String::from_utf8_lossy(&err))))}
        Err(_)=>{let _=child.kill().await; anyhow::bail!("SSH operation timed out. A command already started remotely may still be running.");}
    }
}
pub(super) async fn validate_key(value:&str)->anyhow::Result<()> {
    let files=Files::new(value)?;
    let mut cmd=Command::new("ssh-keygen");cmd.args(["-y","-P","","-f"]).arg(files.dir.join("key"));
    let (ok,_)=collect(cmd,5).await?;
    ensure!(ok,"The private key is invalid or requires a passphrase. Use a dedicated key without a passphrase; Burrow encrypts it in storage.");Ok(())
}
pub(super) async fn ssh(c:&Value,value:&str,command:&str,seconds:u64,known:&str,password:bool)->anyhow::Result<(String,String)> {
    ensure!(!command.trim().is_empty() && command.len()<=32768 && !command.contains('\0'),"Supply a command of 1–32768 bytes.");
    let host=c["host"].as_str().context("Missing SSH host")?;
    let port=c["port"].as_u64().unwrap_or(22) as u16;
    let address=resolve(host,port).await?;
    execute(c,value,command,seconds,address,known,password).await
}
async fn execute(c:&Value,value:&str,command:&str,seconds:u64,address:SocketAddr,known:&str,password:bool)->anyhow::Result<(String,String)> {
    let files=Files::new(value)?;
    // Host pins are per project/destination and independent of the login key.
    std::fs::write(files.dir.join("known_hosts"),known)?;
    let mut cmd=Command::new("ssh");
    cmd.env_remove("SSH_AUTH_SOCK").env_remove("SSH_ASKPASS").env("SSH_ASKPASS_REQUIRE","never");
    cmd.args(["-F","/dev/null","-T","-o","IdentitiesOnly=yes","-o","IdentityAgent=none","-o","HostKeyAlias=burrow-target","-o","CheckHostIP=no","-o","GlobalKnownHostsFile=/dev/null","-o","ForwardAgent=no","-o","ForwardX11=no","-o","ClearAllForwardings=yes","-o","PermitLocalCommand=no","-o","ProxyCommand=none","-o","ProxyJump=none","-o","UpdateHostKeys=no","-o","ConnectTimeout=10","-o","ServerAliveInterval=15","-o","ServerAliveCountMax=2"])
        .arg("-o").arg(format!("UserKnownHostsFile={}",files.dir.join("known_hosts").display()))
        .arg("-i").arg(files.dir.join("key")).arg("-p").arg(address.port().to_string())
        ;
    cmd.args(["-o",if known.is_empty() {"StrictHostKeyChecking=accept-new"} else {"StrictHostKeyChecking=yes"}]);
    if password {
        #[cfg(unix)] {
            use std::{io::Write,os::unix::fs::OpenOptionsExt};
            let askpass=files.dir.join("askpass");
            let mut file=std::fs::OpenOptions::new().create_new(true).write(true).mode(0o700).open(&askpass)?;
            // The password is a private file, never a command argument or environment value.
            file.write_all(b"#!/bin/sh\nexec cat -- \"${0%/*}/key\"\n")?;
            cmd.env("SSH_ASKPASS",askpass).env("SSH_ASKPASS_REQUIRE","force").env("DISPLAY","burrow:0");
            cmd.args(["-o","BatchMode=no","-o","NumberOfPasswordPrompts=1","-o","PreferredAuthentications=password,keyboard-interactive","-o","PubkeyAuthentication=no"]);
        }
    } else {cmd.args(["-o","BatchMode=yes","-o","PreferredAuthentications=publickey"]);}
    // Options must precede the destination and remote command.
    cmd.arg("-l").arg(c["user"].as_str().context("Missing SSH username")?)
        .arg("--").arg(address.ip().to_string()).arg(command);
    let (ok,output)=collect(cmd,seconds).await?;
    let pinned=std::fs::read_to_string(files.dir.join("known_hosts"))?;
    Ok((format!("{}\n{}",if ok {"SSH command completed"} else {"SSH command failed"},output),pinned))
}

#[cfg(test)] mod tests {
    use super::*;
    #[cfg(unix)]
    #[tokio::test]
    #[ignore = "requires an isolated SSH fixture; never point at a user server"]
    async fn fixture_password_key_and_changed_host_pin() {
        let address:SocketAddr=std::env::var("BURROW_TEST_SSH_ADDR").unwrap().parse().unwrap();
        assert!(address.ip().is_loopback());
        let key=std::fs::read_to_string(std::env::var("BURROW_TEST_SSH_KEY_FILE").unwrap()).unwrap();
        let password=std::env::var("BURROW_TEST_SSH_PASSWORD").unwrap();
        let target=serde_json::json!({"user":"fixture"});
        let (out,pin)=execute(&target,&password,"printf credential-fixture-ok",10,address,"",true).await.unwrap();
        assert!(out.contains("SSH command completed"),"{out}");assert!(out.contains("credential-fixture-ok"));assert!(!pin.is_empty());
        let (out,again)=execute(&target,&key,"printf credential-fixture-ok",10,address,&pin,false).await.unwrap();
        assert!(out.contains("SSH command completed"),"{out}");assert_eq!(again,pin);
        let bad=std::env::var("BURROW_TEST_SSH_WRONG_HOST_KEY").unwrap();
        let (out,_)=execute(&target,&password,"printf must-not-run",10,address,&format!("burrow-target {bad}\n"),true).await.unwrap();
        assert!(out.contains("SSH command failed"));assert!(!out.contains("must-not-run"));assert!(out.contains("HOST IDENTIFICATION HAS CHANGED"),"{out}");
    }
    #[tokio::test] async fn local_network_is_not_a_credential_destination() {
        for host in ["127.0.0.1","192.168.1.30","169.254.169.254","::1","::192.168.1.1","2001::1","64:ff9b::c0a8:1"] {assert!(resolve(host,22).await.is_err());}
    }
}
