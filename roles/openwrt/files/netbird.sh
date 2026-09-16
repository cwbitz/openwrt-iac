#!/bin/sh
# OpenWrt NetBird setup: pin the host resolver to the LAN dnsmasq instance,
# create the wt0 interface in UCI, then register/connect the node using the
# setup key from the vault. Idempotent.
set -eu

[ "${OWRT_INSTALL_NETBIRD:-true}" = "true" ] || { echo "__OK__"; exit 0; }
[ -n "${OWRT_NETBIRD_SETUP_KEY:-}" ] || { echo "ERROR: netbird_setup_key is empty." >&2; exit 1; }

changed=0

# --- Resolver: use the LAN dnsmasq instance ----------------------------------
desired="search lan
nameserver ${OWRT_LAN_IP}"
current="$(cat /etc/resolv.conf 2>/dev/null || true)"
if [ "$desired" != "$current" ]; then
    printf '%s\n' "$desired" > /etc/resolv.conf
    changed=1
fi

# --- NetBird UCI interface ----------------------------------------------------
before="$(uci export network 2>/dev/null | md5sum)"
uci -q get network.netbird >/dev/null 2>&1 || uci set network.netbird=interface
uci set network.netbird.device='wt0'
uci set network.netbird.proto='none'
after="$(uci export network 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit network
    service network restart
    changed=1
else
    uci revert network 2>/dev/null || true
fi

# --- Service + registration ---------------------------------------------------
service netbird enable 2>/dev/null || true
if netbird status 2>/dev/null | grep -qi 'Management: Connected'; then
    echo "NetBird already connected."
else
    netbird up --setup-key "$OWRT_NETBIRD_SETUP_KEY" \
        --management-url "${OWRT_NETBIRD_MGMT_URL:-https://api.netbird.io:443}"
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
