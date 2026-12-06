# Umbrel package verification — 2026-12-06

The community package was exercised on an Intel/AMD Linux Docker host with
Landlock enabled, using a disposable database, network, gateway and workspace.
The fixture omitted Umbrel's own app proxy and used separate loopback web/egress
ports and a separate Docker bridge address to avoid affecting the existing
installation. No production account or credentials were copied into it.

Published image source revision: `2cd161ef89b3247669ce6bccea8fcfef34abf85e`.
The package pins the API and workspace by digest; subsequent packaging and
documentation changes do not change those application binaries.

| Image | Release digest |
| --- | --- |
| `burrow-api:umbrel-20261206` | `sha256:385add06d54c41c262d2cae014be8754c7c98a8797b9f1afb10e8e8a231b1ceb` |
| `burrow-workspace:umbrel-20261206` | `sha256:3f608bd50b4ad2daeae93ab5a7c206e5e73af47f24b53ee661f2d67f4ef9cf15` |

Verified:

- Both GHCR packages are public and linked to the Burrow source repository.
  Both pinned image pulls succeeded using a temporary, empty Docker credential
  configuration. Existing image layers were cached on the verification host.
- PostgreSQL initialization and migrations, followed by first-admin creation.
- HTTP health and web serving, admin password login, and rejection of an
  unauthenticated account API request.
- The application database role has neither superuser nor RLS-bypass rights.
- Repeating bootstrap preserves the existing admin password.
- Repeating the first-start hook preserves the encryption key and gateway CA.
- The API's OpenShell client authenticates to the gateway over mTLS.
- Creating a workspace, executing commands as UID 1000, and confirming the
  Docker socket is absent. Node 24 and PostgreSQL 18 are available.
- A file survives workspace stop/start; explicit workspace deletion succeeds.
- Static package checks cover Docker authority, persistence, manifest settings
  and pinned release images.

Not exercised: installation through UmbrelOS's actual Community App Store UI,
Umbrel Home hardware, Umbrel authentication/proxy integration, backup/restore
through Umbrel's UI, and mobile access through an Umbrel HTTPS address. These
need a real Umbrel installation. This is a community package with a deliberately
authorized Docker-socket exception, not an officially approved Umbrel app.

The standard Docker deployment remains available independently. GitHub merges
deploy only the demo; private installations are updated manually.
