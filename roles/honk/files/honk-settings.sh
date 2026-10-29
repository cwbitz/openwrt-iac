#!/bin/sh
set -u
trap '' HUP

fragment=/etc/honk/managed.d/ui.dae
err_file=/tmp/.honk-settings.err
want="${OWRT_HONK_RECORD_FLOWS:-true}"

fail() {
    echo "ERROR: $*" >&2
    printf '%s\n' "$*" > "$err_file" 2>/dev/null || true
    exit 1
}

running() {
    ubus call service list '{"name":"honk"}' 2>/dev/null \
        | jsonfilter -q -e '@.honk.instances[*].running' 2>/dev/null \
        | grep -q true
}

flows_mode() {
    printf '%s' "$1" | sed 's/.*"recording"://' \
        | grep -o '"flows":{[^}]*}' | head -n 1 \
        | sed -n 's/.*"mode":"\([^"]*\)".*/\1/p'
}

rm -f "$err_file"
running || { echo "__OK__"; exit 0; }
[ -f "$fragment" ] || { echo "__OK__"; exit 0; }

addr="$(sed -n "s/.*listen: '\(.*\)'.*/\1/p" "$fragment" | head -n 1)"
[ -n "$addr" ] || fail "cannot read the native API listen address from $fragment."
host="${addr%:*}"
port="${addr##*:}"
token="$(sed -n "s/.*secret: '\(.*\)'.*/\1/p" "$fragment" | head -n 1)"
mode=on
[ "$want" = "true" ] || mode=auto

settings() {
    if [ -n "$token" ]; then
        wget -qO- --timeout=5 --header="Authorization: Bearer $token" "http://$addr/api/v1/runtime/settings"
    else
        wget -qO- --timeout=5 "http://$addr/api/v1/runtime/settings"
    fi
}

current="$(settings 2>/dev/null)" || fail "cannot read the honk runtime settings from $addr; check the native API."
[ "$(flows_mode "$current")" = "$mode" ] && { echo "__OK__"; exit 0; }

body="{\"record_flows\":\"$mode\"}"
if [ -n "$token" ]; then
    response="$( { printf 'PATCH /api/v1/runtime/settings HTTP/1.0\r\nHost: %s\r\nAuthorization: Bearer %s\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' "$addr" "$token" "${#body}" "$body"; sleep 2; } | nc "$host" "$port" )"
else
    response="$( { printf 'PATCH /api/v1/runtime/settings HTTP/1.0\r\nHost: %s\r\nContent-Type: application/json\r\nContent-Length: %s\r\nConnection: close\r\n\r\n%s' "$addr" "${#body}" "$body"; sleep 2; } | nc "$host" "$port" )"
fi
case "$response" in
    "HTTP/1."*" 200 "*) ;;
    *) fail "honk rejected record_flows=$mode on $addr; check 'logread -e honk'." ;;
esac

[ "$(flows_mode "$response")" = "$mode" ] || fail "honk accepted the request but still reports a different flow-recording mode."
echo "__CHANGED__"
