#!/usr/bin/env bash
# Verify the contracts between the media-center containers.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

failures=0

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  failures=$((failures + 1))
}

require_running() {
  local c="$1" state health
  state="$(podman inspect -f '{{.State.Status}}' "$c" 2>/dev/null || true)"
  [ "$state" = running ] || { fail "$c is not running (state=${state:-missing})"; return; }
  health="$(podman inspect -f '{{.State.Health.Status}}' "$c" 2>/dev/null || true)"
  case "$health" in
    healthy|"") ;;
    *) fail "$c health is $health" ;;
  esac
}

check_exec_http() {
  local c="$1" url="$2"
  podman exec "$c" curl -fsS --max-time 10 -o /dev/null "$url" \
    || fail "$c cannot reach $url"
}

for c in vpn lan-proxy leecharr seedarr jackett sonarr radarr lidarr prowlarr tdarr plex jellyfin caddy cloudflare; do
  require_running "$c"
done

if ! podman exec vpn ip addr show wg0 2>/dev/null | grep -q 'inet '; then
  fail 'VPN namespace has no wg0 address'
fi

for spec in \
  'leecharr http://127.0.0.1:7889/ping' \
  'seedarr http://127.0.0.1:9898/api/v1/system/status' \
  'jackett http://127.0.0.1:9117/health' \
  'sonarr http://127.0.0.1:8989/ping' \
  'radarr http://127.0.0.1:7878/ping' \
  'lidarr http://127.0.0.1:8686/ping' \
  'prowlarr http://127.0.0.1:9696/ping' \
  'tdarr http://127.0.0.1:8265/' \
  'plex http://127.0.0.1:32400/identity' \
  'jellyfin http://127.0.0.1:8096/health'; do
  c="${spec%% *}"
  url="${spec#* }"
  check_exec_http "$c" "$url"
done

podman exec caddy wget -qO /dev/null http://127.0.0.1/healthz \
  || fail 'Caddy health endpoint is unavailable'

for c in leecharr sonarr radarr tdarr; do
  podman exec "$c" test -d /downloads \
    || fail "$c cannot see /downloads"
done
podman exec leecharr test -d /downloads/incomplete \
  || fail 'Leecharr cannot see /downloads/incomplete'
podman exec sonarr test -d /downloads/temp \
  || fail 'Sonarr cannot see /downloads/temp'
for path in /tv /movies /music; do
  podman exec tdarr test -d "$path" \
    || fail "Tdarr cannot see $path"
done

if [ "${CHECK_CADDY_ROUTES:-0}" = 1 ]; then
  curl -kfsS --max-time 15 \
    --resolve tdarr.feeditout.online:443:127.0.0.1 \
    https://tdarr.feeditout.online/ -o /dev/null \
    || fail 'Caddy Tdarr route is unavailable'
fi

if [ "$failures" -ne 0 ]; then
  printf '%s interoperability checks failed\n' "$failures" >&2
  exit 1
fi
printf '%s\n' 'Media-center interoperability checks passed'
