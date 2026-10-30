#!/bin/sh
set -eu

sysd=/etc/honk/system.dae
cfg=/etc/honk/config.dae

# The kenzok package keeps the LuCI listener settings in system.dae while the
# operator owns config.dae; keep the duplicate in sync and use password auth.
[ -f "$sysd" ] || { echo "__OK__"; exit 0; }
listen=$(sed -n "s/^[[:space:]]*listen:[[:space:]]*'\([^']*\)'.*/\1/p" "$cfg" | head -1)
[ -n "$listen" ] || { echo "__OK__"; exit 0; }

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
awk -v l="$listen" '
    /^[[:space:]]*listen:/ { print "        listen: \047" l "\047"; next }
    /^[[:space:]]*password_auth:/ { print "        password_auth: true"; next }
    /^[[:space:]]*secret:/ { next }
    /^[[:space:]]*allow_anonymous_loopback:/ { next }
    { print }
' "$sysd" > "$tmp"

if cmp -s "$tmp" "$sysd"; then
    chmod 0600 "$sysd"
    echo "__OK__"
else
    chmod 0600 "$tmp"
    mv "$tmp" "$sysd"
    echo "__CHANGED__"
fi
