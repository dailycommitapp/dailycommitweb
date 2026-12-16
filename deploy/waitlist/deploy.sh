#!/usr/bin/env bash
# Static files and graceful Caddy reload only. Never compose up/down or migrate.
set -Eeuo pipefail
umask 022
ROOT=/opt/dailycommit-waitlist
DEV=/opt/dailycommit
MODE=${1:?Use deploy BUNDLE RELEASE or rollback RELEASE}
if [[ "$MODE" == deploy ]]; then
  BUNDLE=${2:?Bundle directory required}
  RELEASE=${3:?Release ID required}
elif [[ "$MODE" == rollback ]]; then
  RELEASE=${2:?Release ID required}
else
  echo 'Unknown mode' >&2; exit 1
fi
[[ "$RELEASE" =~ ^[a-f0-9]{40}-[0-9]+-[0-9]+$ ]] || { echo 'Invalid release ID' >&2; exit 1; }
for tool in docker flock curl python3 sha256sum; do command -v "$tool" >/dev/null; done
[[ -d "$ROOT" && -w "$ROOT" && -d "$DEV" ]] || { echo 'Complete the documented VM prerequisites first' >&2; exit 1; }
# Same lock as Azure dev deployment: no simultaneous configuration replacement.
exec 9>"$DEV/.deploy.lock"
flock -w 900 9 || { echo 'Another deployment holds the VM lock' >&2; exit 1; }
mapfile -t proxies < <(docker ps --filter label=com.docker.compose.project=dailycommit-dev --filter label=com.docker.compose.service=caddy --format '{{.ID}}')
[[ ${#proxies[@]} == 1 ]] || { echo 'Expected exactly one existing running dev Caddy container' >&2; exit 1; }
PROXY=${proxies[0]}
docker inspect "$PROXY" | python3 -c '
import json,sys
mounts=json.load(sys.stdin)[0]["Mounts"]
assert any(m["Type"] == "bind" and m["Source"] == "/opt/dailycommit-waitlist" and m["Destination"] == "/srv/waitlist" and not m["RW"] for m in mounts), "Persistent read-only Caddy mount is missing; stop before deployment"
'
CADDYFILE=$(docker exec "$PROXY" cat /etc/caddy/Caddyfile)
grep -Fxq 'import /srv/waitlist/caddy/*.caddy' <<< "$CADDYFILE" || {
  echo 'Existing Caddy lacks the persistent import; follow the setup documentation' >&2; exit 1;
}
curl --fail --silent --show-error --max-time 20 --resolve dev.dailycommit.co.za:443:127.0.0.1 https://dev.dailycommit.co.za/api/v1/health >/dev/null
mkdir -p "$ROOT/releases" "$ROOT/caddy" "$ROOT/backups"
FRAGMENT="$ROOT/caddy/waitlist.caddy"
PREVIOUS=''
if [[ -L "$ROOT/current" ]]; then
  PREVIOUS=$(readlink "$ROOT/current")
  [[ "$PREVIOUS" =~ ^releases/[a-f0-9]{40}-[0-9]+-[0-9]+$ ]] || { echo 'Unrecognized current release; manual reconciliation required' >&2; exit 1; }
elif [[ -e "$ROOT/current" ]]; then
  echo 'current must be a release symlink, not an existing file/directory' >&2; exit 1
fi
BACKUP=$(mktemp "$ROOT/backups/config-$RELEASE.XXXXXX")
HAD_CONFIG=false
if [[ -f "$FRAGMENT" ]]; then cp "$FRAGMENT" "$BACKUP"; HAD_CONFIG=true; fi
CHANGED=false
restore_on_failure() {
  result=$?
  if [[ "$CHANGED" == true && "$result" != 0 ]]; then
    if [[ -n "$PREVIOUS" ]]; then
      ln -s "$PREVIOUS" "$ROOT/.restore-$RELEASE"
      mv -Tf "$ROOT/.restore-$RELEASE" "$ROOT/current"
    else
      rm -f "$ROOT/current"
    fi
    if [[ "$HAD_CONFIG" == true ]]; then
      cp "$BACKUP" "$FRAGMENT.restore"
      mv -f "$FRAGMENT.restore" "$FRAGMENT"
    else
      rm -f "$FRAGMENT"
    fi
    if ! docker exec "$PROXY" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile; then
      echo 'URGENT: previous files restored but Caddy reload failed; inspect the proxy before retrying' >&2
    fi
    echo 'Waitlist validation failed; restored the previous release/configuration. Application containers and volumes were not changed.' >&2
  fi
  rm -f "$ROOT/.current-$RELEASE"
  exit "$result"
}
trap restore_on_failure EXIT
if [[ "$MODE" == deploy ]]; then
  [[ -d "$BUNDLE/site" && -f "$BUNDLE/waitlist.caddy" && -f "$BUNDLE/checksums.sha256" ]] || { echo 'Incomplete bundle' >&2; exit 1; }
  (cd "$BUNDLE"; sha256sum --check --quiet checksums.sha256)
  [[ ! -e "$ROOT/releases/$RELEASE" ]] || { echo 'Release already exists; refusing to overwrite it' >&2; exit 1; }
  mkdir "$ROOT/releases/$RELEASE"
  cp -R "$BUNDLE/site/." "$ROOT/releases/$RELEASE/"
  find "$ROOT/releases/$RELEASE" -type d -exec chmod 755 {} +
  find "$ROOT/releases/$RELEASE" -type f -exec chmod 644 {} +
  printf '%s\n' "$RELEASE" > "$ROOT/releases/$RELEASE/release.txt"
else
  [[ -f "$ROOT/releases/$RELEASE/index.html" && -f "$FRAGMENT" ]] || { echo 'Release/configuration unavailable for rollback' >&2; exit 1; }
fi
# Root directory is mounted, so atomic renames/symlink swaps are visible inside Caddy.
CHANGED=true
if [[ "$MODE" == deploy ]]; then
  install -m 644 "$BUNDLE/waitlist.caddy" "$FRAGMENT.next"
  mv -f "$FRAGMENT.next" "$FRAGMENT"
fi
ln -s "releases/$RELEASE" "$ROOT/.current-$RELEASE"
mv -Tf "$ROOT/.current-$RELEASE" "$ROOT/current"
docker exec "$PROXY" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
docker exec "$PROXY" caddy reload --config /etc/caddy/Caddyfile --adapter caddyfile
for host in dailycommit.co.za www.dailycommit.co.za; do
  ready=false
  for _attempt in $(seq 1 12); do
    if [[ "$(curl --fail --silent --connect-timeout 5 --max-time 10 --resolve "$host:443:127.0.0.1" "https://$host/release.txt" || true)" == "$RELEASE" ]]; then ready=true; break; fi
    sleep 5
  done
  [[ "$ready" == true ]] || { echo "HTTPS release check failed for $host (DNS/certificates/firewall)" >&2; exit 1; }
  for path in / /style.css /script.js /assets/wordmark.svg; do
    curl --fail --silent --show-error --max-time 15 --resolve "$host:443:127.0.0.1" "https://$host$path" >/dev/null
  done
done
curl --fail --silent --show-error --max-time 20 --resolve dev.dailycommit.co.za:443:127.0.0.1 https://dev.dailycommit.co.za/api/v1/health >/dev/null
printf '%s\n' "${PREVIOUS#releases/}" > "$ROOT/previous-release.txt"
echo "Waitlist $MODE verified: $RELEASE. Existing development service remains healthy."
