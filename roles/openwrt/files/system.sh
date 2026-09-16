#!/bin/sh
# OpenWrt system configuration: hostname, timezone, NTP sync, dropbear and the
# LuCI dark theme. Idempotent: only commits + restarts when something differs.
set -eu

for c in system dropbear luci; do
    [ -f "/etc/config/$c.orig" ] || cp -p "/etc/config/$c" "/etc/config/$c.orig"
done

before="$( { uci export system; uci export dropbear; uci export luci; } 2>/dev/null | md5sum)"

# --- Hostname + timezone ------------------------------------------------------
uci -q get system.@system[0] >/dev/null 2>&1 || uci add system system
uci set "system.@system[0].hostname=$OWRT_HOSTNAME"
uci set "system.@system[0].zonename=$OWRT_TIMEZONE"
uci set "system.@system[0].timezone=$OWRT_TIMEZONE_CODE"

# --- dropbear (key-only, LAN interface) --------------------------------------
for section in $(uci show dropbear | cut -d= -f1 | cut -d. -f2); do
    uci -q delete "dropbear.$section"
done
uci set dropbear.main=dropbear
uci set dropbear.main.PasswordAuth='off'
uci set dropbear.main.RootPasswordAuth='off'
uci set dropbear.main.Port='22'
uci set dropbear.main.Interface='lan'

# --- LuCI theme --------------------------------------------------------------
uci set luci.main=core
uci set luci.main.mediaurlbase="${OWRT_LUCI_MEDIAURLBASE:-/luci-static/bootstrap-dark}"

after="$( { uci export system; uci export dropbear; uci export luci; } 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit system
    uci commit dropbear
    uci commit luci
    service system restart 2>/dev/null || true
    service dropbear reload 2>/dev/null || true
    changed=1
else
    uci revert system 2>/dev/null || true
    uci revert dropbear 2>/dev/null || true
    uci revert luci 2>/dev/null || true
    changed=0
fi

# --- Synchronize system time (first reachable server) -------------------------
service sysntpd stop 2>/dev/null || true
synced=0
for server in $OWRT_NTP_SERVERS; do
    if command -v ntpd >/dev/null 2>&1; then
        if timeout 10 ntpd -q -n -p "$server" >/dev/null 2>&1; then
            echo "Time synchronized with $server."
            synced=1
            break
        fi
    fi
done
[ "$synced" = "1" ] || echo "WARNING: time synchronization failed on all NTP servers." >&2
service sysntpd start 2>/dev/null || true

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
