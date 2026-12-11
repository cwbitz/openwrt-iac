#!/bin/sh
set -u

interface="${1:-br-lan.10}"
address="${2:-}"
old_ifindex="${3:-}"

tries=0
while [ "$tries" -lt 20 ]; do
    new_ifindex=$(cat "/sys/class/net/$interface/ifindex" 2>/dev/null || true)
    if [ -n "$new_ifindex" ] \
        && { [ -z "$old_ifindex" ] || [ "$new_ifindex" != "$old_ifindex" ]; } \
        && ip -4 addr show "$interface" 2>/dev/null | grep -q "inet $address/"; then
        break
    fi
    tries=$((tries + 1))
    sleep 1
done

/etc/init.d/dropbear restart >/dev/null 2>&1
