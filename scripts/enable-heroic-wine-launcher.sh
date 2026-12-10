#!/usr/bin/env bash
set -euo pipefail

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
applications_dir="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
desktop_file="$applications_dir/com.heroicgameslauncher.hgl.desktop"
backup_file="$desktop_file.pre-media-center-wine-monitoring"
mkdir -p "$applications_dir"

if [ -e "$desktop_file" ] && ! grep -q '^X-Media-Center-WineMonitoring=true$' "$desktop_file"; then
  cp -n "$desktop_file" "$backup_file"
fi

cat >"$desktop_file" <<EOF
[Desktop Entry]
Name=Heroic Games Launcher (monitored)
Exec=$root_dir/scripts/heroic-with-wine-log.sh %U
Terminal=false
SingleMainWindow=true
Type=Application
Icon=com.heroicgameslauncher.hgl
StartupWMClass=heroic
Comment=Heroic Games Launcher with Wine and Proton diagnostics captured
MimeType=x-scheme-handler/heroic;
Categories=Game;PackageManager;
X-Flatpak=com.heroicgameslauncher.hgl
X-Media-Center-WineMonitoring=true
EOF

if command -v update-desktop-database >/dev/null 2>&1; then
  update-desktop-database "$applications_dir" >/dev/null 2>&1 || true
fi
printf 'Installed monitored Heroic launcher: %s\n' "$desktop_file"
