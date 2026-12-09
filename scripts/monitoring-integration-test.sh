#!/usr/bin/env bash
# Validate the monitoring containers and their local integration points.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONTAINER_TOOL="${CONTAINER_TOOL:-podman}"
failures=0

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  failures=$((failures + 1))
}

warn() {
  printf 'WARNING: %s\n' "$*" >&2
}

require_running() {
  local container="$1" state health
  state="$($CONTAINER_TOOL inspect -f '{{.State.Status}}' "$container" 2>/dev/null || true)"
  if [[ "$state" != running ]]; then
    fail "$container is not running (state=${state:-missing})"
    return
  fi
  health="$($CONTAINER_TOOL inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null || true)"
  case "$health" in
    healthy|"") ;;
    *) fail "$container health is $health" ;;
  esac
}

exec_http() {
  local container="$1" url="$2"
  if $CONTAINER_TOOL exec "$container" sh -c \
      'if command -v curl >/dev/null 2>&1; then exec curl -fsS --max-time 10 "$1"; elif command -v wget >/dev/null 2>&1; then exec wget -qO- "$1"; else exit 127; fi' \
      sh "$url" >/dev/null 2>&1; then
    return 0
  fi
  fail "$container cannot reach $url via its local HTTP client"
}

exec_metrics() {
  local container="$1" url="$2" metrics
  if ! metrics="$($CONTAINER_TOOL exec "$container" sh -c \
      'if command -v curl >/dev/null 2>&1; then exec curl -fsS --max-time 10 "$1"; elif command -v wget >/dev/null 2>&1; then exec wget -qO- "$1"; else exit 127; fi' \
      sh "$url" 2>/dev/null)"; then
    fail "$container did not expose metrics at $url"
    return
  fi
  if printf '%s\n' "$metrics" | grep -E '(^|$)[a-zA-Z_:][a-zA-Z0-9_:]*(\{|[[:space:]])' >/dev/null; then
    return 0
  fi
  fail "$container did not expose metrics at $url"
}

# These services are either the monitoring stack or the Caddy endpoint used by it.
for container in prometheus grafana alertmanager node-exporter podman-exporter blackbox-exporter snmp-exporter caddy; do
  require_running "$container"
done

# Check readiness from inside each container so host routing and published ports do not mask failures.
exec_http prometheus http://127.0.0.1:9090/-/ready
exec_http grafana http://127.0.0.1:3000/api/health
exec_http alertmanager http://127.0.0.1:9093/-/ready

# Validate each exporter through its own container-local endpoint.
exec_metrics node-exporter http://127.0.0.1:9100/metrics
exec_metrics podman-exporter http://127.0.0.1:9882/metrics
exec_metrics blackbox-exporter http://127.0.0.1:9115/metrics
exec_metrics snmp-exporter http://127.0.0.1:9116/metrics

# The Pi-hole exporter runs on the separate Pi-hole host. Verify that the
# media-center Prometheus instance can scrape it successfully.
pihole_query='up{job="pihole"}'
pihole_query_encoded="$(printf '%s' "$pihole_query" | sed 's/{/%7B/g; s/}/%7D/g; s/=/%3D/g; s/"/%22/g')"
pihole_result="$($CONTAINER_TOOL exec prometheus sh -c \
  'if command -v curl >/dev/null 2>&1; then exec curl -fsS --max-time 10 "http://127.0.0.1:9090/api/v1/query?query=$1"; elif command -v wget >/dev/null 2>&1; then exec wget -qO- "http://127.0.0.1:9090/api/v1/query?query=$1"; else exit 127; fi' \
  sh "$pihole_query_encoded" 2>/dev/null || true)"
if ! printf '%s' "$pihole_result" | grep -Eq '"job":"pihole"' || \
   ! printf '%s' "$pihole_result" | grep -Eq '"value":\[[^]]*,"1"\]'; then
  fail 'Prometheus cannot scrape the Pi-hole exporter successfully'
fi

for job in grafana cloudflared pihole-node; do
  query="up{job=\"$job\"}"
  query_encoded="$(printf '%s' "$query" | sed 's/{/%7B/g; s/}/%7D/g; s/=/%3D/g; s/"/%22/g')"
  result="$($CONTAINER_TOOL exec prometheus sh -c \
    'if command -v curl >/dev/null 2>&1; then exec curl -fsS --max-time 10 "http://127.0.0.1:9090/api/v1/query?query=$1"; elif command -v wget >/dev/null 2>&1; then exec wget -qO- "http://127.0.0.1:9090/api/v1/query?query=$1"; else exit 127; fi' \
    sh "$query_encoded" 2>/dev/null || true)"
  if ! printf '%s' "$result" | grep -Eq "\"job\":\"$job\"" || \
     ! printf '%s' "$result" | grep -Eq '"value":\[[^]]*,"1"\]'; then
    fail "Prometheus cannot scrape the $job target successfully"
  fi
done

# Exercise Caddy's local virtual-host route without relying on split-horizon DNS.
if ! $CONTAINER_TOOL exec caddy sh -c \
    'if command -v curl >/dev/null 2>&1; then exec curl -fsS --max-time 10 -H "Host: grafana.feeditout.online" http://127.0.0.1/; elif command -v wget >/dev/null 2>&1; then exec wget -qO- --header="Host: grafana.feeditout.online" http://127.0.0.1/; else exit 127; fi' \
    >/dev/null 2>&1; then
  fail 'Caddy local Grafana route is unavailable'
fi

if pgrep -x sshuttle >/dev/null 2>&1 || pgrep -af '(^|/)sshuttle( |$)' >/dev/null 2>&1; then
  warn 'sshuttle is active; skipping split-horizon DNS checks'
else
  # DNS is deliberately checked only when sshuttle is not intercepting resolver traffic.
  if ! getent hosts grafana.feeditout.online >/dev/null 2>&1; then
    fail 'grafana.feeditout.online does not resolve locally'
  fi
fi

if [[ "$failures" -ne 0 ]]; then
  printf '%s monitoring integration check(s) failed\n' "$failures" >&2
  exit 1
fi
printf '%s\n' 'Monitoring integration checks passed'
