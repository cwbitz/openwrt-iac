#!/bin/sh
set -eu

dest=/etc/honk/config.dae
stamp=/etc/honk/.config.dae.pkg
err_file=/tmp/.honk-seed.err
b64="${OWRT_HONK_CONFIG_B64:-}"

fail() {
    echo "ERROR: $*" >&2
    printf '%s\n' "$*" > "$err_file" 2>/dev/null || true
    exit 1
}

rm -f "$err_file"
[ -n "$b64" ] || fail "no configuration payload was passed (OWRT_HONK_CONFIG_B64 is empty)."
command -v base64 >/dev/null 2>&1 || fail "base64 is missing on the device; cannot decode the configuration."

if [ -f "$dest" ]; then
    if [ -f "$stamp" ] \
       && [ "$(md5sum "$dest" | cut -d' ' -f1)" = "$(cat "$stamp")" ]; then
        :
    else
        echo "__OK__"
        exit 0
    fi
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
printf '%s' "$b64" | base64 -d > "$tmp"
[ -s "$tmp" ] || fail "the decoded configuration is empty; check the per-host config.dae."
mkdir -p /etc/honk
cp "$tmp" "$dest"
chmod 0600 "$dest"
rm -f "$stamp"

if [ "$(uci -q get honk.config.enabled 2>/dev/null || true)" = "1" ]; then
    /etc/init.d/honk reload >/dev/null 2>&1 || true
fi

echo "__CHANGED__"
