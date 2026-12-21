# media center

The stack runs on Podman. `make up` and `make build` do not take a `dmc` variable.

On Fedora with SELinux enforcing and rootless Podman, `make up` runs `selinux-setup`:
it restores file contexts on `config/` and `home/`, enables `container_use_devices`
and `virt_use_samba`, and chowns bind sources back to the host user. Compose maps
container uid 0 to that user (`keep-id:uid=0`), gives the VPN `/dev/net/tun` as a
device (not a `:z` bind of `/dev/net`), and uses fully qualified image names so
short-name-mode does not prompt.
<p align="center">
  <img src="https://upload.wikimedia.org/wikipedia/commons/7/79/Docker_%28container_engine%29_logo.png" alt="alt text">
</p>

Media center over WireGuard, run with Podman.

Downloaders, indexers, and *arr apps share the VPN container network namespace (`network_mode: service:vpn`). Their outbound traffic leaves through WireGuard. `lan-proxy` sits on `vpnnet` and publishes the *arr UIs so LAN, Tailscale, and Cloudflare keep working when the VPN container recreates. Plex and Jellyfin are also off that namespace: playback uses the LAN and the home WAN IP. Cloudflare stays on the host network. Start Leecharr from this compose only. The sibling leecharr compose binds 7889 on its own network and knocks those UIs offline.

### VPN endpoint and 502 recovery

The WireGuard source file keeps the AirVPN hostname endpoint, but `config/vpn/wireguard-entrypoint.sh` resolves its IPv4 address before calling `wg setconf`. This avoids startup failures when the local Podman DNS resolver returns an A record but refuses AAAA queries. The source hostname remains unchanged, so the endpoint can be refreshed normally.

If the VPN container is recreated, recreate the VPN-bound applications into the current namespace before testing their HTTPS routes. Avoid a full forced Compose recreation because these services use `network_mode: service:vpn`:

```bash
podman-compose up -d --no-deps --force-recreate vpn
podman-compose up -d --no-deps --force-recreate \
  sonarr radarr jackett lidarr leecharr seedarr prowlarr
```

Wait for the applications to become healthy, then verify the proxy and routes:

```bash
for port in 8989 7878 9117 8686 7889 9898 9696; do
  curl -I --max-time 5 "http://127.0.0.1:${port}/"
done
curl -I --max-time 10 https://seedarr.feeditout.online/
```

A Caddy `502` on these hostnames usually means the app containers still reference an old VPN namespace, or the VPN namespace is not healthy. Check `podman inspect <app> --format '{{.HostConfig.NetworkMode}}'` against the current VPN container ID, then inspect `podman logs caddy` for the affected upstream.

## Basic Overview

![Alt text](/doc/image/overview.png?raw=true "Overview")

# Getting started

## Configuration
You need to provide your home directory for persistent files
```
mkdir home
```

You need to provide your files for config
```
mkdir sensitive
```

WireGuard config (`sensitive/airvpn.conf`) and Jackett indexers
```
sensitive/
├── Indexers
│   ├── eztv.json
│   ├── iptorrents.json
│   ├── limetorrents.json
│   ├── privatehd.json
│   ├── rarbg.json
│   ├── rutracker.json
│   ├── thepiratebay.json
│   ├── torrentview.json
│   ├── yts.json
│   ├── zooqle.json
└── vpn.conf
```

Update env file
```
vim .env
```

Generate an api key
```
# date | md5sum
2dfc7c419f222a1dc23c5af2787ae485
```

Update radarr, sonarr, lidarr keys
```
PUID=1000
PGID=1000
TZ=Europe/Dublin
PRIVATE_TRACKERS="stackoverflow.tech\|empirehost.me\|privatehd.to\|bgp.technology"
SONARR_KEY=2dfc7c419f222a1dc23c5af2787ae485
RADARR_KEY=2dfc7c419f222a1dc23c5af2787ae485
LIDARR_KEY=2dfc7c419f222a1dc23c5af2787ae485
JACKETT_KEY=2dfc7c419f222a1dc23c5af2787ae485
TRAKT_CLIENT_ID=
TRAKT_CLIENT_SECRET=
GVFS_DATA_MUSIC=/smb/series/Entertainment/Music
GVFS_DATA_FILMS=/smb/films/Entertainment/Films
GVFS_DATA_SERIES=/smb/series/Entertainment/Series
GVFS_DATA_DOCUMENTARIES=/smb/series/Entertainment/Documentaries
```

Update the config
```
make update-config
```

### Storage Options
Option 1) Symlink
```
ls -s /path/to/films /films
ls -s /path/to/series /tv
ls -s /path/to/downloads /downloads
ls -s /path/to/documentaries /documentaries
ls -s /path/to/music /music
```

Option 2) Update podman-compose.yaml
```
volumes:
  movies:
    driver: local
    driver_opts:
      o: bind
      type: none
      device: /films

  series:
    driver: local
    driver_opts:
      o: bind
      type: none
      device: /tv

  downloads:
    driver: local
    driver_opts:
      o: bind
      type: none
      device: /downloads

  documentaries:
    driver: local
    driver_opts:
      o: bind
      type: none
      device: /documentaries

  music:
    driver: local
    driver_opts:
      o: bind
      type: none
      device: /music
```

## Build
Build all the images
```
make build
```
## Launch
Bring it up
```
make up
```

## Boot
`restart: unless-stopped` only restarts a container that dies while this user session is already running. Rootless Podman does not bring the stack up after a reboot on its own.

```
make enable-boot
```

That turns on linger for your user, enables the Podman API socket, and installs a user systemd unit. After a reboot you do not need to log in or run `make up`. WireGuard starts first, then the rest of the stack. `make down` removes the containers, so they will not return until you run `make up` again.

```
make disable-boot
```

## Ingress and port exposure

HTTP application UIs are reached through Caddy on ports `80` and `443`.
The `lan-proxy` container still provides the internal bridge from Caddy to
VPN-bound services, but its Arr and indexer UI ports are no longer published
on the host. Privoxy `8118/tcp` and Squid `3128/tcp` remain temporary direct
TCP exceptions, bound to `192.168.0.5` only, until an authenticated TCP ingress
is implemented. Squid now permits only private/LAN client ranges and Privoxy's
web action editor is disabled.

Plex and Jellyfin retain their native media and discovery mappings for now, but
those exception ports are bound to the LAN address `192.168.0.5` instead of all
host interfaces. Their browser and API traffic still goes through Caddy.
See `config/ingress/routes.json` for the route inventory and intentional port
exceptions. Run `make ingress-check` after changing Caddy or Compose ports.

## Other services?
Services with `profiles: ["manual"]` stay stopped. Remove that key from podman-compose.yaml to start one.
```
  rutorrent:
    container_name: rutorrent
    profiles: ["manual"]
    image: linuxserver/rutorrent:latest
    restart: unless-stopped
    network_mode: service:vpn # run on the vpn network
    env_file: .env
    volumes:
      - downloads:/downloads # downloads folder
      - ./config/rutorrent:/config # config files
```

## Leecharr
Leecharr replaces Deluge. The web UI is on port 7889, and Sonarr, Radarr, and Lidarr connect to it with the Deluge download client on `localhost:7889`. Peer traffic uses the existing VPN forward on port 25403.

The service builds `leecharr:dev` from the sibling checkout `../leecharr` (`Containerfile`, release target). `make build` rebuilds it with podman. This host has no `docker` binary, so the Makefile points the compose build at podman.

Completed imports are handled by Sonarr, Radarr, and Lidarr. Leecharr and Sonarr both bind the host `downloads` volume at `/downloads`; finished TV torrents land in `/downloads/temp` and Sonarr imports them to `/tv`. If health warns that Leecharr uses `/downloads/temp` but Sonarr cannot see it, recreate Sonarr from compose (`make redeploy`, then `make check-mounts`) instead of a one-off container run. Remote path mapping is not needed when both share the same bind.

The old Deluge config is left in `config/deluge` and is not started.

## Sonarr
**Monitored does not mean Sonarr keeps searching.** Scheduled tasks include RSS sync every 15 minutes and a series metadata refresh every 12 hours. There is no task that repeatedly runs index searches across the library (~35k missing episodes in this library).

For **new weekly episodes**, Sonarr usually relies on RSS: when a release hits an indexer feed and matches a monitored episode, RSS sync sends it to Leecharr. It does **not** re-search every episode at air time. If RSS never lists the release (naming, indexer gap, or indexer backoff), the episode stays missing until you run an interactive search, **Search Monitored**, or an API `EpisodeSearch`.

For **back catalog** (e.g. Yellowstone 2018 with many missing seasons), only manual **Search Monitored** / season search will query indexers. RSS will not backfill old episodes.

Settings worth checking:

- **Delay profile** should prefer **torrent** when all indexers are Prowlarr/Torznab (no Usenet). A Usenet-first delay profile can mislead even when delays are zero.
- **Indexer backoff** after timeouts looks like nothing is searching (`0 active indexers`). Trim failing Prowlarr indexers and clear backoff when needed.
- **Too many indexers** slows everything. Every season search fans out one HTTP call per indexer; Sonarr waits on the slowest (~100s timeout each). Keep roughly **5–8** reliable indexers for the active TV and movie workflows, and remove failing or irrelevant definitions from Prowlarr. This keeps RSS load and Prowlarr `429` backoff under control.

Audit (dry run) or trim Sonarr indexers outside a keep list:

```
make sonarr-indexer-audit
# KEEP=iptorrents,therarbg,thepiratebay TRIM=1 make sonarr-indexer-audit
```

## Caddy HTTPS reverse proxy

Caddy runs in the Compose stack as the `caddy` service and now listens on host TCP port `80` and TCP/UDP port `443`. It provides split-horizon HTTPS routing for the local names under `feeditout.online`:

- `router.feeditout.online` -> `https://192.168.0.1:443` (the UCG's HTTPS UI, proxied behind Caddy)
- `qnap.feeditout.online` -> `192.168.1.2:80`
- `pihole.feeditout.online` -> `192.168.1.13:80`
- `syno1.feeditout.online` -> `192.168.1.3:5000`
- `syno2.feeditout.online` -> `192.168.1.4:5000`
- The media applications route through `lan-proxy`, Plex, or Jellyfin on their existing local ports.
- `glances.feeditout.online` -> the Glances host and container monitoring web service on port `61208`.
- `grafana.feeditout.online` -> the provisioned Grafana monitoring dashboards on port `3000`.
- `prometheus.feeditout.online` -> the Prometheus query and targets UI on port `9090`.
- `alertmanager.feeditout.online` -> the Alertmanager alerts and silences UI on port `9093`.

Caddy uses the Cloudflare DNS-01 challenge to obtain and renew a wildcard Let’s Encrypt certificate for `*.feeditout.online`. The Cloudflare token is stored only in the ignored, mode-600 file `config/caddy/sensitive/cloudflare.env`. It has only Zone DNS Edit and Zone Read access for `feeditout.online`. Caddy stores its certificate and ACME account state persistently under `config/caddy/data`.

The local Pi-hole split-horizon records point these names to `192.168.0.5`, while public DNS remains managed by Cloudflare. DNS-01 works with this split-horizon arrangement because Caddy uses public resolver `1.1.1.1` for challenge propagation. HTTP requests redirect to HTTPS automatically. The UDP `443` mapping enables HTTP/3.

Pi-hole is proxied through Caddy at `pihole.feeditout.online`. Caddy sends the
LAN origin Host header (`192.168.1.13`) upstream because the current Pi-hole
web service rejects the public hostname. The Cloudflare published application
should therefore use the Caddy origin `https://192.168.0.5:443` with
`pihole.feeditout.online` as the origin server name. Requests to `/` redirect
to Pi-hole's `/admin/` UI.

### Cloudflare Tunnel origin

The Cloudflare Tunnel is managed remotely with a tunnel token, so its
published application routes are not stored in this repository. Public HTTP
hostnames should terminate at Caddy rather than connecting directly to
`lan-proxy`, Plex, Jellyfin, or another application port. Configure the
Cloudflare service URL as `https://192.168.0.5:443`, set the origin server name
to the requested `*.feeditout.online` hostname, and keep origin certificate
verification enabled. Apply the existing Access policy before adding each
public hostname. The expected origin and local DNS target are recorded in
`config/ingress/routes.json`.

#### Protect with Access

The `home` Tunnel uses the wildcard self-hosted Access application named
`feeditout` for `*.feeditout.online`. Protect with Access is enabled on every
HTTP(S) published hostname in the remote Tunnel configuration. `cloudflared`
validates the Access JWT before forwarding the request to Caddy, so Caddy does
not need to parse or trust Cloudflare identity headers. The SSH route remains
under its separate SSH Access application.

This setting is managed in Cloudflare because the Tunnel uses `config_src:
cloudflare`. If it must be recreated through the API, use the existing Access
application's Team name and AUD tag with this origin request setting:

```yaml
originRequest:
  access:
    required: true
    teamName: feeditout
    audTag:
      - <wildcard-access-application-audience-tag>
```

Do not commit API tokens, Tunnel tokens, or other Cloudflare secrets. Keep any
short-lived API token in a local mode-600 file outside the repository. Public
unauthenticated requests should redirect to Cloudflare Access, while local
requests that resolve split-horizon DNS to Caddy intentionally remain on the
trusted-LAN path.

The expected origin and local DNS target are recorded in
`config/ingress/routes.json`.

Do not use the Caddy origin for Privoxy or Squid until an authenticated TCP
route has been designed. Those services remain LAN-only exceptions for now.

The host setting `/etc/sysctl.d/99-media-center-caddy.conf` sets `net.ipv4.ip_unprivileged_port_start=80` so the rootless Podman stack can publish ports `80` and `443`. Validate the service with:

```bash
podman ps --filter name=caddy
curl -I https://sonarr.feeditout.online/
podman logs --tail 100 caddy
```

Glances runs without a host port mapping and is reachable through Caddy at
`glances.feeditout.online`. It uses the host PID namespace, a read-only view of
the host filesystem, and the rootless Podman socket so the web UI can report
host and container metrics. The Podman socket is a privileged monitoring input,
so keep the Glances route behind the existing Cloudflare Access policy and do
not publish port `61208` directly. The checked-in `config/glances/glances.conf`
restricts accepted Host headers and disables the interactive API documentation.
Glances v5 can also protect the Web UI and REST API with a PBKDF2 password hash
in this file if local authentication is required.

### Prometheus monitoring

The monitoring stack consists of Prometheus, Grafana, Alertmanager, node-exporter,
the Podman exporter, Blackbox Exporter, the internal SNMP exporter, and the
LAN-only Pi-hole exporter. The monitoring services share only the internal
`edge` network. Prometheus scrapes the exporters and probes every Caddy
hostname, while Grafana reads the provisioned Prometheus datasource and dashboard.
Grafana, Prometheus, and Alertmanager are routed through Caddy. The existing
Cloudflare Access policy protects their external paths. Prometheus, Alertmanager,
the SNMP exporter, and the other exporters still have no host port mappings.
Exporters remain internal and are not published through Caddy.

The LAN split-horizon path intentionally bypasses Cloudflare Access. Treat these
monitoring endpoints as trusted-LAN services locally. Prometheus exposes detailed
system and application metrics, while Alertmanager exposes alert state and silence
controls. Do not add them to an untrusted network or publish their container ports.

Grafana permits anonymous Viewer access on the trusted LAN so normal dashboard
viewing does not add a second login. Administrative changes still require the
Grafana administrator account. Set `GRAFANA_ADMIN_PASSWORD` in the local `.env`
before the first deployment and replace the bootstrap default if it was used.
The provisioned dashboard series is:

- **Executive Overview**: high-signal KPI cards, gauges, state timelines, response-code mix, target-state mix, alert annotations, a notification-latency heatmap, and exception tables.
- **Fleet Health and Service Map**: target inventory, endpoint health, container health, exporter availability, tunnel HA, Pi-hole, and NAS state.
- **Host and Storage Deep Dive**: resource gauges, capacity bar gauges, disk and network trends, thermal state, pressure stalls, file descriptors, and TCP health.
- **Container Resources**: container state, CPU and memory bar gauges, network throughput, and process tables.
- **Ingress and Endpoints**: Caddy route health, HTTP status, probe latency, and certificate lifetime.
- **Storage and Media**: media filesystem capacity, disk I/O, container block I/O, and read-only filesystem state.
- **Alerting and Rules**: firing alerts, active silences, Alertmanager readiness, and notification activity.
- **Monitoring Control Plane**: Prometheus, Grafana, Alertmanager, exporter scrape health, rule evaluation, query performance, and notification queues.
- **Edge and Cloudflare**: tunnel connections, request rates, response codes, route latency, TLS expiry, and DNS probe timing.
- **Synology NAS**: SNMPv3 reachability, system health, CPU and memory gauges, temperatures, RAID capacity, disk health, bad sectors, and scrape duration.
- **Pi-hole DNS**: exporter reachability, blocking state, query volume, blocked percentage, cache/forwarding activity, blocked domains, top clients, and top queried domains.
- **Pi-hole DNS and Host**: Pi-hole DNS behavior alongside Raspberry Pi CPU, memory, filesystem, and host availability.

Prometheus also scrapes the Grafana and Cloudflare Tunnel metrics endpoints. The tunnel metrics endpoint is bound to the host LAN address rather than loopback so Prometheus can monitor tunnel health without publishing a new external service. Cloudflare route protection remains managed by the existing Access and Tunnel configuration.

Wine and Proton diagnostics are host-level journal messages, not media-center
container metrics. The recurring `RtlpWaitForCriticalSection` and
`SO_RANDOMIZE_PORT` lines are produced by the Heroic Games Launcher/Wine stack,
so they will not appear in Prometheus or Grafana until the optional host
collector is enabled. The collector exports a bounded 24-hour count, newest
event timestamp, journal availability, and collector freshness through the
node-exporter textfile collector. It deliberately does not copy raw log lines
into Prometheus.

Enable it with:

```bash
make enable-wine-monitoring
```

This installs a user-systemd service and one-minute timer. To capture the
interactive Heroic/Wine stderr that is not written to journald, start Heroic
through the repository wrapper instead of the desktop launcher:

```bash
./scripts/heroic-with-wine-log.sh
```

To make the desktop launcher use the wrapper automatically, install the
reversible user-local override:

```bash
make enable-heroic-wine-launcher
# revert with: make disable-heroic-wine-launcher
```

The wrapper writes timestamped, owner-readable lines to
`~/.local/state/media-center/heroic-wine.log`. The collector reads that file
first and falls back to journald when the file does not exist. The resulting
`Wine/Proton loader stalls` panel appears in **Host and Storage Deep Dive** and
the `WineLoaderSectionStallDetected` alert is sent through Alertmanager. View
the captured original messages with:

```bash
grep -E 'loader_section|SO_RANDOMIZE_PORT|RtlpWaitForCriticalSection' ~/.local/state/media-center/heroic-wine.log
```

If raw log search, context, and stack traces are required in Grafana, add a
log backend such as Loki with Grafana Alloy. Prometheus is intentionally used
here for numeric health signals, not log storage.

SNMPv3 credentials are read from the ignored mode-600 file
`config/snmp/sensitive/snmp.env`. The checked-in exporter configuration uses the
official Synology module and monitors `192.168.1.3` as `syno1` and `192.168.1.4`
as `syno2`. The exporter is intentionally internal only. The current NAS
profiles use SHA for `syno1` and MD5 for `syno2`, both with `authNoPriv`, because
those are the protocols accepted by the live devices. Prefer changing `syno2`
to SHA in DSM and then removing the MD5 profile from `config/snmp/snmp.yml`.
If a NAS reports authentication failures, verify its DSM SNMPv3 username,
password, authentication protocol, security level, and privacy settings.

Dashboard JSON files are provisioned from `config/grafana/dashboards/` by the
existing Grafana file provider. The repository now provisions focused dashboards
instead of one oversized dashboard. The current suite contains 8 dashboards, 12
sections, and 157 panels covering availability, saturation, capacity, latency,
errors, alerting, DNS, containers, and external devices. Their source sections live in
`config/grafana/dashboard-sections/`, while
`config/grafana/dashboard-manifests/` defines which sections belong to each
dashboard:

- `executive-overview.json`: high-signal landing page
- `fleet-health.json`: services, targets, and exporter reachability
- `edge-and-ingress.json`: Cloudflare, Caddy, probes, and certificates
- `host-and-storage.json`: host capacity and media storage
- `container-resources.json`: container resource usage
- `monitoring-control-plane.json`: Prometheus, Grafana, and Alertmanager
- `pihole.json`: Pi-hole DNS and Raspberry Pi host telemetry
- `synology.json`: both Synology NAS devices and SNMPv3 metrics

Do not hand-edit generated dashboard files. To add or change a section:

1. Copy or edit one section file under `config/grafana/dashboard-sections/`.
2. Keep its top-level `title`, optional `description`, and `panels` array.
3. Add the section filename to the appropriate manifest, or create a new
   manifest with a unique `title`, `uid`, `output`, and `sections` array.
4. Use the existing Prometheus datasource UID `prometheus` and validate PromQL
   against the live Prometheus API when adding a target.
5. Run `make grafana-validate` to regenerate and validate every dashboard.
6. Recreate Grafana, or restart it through the normal Compose workflow, to load
   the generated files.

The compiler is `scripts/compile-grafana-dashboard.py`. It reads every manifest,
creates native Grafana section rows, assigns stable panel IDs, normalizes each
layout into two columns, and writes each generated artifact atomically. Every
dashboard includes a Grafana dashboard switcher so operators can move between
focused views without returning to the home page. `make grafana-compile` is
available when only regeneration is needed. Generated files are disposable and
must not be edited directly.


The default Alertmanager receiver is intentionally a no-op until an operator
configures email, Slack, PagerDuty, or a webhook in
`config/alertmanager/alertmanager.yml`.

Run the non-destructive validation suite with:

```bash
make integration-check
```

This renders Compose, validates the Caddy ingress contract, checks existing
application interoperability, verifies monitoring health and exporter metrics,
and probes the Grafana route. If an SSHuttle session is active, the split-horizon
DNS portion reports a warning and skips that check because the alternate DNS path
is deliberate for work traffic.

### Local `.env` inputs

`.env` is a local deployment input and is not a source of truth for whether a
credential is valid. `sensitive/.env.template` contains placeholders for future
agents and must not be treated as live credentials. Keep real values in the local
ignored `.env` or in the existing `sensitive/` workflow, never in committed
configuration. In particular:

- `GRAFANA_ADMIN_PASSWORD` controls the initial Grafana administrator password.
- `CF_TOKEN` is only used by the existing local automation and may be a placeholder.
- Caddy DNS credentials belong in `config/caddy/sensitive/cloudflare.env` with mode
  `600`, not in `.env`.
- The Cloudflare Tunnel token belongs in
  `config/cloudflare/sensitive/tunnel.token` with mode `600`.

When adding a new environment variable, update `sensitive/.env.template` with a
clearly marked placeholder and document whether the value is required at startup,
used only by a helper, or managed outside this repository.

If the Cloudflare token must be replaced, update `config/caddy/sensitive/cloudflare.env` with mode `600`, then recreate only Caddy with the normal user service or direct container start procedure. Do not commit this file.

To search **recently aired** missing episodes on a schedule (cron every few hours is reasonable):

```
make sonarr-search-recent
# or: DAYS=14 ./scripts/sonarr-search-recent-missing.sh
```

## Jellyfin
Jellyfin listens on port 8096 on `vpnnet`, not the VPN namespace. Media folders are the same ones Plex uses, plus books and comics. The admin account is in `config/jellyfin/sensitive/account`.
