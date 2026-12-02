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
