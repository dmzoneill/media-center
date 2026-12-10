.PHONY: build build-images up redeploy down check clean clean-mounts selinux-setup media-links backup-diff backup-config update-config reset compose-socket keyring-quota up-sync-config compose-up up-wait-vpn sonarr-search-recent sonarr-indexer-audit ingress-check interop-check monitoring-check integration-check grafana-compile grafana-validate enable-boot disable-boot enable-wine-monitoring disable-wine-monitoring wine-metrics enable-heroic-wine-launcher disable-heroic-wine-launcher

SHELL := /bin/bash
CWD := $(shell dirname $(realpath $(firstword $(MAKEFILE_LIST))))
THIS_FILE := $(lastword $(MAKEFILE_LIST))
WHOAMI := $(shell whoami)

ifeq ($(origin dmc),command line)
ifneq ($(dmc),podman)
    $(error This stack runs on podman only. Drop dmc, or set dmc=podman)
endif
endif

CONTAINER_TOOL := podman
COMPOSE_TOOL := podman-compose
COMPOSE_FILE := podman-compose.yaml
COMPOSE_FLAGS := -f $(COMPOSE_FILE) --podman-run-args=--replace --parallel 1
COMPOSE_STACK_NAMES := vpn lan-proxy leecharr seedarr jackett sonarr radarr privoxy squid lidarr prowlarr plex jellyfin glances prometheus alertmanager node-exporter podman-exporter blackbox-exporter snmp-exporter grafana caddy cloudflare
# docker-compose 1.29 runs `docker build`. There is no docker CLI here, so give it podman.
DOCKER_SHIM_DIR := /run/user/$(shell id -u)/media-center-bin
PODMAN_SOCK := /run/user/$(shell id -u)/podman/podman.sock

# Rootless crun creates a session keyring per container. pass(1) cached secrets
# can fill the default 20KB user quota, then start fails with:
#   crun: create keyring: Disk quota exceeded
# jellyfin waits on vpn healthy, so compose then hangs in Created forever.
KEYRING_MIN_BYTES := 65536
KEYRING_MIN_KEYS := 32

keyring-quota:
	@uid=$$(id -u); \
	read used limit nkeys maxkeys <<<"$$(awk -v u="$$uid:" '$$1==u {split($$4,k,"/"); split($$5,b,"/"); print b[1]+0, b[2]+0, k[1]+0, k[2]+0}' /proc/key-users)"; \
	if [ -z "$$limit" ]; then exit 0; fi; \
	remain=$$((limit - used)); \
	kremain=$$((maxkeys - nkeys)); \
	if [ "$$remain" -lt $(KEYRING_MIN_BYTES) ] || [ "$$kremain" -lt $(KEYRING_MIN_KEYS) ]; then \
		echo "kernel keyring quota low ($$used/$$limit bytes, $$nkeys/$$maxkeys keys). Raising so crun can start containers."; \
		sudo sysctl -q -w kernel.keys.maxkeys=2000 kernel.keys.maxbytes=2000000; \
		if [ ! -f /etc/sysctl.d/91-podman-keyring.conf ]; then \
			printf '%s\n' '# Raised for rootless podman/crun. Default 20KB is too small when pass(1) caches secrets.' 'kernel.keys.maxkeys = 2000' 'kernel.keys.maxbytes = 2000000' | sudo tee /etc/sysctl.d/91-podman-keyring.conf >/dev/null; \
		fi; \
	fi

compose-socket: keyring-quota
	@if [ ! -S "$(PODMAN_SOCK)" ]; then \
		systemctl --user start podman.socket; \
	fi
	@test -S "$(PODMAN_SOCK)"

# Rootless Podman cannot lsetxattr /dev/net (the old :z mount). Compose uses
# devices: /dev/net/tun and label:disable instead. Bind sources owned by a
# leftover subuid (mode 0700) also fail statfs. Keep them owned by the host user.
selinux-setup:
	@if [ "$$(getenforce 2>/dev/null || echo Disabled)" = Enforcing ] || [ "$$(getenforce 2>/dev/null)" = Permissive ]; then \
		if getsebool container_use_devices 2>/dev/null | grep -q 'off$$'; then \
			echo "SELinux: enabling container_use_devices for tun"; \
			sudo setsebool -P container_use_devices 1; \
		fi; \
		if getsebool virt_use_samba 2>/dev/null | grep -q 'off$$'; then \
			echo "SELinux: enabling virt_use_samba for CIFS library mounts"; \
			sudo setsebool -P virt_use_samba 1; \
		fi; \
		sudo restorecon -R $(CWD)/config $(CWD)/home >/dev/null 2>&1 || true; \
	fi

clean-mounts: selinux-setup
	@sudo chown -R ${WHOAMI}:${WHOAMI} config home
	@chmod u+rwx,go+rx config/leecharr 2>/dev/null || true
	@chmod -R a+rwX config/squid/cache config/squid/logs 2>/dev/null || true

# Named volumes bind /films /tv and friends. On this host those are autofs CIFS.
MEDIA_FILMS ?= /smb/films/Entertainment/Films
MEDIA_TV ?= /smb/tv/Entertainment/Series
MEDIA_DOCUMENTARIES ?= /smb/tv/Entertainment/Documentaries
MEDIA_MUSIC ?= /smb/tv/Entertainment/Music
MEDIA_BOOKS ?= /smb/tv/Entertainment/Books

media-links:
	@set -euo pipefail; \
	for spec in films:$(MEDIA_FILMS) tv:$(MEDIA_TV) documentaries:$(MEDIA_DOCUMENTARIES) music:$(MEDIA_MUSIC) books:$(MEDIA_BOOKS); do \
		dest="/$${spec%%:*}"; src="$${spec#*:}"; \
		if [ -d "$$src" ]; then \
			sudo ln -sfn "$$src" "$$dest"; \
		elif [ ! -e "$$dest" ]; then \
			echo "WARN: $$src missing, creating empty $$dest"; \
			sudo mkdir -p "$$dest"; \
		fi; \
	done; \
	if [ ! -e /comics ]; then sudo mkdir -p /comics; fi; \
	sudo chown ${WHOAMI}:${WHOAMI} /comics 2>/dev/null || true

build-images: compose-socket
	@mkdir -p $(DOCKER_SHIM_DIR)
	@printf '%s\n' '#!/bin/sh' 'exec podman "$$@"' > $(DOCKER_SHIM_DIR)/docker
	@chmod +x $(DOCKER_SHIM_DIR)/docker
	@PATH="$(DOCKER_SHIM_DIR):$$PATH" $(COMPOSE_TOOL) $(COMPOSE_FLAGS) build

build: build-images clean-mounts

# podman-compose always runs `podman run` on up; that collides with existing names.
# When the stack is already running, skip compose up (exit 137 is SIGKILL from stop during recreate).
# Use `make redeploy` or `make up RECREATE=1` after image rebuilds.
up-sync-config:
	@cp sensitive/.env .env 2>/dev/null || true
	@if $(CONTAINER_TOOL) info --format '{{.Host.Security.Rootless}}' | grep -qx true; then \
		$(CONTAINER_TOOL) unshare sh -c 'cp -f sensitive/Indexers/* ./config/jackett/Jackett/Indexers/ && chown -R 1000:1000 ./config/jackett/Jackett/Indexers/'; \
	else \
		cp -f sensitive/Indexers/* ./config/jackett/Jackett/Indexers/; \
	fi
	@mkdir -p config/vpn/wg_confs
	@cp -f sensitive/airvpn.conf config/vpn/wg_confs/wg0.conf
	@chmod 600 config/vpn/wg_confs/wg0.conf
	@cp -f sensitive/airvpn.conf config/vpn/
	@cp -f sensitive/vpn.conf config/vpn/

up-wait-vpn:
	@for i in $$(seq 1 45); do \
		if ${CONTAINER_TOOL} exec vpn ip addr show wg0 2>/dev/null | grep -q 'inet '; then \
			break; \
		fi; \
		sleep 2; \
	done
	${CONTAINER_TOOL} exec vpn ip addr show wg0 | grep -q 'inet '
	${CONTAINER_TOOL} exec vpn /vpn/port-forward.sh
	- cp sensitive/.env.template .env

compose-up: compose-socket
	@set -euo pipefail; \
	if [ "$${RECREATE:-}" = "1" ]; then \
		echo "Recreating compose stack (RECREATE=1)..."; \
		$(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build --force-recreate; \
	else \
		missing=0; \
		for c in $(COMPOSE_STACK_NAMES); do \
			state=$$($(CONTAINER_TOOL) inspect -f '{{.State.Status}}' "$$c" 2>/dev/null || echo missing); \
			if [ "$$state" != running ]; then missing=1; break; fi; \
		done; \
		if [ "$$missing" -eq 0 ]; then \
			echo "Compose stack already running; skipping recreate (make redeploy after image changes)."; \
		else \
			up_log=$$(mktemp); \
			if ! $(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build 2>&1 | tee "$$up_log"; then \
				if grep -q 'already in use' "$$up_log"; then \
					echo "Container name conflict; compose down then up..."; \
					$(COMPOSE_TOOL) $(COMPOSE_FLAGS) down; \
					$(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build; \
				else \
					rm -f "$$up_log"; \
					exit 1; \
				fi; \
			fi; \
			rm -f "$$up_log"; \
		fi; \
	fi

USER_SYSTEMD_DIR := $(HOME)/.config/systemd/user

# Rootless Podman does not start unless-stopped containers on boot unless the
# user systemd instance is lingering and a unit starts them. VPN-linked apps
# must wait for wg0, so we start WireGuard first instead of relying on
# podman-restart's unordered start --all.
enable-boot:
	@chmod +x $(CWD)/scripts/start-on-boot.sh
	sudo loginctl enable-linger $(WHOAMI)
	@mkdir -p $(USER_SYSTEMD_DIR)
	sed 's#@MEDIA_CENTER_DIR@#$(CWD)#g' $(CWD)/systemd/media-center.service.in > $(USER_SYSTEMD_DIR)/media-center.service
	systemctl --user daemon-reload
	systemctl --user enable --now podman.socket
	systemctl --user enable podman-restart.service
	systemctl --user enable --now media-center.service
	@echo "Linger=$$(loginctl show-user $(WHOAMI) -p Linger --value)"
	@systemctl --user is-enabled podman.socket podman-restart.service media-center.service
	@systemctl --user --no-pager --full status media-center.service | head -20

wine-metrics:
	@chmod +x $(CWD)/scripts/wine-metrics.sh
	@$(CWD)/scripts/wine-metrics.sh

enable-heroic-wine-launcher:
	@chmod +x $(CWD)/scripts/heroic-with-wine-log.sh $(CWD)/scripts/enable-heroic-wine-launcher.sh
	@$(CWD)/scripts/enable-heroic-wine-launcher.sh

disable-heroic-wine-launcher:
	@chmod +x $(CWD)/scripts/disable-heroic-wine-launcher.sh
	@$(CWD)/scripts/disable-heroic-wine-launcher.sh

enable-wine-monitoring:
	@chmod +x $(CWD)/scripts/wine-metrics.sh
	@mkdir -p $(USER_SYSTEMD_DIR)
	@mkdir -p $(CWD)/config/node-exporter/textfile
	sed 's#@MEDIA_CENTER_DIR@#$(CWD)#g' $(CWD)/systemd/media-center-wine-metrics.service.in > $(USER_SYSTEMD_DIR)/media-center-wine-metrics.service
	sed 's#@MEDIA_CENTER_DIR@#$(CWD)#g' $(CWD)/systemd/media-center-wine-metrics.timer.in > $(USER_SYSTEMD_DIR)/media-center-wine-metrics.timer
	systemctl --user daemon-reload
	systemctl --user enable --now media-center-wine-metrics.timer
	@systemctl --user --no-pager --full status media-center-wine-metrics.timer | head -20

disable-wine-monitoring:
	- systemctl --user disable --now media-center-wine-metrics.timer
	- systemctl --user stop media-center-wine-metrics.service
	@rm -f $(USER_SYSTEMD_DIR)/media-center-wine-metrics.timer $(USER_SYSTEMD_DIR)/media-center-wine-metrics.service
	systemctl --user daemon-reload

disable-boot:
	- systemctl --user disable --now media-center.service
	- systemctl --user disable podman-restart.service
	@rm -f $(USER_SYSTEMD_DIR)/media-center.service
	systemctl --user daemon-reload
	@echo "Linger left on so other user services can still start at boot. Run: sudo loginctl disable-linger $(WHOAMI)"

up: build up-sync-config media-links compose-up up-wait-vpn

redeploy: build up-sync-config
	$(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build --force-recreate
	$(MAKE) up-wait-vpn
	$(MAKE) check-mounts

down: compose-socket
	$(COMPOSE_TOOL) $(COMPOSE_FLAGS) down
	@$(MAKE) clean-mounts

check: compose-socket
	$(COMPOSE_TOOL) $(COMPOSE_FLAGS) config

ingress-check:
	./scripts/check-ingress-contract.sh

# Sonarr import/search need the shared downloads volume and series library mount.
# A manual `podman run` or partial recreate can leave /downloads empty and trigger
# "Download client Leecharr places downloads in /downloads/temp but Sonarr cannot see".
check-mounts: compose-socket
	@set -euo pipefail; \
	fail=0; \
	for c in sonarr radarr; do \
		state=$$($(CONTAINER_TOOL) inspect -f '{{.State.Status}}' "$$c" 2>/dev/null || echo missing); \
		if [ "$$state" != running ]; then \
			echo "$$c is not running (state=$$state); skip mount check"; \
			continue; \
		fi; \
		for path in /downloads /downloads/temp; do \
			if ! $(CONTAINER_TOOL) exec "$$c" test -d "$$path"; then \
				echo "FAIL: $$c missing $$path"; fail=1; \
			fi; \
		done; \
		case "$$c" in \
		sonarr) lib=/tv ;; radarr) lib=/movies ;; esac; \
		if ! $(CONTAINER_TOOL) exec "$$c" test -d "$$lib"; then \
			echo "FAIL: $$c missing $$lib library mount"; fail=1; \
		fi; \
	done; \
	if [ "$$fail" -ne 0 ]; then \
		echo "Run: make redeploy  (or podman-compose up -d --force-recreate sonarr)"; \
		exit 1; \
	fi; \
	echo "Arr stack volume mounts OK"

# Sonarr monitors series but does not run periodic missing-episode index searches.
# RSS sync (every 15m) grabs only when a release appears on an indexer feed.
sonarr-search-recent:
	@./scripts/sonarr-search-recent-missing.sh

sonarr-indexer-audit:
	@chmod +x ./scripts/sonarr-indexer-audit.sh
	@./scripts/sonarr-indexer-audit.sh

interop-check: compose-socket
	@chmod +x ./scripts/interoperability-smoke-test.sh
	@./scripts/interoperability-smoke-test.sh

monitoring-check: compose-socket
	@chmod +x ./scripts/monitoring-integration-test.sh
	@./scripts/monitoring-integration-test.sh

grafana-compile:
	@find config/grafana/dashboards -maxdepth 1 -type f -name '*.json' -delete
	@./scripts/compile-grafana-dashboard.py
	@for dashboard in config/grafana/dashboards/*.json; do python3 -m json.tool "$$dashboard" >/dev/null; done
	@echo 'Compiled focused Grafana dashboards under config/grafana/dashboards/'

grafana-validate: grafana-compile
	@./scripts/validate-grafana-dashboards.py

integration-check: check ingress-check interop-check monitoring-check

clean: down
	- sudo find . -type d -name "__pycache__" -exec sudo rm -rf {} \;
	- ${CONTAINER_TOOL} system prune -a -f

backup-diff:
	- diff config/documentaries/config.xml config/documentaries/config.xml.bak
	- diff config/radarr/config.xml config/radarr/config.xml.bak
	- diff config/sonarr/config.xml config/sonarr/config.xml.bak
	- diff config/lidarr/config.xml config/lidarr/config.xml.bak
	- diff config/jackett/Jackett/ServerConfig.json config/jackett/Jackett/ServerConfig.json.bak
	- diff config/traktarr/config.json config/traktarr/config.json.bak

backup-config:
	- cp -vf config/documentaries/config.xml config/documentaries/config.xml.bak
	- cp -vf config/radarr/config.xml config/radarr/config.xml.bak
	- cp -vf config/sonarr/config.xml config/sonarr/config.xml.bak
	- cp -vf config/lidarr/config.xml config/lidarr/config.xml.bak
	- cp -vf config/jackett/Jackett/ServerConfig.json config/jackett/Jackett/ServerConfig.json.bak
	- cp -vf config/traktarr/config.json config/traktarr/config.json.bak

update-config: backup-config
	- cp sensitive/.env .env
	{ \
		set -e ;\
		set -x ;\
		source .env; \
		sed "s#<ApiKey>.*</ApiKey>#<ApiKey>$$RADARR_KEY</ApiKey>#g" -i config/documentaries/config.xml; \
		sed "s#<ApiKey>.*</ApiKey>#<ApiKey>$$RADARR_KEY</ApiKey>#g" -i config/radarr/config.xml; \
		sed "s#<ApiKey>.*</ApiKey>#<ApiKey>$$SONARR_KEY</ApiKey>#g" -i config/sonarr/config.xml; \
		sed "s#<ApiKey>.*</ApiKey>#<ApiKey>$$LIDARR_KEY</ApiKey>#g" -i config/lidarr/config.xml; \
		sed "s#\"APIKey\": \".*\",#\"APIKey\": \"$$JACKETT_KEY\",#g" -i config/jackett/Jackett/ServerConfig.json; \
		sed "s#\"api_key\": \".*\",#\"api_key\": \"$$SONARR_KEY\",#g" -i config/traktarr/config.json; \
		sed "s#PlexOnlineToken=\".*?\"#PlexOnlineToken=\"$$PLEX_TOKEN\"#g" -i "config/plex/Library/Application Support/Plex Media Server/Preferences.xml"; \
		sed "s#\"client_id\": \".*\",#\"client_id\": \"$$TRAKT_CLIENT_ID\",#g" -i config/traktarr/config.json; \
		sed "s#\"client_secret\": \".*\",#\"client_secret\": \"$$TRAKT_CLIENT_SECRET\",#g" -i config/traktarr/config.json; \
	}
	- cp sensitive/.env.template .env

reset: clean update-config up

check-update:
	{ \
		cmd="python3 ${CWD}/check_updates.py"; \
		$$($$cmd); \
		if [ $$? -eq 1 ]; then \
		   echo "Update required"; \
		   $$(make -f ${THIS_FILE} reset); \
		fi; \
	}
