#!/bin/sh
# Device-side dead-man switch for a management-path network change.
#
# Usage: network-guard.sh <seconds> [backup]
#
# It restores <backup> (default /root/network.pre-apply) and restarts the
# network unless /tmp/network-guard-keep exists when the timer expires. The
# control node creates that file only after it confirmed the device is still
# reachable, so an unreachable or failed run heals itself.
set -u

delay="${1:-600}"
backup="${2:-/root/network.pre-apply}"

sleep "$delay"

if [ -f /tmp/network-guard-keep ]; then
    rm -f /tmp/network-guard-keep /tmp/network-guard.log /usr/lib/openwrt-iac/network-guard.sh
    exit 0
fi

if [ -f "$backup" ]; then
    cp "$backup" /etc/config/network
    /etc/init.d/network restart >/dev/null 2>&1
    logger -t network-guard "restored $backup after $delay s without confirmation"
else
    logger -t network-guard "no backup at $backup; nothing to restore"
fi
