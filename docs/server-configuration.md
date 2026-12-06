# Server configuration

Administrators can open **Settings → Admin → Server configuration** on web and
iOS, or **Settings → Server configuration** on Android. Ordinary users cannot
read or change the endpoint, credentials or deployment inventory.

The portal currently edits 44 operational defaults: local AI address and key,
default/title models, concurrency, public address, session duration, search,
knowledge indexing and upload limits, image/import models, context compaction,
workspace access, MCP, network-rule delegation/retention, learning, scheduler
limits and subagent budgets. The catalog in `server_config.rs` is the shared
definition for all three clients; it also shows 21 deployment-managed values.

Saved settings override environment variables **on the next restart**. A running
process keeps one immutable configuration snapshot. The page distinguishes the
active source, saved override and pending restart. Changing a value never
silently switches the model or endpoint of a running task. Stop accepting new
work and wait for current tasks before restarting the container manually.

The API is `GET/PUT /v1/admin/settings/server`. Updates contain the last-read
revision and only changed keys; stale revisions return HTTP 409. A null value
removes an override; an empty API key explicitly disables authentication.
Unsupported keys, invalid URLs, out-of-range limits and invalid time zones are
rejected before writing. Audit records contain changed key names, never values.

API keys are encrypted using the deployment's existing secrets key file and
never returned to clients. When changing the AI endpoint, the administrator must
explicitly supply a replacement key or an empty key. Burrow does not carry a
credential from the previous endpoint to a new service. An explicit saved key
also overrides the older `ENGINE_KEY_FILE` source. Back up the database and
sealing key together. A missing sealing key blocks saving a nonempty API key.

The local AI service itself remains separately deployed. This page configures
Burrow's connection to it; it does not download models or change that service's
GPU/memory settings. Model IDs should match the service's `/v1/models` response.
Use Models offered for picker visibility, Roles for model assignments, and the
existing per-user Cloud APIs/Subscriptions pages for cloud accounts.

## Audit boundaries

These categories still need deployment changes, not a database toggle:

- Database URL, database role safety, bind/listen addresses, static-file path,
  storage/model directories, secrets-key file and container volume mounts.
- Cloudflare Access audience/team, Tailscale gates, network listeners and port
  allowlists, LAN domain/networks and TLS/ACME files. The public-address setting
  changes generated links; it does not create DNS records or certificates.
- Workspace backend/provisioner files and provider/tool bridge wiring.
- Google/Apple sign-in and APNs/FCM credential files, key/team IDs and app IDs.
  File contents are not exposed by the inventory. External callback registration
  still belongs to the provider console.
- Legacy phone-service token files, WhatsApp session storage, service rate caps,
  skill catalog location, import mirrors and MCP file trust boundaries.
- Bootstrap admin password and development/test switches are intentionally not
  administrator form fields. Code-level schema bounds and protocol invariants
  are not deployment preferences.

Account model catalogs and role overrides already have dedicated settings.
Do not duplicate them in the server configuration form. The inventory does not
claim that changing a path provisions a host directory, external credential,
firewall rule or model service.

## Mobile archive parity

In iOS, use a chat's **⋯ → Archive chat**, long-press its list row, or swipe the
row. In the chat-list filter menu, enable **Show archived chats** and use
**Restore chat**. The selection toolbar supports bulk Archive/Restore.

Android has Archive/Restore in both the list-row action menu and the open chat's
menu, with **Show archived chats** above the list. Archiving keeps the messages
and does not delete the project. Web uses the corresponding chat menu/filter.
All future iOS behavior changes must include Android equivalents (DESIGN.md).
