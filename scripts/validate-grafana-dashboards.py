#!/usr/bin/env python3
"""Validate generated Grafana dashboards and report their inventory."""
from __future__ import annotations

import json
from pathlib import Path


OUTPUT_DIR = Path("config/grafana/dashboards")


def main() -> None:
    files = sorted(OUTPUT_DIR.glob("*.json"))
    if not files:
        raise SystemExit("no compiled dashboards")

    dashboards = [json.loads(path.read_text()) for path in files]
    uids = [dashboard.get("uid") for dashboard in dashboards]
    if any(not uid for uid in uids):
        raise SystemExit("every dashboard needs a uid")
    if len(set(uids)) != len(uids):
        raise SystemExit("duplicate dashboard UIDs")

    section_count = 0
    panel_count = 0
    for path, dashboard in zip(files, dashboards):
        rows = [panel for panel in dashboard.get("panels", []) if panel.get("type") == "row"]
        panels = sum(len(row.get("panels", [])) for row in rows)
        if not rows or not panels:
            raise SystemExit(f"{path}: dashboard has no sections or panels")
        section_count += len(rows)
        panel_count += panels
        print(f"{path}: {dashboard['title']} ({len(rows)} sections, {panels} panels)")

    print(
        f"Grafana dashboard validation passed: {len(files)} dashboards, "
        f"{section_count} sections, {panel_count} panels"
    )


if __name__ == "__main__":
    main()
