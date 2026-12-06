# Burrow with NVIDIA OpenShell

This deployment uses Docker Compose for Burrow, PostgreSQL and the OpenShell
gateway. OpenShell creates a separate coding workspace for each Burrow account.
Proxmox and Android/redroid are not required. WhatsApp links to a physical phone
with a QR code in Burrow Settings; its encrypted session persists in PostgreSQL.

## Install

Use a dedicated x86_64 Linux host with Docker Engine, Docker Compose, Landlock
enabled, at least 8 GB RAM and 30 GB free storage. Allow more space for projects,
browser dependencies and Rust builds. The tested host uses Linux 7.0 and Docker
29.7. Images and OpenShell artifacts are pinned; the installer verifies downloaded
CLI and Node archives. A GPU is not required.

From the repository checkout:

```sh
sudo sh deploy/portable/install.sh
cd deploy/portable
docker compose run --rm burrow create-admin --email you@example.com --name "Your name"
```

The admin command reads the password from stdin. Open `http://127.0.0.1:3100`,
configure cloud providers, and link WhatsApp. For another machine, use an SSH
tunnel or a TLS reverse proxy; the installer publishes only on loopback. Keep
authentication enabled on any public reverse proxy. Existing Cloudflare/LAN TLS
deployments can retain their current listener configuration.

Set `BURROW_DATA=/absolute/local/path` before the first install to choose storage.
The installer records it in its private `.env`, generates independent database
passwords, a sealing key and gateway certificates, and preserves them on reruns.
Docker manages workspace volumes in its own data directory. NAS storage is useful
for backups; do not put live SQLite state on an unverified network filesystem.

The local model remains a separate service. Configure its endpoint with
`ENGINE_BASE_URL`; installing Burrow does not install or modify that service.
If that endpoint requires authentication, set `ENGINE_API_KEY` in the private
deployment `.env` and recreate the Burrow service. Existing deployments that
mount a key file must also set `ENGINE_KEY_FILE` to its path inside the container.
Mounting the file alone does not configure authentication.
For an engine that switches between local models, see the optional
[local inference gateway](../local-gateway/README.md). Model switching stays
under the engine admin's control; Burrow uses the currently loaded model.

## Security and behavior

- Only the trusted OpenShell gateway has Docker socket access. Burrow and coding
  workspaces have none. Run this gateway on a host dedicated to trusted services.
- Gateway control uses certificate authentication. Its listener binds to Docker's
  host bridge, and credentials are mounted only in Burrow's runtime directory.
- Workspaces run as UID 1000 with OpenShell's filesystem, process and network
  restrictions. The policy requires Landlock; it does not silently weaken it.
- Outbound workspace traffic must use Burrow's authenticated egress proxy. Each
  account receives its own token; other accounts' rules and secrets cannot be
  selected by sharing the gateway IP. Configure allowed destinations in the
  existing admin network settings. Removing a sandbox revokes its proxy access.
- Files under `/workspace` and `/home/agent` live on the same private persistent
  workspace volume. Stop/start and API restarts preserve them. Account deletion
  intentionally destroys that account's workspace.
- Workspaces include Node/npm, Git/GitHub CLI, Python, Rust, Chromium, media tools,
  subscription CLIs and a private PostgreSQL 18 development database on port
  55432. It accepts local test connections only; it is not a production database.
- Projects retain their existing file scopes and approval policies. Each account
  shares its workspace among its projects, as before. Project secrets remain
  behind Burrow's authorized credential tools.
- Docker builds and Docker-specific tests belong on an authorized CI runner.
  Giving a coding workspace the host Docker socket would bypass its isolation.
- Chromium runs inside the account workspace using OpenShell's outer isolation;
  its nested Linux sandbox is unavailable there. Browser processes share that
  account's workspace permissions. The only uninspected network tunnel leads to
  Burrow's authenticated proxy, which enforces the destination policy itself.

Workspace size is configured in the generated `client/openshell.toml` (2 CPUs,
4 GiB by default). Changing it affects newly created workspaces. Never delete an
existing workspace to resize it without first backing up its files.

## Backups and migration

Preserve the database, sealing key, application uploads, operator `.env`, gateway
configuration/PKI/state, and workspace files together. Without the sealing key,
saved provider credentials and WhatsApp sessions cannot be decrypted.

Stop accepting chat work and wait for active runs before a backup or migration.
Take a PostgreSQL `pg_dump`, stop workspace runtimes and the gateway, then archive
the persistent directories and Docker workspace volumes. Resume services afterward.
Keep the archives private: they include credentials and source code.

For a new host, install a fresh gateway and restore Burrow's database, sealing
key and uploads. Recreate each `burrow-<vmid>` workspace using its saved database workspace ID
through OpenShell, stop it, and restore its files into the newly created workspace
volume as UID/GID 1000. This preserves OpenShell's new volume identity records;
copying old gateway metadata onto newly created Docker volumes is not a valid
restore. Restart the workspace and verify file access before reopening chats.

Keep the old deployment and its workspace unchanged until the new deployment
passes command execution, file persistence, project isolation and WhatsApp checks.
Do not delete Proxmox containers or hosted Android instances as part of cutover.

## Verification

`harness-provisioner` includes the `openshell-smoke` example for a disposable
workspace. It tests the real authenticated command stream, stdin, scoped files,
timeouts, terminal sessions, non-root isolation and the local test database:

```sh
cargo run --release -p harness-provisioner --example openshell-smoke -- \
  /path/to/openshell /path/to/client https://GATEWAY_IP:17670 disposable-workspace
```

Also test stop/start persistence, denial of direct network access and the absence
of host sockets. The server tests check that a proxy token cannot impersonate
another owner and that deleting a workspace revokes access.
