#!/usr/bin/env bash
# Queue Sonarr EpisodeSearch for monitored episodes that aired recently.
# Sonarr does not schedule library-wide missing searches; RSS only catches
# releases that appear on indexers. This closes the gap for new episodes.
set -euo pipefail

DAYS="${DAYS:-7}"
SONARR_URL="${SONARR_URL:-http://127.0.0.1:8989}"

if [[ -z "${SONARR_KEY:-}" ]]; then
  if [[ -f "${SONARR_CONFIG:-./config/sonarr/config.xml}" ]]; then
    SONARR_KEY="$(sed -n 's:.*<ApiKey>\(.*\)</ApiKey>.*:\1:p' "${SONARR_CONFIG}")"
  elif [[ -f "./.env" ]]; then
    # shellcheck source=/dev/null
    SONARR_KEY="$(grep -E '^SONARR_KEY=' ./.env | cut -d= -f2-)"
  fi
fi

if [[ -z "${SONARR_KEY:-}" ]]; then
  echo "SONARR_KEY unset and could not read from config or .env" >&2
  exit 1
fi

exec python3 - "$SONARR_URL" "$SONARR_KEY" "$DAYS" <<'PY'
import json
import sys
import urllib.request
from datetime import datetime, timedelta, timezone

base, api_key, days_s = sys.argv[1:4]
days = int(days_s)
cut = datetime.now(timezone.utc) - timedelta(days=days)

def get(url):
    req = urllib.request.Request(url, headers={"X-Api-Key": api_key})
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.load(resp)

def post(body):
    data = json.dumps(body).encode()
    req = urllib.request.Request(
        f"{base}/api/v3/command",
        data=data,
        headers={"X-Api-Key": api_key, "Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.load(resp)

ids = []
page = 1
while True:
    url = (
        f"{base}/api/v3/wanted/missing?page={page}&pageSize=250"
        "&sortDirection=descending&sortKey=episodes.airDateUtc"
    )
    data = get(url)
    recs = data.get("records", [])
    if not recs:
        break
    stop = False
    for ep in recs:
        ad = ep.get("airDateUtc")
        if not ad:
            continue
        aired = datetime.fromisoformat(ad.replace("Z", "+00:00"))
        if aired < cut:
            stop = True
            break
        if ep.get("monitored"):
            ids.append(ep["id"])
    if stop or page * data["pageSize"] >= data.get("totalRecords", 0):
        break
    page += 1

if not ids:
    print(f"No monitored missing episodes aired in the last {days} day(s).")
    sys.exit(0)

print(f"Queueing EpisodeSearch for {len(ids)} episode(s) (aired last {days} day(s)).")
for i in range(0, len(ids), 50):
    batch = ids[i : i + 50]
    out = post({"name": "EpisodeSearch", "episodeIds": batch})
    print(f"  command {out.get('id')}: {len(batch)} episode(s)")
PY
