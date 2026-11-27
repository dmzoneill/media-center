.PHONY: build build-images up redeploy down check clean clean-mounts backup-diff backup-config update-config reset compose-socket up-sync-config compose-up up-wait-vpn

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
COMPOSE_STACK_NAMES := vpn leecharr seedarr jackett sonarr radarr privoxy squid lidarr prowlarr plex cloudflare jellyfin
# docker-compose 1.29 runs `docker build`. There is no docker CLI here, so give it podman.
DOCKER_SHIM_DIR := /run/user/$(shell id -u)/media-center-bin
PODMAN_SOCK := /run/user/$(shell id -u)/podman/podman.sock

compose-socket:
	@if [ ! -S "$(PODMAN_SOCK)" ]; then \
		systemctl --user start podman.socket; \
	fi
	@test -S "$(PODMAN_SOCK)"

clean-mounts:
	@if podman info --format '{{.Host.Security.Rootless}}' | grep -qx true; then \
		echo "rootless podman: leaving config ownership alone"; \
	else \
		sudo chown -R ${WHOAMI}:${WHOAMI} config/*; \
	fi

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

compose-up:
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
			if ! $(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build >"$$up_log" 2>&1; then \
				if grep -q 'already in use' "$$up_log"; then \
					cat "$$up_log"; \
					echo "Container name conflict; compose down then up..."; \
					$(COMPOSE_TOOL) $(COMPOSE_FLAGS) down; \
					$(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build; \
				else \
					cat "$$up_log"; \
					rm -f "$$up_log"; \
					exit 1; \
				fi; \
			fi; \
			rm -f "$$up_log"; \
		fi; \
	fi

up: build up-sync-config compose-up up-wait-vpn

redeploy: build up-sync-config
	$(COMPOSE_TOOL) $(COMPOSE_FLAGS) up -d --no-build --force-recreate
	$(MAKE) up-wait-vpn

down: compose-socket
	$(COMPOSE_TOOL) $(COMPOSE_FLAGS) down
	@if podman info --format '{{.Host.Security.Rootless}}' | grep -qx true; then \
		echo "rootless podman: leaving config ownership alone"; \
	else \
		sudo chown -R ${WHOAMI}:${WHOAMI} config/*; \
	fi

check: compose-socket
	$(COMPOSE_TOOL) $(COMPOSE_FLAGS) config

clean: down
	- sudo find . -type d -name "__pycache__" -exec sudo rm -rf {} \;
	- ${CONTAINER_TOOL} system prune -a -f

backup-diff:
	- diff config/documentaries/config.xml config/documentaries/config.xml.bak
	- diff config/radarr/config.xml config/radarr/config.xml.bak
	- diff config/sonarr/config.xml config/sonarr/config.xml.bak
	- diff config/lidarr/config.xml config/lidarr/config.xml.bak
	- diff config/readarr/config.xml config/readarr/config.xml.bak
	- diff config/jackett/Jackett/ServerConfig.json config/jackett/Jackett/ServerConfig.json.bak
	- diff config/traktarr/config.json config/traktarr/config.json.bak

backup-config:
	- cp -vf config/documentaries/config.xml config/documentaries/config.xml.bak
	- cp -vf config/radarr/config.xml config/radarr/config.xml.bak
	- cp -vf config/sonarr/config.xml config/sonarr/config.xml.bak
	- cp -vf config/lidarr/config.xml config/lidarr/config.xml.bak
	- cp -vf config/readarr/config.xml config/readarr/config.xml.bak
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
		sed "s#<ApiKey>.*</ApiKey>#<ApiKey>$$READARR_KEY</ApiKey>#g" -i config/readarr/config.xml; \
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
