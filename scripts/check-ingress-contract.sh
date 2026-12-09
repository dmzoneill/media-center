#!/usr/bin/env bash
# Validate that Caddy routes and Compose port exposure match the ingress contract.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

python3 - "$ROOT" <<'PY'
import json
import re
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
contract = json.loads((root / "config/ingress/routes.json").read_text())
caddy = (root / "config/caddy/Caddyfile").read_text()
errors = []

expected_hosts = set(contract["routes"])
actual_hosts = set(re.findall(r"\bhost\s+([A-Za-z0-9.-]+)", caddy))
if expected_hosts != actual_hosts:
    missing = sorted(expected_hosts - actual_hosts)
    extra = sorted(actual_hosts - expected_hosts)
    if missing:
        errors.append("Caddy is missing routes: " + ", ".join(missing))
    if extra:
        errors.append("Caddy has routes absent from the contract: " + ", ".join(extra))

for host, route in contract["routes"].items():
    if route["upstream"] not in caddy:
        errors.append(f"{host} upstream is absent from Caddy: {route['upstream']}")

rendered = subprocess.run(
    ["podman-compose", "-f", "podman-compose.yaml", "config"],
    check=True,
    capture_output=True,
    text=True,
).stdout

ports = set()
for line in rendered.splitlines():
    value = line.strip().strip("'")
    match = re.fullmatch(r"-\s*(?:[0-9.]+:)?([0-9]+):[0-9]+(?:/(tcp|udp))?", value)
    if match:
        ports.add(f"{match.group(1)}/{match.group(2) or 'tcp'}")

allowed = set(contract["target_host_ports"])
allowed.update(contract["media_protocol_exceptions"])
allowed.update(contract["tcp_proxy_exceptions"])
unexpected = sorted(ports - allowed)
if unexpected:
    errors.append("Unexpected host ports: " + ", ".join(unexpected))

if errors:
    for error in errors:
        print(f"FAIL: {error}", file=sys.stderr)
    raise SystemExit(1)

print("Ingress contract passed")
print("Caddy routes:", len(actual_hosts))
print("Published ports:", ", ".join(sorted(ports)))
print("Temporary TCP exceptions:", ", ".join(contract["tcp_proxy_exceptions"]))
PY
