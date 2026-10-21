#!/bin/sh
set -eu

[ "${OWRT_DAEDE_ENABLED:-false}" = "true" ] || { echo "__OK__"; exit 0; }

core="${OWRT_DAEDE_CORE:-daed}"
url="${OWRT_DAEDE_INSTALL_URL:-https://raw.githubusercontent.com/kenzok8/openwrt-daede/refs/heads/main/scripts/install.sh}"

core_installed() {
    case "$core" in
        dae)  [ -x /usr/bin/dae ] ;;
        both) [ -x /usr/bin/dae ] && [ -x /usr/bin/daed ] ;;
        *)    [ -x /usr/bin/daed ] ;;
    esac
}

if core_installed && [ "${OWRT_DAEDE_REINSTALL:-false}" != "true" ]; then
    echo "daede core '$core' already installed; skipping (set daede_reinstall: true to upgrade)."
    echo "__OK__"
    exit 0
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT

if command -v wget >/dev/null 2>&1; then
    wget -qO "$tmp" "$url"
elif command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$tmp"
else
    echo "ERROR: neither wget nor curl is available to fetch the daede installer." >&2
    exit 1
fi

DAEDE_CORE="$core" ash "$tmp"

core_installed || { echo "ERROR: daede installer finished but the '$core' core is missing." >&2; exit 1; }

echo "__CHANGED__"
