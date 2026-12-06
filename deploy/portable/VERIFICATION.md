# Portable deployment verification

Verified on the existing dedicated Linux Docker host, 2026-12-06.

- The provisioner, sandbox daemon, egress proxy and focused server tests passed
  (48 checks), including database-backed ownership and token-revocation checks.
- Real OpenShell 0.1.11 workspaces passed command/stdin, scoped file access,
  traversal rejection, command cancellation, terminal, non-root filesystem and
  PostgreSQL 18 readiness checks.
- A file survived a workspace stop/start. Direct internet access was denied.
- Chromium rendered a page through an authenticated test proxy. OpenShell's
  exact proxy endpoint uses raw tunnelling; Burrow retains destination filtering
  and authentication. Other outbound endpoints remain blocked.
- Installer shell syntax and the generated Compose configuration were checked.
- A fresh database and first admin were created with the packaged images. The
  read-only API started successfully and used its read-only gateway credentials.

## Existing installation

The live installation was migrated after database, settings and stopped-workspace
backups. Repository commit, staged changes and working changes matched the
original fingerprint. The saved Node 24.22.3 and Cargo 1.99.1 installations and
PostgreSQL 18 database remained usable.

The deployed API passed project-scoped file, command and authenticated browser
checks, including after an API restart. Direct outbound access was denied and an
unauthenticated proxy request returned 407. WhatsApp restored its encrypted
session and recorded a fresh successful connection with no reported error;
no test message was sent. The local model endpoint was preserved.

The old workspace was stopped and retained. Hosted Android and the old workspace
control listener were disabled in the live API configuration. Temporary transfer
credentials and disposable OpenShell test workspaces were removed. Three legacy
migration checksums were normalized only after verifying their differences were
CRLF versus LF; their SQL was unchanged, and original metadata was backed up.

The original Proxmox backend remains available for existing installations.
Docker-specific project builds require a separate authorized CI runner; coding
workspaces receive no Docker socket. Browser isolation is provided by OpenShell,
not Chromium's nested Linux sandbox. See README.md for backup and restore scope.

## Local model connection and picker follow-up

The existing engine-key mount now has an explicit `ENGINE_KEY_FILE` setting.
A temporary chat through the deployed Burrow API completed with a real local
model reply. Its test session was removed and its chat deleted afterward.

The optional local gateway now discovers the active model for display while
preserving existing effort aliases. A separate canary verified real Qwen4
responses in both streaming and non-streaming modes; a mock upstream verified
Qwen4/DeepSeek changes, authentication rejection and unavailable-model errors.
Deploying the gateway did not restart or switch the inference engine.

The live model catalogue showed Qwen4 in the Local group, retained signed-in
Claude and Codex accounts, and omitted unsigned-in Kimi. The picker retains
the last observed sign-in state while a workspace sleeps and rechecks it when
connected; token expiry can still require signing in again.

Checks passed: 3 gateway unit tests, 11 model-catalogue/provider-auth unit tests,
1 model API test against disposable PostgreSQL, 106 web tests and 19 exporter
tests. Two optional web skill-catalogue checks were skipped because their
external catalogue was not installed.
