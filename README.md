# Burrow

Burrow is a self-hosted, multi-user AI chat and coding platform. Its backend, agent orchestration, terminal client and workspace service are written in **Rust**. The web interface uses HTML, CSS and JavaScript; the native iOS app uses **Swift and SwiftUI** ([source and build guide](ios/README.md)). The initial native Android client uses **Kotlin and Jetpack Compose**; [build instructions and current coverage](android/README.md) include signing, Google Play internal testing and optional Firebase notifications. Android does not yet cover every iOS or web feature.

Deploy Burrow with **Docker Compose and NVIDIA OpenShell**: Compose runs the API, PostgreSQL and the OpenShell gateway, while OpenShell creates an isolated coding workspace for each account. Proxmox and an Android VM are not required. Connect a configured cloud model or a separate OpenAI-compatible model service; Burrow does not install or run the inference engine itself.

## Features

Optional: install the [Umbrel community app](docs/UMBREL.md) on Intel/AMD hardware.
It includes OpenShell and requires trusting its gateway with host Docker access.

Public changes use protected pull requests. Merges deploy the demo automatically;
private/local installations update manually. See [releases and deployments](docs/RELEASES.md).

- Email and password accounts, admin user management, optional invite codes, groups and resource grants, and per-device sessions.
- Streaming chat with thinking, generated titles, search, regeneration, edit-as-branch, and reply resume after a disconnect.
- Web search through SearXNG, URL fetching, and document retrieval with citations.
- Learning memory and skills, scheduled jobs with an inbox and emergency stop, subagents, and remote sessions.
- Artifacts: editable whiteboards, sheets and dashboards, with installable web-app (PWA) support.
- Meetings through a browser companion in the user's own Google Meet session, with notes and reviewed artifact proposals.
- MCP connectors, tasks, skills, elicitation and bounded file transfer; bounded JavaScript CodeMode.
- Opt-in advisor reviews, `/ship` PR preparation and monitoring, and owner-scoped activity with a monthly recap.
- Persistent per-account OpenShell workspaces for shell, file, terminal and browser tools, with authenticated network access. The original Proxmox backend remains available for existing installations.
- WhatsApp messaging through QR linking to an account registered on a physical phone, with encrypted session persistence; no redroid or Google Play login is needed.
- In-chat questions and tool approvals, per-chat Auto/Manual selection where admin policy allows, and admin-managed automatic command rules.
- [Chat goals](docs/chat-goals.md): save the intended outcome with `/goal <outcome>`, view it with `/goal`, or remove it with `/goal clear`. Archive individual chats independently of their project.
- [Hourly chat review](docs/chat-review.md): continue authorized unfinished work in unarchived chats using their selected models, ask for owner decisions, and leave completed tasks open for validation.
- A built-in web UI served by the Rust server. It uses a strict Content Security Policy and needs no build step.
- An interactive terminal workspace: launch `burrow` to browse shared chats, projects, models, approvals and active runs. Explicit commands and JSON output remain available for scripts.
- Private projects or connected repositories, with shared chats and an editable feature/file map that records evidence and known impact.
- Per-chat Files, Changes, Terminal, Browser and Background tasks panels, plus up to four independent web chat panes.
- Automatic direct connection when the same server address is reachable without Cloudflare Access. Burrow account authentication remains required.
- Native iOS and Android apps, with their source code in this repository.

<!-- ![Burrow screenshot](docs/screenshot.png) -->

## Quick start

Use a dedicated **x86_64 Linux host** with Docker Engine, Docker Compose, **Landlock enabled**, at least **8 GB RAM** and **30 GB free storage**. Allow additional storage for repositories and build artifacts. A GPU is not required for Burrow; a separately hosted local model may need one.

1. Clone the repository:

   ```sh
   git clone https://github.com/r0kud0mukur0/burrow.git
   cd burrow
   ```

2. Install the Docker/OpenShell deployment:

   ```sh
   sudo sh deploy/portable/install.sh
   ```

   The installer builds the images, generates database passwords, a sealing key and gateway certificates, and starts the services. Reruns preserve these settings and existing data.

3. Create the first admin; the command reads the password from stdin:

   ```sh
   cd deploy/portable
   sudo docker compose run --rm burrow create-admin --email you@example.com --name "Your name"
   ```

4. Open `http://127.0.0.1:3100` on the host and sign in. For a remote host, use an SSH tunnel or an authenticated TLS reverse proxy. The default install binds the web service to loopback.

5. Configure a cloud provider in Settings, or use **Settings → Admin → Server configuration → Local AI** for a separate local model. Saved server settings apply after a restart. Link WhatsApp from Settings by scanning the QR code with the registered phone.

See the [Docker/OpenShell guide](deploy/portable/README.md) for storage, network policy, backups and migration. The [existing Compose guide](docs/SELF_HOSTING.md) covers the original deployment without OpenShell.

## Isolation and limits

- Each account has its own persistent workspace. Projects within that account share it; project file scopes and authorized credential tools still apply.
- Only the trusted OpenShell gateway has access to the host Docker socket. Coding workspaces and the API do not.
- Workspace traffic uses Burrow's authenticated egress proxy and destination policy. Direct internet access is blocked.
- Workspaces include Node/npm, Rust, Python, Git/GitHub CLI, Chromium and a private PostgreSQL 18 development database. Docker builds and Docker-specific tests require an authorized CI runner.
- Chromium uses the outer OpenShell isolation because its nested Linux sandbox is unavailable there; browser processes share the account workspace's permissions.
- Back up the database, sealing key, uploads, gateway state and workspace volumes together. The sealing key is required to decrypt saved credentials and WhatsApp sessions.

## Documentation

- [Docker and NVIDIA OpenShell deployment](deploy/portable/README.md): installation, security, persistent storage, backups and migration.
- [Deployment verification](deploy/portable/VERIFICATION.md): tested behavior and remaining limitations.
- [Optional local inference gateway](deploy/local-gateway/README.md): authentication and accurate model names when an admin switches a single-slot local engine.
- [User guide](docs/USER_GUIDE.md): using Burrow day to day on the web, iPhone and CLI.
- [Self-hosting and configuration](docs/SELF_HOSTING.md): Docker Compose install, engines, configuration reference, backups.
- [Admin server configuration](docs/server-configuration.md): editable local AI and server defaults, encrypted keys, restart behavior, deployment-managed settings, and chat archive controls.
- [Deploying on Proxmox VE](docs/DEPLOY_PROXMOX.md): a step-by-step home-server install in a VM, with optional sandboxes.
- [Deploying on DigitalOcean](docs/DEPLOY_DIGITALOCEAN.md): a cloud Droplet for a personal server or a public demo.
- [Reaching Burrow from outside your network](docs/REMOTE_ACCESS.md): Cloudflare Tunnel and Access, Tailscale, public HTTPS.
- [Connecting the web, CLI and iOS clients](docs/CONNECTING.md)
- [Official coding CLIs and cross-provider delegation](deploy/PROVIDER-CLIS.md): Claude Code and Codex in a project terminal.
- [Projects, goals and provider terminals](docs/PROJECTS.md)
- [Project sharing](docs/PROJECT_SHARING.md)
- [Chat workspace: files, changes, terminal and browser](docs/CHAT-WORKSPACE.md)
- [HTTP API](docs/API.md)
- [iOS app privacy policy](docs/PRIVACY.md)

## Repository layout

- `crates/harness-server/` — Rust server, API, web host, and database migrations.
- `crates/harness-cli/` — terminal client.
- `crates/harness-provisioner/` — workspace control transport and the original Proxmox provisioner; OpenShell lifecycle integration lives in the server.
- `crates/sandboxd/` — agent that runs inside a sandbox.
- `crates/harness-sandbox-proto/` — shared sandbox protocol types.
- `ios/` � SwiftUI app, share extension, Swift package and tests.
- `android/` � Kotlin/Compose app and tests.
- `web/` — HTML, CSS and JavaScript UI served by the Rust server.
- `deploy/portable/` — Docker Compose, pinned images, installer and OpenShell workspace policy.
- `deploy/` — original deployment and Postgres initialization files.
- `docs/` — deployment, client, API, and privacy documentation.

## Building from source

Use Rust stable. The server needs Postgres 15 or newer with the `pgvector` and `citext` extensions.

```sh
cargo build --release -p harness-server -p harness-cli
```

The binaries are `target/release/harness` (the server) and `target/release/burrow` (the CLI; `burrow.exe` on Windows).

The only GitHub release so far (0.1.0, published under the earlier name "AI Harness" with `harness-cli` binaries) predates the current server and CLI. Until a new release is published, build the CLI from source with `cargo build --release -p harness-cli`.

"Harness" is the project's earlier name. It survives in the crate names, the server binary, the Compose project and image (`ai-harness`), the `HARNESS_*` settings (each also accepts a `BURROW_*` spelling) and the CLI's config folder; these are kept so existing installs keep working.

## Status

The Docker/OpenShell deployment has passed 48 focused automated checks plus live workspace, browser, persistence and API restart checks. WhatsApp session reconnection was verified; a fresh end-to-end message/reply exchange was not part of that deployment check. See the [verification record](deploy/portable/VERIFICATION.md). Optional integrations such as APNs push and Google Meet pairing require their own setup. Both native clients are included; see the [iOS build guide](ios/README.md) and [Android build guide](android/README.md).

## Contributions

Anyone can open a PR. Only **@r0kud0mukur0** can merge to protected `main`, after required checks pass. See [contributing](CONTRIBUTING.md).

## License

MIT. See [LICENSE](LICENSE).
