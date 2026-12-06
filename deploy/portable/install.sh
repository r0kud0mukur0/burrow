#!/bin/sh
# Run from a checkout on a dedicated Linux Docker host. Re-running preserves data.
set -eu
umask 077
test "$(id -u)" = 0 || { echo 'Run this installer with sudo to protect gateway credentials and set data ownership.' >&2; exit 1; }
cd "$(dirname "$0")"
test "$(uname -s)" = Linux || { echo 'OpenShell requires a Linux host.' >&2; exit 1; }
test "$(uname -m)" = x86_64 || { echo 'This pinned installer supports x86_64.' >&2; exit 1; }
docker info >/dev/null
docker compose version >/dev/null
grep -qw landlock /sys/kernel/security/lsm || { echo 'Landlock must be enabled on the host.' >&2; exit 1; }
if [ ! -f .env ]; then
  data=${BURROW_DATA:-/opt/burrow/data}
  case "$data" in /*) ;; *) echo 'BURROW_DATA must be absolute.' >&2; exit 1;; esac
  case "$data" in *[!a-zA-Z0-9/_.-]*) echo 'Use a data path without spaces or shell characters.' >&2; exit 1;; esac
  gateway_ip=$(docker network inspect bridge --format '{{(index .IPAM.Config 0).Gateway}}')
  test -n "$gateway_ip"
  password() { od -An -N32 -tx1 /dev/urandom | tr -d ' \n'; }
  printf 'BURROW_DATA=%s\nBURROW_GATEWAY_IP=%s\nPOSTGRES_PASSWORD=%s\nHARNESS_DB_PASSWORD=%s\n' "$data" "$gateway_ip" "$(password)" "$(password)" > .env
fi
# .env is generated here and must remain operator-owned, never workspace writable.
set -a
. ./.env
set +a
mkdir -p "$BURROW_DATA/pki" "$BURROW_DATA/gateway-state" "$BURROW_DATA/client" "$BURROW_DATA/app"
test -f "$BURROW_DATA/sealing-key" || head -c 32 /dev/urandom > "$BURROW_DATA/sealing-key"
chown 1000:1000 "$BURROW_DATA/app" "$BURROW_DATA/sealing-key"
chmod 400 "$BURROW_DATA/sealing-key"
gateway=quay.io/ai-openshell/gateway:0.1.11@sha256:bd9d96fe8c9dd178028e74a99f9212fc00098123bae238a25d340ad9426b646e
docker run --rm --user 0:0 -v "$BURROW_DATA/pki:/pki" "$gateway" generate-certs --output-dir /pki --server-san "$BURROW_GATEWAY_IP"
client_dir="$BURROW_DATA/client/openshell/gateways/https___${BURROW_GATEWAY_IP}_17670/mtls"
mkdir -p "$client_dir"
cp "$BURROW_DATA/pki/ca.crt" "$BURROW_DATA/pki/client/tls.crt" "$BURROW_DATA/pki/client/tls.key" "$client_dir/"
cat > "$BURROW_DATA/gateway.toml" <<EOF
[openshell]
version = 2
[openshell.gateway]
compute_driver = "docker"
guest_tls_ca = "$BURROW_DATA/pki/ca.crt"
[openshell.gateway.gateway_jwt]
signing_key_path = "$BURROW_DATA/pki/jwt/signing.pem"
public_key_path = "$BURROW_DATA/pki/jwt/public.pem"
kid_path = "$BURROW_DATA/pki/jwt/kid"
gateway_id = "burrow"
[openshell.drivers.docker]
socket_path = "/var/run/docker.sock"
image_pull_policy = "if_not_present"
sandbox_label = "burrow"
grpc_endpoint = "https://$BURROW_GATEWAY_IP:17670"
host_gateway_ip = "127.0.0.1"
sandbox_runtime_image = "quay.io/ai-openshell/sandbox:0.1.11@sha256:bb4acf54be4389e49bd51da83d6dbbd2c37e4ef889fc8e5b961f57179b7a77ae"
supervisor_image = "quay.io/ai-openshell/supervisor:0.1.11@sha256:32be028b0d174e7e2144d3c373ff7b377110f2ed6456c51a2fbd0d66f5365820"
persist_workspace = true
EOF
cat > "$BURROW_DATA/client/openshell.toml" <<EOF
endpoint = "https://$BURROW_GATEWAY_IP:17670"
config_home = "/runtime"
cli = "/usr/local/bin/openshell"
image = "burrow-workspace:portable"
policy = "/runtime/workspace-policy.yaml"
cpu = 2
memory = "4Gi"
EOF
cp workspace-policy.yaml "$BURROW_DATA/client/workspace-policy.yaml"
chown -R 1000:1000 "$BURROW_DATA/client"
chown -R 0:0 "$BURROW_DATA/gateway-state" "$BURROW_DATA/pki/server" "$BURROW_DATA/pki/jwt"
chown 0:0 "$BURROW_DATA/gateway.toml" "$BURROW_DATA/pki/ca.crt"
docker build --target workspace -f Dockerfile -t burrow-workspace:portable ../..
docker compose build burrow
docker compose up -d
echo 'Burrow is available at http://127.0.0.1:3100. Configure providers and link WhatsApp in Settings.'
echo 'Keep .env, the sealing key, gateway state, database and workspace volumes in your backups.'
