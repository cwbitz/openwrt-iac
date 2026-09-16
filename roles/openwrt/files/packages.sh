#!/bin/sh
# OpenWrt package installation: apk feed mirror, AdGuard Home and an arbitrary
# extra-package list. dnsmasq-full and wpad-mbedtls must already be baked into
# the firmware (they conflict with the stock dnsmasq / wpad-basic-mbedtls and a
# runtime swap can break DNS/Wi-Fi), so they are only verified here.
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

# --- apk feed mirror ----------------------------------------------------------
if [ -n "${OWRT_PACKAGE_MIRROR:-}" ] && [ -f /etc/apk/repositories.d/distfeeds.list ]; then
    if grep -q "$upstream" /etc/apk/repositories.d/distfeeds.list 2>/dev/null; then
        sed -i "s|$upstream|$OWRT_PACKAGE_MIRROR|g" /etc/apk/repositories.d/distfeeds.list
        changed=1
    fi
fi

apk update

# --- Verify packages that must come from the firmware -------------------------
if [ "${OWRT_REQUIRE_DNSMASQ_FULL:-true}" = "true" ] && ! pkg_installed dnsmasq-full; then
    echo "ERROR: dnsmasq-full is required in the firmware image (build with -dnsmasq +dnsmasq-full)." >&2
    exit 1
fi
if [ "${OWRT_REQUIRE_WPAD_MBEDTLS:-true}" = "true" ] && ! pkg_installed wpad-mbedtls; then
    echo "ERROR: wpad-mbedtls is required in the firmware image (build with -wpad-basic-mbedtls +wpad-mbedtls)." >&2
    exit 1
fi

# --- AdGuard Home -------------------------------------------------------------
if [ "${OWRT_INSTALL_ADGUARDHOME:-true}" = "true" ]; then
    ensure_pkg adguardhome
    service adguardhome enable 2>/dev/null || true
    service adguardhome start 2>/dev/null || true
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
