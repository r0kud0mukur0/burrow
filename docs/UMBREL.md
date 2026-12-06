# Optional Umbrel community deployment

This is an additional deployment option. The standard [Docker installation](../deploy/portable/README.md)
and manually managed installations remain supported. Burrow's API is Rust; its
web client is JavaScript, iOS is Swift, and Android is Kotlin.

## Requirements and trust

Use Intel/AMD Linux (including Umbrel Home), UmbrelOS 2.0+, Landlock enabled,
at least 8 GB RAM, and 30 GB free disk. Raspberry Pi/ARM is not supported by
the pinned OpenShell distribution. Local inference is an external service or
cloud provider configured after installation, not another model downloaded by
this app. Two concurrent coding workspaces need additional RAM.

This is a **community package**, not an official Umbrel App Store submission.
The trusted NVIDIA OpenShell gateway mounts the host Docker socket. That grants
host-level authority, including control over other containers and host files.
The API, PostgreSQL and coding workspaces never receive that socket. OpenShell
uses mTLS, signed workspace identity, Landlock and Burrow's authenticated egress
proxy. The gateway binds to the Docker bridge, and egress port 3128 binds to
loopback. Do not install a second OpenShell deployment using these same ports.

This deliberately differs from [Umbrel's official packaging restrictions](https://github.com/getumbrel/umbrel-apps/blob/master/.agents/skills/umbrel-package-app/SKILL.md).
Only install this package and future updates if you trust the maintainer with
that host-level access. It is not a way to isolate an untrusted administrator.

## Install

1. In Umbrel's App Store, open Community App Stores and add
   `https://github.com/r0kud0mukur0/burrow`.
2. Install **Burrow**. The package initializes PostgreSQL, the gateway identity,
   encrypted secret storage and the first admin account. It downloads the pinned
   workspace image; the initial download can take several minutes.
3. Open Burrow and sign in as `admin@burrow.local` using the password Umbrel
   displays. Change it in Burrow Settings. Restarts and updates never reset it.
4. Add a cloud provider in Settings, or configure your local AI endpoint in
   **Settings → Admin → Server configuration**. Restart the app after saving a
   setting marked as requiring restart.
5. Add GitHub accounts and repositories in Burrow. Link WhatsApp by scanning its
   QR code from the dedicated account already registered on your physical phone.

Web access retains Umbrel authentication. `/v1/*` is exempt from Umbrel's extra
login for native clients and remains protected by Burrow authentication. Use the
Umbrel app's HTTPS address in mobile clients. Do not expose plain HTTP login to
the public internet. Configure a public URL and provider callbacks when enabling
internet-facing OAuth/webhooks.

## Persistence, backups and uninstall

The database, uploads, credentials, gateway state and mTLS keys live under the
app's `data/` directory. Back up them together and retain the Umbrel seed so the
derived database passwords remain the same. The first-run hook refuses incomplete
gateway identities instead of silently replacing keys.

**OpenShell workspace volumes live in Docker storage outside the app directory.**
Umbrel's ordinary app backup is not a complete workspace backup. Push code to
GitHub and separately snapshot the Docker workspace volumes while stopped. This
package intentionally does not advertise Umbrel's data-move support: moving only
the app directory would not move workspace volumes or update their gateway paths.
Do not assume moving app data to an external drive also moves coding workspaces.

Before uninstalling, stop active work and use Burrow to remove workspaces you no
longer need. The package does not automatically delete Docker volumes because
they may contain unpushed work. Keep backups when uninstalling/reinstalling.

## Releases and validation

Maintainers publish API and workspace images with the **Publish portable
containers** workflow on protected `main`, then update the package's immutable
image digests. Both GHCR packages must be public before shipping; test anonymous
pulls. A moving tag alone is not sufficient release validation. Main merges
deploy only the demo; this workflow publishes images and never upgrades a private
installation or local inference service.

See the [release verification report](UMBREL-VERIFICATION.md) for what was actually exercised. A successful
Docker Compose check is not evidence that an install was tested on Umbrel hardware.
