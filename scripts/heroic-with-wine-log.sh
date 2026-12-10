#!/usr/bin/env bash
set -euo pipefail

# Launch Heroic while preserving its child Wine/Proton stderr in a format the
# media-center Wine collector can read. Run this instead of `flatpak run` when
# troubleshooting or when Wine failures should appear in Grafana.
log_file="${WINE_LOG_FILE:-${XDG_STATE_HOME:-$HOME/.local/state}/media-center/heroic-wine.log}"
mkdir -p "$(dirname "$log_file")"
touch "$log_file"
chmod 0600 "$log_file"

flatpak run --branch=stable --arch=x86_64 --command=heroic-run --file-forwarding com.heroicgameslauncher.hgl "$@" 2>&1 | while IFS= read -r line || [ -n "$line" ]; do
  printf '%s %s\n' "$(date +%s)" "$line" >> "$log_file"
done
