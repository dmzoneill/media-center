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
  project="$(podman inspect -f '{{index .Config.Labels "io.podman.compose.project"}}' "$c" 2>/dev/null || true)"
  workdir="$(podman inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' "$c" 2>/dev/null || true)"
  if [ "$project" != "media-center" ] || [ "$workdir" != "$ROOT" ]; then
    log "$c is not owned by the media-center compose project (project=${project:-unknown}, workdir=${workdir:-unknown})"
    return 1
  fi
}

start_container() {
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

start_container vpn
vpn_ready=0
for _ in $(seq 1 60); do
  if podman exec vpn ip addr show wg0 2>/dev/null | grep -q 'inet '; then
    vpn_ready=1
    break
  fi
  sleep 2
done
if [ "$vpn_ready" -ne 1 ]; then
  log "vpn wg0 did not come up"
  exit 1
fi

# Do not wait for each healthcheck here. Several services intentionally have
# 60-90 second healthcheck start periods, and waiting serially made the
# 180-second systemd startup timeout before later services were even started.
# Once the VPN namespace is ready, start every sibling promptly. Their
# restart policies and healthchecks continue to manage readiness afterward.
failed=0
for c in "${STACK[@]}"; do
  [ "$c" = vpn ] && continue
  if ! start_container "$c"; then
    failed=1
  fi
done

for _ in $(seq 1 30); do
  all_running=1
  for c in "${STACK[@]}"; do
    if [ "$(podman inspect -f '{{.State.Status}}' "$c" 2>/dev/null || true)" != running ]; then
      all_running=0
      break
    fi
  done
  [ "$all_running" -eq 1 ] && break
  sleep 1
done

for c in "${STACK[@]}"; do
  state="$(podman inspect -f '{{.State.Status}}' "$c" 2>/dev/null || true)"
  if [ "$state" != running ]; then
    log "$c did not remain running (status=${state:-missing})"
    failed=1
  fi
done

podman exec vpn /vpn/port-forward.sh >/dev/null || log "port-forward skipped"
if [ "$failed" -ne 0 ]; then
  log "media-center stack started with one or more failed containers"
  exit 1
fi
log "media-center stack started"
