#!/bin/sh
# OpenWrt package installation: apk feed mirror, wpad-mbedtls (802.11r/k/v),
# AdGuard Home, momo and NetBird. All operations are idempotent.
set -eu

changed=0
upstream="https://downloads.openwrt.org"

# --- apk feed mirror ----------------------------------------------------------
if [ -n "${OWRT_PACKAGE_MIRROR:-}" ] && [ -f /etc/apk/repositories.d/distfeeds.list ]; then
    if grep -q "$upstream" /etc/apk/repositories.d/distfeeds.list 2>/dev/null; then
        sed -i "s|$upstream|$OWRT_PACKAGE_MIRROR|g" /etc/apk/repositories.d/distfeeds.list
        changed=1
    fi
fi

apk update

# --- wpad-mbedtls (full 802.11r/k/v) -----------------------------------------
if [ "${OWRT_INSTALL_WPAD:-true}" = "true" ]; then
    if apk list --installed 2>/dev/null | grep -q '^wpad-basic-mbedtls'; then
        apk del wpad-basic-mbedtls
        changed=1
    fi
    apk list --installed 2>/dev/null | grep -q '^wpad-mbedtls' || changed=1
    apk add wpad-mbedtls
fi

# --- AdGuard Home -------------------------------------------------------------
if [ "${OWRT_INSTALL_ADGUARDHOME:-true}" = "true" ]; then
    apk list --installed 2>/dev/null | grep -q '^adguardhome' || { apk add adguardhome; changed=1; }
    service adguardhome enable 2>/dev/null || true
    service adguardhome start 2>/dev/null || true
fi

# --- momo (OpenClash-style proxy manager) ------------------------------------
if [ "${OWRT_INSTALL_MOMO:-true}" = "true" ]; then
    if ! apk list --installed 2>/dev/null | grep -q '^luci-app-momo'; then
        wget -O - https://github.com/nikkinikki-org/OpenWrt-momo/raw/refs/heads/main/feed.sh | ash
        apk add momo luci-app-momo luci-i18n-momo-zh-cn
        changed=1
    fi
fi

# --- NetBird -----------------------------------------------------------------
if [ "${OWRT_INSTALL_NETBIRD:-true}" = "true" ]; then
    apk list --installed 2>/dev/null | grep -q '^netbird' || changed=1
    apk add netbird
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
