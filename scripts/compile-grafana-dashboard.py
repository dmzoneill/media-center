#!/usr/bin/env python3
"""Compile modular Grafana dashboard sections into focused dashboards."""
from __future__ import annotations

import argparse
import copy
import json
import os
import tempfile
from pathlib import Path


def load_sections(source_dir: Path, names: list[str] | None = None) -> list[dict]:
    sections = []
    paths = [source_dir / name for name in names] if names else sorted(source_dir.rglob("*.json"))
    for path in paths:
        if path.suffix != ".json":
            path = path.with_suffix(".json")
        if path.name.startswith("."):
            continue
        if not path.is_file():
            raise ValueError(f"missing dashboard section: {path}")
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


def compile_dashboard(
    sections: list[dict],
    title: str,
    uid: str,
    description: str = "",
    tags: list[str] | None = None,
) -> dict:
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
        "tags": tags or ["media-center", "compiled", "monitoring"],
        "description": description,
        "links": [
            {
                "asDropdown": True,
                "icon": "external link",
                "includeVars": True,
                "keepTime": True,
                "tags": ["media-center"],
                "title": "Media Center dashboards",
                "type": "dashboards",
            }
        ],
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


def load_manifest(path: Path) -> dict:
    manifest = json.loads(path.read_text())
    for key in ("title", "uid", "sections"):
        if key not in manifest:
            raise ValueError(f"{path}: missing manifest field {key!r}")
    if not isinstance(manifest["sections"], list) or not manifest["sections"]:
        raise ValueError(f"{path}: sections must be a non-empty array")
    return manifest


def write_dashboard(output: Path, dashboard: dict) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    payload = json.dumps(dashboard, indent=2) + "\n"
    with tempfile.NamedTemporaryFile(
        "w", dir=output.parent, prefix=f".{output.name}.", delete=False
    ) as handle:
        handle.write(payload)
        temporary = Path(handle.name)
    os.replace(temporary, output)


def compile_manifests(manifest_dir: Path, source_dir: Path, output_dir: Path) -> int:
    manifests = sorted(manifest_dir.glob("*.json"))
    if not manifests:
        raise ValueError(f"no dashboard manifests found in {manifest_dir}")

    generated = 0
    for manifest_path in manifests:
        manifest = load_manifest(manifest_path)
        sections = load_sections(source_dir, manifest["sections"])
        dashboard = compile_dashboard(
            sections,
            manifest["title"],
            manifest["uid"],
            manifest.get("description", ""),
            manifest.get("tags"),
        )
        output_name = manifest.get("output", f"{manifest_path.stem}.json")
        output = output_dir / output_name
        write_dashboard(output, dashboard)
        panel_count = sum(len(row["panels"]) for row in dashboard["panels"])
        print(
            f"compiled {len(dashboard['panels'])} sections and {panel_count} panels "
            f"-> {output}"
        )
        generated += 1
    return generated


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source-dir", type=Path, default=Path("config/grafana/dashboard-sections"))
    parser.add_argument("--manifest-dir", type=Path, default=Path("config/grafana/dashboard-manifests"))
    parser.add_argument("--output-dir", type=Path, default=Path("config/grafana/dashboards"))
    parser.add_argument("--output", type=Path, help="Compile one dashboard to this path")
    parser.add_argument("--title", default="Media Center Monitoring")
    parser.add_argument("--uid", default="media-center-monitoring")
    args = parser.parse_args()
    if args.output:
        dashboard = compile_dashboard(load_sections(args.source_dir), args.title, args.uid)
        write_dashboard(args.output, dashboard)
        print(
            f"compiled {len(dashboard['panels'])} sections and "
            f"{sum(len(r['panels']) for r in dashboard['panels'])} panels -> {args.output}"
        )
    else:
        compile_manifests(args.manifest_dir, args.source_dir, args.output_dir)


if __name__ == "__main__":
    main()
