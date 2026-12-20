#!/bin/sh
# Start WireGuard as PID 1 when the vpn container is created.
# Do not run this in the current OpenVPN container: it deletes an existing wg0.
# wg-quick is not used. On this rootless Podman host it tries to set
# src_valid_mark, gets "read-only file system", and then deletes wg0.
set -eu

xt=""
for cand in /sbin/xtables-nft-multi /usr/sbin/xtables-nft-multi /usr/bin/xtables-nft-multi; do
    if [ -x "$cand" ]; then
        xt=$cand
        break
    fi
done
if [ -z "$xt" ]; then
    echo "xtables-nft-multi is missing" >&2
    exit 1
fi
for cmd in iptables iptables-nft iptables-save iptables-restore ip6tables ip6tables-save ip6tables-restore; do
    ln -sfn "$xt" "/sbin/$cmd"
done
ln -sfn "$xt" /sbin/xtables-nft-multi

CONF=/vpn/wg_confs/wg0.conf
if [ ! -s "$CONF" ] && [ -s /vpn/airvpn.conf ]; then
    mkdir -p /vpn/wg_confs
    cp /vpn/airvpn.conf "$CONF"
    chmod 600 "$CONF"
fi
if [ ! -s "$CONF" ]; then
    echo "missing WireGuard config: $CONF" >&2
    exit 1
fi

def=$(ip -4 route show default | awk 'NR==1 {print}')
GW=$(printf '%s\n' "$def" | awk '{for (i = 1; i <= NF; i++) if ($i == "via") {print $(i + 1); exit}}')
IF=$(printf '%s\n' "$def" | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
if [ -z "$GW" ] || [ -z "$IF" ]; then
    echo "no IPv4 default route" >&2
    exit 1
fi
ADDR=$(ip -4 addr show dev "$IF" | awk '/inet / {print $2; exit}')
ADDR_IP=${ADDR%%/*}
LINKNET=$(ip -4 route show dev "$IF" scope link | awk 'NR==1 {print $1}')

install -d -m 700 /run/wg
WG_CONF=/run/wg/wg0.conf
grep -E -v '^[[:space:]]*DNS[[:space:]]*=' "$CONF" > "$WG_CONF"
chmod 600 "$WG_CONF"

# wg setconf may try both A and AAAA lookups for a hostname endpoint. The
# local Podman DNS intentionally refuses AAAA, so resolve the endpoint's A
# record first and give WireGuard an IPv4 literal while retaining the hostname
# in the source configuration for future refreshes.
endpoint=$(sed -n 's/^[[:space:]]*Endpoint[[:space:]]*=[[:space:]]*//p' "$WG_CONF" | head -n 1 | tr -d ' ')
case "$endpoint" in
    \[*\]:*)
        endpoint_host=${endpoint#\[}
        endpoint_host=${endpoint_host%%\]*}
        endpoint_port=${endpoint##*:}
        ;;
    *:*)
        endpoint_host=${endpoint%:*}
        endpoint_port=${endpoint##*:}
        ;;
    *)
        endpoint_host=""
        endpoint_port=""
        ;;
esac
case "$endpoint_host" in
    ""|*[!A-Za-z0-9.-]*) ;;
    *[!0-9.]* )
        endpoint_ip=$(getent ahostsv4 "$endpoint_host" | awk 'NR == 1 {print $1}')
        if [ -n "$endpoint_ip" ] && [ -n "$endpoint_port" ]; then
            awk -v replacement="$endpoint_ip:$endpoint_port" '
                /^[[:space:]]*Endpoint[[:space:]]*=/ {
                    sub(/=.*/, "= " replacement)
                }
                { print }
            ' "$WG_CONF" > /run/wg/wg0.resolved.conf
            mv /run/wg/wg0.resolved.conf "$WG_CONF"
        fi
        ;;
esac

wg-quick strip "$WG_CONF" > /run/wg/wg0.strip
chmod 600 /run/wg/wg0.strip

if ip link show wg0 >/dev/null 2>&1; then
    echo "wg0 already exists; refusing to replace it" >&2
    exit 1
fi
ip link add wg0 type wireguard
trap 'ip link del wg0 >/dev/null 2>&1 || true' EXIT
wg setconf wg0 /run/wg/wg0.strip

raw=$(sed -n 's/^[[:space:]]*Address[[:space:]]*=[[:space:]]*//p' "$CONF" | head -n 1)
oldifs=$IFS
IFS=,
for a in $raw; do
    a=$(printf '%s' "$a" | tr -d ' ')
    [ -n "$a" ] || continue
    case "$a" in
        *:*) ip -6 addr replace "$a" dev wg0 ;;
        *) ip addr replace "$a" dev wg0 ;;
    esac
done
IFS=$oldifs

mtu=$(sed -n 's/^[[:space:]]*MTU[[:space:]]*=[[:space:]]*//p' "$CONF" | head -n 1 | tr -d ' ')
ip link set mtu "${mtu:-1320}" up dev wg0

EP_IP=""
EP_PORT=""
i=0
while [ "$i" -lt 15 ]; do
    EP=$(wg show wg0 endpoints | awk 'NR==1 {print $2}')
    case "$EP" in
        ""|"(none)")
            EP_IP=""
            ;;
        \[*\]:*)
            EP_IP=${EP#\[}
            EP_IP=${EP_IP%%\]*}
            EP_PORT=${EP##*:}
            ;;
        *:*)
            EP_IP=${EP%:*}
            EP_PORT=${EP##*:}
            ;;
    esac
    [ -n "$EP_IP" ] && break
    i=$((i + 1))
    sleep 1
done
if [ -z "$EP_IP" ] || [ -z "$EP_PORT" ]; then
    echo "WireGuard endpoint did not resolve" >&2
    exit 1
fi

ip route replace "$EP_IP/32" via "$GW" dev "$IF"
ip route replace 192.168.0.0/24 via "$GW" dev "$IF"
ip route replace 192.168.1.0/24 via "$GW" dev "$IF"
# Keep Pi-hole DNS on the LAN while all other traffic uses WireGuard.
PIHOLE_DNS_ADDRESS=${PIHOLE_DNS_ADDRESS:-192.168.0.254}
ip route replace "$PIHOLE_DNS_ADDRESS/32" via "$GW" dev "$IF"
# Tailscale/Headscale CGNAT. This host's wt0 is 100.91.73.46/15.
ip route replace 100.64.0.0/10 via "$GW" dev "$IF"

ip route replace "$EP_IP/32" via "$GW" dev "$IF" table 51820
ip route replace 192.168.0.0/24 via "$GW" dev "$IF" table 51820
ip route replace 192.168.1.0/24 via "$GW" dev "$IF" table 51820
ip route replace "$PIHOLE_DNS_ADDRESS/32" via "$GW" dev "$IF" table 51820
ip route replace 100.64.0.0/10 via "$GW" dev "$IF" table 51820
if [ -n "$LINKNET" ]; then
    ip route replace "$LINKNET" dev "$IF" table 51820
fi
ip route replace default dev wg0 table 51820
ip -6 route replace default dev wg0 table 51820

if [ -n "$ADDR_IP" ]; then
    ip rule add priority 100 from "$ADDR_IP" lookup main
fi
ip rule add priority 110 lookup 51820
ip -6 rule add priority 110 lookup 51820

dns=${PIHOLE_DNS_ADDRESS}
: > /etc/resolv.conf
printf 'nameserver %s\n' "$dns" >> /etc/resolv.conf

iptables -P INPUT DROP
iptables -P FORWARD DROP
iptables -P OUTPUT DROP
iptables -A INPUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -i wg0 -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A OUTPUT -o wg0 -j ACCEPT
for net in 10.89.0.0/24 192.168.0.0/24 192.168.1.0/24 100.64.0.0/10 169.254.0.0/16; do
    iptables -A INPUT -s "$net" -j ACCEPT
    iptables -A OUTPUT -d "$net" -j ACCEPT
done
# App UIs published toward the LAN arrive on eth0 (pasta, localhost, Tailscale).
# Keep these off wg0 so the AirVPN exit does not expose Sonarr/Radarr.
for port in 8989 7878 8686 9696 9117 9898 7889 3128 8118 6767 8265 8266; do
    iptables -A INPUT -i eth0 -p tcp --dport "$port" -j ACCEPT
done
if [ -n "$LINKNET" ] && [ "$LINKNET" != "10.89.0.0/24" ]; then
    iptables -A INPUT -s "$LINKNET" -j ACCEPT
    iptables -A OUTPUT -d "$LINKNET" -j ACCEPT
fi
case "$EP_IP" in
    *:*)
        ip6tables -A OUTPUT -p udp -d "$EP_IP" --dport "$EP_PORT" -j ACCEPT
        ;;
    *)
        iptables -A OUTPUT -p udp -d "$EP_IP" --dport "$EP_PORT" -j ACCEPT
        ;;
esac

ip6tables -P INPUT DROP
ip6tables -P FORWARD DROP
ip6tables -P OUTPUT DROP
ip6tables -A INPUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
ip6tables -A INPUT -i lo -j ACCEPT
ip6tables -A INPUT -i wg0 -j ACCEPT
ip6tables -A INPUT -p icmpv6 -j ACCEPT
ip6tables -A OUTPUT -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
ip6tables -A OUTPUT -o lo -j ACCEPT
ip6tables -A OUTPUT -o wg0 -j ACCEPT
ip6tables -A OUTPUT -p icmpv6 -j ACCEPT

/vpn/port-forward.sh

while true; do
    sleep 3600
done
