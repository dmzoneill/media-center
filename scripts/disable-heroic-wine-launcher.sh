#!/usr/bin/env bash
set -euo pipefail

applications_dir="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
desktop_file="$applications_dir/com.heroicgameslauncher.hgl.desktop"
backup_file="$desktop_file.pre-media-center-wine-monitoring"

if ! [ -e "$desktop_file" ] || ! grep -q '^X-Media-Center-WineMonitoring=true$' "$desktop_file"; then
  echo 'Monitored Heroic launcher is not installed.'
  exit 0
fi

if [ -e "$backup_file" ]; then
  mv -f "$backup_file" "$desktop_file"
else
  rm -f "$desktop_file"
fi

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$applications_dir" >/dev/null 2>&1 || true
fi
printf 'Removed monitored Heroic launcher override.\n'
