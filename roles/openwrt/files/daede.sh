#!/bin/sh
# daede (dae/daed eBPF proxy + luci-app-daede) slice. The stack is NOT served by
# the apk feeds, so it is installed with the upstream one-liner instead of
# openwrt_extra_packages (see docs/services.md):
#   wget -O - <install_url> | ash
# The installer resolves the arch-specific packages, downloads them locally and
# verifies their checksums. Idempotent: skipped once the requested core binary
# exists, unless OWRT_DAEDE_REINSTALL=true forces an upgrade/reinstall.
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

# Fetch the upstream installer (wget per the canonical one-liner, curl as a
# fallback) and run it with ash. DAEDE_CORE is exported so the installer picks
# the requested backend.
if command -v wget >/dev/null 2>&1; then
    wget -qO "$tmp" "$url"
elif command -v curl >/dev/null 2>&1; then
    curl -fsSL "$url" -o "$tmp"
else
    echo "ERROR: neither wget nor curl is available to fetch the daede installer." >&2
    exit 1
fi

DAEDE_CORE="$core" ash "$tmp"

# The installer can exit 0 yet skip the core on a dependency hiccup; verify.
core_installed || { echo "ERROR: daede installer finished but the '$core' core is missing." >&2; exit 1; }

echo "__CHANGED__"
