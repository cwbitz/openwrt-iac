#!/bin/sh
set -eu

guard=/usr/sbin/honk-nfqueue-guard
init=/etc/init.d/honk-nfqueue-guard
changed=0

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

command -v base64 >/dev/null 2>&1 || fail "base64 is missing on the device."
[ -n "${OWRT_NFQUEUE_GUARD_B64:-}" ] || fail "the guard payload was not passed."
[ -n "${OWRT_NFQUEUE_INIT_B64:-}" ] || fail "the init payload was not passed."

write_file() {
    dest="$1"
    mode="$2"
    payload="$3"
    tmp="$(mktemp)"
    printf '%s' "$payload" | base64 -d > "$tmp"
    [ -s "$tmp" ] || { rm -f "$tmp"; fail "the decoded payload for $dest is empty."; }
    if [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then
        rm -f "$tmp"
        return 0
    fi
    mkdir -p "$(dirname "$dest")"
    cp "$tmp" "$dest"
    chmod "$mode" "$dest"
    rm -f "$tmp"
    changed=1
}

write_file "$guard" 0755 "$OWRT_NFQUEUE_GUARD_B64"
write_file "$init" 0755 "$OWRT_NFQUEUE_INIT_B64"

/etc/init.d/honk-nfqueue-guard enable >/dev/null 2>&1 || true
if [ "$changed" = "1" ]; then
    /etc/init.d/honk-nfqueue-guard restart >/dev/null 2>&1 \
        || /etc/init.d/honk-nfqueue-guard start >/dev/null 2>&1 || true
else
    ubus call service list '{"name":"honk-nfqueue-guard"}' 2>/dev/null \
        | grep -q '"running": *true' \
        || /etc/init.d/honk-nfqueue-guard start >/dev/null 2>&1 || true
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
