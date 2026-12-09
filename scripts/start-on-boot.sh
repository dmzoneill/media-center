#!/usr/bin/env bash
# Start existing media-center containers after boot.
# VPN first so network_mode: service:vpn containers can attach.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

STACK=(vpn lan-proxy leecharr seedarr jackett sonarr radarr privoxy squid lidarr prowlarr plex jellyfin glances prometheus alertmanager node-exporter podman-exporter blackbox-exporter snmp-exporter grafana caddy cloudflare)

log() {
  printf '%s %s\n' "$(date -Is)" "$*"
}

assert_owned() {
  local c="$1" project workdir
  project="$(podman inspect -f '{{index .Config.Labels \"io.podman.compose.project\"}}' "$c" 2>/dev/null || true)"
  workdir="$(podman inspect -f '{{index .Config.Labels \"io.podman.compose.project.working_dir\"}}' "$c" 2>/dev/null || true)"
  if [ "$project" != "media-center" ] || [ "$workdir" != "$ROOT" ]; then
    log "$c is not owned by the media-center compose project (project=${project:-unknown}, workdir=${workdir:-unknown})"
    return 1
  fi
}

wait_healthy() {
  local c="$1" status
  for _ in $(seq 1 120); do
    status="$(podman inspect -f '{{.State.Health.Status}}' "$c" 2>/dev/null || true)"
    case "$status" in
      healthy) return 0 ;;
      unhealthy)
        log "$c became unhealthy"
        return 1
        ;;
    esac
    sleep 2
  done
  log "$c did not become healthy (status=${status:-unknown})"
  return 1
}

start_and_wait() {
  local c="$1" state
  if ! podman inspect "$c" >/dev/null 2>&1; then
    log "$c container is missing. Run make up before enabling boot start."
    return 1
  fi
  assert_owned "$c"
  state="$(podman inspect -f '{{.State.Status}}' "$c")"
  if [ "$state" != running ]; then
    log "starting $c"
    podman start "$c" >/dev/null
  else
    log "$c is already running"
  fi
  wait_healthy "$c"
}

if [ ! -S "/run/user/$(id -u)/podman/podman.sock" ]; then
  systemctl --user start podman.socket || true
fi

for _ in $(seq 1 30); do
  if systemctl is-active --quiet autofs 2>/dev/null; then
    break
  fi
  sleep 1
done
for p in /films /tv /music /downloads /books /comics /documentaries; do
  if ! ls "$p" >/dev/null 2>&1; then
    log "required media path is unavailable: $p"
    exit 1
  fi
done

start_and_wait vpn
if ! podman exec vpn ip addr show wg0 2>/dev/null | grep -q 'inet '; then
  log "vpn wg0 did not come up"
  exit 1
fi

for c in "${STACK[@]}"; do
  [ "$c" = vpn ] && continue
  start_and_wait "$c"
done

podman exec vpn /vpn/port-forward.sh >/dev/null || log "port-forward skipped"
log "media-center stack started"
