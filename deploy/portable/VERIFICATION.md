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
