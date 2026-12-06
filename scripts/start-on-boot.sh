#!/usr/bin/env bash
# Start existing media-center containers after boot.
# VPN first so network_mode: service:vpn containers can attach.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

STACK=(vpn lan-proxy leecharr seedarr jackett sonarr radarr privoxy squid lidarr prowlarr plex jellyfin caddy cloudflare)

log() {
  printf '%s %s\n' "$(date -Is)" "$*"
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
for p in /films /tv /music /downloads /anime /books /comics /documentaries; do
  ls "$p" >/dev/null 2>&1 || true
done

if ! podman inspect vpn >/dev/null 2>&1; then
  log "vpn container is missing. Run make up once before expecting boot start."
  exit 1
fi

log "starting vpn"
podman start vpn >/dev/null

ok=0
for _ in $(seq 1 45); do
  if podman exec vpn ip addr show wg0 2>/dev/null | grep -q 'inet '; then
    ok=1
    break
  fi
  sleep 2
done
if [ "$ok" -ne 1 ]; then
  log "vpn wg0 did not come up"
  exit 1
fi

for c in "${STACK[@]}"; do
  [ "$c" = vpn ] && continue
  if podman inspect "$c" >/dev/null 2>&1; then
    log "starting $c"
    podman start "$c" >/dev/null
  else
    log "skip missing $c"
  fi
done

podman exec vpn /vpn/port-forward.sh >/dev/null || log "port-forward skipped"
log "media-center stack started"
