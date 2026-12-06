#!/bin/bash
# Install on the DEMO host as a root-owned forced SSH command. Not for LAN installs.
set -euo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 077

if [[ ! ${SSH_ORIGINAL_COMMAND:-} =~ ^deploy\ ([0-9a-f]{40})$ ]]; then
  echo 'Expected: deploy <40-character commit SHA>' >&2
  exit 2
fi
revision=${BASH_REMATCH[1]}
image="burrow-demo:$revision"
# This opt-in file exists only on the dedicated demo host; never create it on LAN.
source /etc/burrow-demo-deploy.conf
: "${DEMO_COMPOSE_DIR:?}" "${DEMO_HEALTH_URL:?}"
cd "$DEMO_COMPOSE_DIR"
compose=(docker compose -f compose.yml -f digitalocean/compose.demo.yml)
exec 9>/var/lock/burrow-demo-deploy.lock
flock -n 9 || { echo 'Another demo deployment is running' >&2; exit 1; }

gzip -dc | docker load >/dev/null
test "$(docker image inspect "$image" --format '{{index .Config.Labels "org.opencontainers.image.revision"}}')" = "$revision"
container=$("${compose[@]}" ps -q harness)
test -n "$container"
old=$(docker inspect "$container" --format '{{.Image}}')
if [ "$old" = "$(docker image inspect "$image" --format '{{.Id}}')" ]; then
  curl --fail --silent --show-error --max-time 10 "$DEMO_HEALTH_URL"
  echo "Demo already runs $revision"
  exit 0
fi

# Allow existing demo work to finish instead of terminating it during an update.
for attempt in $(seq 1 60); do
  active=$("${compose[@]}" exec -T postgres psql -U postgres -d harness -qAt -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM runs WHERE status IN ('running','queued');")
  [ "$active" = 0 ] && break
  [ "$attempt" != 60 ] || { echo 'Demo is busy; retry this workflow later' >&2; exit 1; }
  sleep 15
done

mkdir -p /var/backups/burrow-demo
backup="/var/backups/burrow-demo/$(date -u +%Y%m%dT%H%M%SZ)-$revision.pgdump"
"${compose[@]}" exec -T postgres pg_dump -U postgres -Fc harness > "$backup"
test -s "$backup"
docker tag "$old" burrow-demo:rollback
docker tag "$image" ai-harness:latest
rollback() {
  docker tag "$old" ai-harness:latest
  "${compose[@]}" up -d --no-build --no-deps --force-recreate harness
  echo "Demo update failed; previous image restored. Database backup: $backup" >&2
}
if ! "${compose[@]}" up -d --no-build --no-deps --force-recreate harness; then
  rollback; exit 1
fi
for attempt in $(seq 1 40); do
  if curl --fail --silent --show-error --max-time 5 "$DEMO_HEALTH_URL" >/dev/null 2>&1; then
    printf '%s\n' "$revision" > /var/lib/burrow-demo-revision
    echo "Demo deployed $revision"
    # Keep bounded backups and the previous image; do not touch application volumes.
    find /var/backups/burrow-demo -maxdepth 1 -type f -name '*.pgdump' -mtime +14 -delete
    while read -r tag; do
      if [[ "$tag" =~ ^[0-9a-f]{40}$ && "$tag" != "$revision" ]]; then
        docker image rm "burrow-demo:$tag" >/dev/null 2>&1 || true
      fi
    done < <(docker image ls burrow-demo --format '{{.Tag}}')
    exit 0
  fi
  sleep 3
done
rollback
exit 1
