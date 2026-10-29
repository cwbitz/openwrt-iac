#!/bin/sh
set -eu

url="${OWRT_HONK_SUBSCRIPTION_URL:-}"
dir=/etc/honk/managed.d
fragment="$dir/subscription.dae"
err_file=/tmp/.honk-subscription.err

[ -n "$url" ] || { echo "__OK__"; exit 0; }
rm -f "$err_file"

fail() {
    echo "ERROR: $*" >&2
    printf '%s\n' "$*" > "$err_file" 2>/dev/null || true
    exit 1
}

case "$url" in
    http://*|https://*) ;;
    *) fail "vault_honk_subscription_url must be an http(s) URL." ;;
esac
case "$url" in
    *"'"*) fail "vault_honk_subscription_url must not contain a single quote." ;;
esac

content="subscription {
    sub-store: '$url' {
        ua: 'clash.meta/1.19.30'
        interval: 86400s
        cache: true
        route: direct
    }
}"

mkdir -p "$dir"
if [ -f "$fragment" ] && [ "$(cat "$fragment")" = "$content" ]; then
    echo "__OK__"
    exit 0
fi

printf '%s\n' "$content" > "$fragment"
chmod 0600 "$fragment"
echo "__CHANGED__"
