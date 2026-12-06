# Releases and deployments

The public default branch is `main`. Changes go through a pull request and the
required **Public checks** job. Review approval is optional so the owner can merge
their own PR after the checks pass. Force pushes and branch deletion are disabled;
these rules also apply to administrators.

## Automatic demo

Merging to `main` runs web unit tests, deployment-script tests and a release Docker
build. Only a successful main-branch run uploads its exact built image as an
Actions artifact and deploys it to the `demo` environment. Pull requests never
receive deployment secrets or deploy. A manual workflow dispatch on `main` can
retry a failed deployment. GitHub-hosted runners perform the build, so the small
demo host does not need enough RAM to compile Rust.

The demo environment is restricted to `main` and stores three secrets:
`DEMO_HOST`, `DEMO_SSH_KEY`, and `DEMO_KNOWN_HOSTS`. Its dedicated SSH key is limited
to the root-owned `deploy/digitalocean/deploy-from-github.sh` forced command, with
port forwarding, PTYs and arbitrary SSH commands disabled. Pin the host key from
an independently verified connection; do not use a fresh unverified keyscan in CI.

On the existing demo host, install that script at
`/usr/local/sbin/burrow-demo-deploy` (root-owned, mode 755). Create
`/etc/burrow-demo-deploy.conf` (root-owned, mode 600):

```sh
DEMO_COMPOSE_DIR=/opt/ai-harness/deploy
DEMO_HEALTH_URL=https://demo.example.com/healthz
```

Add the dedicated public key to root's `authorized_keys` with this prefix:

```text
restrict,command="/usr/local/sbin/burrow-demo-deploy" ssh-ed25519 <public-key> github-demo-deploy
```

The script verifies the revision label, waits for demo runs to finish, backs up
PostgreSQL, preserves existing Compose settings and volumes, and recreates only
the API service. A failing health check restores the previous image. Database
backups remain under `/var/backups/burrow-demo` for 14 days. Image rollback does
not reverse migrations; a breaking migration may require a deliberate database
restore. Keep ordinary volume/sealing-key backups as described in the hosting
guide. GitHub reports failed deployments in the workflow run.

## Manual local installations

Local/private installations do not receive GitHub deployment keys, run an Actions
runner, or poll the public repository for upgrades. They update only when the
operator explicitly deploys a chosen version using their existing Docker/Compose
workflow. Publishing a commit or merging a public PR does not update them.

Only install the forced command and its opt-in configuration on the demo host.
Changes to the host-side deployment script itself require a manual installation;
the public workflow cannot replace its own SSH restrictions.
