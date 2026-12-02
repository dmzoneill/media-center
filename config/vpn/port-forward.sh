#!/bin/bash
# Punch holes in the VPN firewall for AirVPN forwards and published apps.
# Safe to run more than once. Also sourced from .firewall_cust at startup.

ipt() {
    if [ -x /sbin/iptables-nft ]; then
        /sbin/iptables-nft "$@"
    else
        iptables "$@"
    fi
}

allow() {
    local proto="$1" port="$2"
    ipt -C INPUT -p "$proto" --dport "$port" -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT 2>/dev/null \
        || ipt -A INPUT -p "$proto" --dport "$port" -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT
}

allow tcp 25403
allow udp 25403
allow tcp 25407
allow tcp 25749
allow tcp 42232

# Trackers hand back our own VPN exit IP on the forwarded listen port.
# AirVPN does not hairpin that, so libtorrent burns half-open slots on itself.
block_hairpin() {
    local port="$1"
    local pub
    pub=$(curl -4 -fsS --max-time 8 https://ifconfig.me 2>/dev/null || true)
    case "$pub" in
        *.*.*.*) ;;
        *) return 0 ;;
    esac
    for proto in tcp udp; do
        ipt -C OUTPUT -o wg0 -d "$pub" -p "$proto" --dport "$port" -j REJECT --reject-with icmp-port-unreachable 2>/dev/null \
            || ipt -I OUTPUT -o wg0 -d "$pub" -p "$proto" --dport "$port" -j REJECT --reject-with icmp-port-unreachable
    done
}

block_hairpin 25403
