//! sandboxd binary entry point; see the library docs.

use std::path::PathBuf;

use anyhow::Result;
use harness_sandbox_proto as proto;

fn usage() -> ! {
    eprintln!("usage: sandboxd [--config PATH] [--vmid ID] [run|stdio|check|version]");
    std::process::exit(2)
}

fn main() -> Result<()> {
    let mut args = std::env::args().skip(1);
    let mut config = PathBuf::from(sandboxd::DEFAULT_CONFIG);
    let mut cmd = String::from("run");
    let mut vmid_override = None;
    while let Some(a) = args.next() {
        match a.as_str() {
            "--config" | "-c" => config = args.next().map(PathBuf::from).unwrap_or_else(|| usage()),
            "--vmid" => vmid_override = Some(args.next().and_then(|v|v.parse::<u32>().ok()).unwrap_or_else(||usage())),
            "run" | "stdio" | "check" | "version" => cmd = a,
            "-h" | "--help" => usage(),
            _ => usage(),
        }
    }
    if cmd == "version" {
        println!("sandboxd {} (protocol {})", env!("CARGO_PKG_VERSION"), proto::PROTOCOL_VERSION);
        return Ok(());
    }

    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "sandboxd=info".into()),
        )
        .with_target(false)
        .with_writer(std::io::stderr)
        .without_time() // journald timestamps
        .init();

    let mut cfg = sandboxd::config::Config::load(&config)?;
    if let Some(vmid) = vmid_override { cfg.vmid = Some(vmid); }
    let (vmid, hostname) = sandboxd::net::detect_identity(&cfg)?;
    if cmd == "check" {
        println!("vmid={vmid} hostname={hostname} control={} enrolled={}", cfg.control, sandboxd::net::has_identity(&cfg));
        return Ok(());
    }

    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()?
        .block_on(async { if cmd == "stdio" { sandboxd::stdio(cfg, vmid, hostname).await } else { sandboxd::run(cfg, vmid, hostname).await } })
}

