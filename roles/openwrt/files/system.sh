#!/bin/sh
# OpenWrt system configuration: hostname, timezone, NTP sync, dropbear and the
# LuCI dark theme. Idempotent. Dropbear management is OPT-IN (OWRT_MANAGE_DROPBEAR)
# because restarting the SSH server can drop the connection running this script;
# when enabled, the service restart is deferred to a playbook handler.
set -eu

manage_dropbear="${OWRT_MANAGE_DROPBEAR:-true}"

for c in system dropbear luci; do
    [ -f "/etc/config/$c.orig" ] || cp -p "/etc/config/$c" "/etc/config/$c.orig"
done

sys_before="$( { uci export system; uci export luci; } 2>/dev/null | md5sum)"
db_before=""
[ "$manage_dropbear" = "true" ] && db_before="$(uci export dropbear 2>/dev/null | md5sum)"

# --- Hostname + timezone ------------------------------------------------------
uci -q get system.@system[0] >/dev/null 2>&1 || uci add system system
uci set "system.@system[0].hostname=$OWRT_HOSTNAME"
uci set "system.@system[0].zonename=$OWRT_TIMEZONE"
uci set "system.@system[0].timezone=$OWRT_TIMEZONE_CODE"

# --- LuCI theme --------------------------------------------------------------
uci set luci.main=core
uci set luci.main.mediaurlbase="${OWRT_LUCI_MEDIAURLBASE:-/luci-static/bootstrap-dark}"

# --- dropbear (LAN interface; password auth optional) -------------------------
if [ "$manage_dropbear" = "true" ]; then
    for section in $(uci show dropbear | cut -d= -f1 | cut -d. -f2); do
        uci -q delete "dropbear.$section"
    done
    uci set dropbear.main=dropbear
    uci set dropbear.main.Port='22'
    uci set dropbear.main.Interface='lan'
    if [ "${OWRT_PASSWORD_AUTH:-false}" = "true" ]; then
        uci set dropbear.main.PasswordAuth='on'
        uci set dropbear.main.RootPasswordAuth='on'
    else
        uci set dropbear.main.PasswordAuth='off'
        uci set dropbear.main.RootPasswordAuth='off'
    fi
fi

sys_after="$( { uci export system; uci export luci; } 2>/dev/null | md5sum)"

changed=0
db_changed=0
if [ "$sys_before" != "$sys_after" ]; then
    uci commit system
    uci commit luci
    service system restart 2>/dev/null || true
    changed=1
else
    uci revert system 2>/dev/null || true
    uci revert luci 2>/dev/null || true
fi

if [ "$manage_dropbear" = "true" ]; then
    db_after="$(uci export dropbear 2>/dev/null | md5sum)"
    if [ "$db_before" != "$db_after" ]; then
        uci commit dropbear
        changed=1
        db_changed=1
    else
        uci revert dropbear 2>/dev/null || true
    fi
fi

# --- Root authorized key (read per connection; no dropbear restart needed) ----
if [ -n "${OWRT_ROOT_SSH_PUBKEY:-}" ]; then
    auth=/etc/dropbear/authorized_keys
    mkdir -p /etc/dropbear
    touch "$auth"
    if ! grep -qxF "$OWRT_ROOT_SSH_PUBKEY" "$auth" 2>/dev/null; then
        printf '%s\n' "$OWRT_ROOT_SSH_PUBKEY" >> "$auth"
        changed=1
    fi
    chmod 600 "$auth"
fi

# --- Register the router's own name in /etc/hosts -----------------------------
# dnsmasq's add_local_fqdn does not reliably publish the router name for
# per-instance dnsmasq configs, so manage a static /etc/hosts entry here
# (marked `openwrt-iac`). With dnsmasq `expand-hosts`, this makes <hostname>
# resolve as well as its zone FQDN (<hostname>.<zone>.<domain_suffix>).
if [ -n "${OWRT_LAN_IP:-}" ]; then
    tmp_hosts="$(mktemp)"
    grep -v 'openwrt-iac' /etc/hosts > "$tmp_hosts" 2>/dev/null || true
    printf '%s\t%s\t# openwrt-iac\n' "$OWRT_LAN_IP" "$OWRT_HOSTNAME" >> "$tmp_hosts"
    if ! cmp -s "$tmp_hosts" /etc/hosts; then
        cat "$tmp_hosts" > /etc/hosts
        changed=1
    fi
    rm -f "$tmp_hosts"
fi

# --- Synchronize system time (first reachable server) -------------------------
if command -v ntpd >/dev/null 2>&1; then
    service sysntpd stop 2>/dev/null || true
    synced=0
    for server in $OWRT_NTP_SERVERS; do
        if ntpd -q -n -N -p "$server" >/dev/null 2>&1; then
            echo "Time synchronized with $server."
            synced=1
            break
        fi
    done
    [ "$synced" = "1" ] || echo "WARNING: NTP step failed on all servers; sysntpd will keep syncing." >&2
    service sysntpd start 2>/dev/null || true
else
    service sysntpd restart 2>/dev/null || true
fi

echo "DROPBEAR_CHANGED=$db_changed"
if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
