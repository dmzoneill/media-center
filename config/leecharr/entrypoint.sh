#!/bin/sh
set -e

UMASK=${UMASK:-022}
umask "$UMASK"

PUID=${PUID:-1000}
PGID=${PGID:-1000}

mkdir -p /config /downloads/incomplete

if [ "$(id -u)" = "0" ]; then
    if ! getent group "$PGID" >/dev/null 2>&1; then
        groupadd -g "$PGID" leecharr 2>/dev/null || addgroup -g "$PGID" leecharr 2>/dev/null || true
    fi
    GROUP_NAME=$(getent group "$PGID" | cut -d: -f1)
    GROUP_NAME=${GROUP_NAME:-$PGID}

    if ! getent passwd "$PUID" >/dev/null 2>&1; then
        useradd -u "$PUID" -g "$GROUP_NAME" -d /config -s /bin/sh -M -N leecharr 2>/dev/null || adduser -u "$PUID" -G "$GROUP_NAME" -h /config -s /bin/sh -D leecharr 2>/dev/null || true
    fi

    chown -R "$PUID:$PGID" /config
    # Rootless Podman on the host must still be able to stat this bind source.
    chmod 755 /config || true

    if command -v gosu >/dev/null 2>&1; then
        exec gosu "$PUID:$PGID" dotnet /app/Leecharr.Console.dll --data=/config
    elif command -v su-exec >/dev/null 2>&1; then
        exec su-exec "$PUID:$PGID" dotnet /app/Leecharr.Console.dll --data=/config
    fi
fi

exec dotnet /app/Leecharr.Console.dll --data=/config
