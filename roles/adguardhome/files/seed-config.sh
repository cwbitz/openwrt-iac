#!/bin/sh
set -eu

dest=/etc/adguardhome/adguardhome.yaml
err_file=/tmp/.adguardhome-seed.err
b64="${OWRT_AGH_CONFIG_B64:-}"

fail() {
    echo "ERROR: $*" >&2
    printf '%s\n' "$*" > "$err_file" 2>/dev/null || true
    exit 1
}

running() {
    pidof AdGuardHome >/dev/null 2>&1
}

rm -f "$err_file"
[ -n "$b64" ] || fail "no configuration payload was passed (OWRT_AGH_CONFIG_B64 is empty)."
command -v base64 >/dev/null 2>&1 || fail "base64 is missing on the device; cannot decode the configuration."

if [ -f "$dest" ]; then
    echo "__OK__"
    exit 0
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
printf '%s' "$b64" | base64 -d > "$tmp"
[ -s "$tmp" ] || fail "the decoded configuration is empty; check the per-host AdGuardHome.yaml."
mkdir -p /etc/adguardhome
cp "$tmp" "$dest"
chmod 0600 "$dest"

if [ -x /etc/init.d/adguardhome ]; then
    /etc/init.d/adguardhome restart >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 10 ] && ! running; do
        sleep 1
        i=$((i + 1))
    done
    running || fail "AdGuard Home did not start with the seeded configuration; check 'logread -e AdGuardHome'."
fi

echo "__CHANGED__"
