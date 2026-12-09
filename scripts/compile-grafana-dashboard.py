#!/usr/bin/env python3
"""Compile modular Grafana dashboard sections into one provisioned dashboard."""
from __future__ import annotations

import argparse
import copy
import json
import os
import tempfile
from pathlib import Path


def load_sections(source_dir: Path) -> list[dict]:
    sections = []
    for path in sorted(source_dir.rglob("*.json")):
        if path.name.startswith("."):
            continue
        data = json.loads(path.read_text())
        panels = data.get("panels")
        if not isinstance(panels, list):
            raise ValueError(f"{path}: expected a panels array")
        sections.append({
            "source": str(path),
            "title": data.get("title", path.stem.replace("-", " ").title()),
            "description": data.get("description", ""),
            "panels": panels,
        })
    if not sections:
        raise ValueError(f"no JSON dashboard sections found in {source_dir}")
    return sections


def flatten_panels(panels: list[dict]) -> list[dict]:
    flattened = []
    for panel in panels:
        if panel.get("type") == "row":
            flattened.extend(flatten_panels(panel.get("panels", [])))
        else:
            flattened.append(copy.deepcopy(panel))
    return flattened


def layout_section(panels: list[dict]) -> tuple[list[dict], int]:
    """Place panels into two columns and return panels plus section height."""
    placed = []
    left_y = 0
    right_y = 0
    for panel in panels:
        panel.pop("id", None)
        panel.pop("gridPos", None)
        width = 24 if panel.get("type") == "table" and len(panels) <= 2 else 12
        height = 8 if panel.get("type") in {"timeseries", "table"} else 6
        if width == 24:
            x, y = 0, max(left_y, right_y)
            left_y = right_y = y + height
        elif left_y <= right_y:
            x, y = 0, left_y
            left_y += height
        else:
            x, y = 12, right_y
            right_y += height
        panel["gridPos"] = {"h": height, "w": width, "x": x, "y": y}
        placed.append(panel)
    return placed, max(left_y, right_y, 1)


def compile_dashboard(sections: list[dict], title: str, uid: str) -> dict:
    rows = []
    dashboard_y = 0
    next_id = 1
    for section in sections:
        panels, height = layout_section(flatten_panels(section["panels"]))
        for panel in panels:
            panel["id"] = next_id
            next_id += 1
        row = {
            "id": next_id,
            "type": "row",
            "title": section["title"],
            "collapsed": False,
            "gridPos": {"h": height + 1, "w": 24, "x": 0, "y": dashboard_y},
            "panels": panels,
        }
        next_id += 1
        if section["description"]:
            row["description"] = section["description"]
        rows.append(row)
        dashboard_y += height + 1
    return {
        "annotations": {
            "list": [
                {
                    "name": "Firing alerts",
                    "datasource": {"type": "prometheus", "uid": "prometheus"},
                    "enable": True,
                    "expr": "ALERTS{alertstate=\"firing\"}",
                    "iconColor": "#f2495c",
                    "lineColor": "#f2495c",
                    "titleFormat": "{{alertname}} {{severity}}",
                    "textFormat": "{{summary}}",
                    "tags": ["alert", "{{severity}}"],
                }
            ]
        },
        "editable": False,
        "graphTooltip": 1,
        "panels": rows,
        "refresh": "30s",
        "schemaVersion": 39,
        "tags": ["media-center", "compiled", "monitoring"],
        "templating": {
            "list": [
                {
                    "name": "job",
                    "label": "Job",
                    "type": "query",
                    "datasource": {"type": "prometheus", "uid": "prometheus"},
                    "query": "label_values(up, job)",
                    "refresh": 1,
                    "includeAll": True,
                    "multi": True,
                    "current": {"selected": True, "text": ["All"], "value": ["$__all"]},
                },
                {
                    "name": "device",
                    "label": "Device",
                    "type": "query",
                    "datasource": {"type": "prometheus", "uid": "prometheus"},
                    "query": "label_values(up, device)",
                    "refresh": 1,
                    "includeAll": True,
                    "multi": True,
                    "current": {"selected": True, "text": ["All"], "value": ["$__all"]},
                },
            ]
        },
        "time": {"from": "now-6h", "to": "now"},
        "timezone": "browser",
        "title": title,
        "uid": uid,
        "version": 1,
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-dir", type=Path, default=Path("config/grafana/dashboard-sections"))
    parser.add_argument("--output", type=Path, default=Path("config/grafana/dashboards/media-center.json"))
    parser.add_argument("--title", default="Media Center Monitoring")
    parser.add_argument("--uid", default="media-center-monitoring")
    args = parser.parse_args()
    dashboard = compile_dashboard(load_sections(args.source_dir), args.title, args.uid)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(dashboard, indent=2) + "\n"
    with tempfile.NamedTemporaryFile("w", dir=args.output.parent, prefix=f".{args.output.name}.", delete=False) as handle:
        handle.write(payload)
        temporary = Path(handle.name)
    os.replace(temporary, args.output)
    print(f"compiled {len(dashboard['panels'])} sections and {sum(len(r['panels']) for r in dashboard['panels'])} panels -> {args.output}")


if __name__ == "__main__":
    main()
