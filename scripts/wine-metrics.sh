#!/usr/bin/env bash
set -euo pipefail

# Export a small, bounded signal from host Wine/Proton logs. Prometheus is not a
# log store, so this intentionally exposes counts and timestamps only. The raw
# lines remain in journald and should be viewed with journalctl.
output_dir="${WINE_METRICS_OUTPUT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../config/node-exporter/textfile" && pwd)}"
output_file="$output_dir/wine.prom"
pattern='loader_section|SO_RANDOMIZE_PORT|RtlpWaitForCriticalSection'
window='24 hours ago'

mkdir -p "$output_dir"
tmp_file="$(mktemp "${output_file}.tmp.XXXXXX")"
cleanup() {
  rm -f "$tmp_file"
}
trap cleanup EXIT

source_available=0
journal_lines=''
if command -v journalctl >/dev/null 2>&1; then
  if journal_lines="$(timeout 10s journalctl --since "$window" --no-pager -o short-unix -g "$pattern" 2>/dev/null)"; then
    source_available=1
  elif journal_lines="$(timeout 10s journalctl --user --since "$window" --no-pager -o short-unix -g "$pattern" 2>/dev/null)"; then
    source_available=1
  fi
fi

count=0
last_timestamp=0
if [ -n "$journal_lines" ]; then
  count="$(printf '%s\n' "$journal_lines" | awk 'NF {count++} END {print count+0}')"
  last_timestamp="$(printf '%s\n' "$journal_lines" | awk 'NF {print $1}' | tail -1 | cut -d. -f1)"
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
# HELP media_center_wine_log_source_available Whether the journal query completed successfully.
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
