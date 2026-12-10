#!/usr/bin/env bash
set -euo pipefail

# Export a small, bounded signal from host Wine/Proton logs. Prometheus is not a
# log store, so this intentionally exposes counts and timestamps only. The raw
# lines remain in the captured Heroic log or journald.
output_dir="${WINE_METRICS_OUTPUT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../config/node-exporter/textfile" && pwd)}"
output_file="$output_dir/wine.prom"
pattern='loader_section|SO_RANDOMIZE_PORT|RtlpWaitForCriticalSection'
log_file="${WINE_LOG_FILE:-${XDG_STATE_HOME:-$HOME/.local/state}/media-center/heroic-wine.log}"
cutoff="$(date -d '24 hours ago' +%s)"

mkdir -p "$output_dir"
tmp_file="$(mktemp "${output_file}.tmp.XXXXXX")"
cleanup() {
  rm -f "$tmp_file"
}
trap cleanup EXIT

source_available=0
matched_lines=''
if [ -r "$log_file" ]; then
  source_available=1
  matched_lines="$(awk -v cutoff="$cutoff" -v pattern="$pattern" '
    $1 ~ /^[0-9]+$/ && $1 >= cutoff && $0 ~ pattern { print }
  ' "$log_file")"
elif command -v journalctl >/dev/null 2>&1; then
  journal_lines=''
  if journal_lines="$(timeout 10s journalctl --since '24 hours ago' --no-pager -o short-unix -g "$pattern" 2>/dev/null)"; then
    source_available=1
    matched_lines="$journal_lines"
  elif journal_lines="$(timeout 10s journalctl --user --since '24 hours ago' --no-pager -o short-unix -g "$pattern" 2>/dev/null)"; then
    source_available=1
    matched_lines="$journal_lines"
  fi
fi

count=0
last_timestamp=0
if [ -n "$matched_lines" ]; then
  count="$(printf '%s\n' "$matched_lines" | awk 'NF {count++} END {print count+0}')"
  last_timestamp="$(printf '%s\n' "$matched_lines" | awk 'NF {print $1}' | tail -1 | cut -d. -f1)"
  [[ "$last_timestamp" =~ ^[0-9]+$ ]] || last_timestamp=0
fi

now="$(date +%s)"
cat >"$tmp_file" <<EOF
# HELP media_center_wine_loader_section_stalls_24h Wine/Proton loader critical-section timeout lines observed in the last 24 hours.
# TYPE media_center_wine_loader_section_stalls_24h gauge
media_center_wine_loader_section_stalls_24h $count
# HELP media_center_wine_last_loader_section_stall_timestamp_seconds Unix timestamp of the newest Wine/Proton loader timeout line observed.
# TYPE media_center_wine_last_loader_section_stall_timestamp_seconds gauge
media_center_wine_last_loader_section_stall_timestamp_seconds $last_timestamp
# HELP media_center_wine_log_source_available Whether the configured Heroic log or journal query was readable.
# TYPE media_center_wine_log_source_available gauge
media_center_wine_log_source_available $source_available
# HELP media_center_wine_observer_last_success_timestamp_seconds Unix timestamp when the collector last completed.
# TYPE media_center_wine_observer_last_success_timestamp_seconds gauge
media_center_wine_observer_last_success_timestamp_seconds $now
EOF

chmod 0644 "$tmp_file"
mv -f "$tmp_file" "$output_file"
trap - EXIT
printf 'Wine metrics written to %s (source_available=%s stalls_24h=%s)\n' "$output_file" "$source_available" "$count"
