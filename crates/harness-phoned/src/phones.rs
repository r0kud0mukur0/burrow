//! The phones: one redroid container per account, driven with `docker` and
//! `adb`. Commands get fixed argument lists (no shell); the only free text
//! that reaches the phone is typed input, limited to a small character set.
use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::{Arc, Mutex},
    time::Duration,
    process::Stdio,
};

use anyhow::{Context, anyhow, bail};
use serde::{Deserialize, Serialize};
use tokio::process::{Command,Child,ChildStdin,ChildStdout};
use tokio::io::{AsyncWriteExt,AsyncBufReadExt,BufReader};
use uuid::Uuid;

pub const WHATSAPP: &str = "com.whatsapp";
const BOOT_WAIT: Duration = Duration::from_secs(240);

pub struct Config {
    pub image: String,
    pub apk: PathBuf,
    pub max: usize,
    pub memory: String,
}

#[derive(Debug)]
pub enum PhoneError {
    NotFound,
    Limit(usize),
    BadInput(String),
    NotReady,
    Failed(anyhow::Error),
}

impl From<anyhow::Error> for PhoneError {
    fn from(e: anyhow::Error) -> Self {
        PhoneError::Failed(e)
    }
}

type R<T> = Result<T, PhoneError>;

#[derive(Serialize)]
pub struct Status {
    pub id: Uuid,
    /// "running", "exited", "created" ... as Docker reports it.
    pub state: String,
    pub booted: bool,
    pub whatsapp_installed: bool,
    /// Starting up or installing WhatsApp in the background.
    pub preparing: bool,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub error: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Input {
    Tap { x: u32, y: u32 },
    Swipe { x1: u32, y1: u32, x2: u32, y2: u32, #[serde(default)] ms: Option<u32> },
    Text { text: String },
    Key { key: String },
}

#[derive(Default)]
struct Notes {
    preparing: HashSet<Uuid>,
    errors: HashMap<Uuid, String>,
}

#[derive(Clone)]
pub struct Phones {
    cfg: Arc<Config>,
    notes: Arc<Mutex<Notes>>,
    create: Arc<tokio::sync::Mutex<()>>,
    inputs: Arc<tokio::sync::Mutex<HashMap<Uuid,InputBridge>>>,
}

struct InputBridge {
    stdin: ChildStdin,
    stdout: BufReader<ChildStdout>,
    _child: Child,
}
impl InputBridge {
    async fn reply(&mut self, expected: &str) -> anyhow::Result<()> {
        let mut line=String::new();
        tokio::time::timeout(Duration::from_secs(35),self.stdout.read_line(&mut line)).await??;
        anyhow::ensure!(line.trim()==expected,"phone input device did not respond");
        Ok(())
    }
    async fn start(serial:&str)->anyhow::Result<Self> {
        // Dropping stdin gives the helper EOF so its finally block removes the
        // device node before closing uinput. SIGKILL would bypass that cleanup.
        let mut child=Command::new("python3").args(["-c",include_str!("input_device.py"),serial])
            .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
        let mut bridge=Self{stdin:child.stdin.take().unwrap(),stdout:BufReader::new(child.stdout.take().unwrap()),_child:child};
        bridge.reply("ready").await?;
        Ok(bridge)
    }
}

fn name(id: Uuid) -> String {
    format!("burrow-phone-{}", id.simple())
}

async fn run(program: &str, args: &[&str], timeout: Duration) -> anyhow::Result<Vec<u8>> {
    let out = tokio::time::timeout(timeout, Command::new(program).args(args).kill_on_drop(true).output())
        .await
        .map_err(|_| anyhow!("{program} {} timed out", args.first().unwrap_or(&"")))?
        .with_context(|| format!("running {program}"))?;
    if !out.status.success() {
        bail!("{program} {} failed: {}", args.first().unwrap_or(&""), String::from_utf8_lossy(&out.stderr).trim());
    }
    Ok(out.stdout)
}

async fn text(program: &str, args: &[&str], timeout: Duration) -> anyhow::Result<String> {
    Ok(String::from_utf8_lossy(&run(program, args, timeout).await?).trim().to_string())
}

const SHORT: Duration = Duration::from_secs(15);

/// `input text` takes one shell word on the phone: allow only characters that
/// need no quoting there, and send spaces as `%s`.
pub fn typed(s: &str) -> Result<String, String> {
    if s.is_empty() || s.chars().count() > 200 {
        return Err("type 1 to 200 characters at a time".into());
    }
    if let Some(c) = s.chars().find(|c| !(c.is_ascii_alphanumeric() || " +-.@_,:/".contains(*c))) {
        return Err(format!("the phone can't be sent the character {c:?}; type it on the phone's keyboard"));
    }
    Ok(s.replace(' ', "%s"))
}

pub fn keycode(key: &str) -> Option<&'static str> {
    Some(match key {
        "back" => "4",
        "home" => "3",
        "enter" => "66",
        "delete" => "67",
        "app_switch" => "187",
        _ => return None,
    })
}

impl Phones {
    pub fn new(cfg: Config) -> Self {
        Self { cfg: Arc::new(cfg), notes: Default::default(), create: Default::default(), inputs: Default::default() }
    }

    pub fn max(&self) -> usize {
        self.cfg.max
    }

    /// Docker state of the phone, or None when it doesn't exist.
    async fn state(&self, id: Uuid) -> anyhow::Result<Option<String>> {
        let out = Command::new("docker").args(["inspect", "-f", "{{.State.Status}}", &name(id)]).output().await?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr);
            if err.to_ascii_lowercase().contains("no such object") {
                return Ok(None);
            }
            bail!("docker inspect failed: {}", err.trim());
        }
        Ok(Some(String::from_utf8_lossy(&out.stdout).trim().to_string()))
    }

    async fn serial(&self, id: Uuid) -> anyhow::Result<String> {
        let ip = text("docker", &["inspect", "-f", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}", &name(id)], SHORT).await?;
        if ip.is_empty() || ip.contains(char::is_whitespace) {
            bail!("the phone has no address");
        }
        let serial = format!("{ip}:5555");
        // Connecting twice is harmless; adb reports "already connected".
        let _ = text("adb", &["connect", &serial], SHORT).await;
        Ok(serial)
    }

    async fn adb(&self, serial: &str, args: &[&str], timeout: Duration) -> anyhow::Result<String> {
        let mut all = vec!["-s", serial];
        all.extend_from_slice(args);
        text("adb", &all, timeout).await
    }

    async fn booted(&self, serial: &str) -> bool {
        matches!(self.adb(serial, &["shell", "getprop", "sys.boot_completed"], Duration::from_secs(5)).await.as_deref(), Ok("1"))
    }

    async fn has_whatsapp(&self, serial: &str) -> bool {
        self.adb(serial, &["shell", "pm", "path", WHATSAPP], Duration::from_secs(10)).await.is_ok_and(|s| s.contains("package:"))
    }

    pub async fn list(&self) -> R<Vec<serde_json::Value>> {
        let out = text("docker", &["ps", "-a", "--filter", "label=burrow.phone", "--format", "{{.Label \"burrow.phone\"}} {{.State}}"], SHORT).await?;
        Ok(out
            .lines()
            .filter_map(|l| l.split_once(' '))
            .map(|(id, state)| serde_json::json!({ "id": id, "state": state }))
            .collect())
    }

    pub async fn status(&self, id: Uuid) -> R<Status> {
        let state = self.state(id).await?.ok_or(PhoneError::NotFound)?;
        let (preparing, error) = {
            let n = self.notes.lock().unwrap();
            (n.preparing.contains(&id), n.errors.get(&id).cloned())
        };
        let mut s = Status { id, state, booted: false, whatsapp_installed: false, preparing, width: None, height: None, error };
        if s.state == "running" {
            let serial = self.serial(id).await?;
            s.booted = self.booted(&serial).await;
            if s.booted {
                s.whatsapp_installed = self.has_whatsapp(&serial).await;
                if let Ok(size) = self.adb(&serial, &["shell", "wm", "size"], Duration::from_secs(5)).await
                    && let Some((w, h)) = size.rsplit(' ').next().and_then(|d| d.split_once('x'))
                {
                    s.width = w.trim().parse().ok();
                    s.height = h.trim().parse().ok();
                }
            }
        }
        Ok(s)
    }

    /// Create the phone if needed, start it, and in the background wait for it
    /// to boot and install WhatsApp.
    pub async fn ensure(&self, id: Uuid) -> R<Status> {
        {
            let _one = self.create.lock().await;
            match self.state(id).await? {
                Some(s) if s == "running" => {}
                Some(_) => {
                    run("docker", &["start", &name(id)], Duration::from_secs(60)).await?;
                }
                None => {
                    let used = self.list().await?.len();
                    if used >= self.cfg.max {
                        return Err(PhoneError::Limit(self.cfg.max));
                    }
                    let n = name(id);
                    let label = format!("burrow.phone={id}");
                    let volume = format!("{n}-data:/data");
                    run(
                        "docker",
                        &[
                            "run", "-d", "--privileged", "--name", &n, "--label", &label, "--restart", "unless-stopped",
                            "--memory", &self.cfg.memory, "-v", &volume, &self.cfg.image,
                            "androidboot.redroid_width=720", "androidboot.redroid_height=1440", "androidboot.redroid_dpi=320",
                            "androidboot.redroid_gpu_mode=guest",
                        ],
                        Duration::from_secs(120),
                    )
                    .await?;
                }
            }
        }
        let fresh = self.notes.lock().unwrap().preparing.insert(id);
        if fresh {
            self.notes.lock().unwrap().errors.remove(&id);
            let me = self.clone();
            tokio::spawn(async move {
                let result = me.prepare(id).await;
                let mut n = me.notes.lock().unwrap();
                n.preparing.remove(&id);
                if let Err(e) = result {
                    tracing::warn!("preparing phone {id}: {e:#}");
                    n.errors.insert(id, format!("{e:#}"));
                }
            });
        }
        self.status(id).await
    }

    async fn prepare(&self, id: Uuid) -> anyhow::Result<()> {
        let deadline = tokio::time::Instant::now() + BOOT_WAIT;
        let serial = loop {
            if let Ok(serial) = self.serial(id).await
                && self.booted(&serial).await
            {
                break serial;
            }
            if tokio::time::Instant::now() > deadline {
                bail!("the phone did not finish starting in {} seconds", BOOT_WAIT.as_secs());
            }
            tokio::time::sleep(Duration::from_secs(3)).await;
        };
        if !self.has_whatsapp(&serial).await {
            let apk = self.cfg.apk.to_str().context("APK path")?;
            self.adb(&serial, &["install", "-r", apk], Duration::from_secs(300)).await.context("installing WhatsApp")?;
        }
        // Open WhatsApp so the person lands on its welcome screen.
        let activity = self.adb(&serial, &["shell", "cmd", "package", "resolve-activity", "--brief", "-c", "android.intent.category.LAUNCHER", WHATSAPP], SHORT).await?;
        let activity = activity.lines().last().unwrap_or_default().trim().to_string();
        if !activity.starts_with("com.whatsapp/") || activity.contains(char::is_whitespace) {
            bail!("WhatsApp is installed but its launcher could not be found");
        }
        let launched = self.adb(&serial, &["shell", "am", "start", "-W", "-n", &activity], SHORT).await.context("opening WhatsApp")?;
        if launched.contains("Error:") || launched.contains("Exception") { bail!("WhatsApp could not open: {launched}"); }
        Ok(())
    }

    pub async fn stop(&self, id: Uuid) -> R<()> {
        self.inputs.lock().await.remove(&id);
        if self.state(id).await?.is_none() {
            return Err(PhoneError::NotFound);
        }
        if let Ok(serial) = self.serial(id).await {
            let _ = text("adb", &["disconnect", &serial], SHORT).await;
        }
        run("docker", &["stop", "-t", "30", &name(id)], Duration::from_secs(60)).await?;
        Ok(())
    }

    pub async fn remove(&self, id: Uuid) -> R<()> {
        self.inputs.lock().await.remove(&id);
        if self.state(id).await?.is_none() {
            return Err(PhoneError::NotFound);
        }
        if let Ok(serial) = self.serial(id).await {
            let _ = text("adb", &["disconnect", &serial], SHORT).await;
        }
        run("docker", &["rm", "-f", &name(id)], Duration::from_secs(60)).await?;
        run("docker", &["volume", "rm", &format!("{}-data", name(id))], SHORT).await?;
        self.notes.lock().unwrap().errors.remove(&id);
        Ok(())
    }

    async fn ready(&self, id: Uuid) -> R<String> {
        match self.state(id).await? {
            None => return Err(PhoneError::NotFound),
            Some(s) if s != "running" => return Err(PhoneError::NotReady),
            _ => {}
        }
        let serial = self.serial(id).await?;
        if !self.booted(&serial).await {
            return Err(PhoneError::NotReady);
        }
        Ok(serial)
    }

    pub async fn screen(&self, id: Uuid) -> R<Vec<u8>> {
        let serial = self.ready(id).await?;
        // Connect controls before showing the screen, so Android's keyboard
        // configuration change cannot steal focus on the person's first tap.
        self.input_bridge(id,&serial).await?;
        let png = run("adb", &["-s", &serial, "exec-out", "screencap", "-p"], Duration::from_secs(10)).await?;
        if !png.starts_with(b"\x89PNG") {
            return Err(PhoneError::Failed(anyhow!("the phone returned no screenshot")));
        }
        Ok(png)
    }

    async fn input_bridge(&self,id:Uuid,serial:&str)->anyhow::Result<()> {
        let mut inputs=self.inputs.lock().await;
        if let std::collections::hash_map::Entry::Vacant(entry)=inputs.entry(id) {
            entry.insert(InputBridge::start(serial).await?);
        }
        Ok(())
    }

    pub async fn input(&self, id: Uuid, input: Input) -> R<()> {
        let bad = |m: &str| PhoneError::BadInput(m.into());
        let coord = |v: u32| if v <= 4000 { Ok(()) } else { Err(bad("coordinates are off the screen")) };
        match &input {
            Input::Tap { x, y } => { coord(*x)?; coord(*y)?; }
            Input::Swipe { x1, y1, x2, y2, .. } => {
                for value in [x1,y1,x2,y2] {coord(*value)?;}
            }
            Input::Text { text } => {typed(text).map_err(PhoneError::BadInput)?;}
            Input::Key { key } => {keycode(key).ok_or_else(|| bad("unknown key"))?;}
        }
        let serial = self.ready(id).await?;
        self.input_bridge(id,&serial).await?;
        let mut inputs=self.inputs.lock().await;
        let bridge=inputs.get_mut(&id).ok_or_else(||anyhow!("phone controls were closed"))?;
        let mut body=serde_json::to_vec(&input).context("encoding phone input")?;body.push(b'\n');
        let result=async {bridge.stdin.write_all(&body).await?;bridge.reply("ok").await}.await;
        if result.is_err() {inputs.remove(&id);}
        result?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn typing_is_limited_to_safe_characters() {
        assert_eq!(typed("+965 1234").unwrap(), "+965%s1234");
        assert!(typed("a;rm -rf /").is_err());
        assert!(typed("$(id)").is_err());
        assert!(typed("it's").is_err());
        assert!(typed("").is_err());
        assert!(typed(&"1".repeat(201)).is_err());
    }

    #[test]
    fn keys_map_to_android_codes() {
        assert_eq!(keycode("back"), Some("4"));
        assert_eq!(keycode("power"), None);
    }

    #[test]
    fn input_json_shapes() {
        let i: Input = serde_json::from_str(r#"{"kind":"tap","x":10,"y":20}"#).unwrap();
        assert!(matches!(i, Input::Tap { x: 10, y: 20 }));
        assert!(serde_json::from_str::<Input>(r#"{"kind":"shell","cmd":"id"}"#).is_err());
    }
}
