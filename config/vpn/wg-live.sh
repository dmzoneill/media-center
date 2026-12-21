#!/bin/sh
# Apply WireGuard inside the already-running vpn network namespace.
# OpenVPN stays up so `sh /vpn/wg-live.sh down` can fall back without
# recreating containers. IPv6 is left on tun0.
set -u

CONF=/vpn/wg_confs/wg0.conf
GW=$(ip -4 route show default dev eth0 | awk '{print $3; exit}')

endpoint_ip() {
    wg show wg0 endpoints 2>/dev/null | awk '{print $2}' | awk -F: '{print $1}' | head -n 1
}

allow_udp() {
    iptables -C OUTPUT -p udp -d "$1" --dport 1637 -j ACCEPT 2>/dev/null \
        || iptables -I OUTPUT 1 -p udp -d "$1" --dport 1637 -j ACCEPT
}

down() {
    ip rule del priority 110 2>/dev/null || true
    ip rule del priority 100 2>/dev/null || true
    ip route flush table 51820 2>/dev/null || true
    ip link del wg0 2>/dev/null || true
    iptables -D OUTPUT -o wg0 -j ACCEPT 2>/dev/null || true
    ip6tables -D OUTPUT -o wg0 -j ACCEPT 2>/dev/null || true
    if [ -f /etc/resolv.conf-tun0.sv ]; then
        cat /etc/resolv.conf-tun0.sv > /etc/resolv.conf || true
    fi
    echo ROLLED_BACK
}

if [ "${1:-up}" = "down" ]; then
    down
    exit 0
fi

fail() {
    echo "FAIL: $1" >&2
    down
    exit 1
}

[ -n "$GW" ] || fail "no eth0 gateway"

iptables -C OUTPUT -o wg0 -j ACCEPT 2>/dev/null || iptables -I OUTPUT 1 -o wg0 -j ACCEPT || fail "iptables wg"
ip6tables -C OUTPUT -o wg0 -j ACCEPT 2>/dev/null || ip6tables -I OUTPUT 1 -o wg0 -j ACCEPT || fail "ip6tables wg"

if ! ip link show wg0 >/dev/null 2>&1; then
    wg-quick strip "$CONF" > /tmp/wg0.strip || fail "strip"
    ip link add wg0 type wireguard || fail "link add"
    wg setconf wg0 /tmp/wg0.strip || fail "setconf"
    rm -f /tmp/wg0.strip
    ip addr replace 10.169.0.202/32 dev wg0 || fail "addr4"
    ip addr replace fd7d:76ee:e68f:a993:6a95:ac8d:adbb:58dd/128 dev wg0 || fail "addr6"
    ip link set mtu 1320 up dev wg0 || fail "link up"
fi

EP=$(endpoint_ip)
[ -n "$EP" ] || fail "no endpoint"
ip route replace "$EP/32" via "$GW" dev eth0 || fail "endpoint route"
allow_udp "$EP" || fail "allow endpoint"

ip route replace "$EP/32" via "$GW" dev eth0 table 51820
ip route replace 192.168.0.0/24 via "$GW" dev eth0 table 51820
ip route replace 192.168.1.0/24 via "$GW" dev eth0 table 51820
ip route replace 10.89.0.0/24 dev eth0 table 51820
ip route replace default dev wg0 table 51820
ip rule del priority 100 2>/dev/null || true
ip rule del priority 110 2>/dev/null || true
ip rule add priority 100 from 10.89.0.4 table 10 || fail "rule bridge"
ip rule add priority 110 table 51820 || fail "rule wg"

printf 'nameserver 10.128.0.1\nnameserver 10.19.192.1\n' > /etc/resolv.conf || true

echo "EP=$EP"
echo "GET=$(ip route get 1.1.1.1)"
if ! curl -4 --max-time 15 -o /dev/null -sS http://1.1.1.1; then
    fail "curl v4"
fi
echo CURL4_OK
echo "WG=$(ip -br addr show wg0)"
echo DONE
