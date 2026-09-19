#!/bin/sh
# OpenWrt package installation: apk feed mirror, AdGuard Home, Attended
# Sysupgrade (ASU), a VM guest agent (only when running in a VM) and an
# arbitrary extra-package list. Which dnsmasq/wpad variant the firmware ships
# is the operator's ImageBuilder choice; the role probes capabilities where it
# needs them (see wireless.sh) instead of hard-requiring a package.
set -eu

changed=0
upstream="https://downloads.openwrt.org"

pkg_installed() {
    apk list --installed 2>/dev/null | grep -q "^$1-"
}

ensure_pkg() {
    pkg_installed "$1" && return 0
    apk add "$1"
    changed=1
}

is_virtual_machine() {
    grep -qw hypervisor /proc/cpuinfo 2>/dev/null && return 0
    [ -n "$(ls -A /sys/bus/virtio/devices 2>/dev/null)" ] && return 0
    [ -n "$(ls -A /dev/virtio-ports 2>/dev/null)" ] && return 0
    for f in /sys/class/dmi/id/sys_vendor /sys/class/dmi/id/product_name \
             /sys/class/dmi/id/board_vendor /sys/class/dmi/id/chassis_vendor; do
        [ -f "$f" ] || continue
        if grep -qiE 'qemu|kvm|vmware|virtualbox|innotek|oracle|xen|bhyve|bochs|parallels|microsoft corporation|amazon ec2|google compute|alibaba cloud' "$f"; then
            return 0
        fi
    done
    return 1
}

# --- apk feed mirror ----------------------------------------------------------
if [ -n "${OWRT_PACKAGE_MIRROR:-}" ] && [ -f /etc/apk/repositories.d/distfeeds.list ]; then
    if grep -q "$upstream" /etc/apk/repositories.d/distfeeds.list 2>/dev/null; then
        sed -i "s|$upstream|$OWRT_PACKAGE_MIRROR|g" /etc/apk/repositories.d/distfeeds.list
        changed=1
    fi
fi

apk update

# --- AdGuard Home (installed here; configured by the adguardhome slice) -------
if [ "${OWRT_ADGUARDHOME_ENABLED:-false}" = "true" ]; then
    ensure_pkg adguardhome
    ensure_pkg luci-app-adguardhome
    service adguardhome enable 2>/dev/null || true
fi

# --- openNDS captive portal (installed here; configured by the opennds slice) --
# openNDS itself is in the apk feed; the local PHP FAS additionally needs a web
# server with php-cgi (there is no uhttpd PHP module), sha256sum is a hard
# runtime requirement.
if [ "${OWRT_OPENNDS_ENABLED:-false}" = "true" ]; then
    ensure_pkg opennds
    ensure_pkg coreutils-sha256sum
    if [ "${OWRT_OPENNDS_FAS_MODE:-local}" = "local" ]; then
        ensure_pkg lighttpd
        ensure_pkg lighttpd-mod-cgi
        ensure_pkg php8-cgi
        ensure_pkg php8-mod-openssl
    fi
fi

# --- Attended Sysupgrade (ASU) web UI + enable the auto upgrade check ---------
if [ "${OWRT_INSTALL_ATTENDEDSYSUPGRADE:-true}" = "true" ]; then
    ensure_pkg luci-app-attendedsysupgrade
    asu_before="$(uci export attendedsysupgrade 2>/dev/null | md5sum)"
    uci -q get attendedsysupgrade.client >/dev/null 2>&1 || uci set attendedsysupgrade.client=client
    uci set attendedsysupgrade.client.auto_search='1'
    uci set attendedsysupgrade.client.advanced_mode='1'
    uci set attendedsysupgrade.client.upgrade_packages='1'
    asu_after="$(uci export attendedsysupgrade 2>/dev/null | md5sum)"
    if [ "$asu_before" != "$asu_after" ]; then
        uci commit attendedsysupgrade
        changed=1
    else
        uci revert attendedsysupgrade 2>/dev/null || true
    fi
fi

# --- Guest agent (auto-detected: installed only when running in a VM) ---------
if is_virtual_machine; then
    ensure_pkg qemu-ga
    for svc in qemu-ga qemu-guest-agent; do
        if [ -x "/etc/init.d/$svc" ]; then
            service "$svc" enable 2>/dev/null || true
            service "$svc" start 2>/dev/null || true
            break
        fi
    done
fi

# --- extra packages -----------------------------------------------------------
for p in ${OWRT_EXTRA_PACKAGES:-}; do
    ensure_pkg "$p"
done

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
