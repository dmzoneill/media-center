#!/bin/sh
# iptables-legacy returns "Permission denied (you must be root)" inside a
# rootless podman user namespace. The nft backend works with CAP_NET_ADMIN.
set -eu
if [ ! -x /sbin/xtables-nft-multi ]; then
    echo "xtables-nft-multi is missing; cannot install VPN firewall" >&2
    exit 1
fi
for cmd in iptables iptables-save iptables-restore ip6tables ip6tables-save ip6tables-restore; do
    ln -sf xtables-nft-multi "/sbin/$cmd"
done
exec /sbin/tini -- /usr/bin/openvpn.sh "$@"
