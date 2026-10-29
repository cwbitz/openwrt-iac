#!/bin/sh
set -eu

config_file=/etc/honk/config.dae
ui_dir=/etc/honk/managed.d
ui_file="$ui_dir/ui.dae"
include_line="include { 'managed.d/ui.dae' }"
err_file=/tmp/.honk-ui.err
ui="${OWRT_HONK_UI_IFACE:-}"
secret="${OWRT_HONK_UI_SECRET:-}"
config_write="${OWRT_HONK_UI_CONFIG_WRITE:-true}"
changed=0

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

restart_honk() {
    [ -x /etc/init.d/honk ] || fail "/etc/init.d/honk is missing; install honk first."
    /etc/init.d/honk restart >/dev/null 2>&1 || true
    i=0
    while [ "$i" -lt 10 ] && ! running; do
        sleep 1
        i=$((i + 1))
    done
    running || fail "honk did not start after the Doona UI change; check 'logread -e honk' (a rejected config.dae is the usual cause)."
}

has_include() {
    grep -qxF "$include_line" "$config_file"
}

rm -f "$err_file"
[ -f "$config_file" ] || fail "$config_file is missing; install honk first."

if [ -n "$ui" ]; then
    [ -n "$secret" ] \
        || fail "honk_ui_listen_interface is '$ui' but no Doona UI secret was generated; enable honk in the inventory and re-run the secrets slice."
    case "$secret" in
        *[!A-Za-z0-9]*) fail "the generated Doona UI secret contains characters the native API rejects." ;;
    esac
    [ "${#secret}" -ge 16 ] || fail "the generated Doona UI secret is shorter than 16 bytes."

    ipaddr="$(uci -q get "network.$ui.ipaddr" || true)"
    if [ -z "$ipaddr" ]; then
        dev="$(uci -q get "network.$ui.device" || true)"
        [ -n "$dev" ] || dev="$(uci -q get "network.$ui.ifname" || true)"
        [ -n "$dev" ] || fail "interface '$ui' has neither 'ipaddr' nor a device in /etc/config/network."
        ipaddr="$(ip -4 -o addr show dev "$dev" 2>/dev/null | awk '{print $4; exit}')"
    fi
    ipaddr="${ipaddr%%/*}"
    case "$ipaddr" in
        ''|*[!0-9.]*) fail "interface '$ui' has no IPv4 address (got '$ipaddr')." ;;
    esac

    new_content="experimental {
    native_api {
        enabled: true
        listen: '$ipaddr:9527'
        secret: '$secret'
        allow_anonymous_loopback: false
        config_write: $config_write
        ui: 'embedded'
    }
}"
else
    new_content="experimental {
    native_api {
        enabled: true
        listen: '127.0.0.1:9527'
        allow_anonymous_loopback: true
        ui: 'embedded'
    }
}"
fi

if [ -f "$ui_file" ] && [ "$(cat "$ui_file")" = "$new_content" ]; then
    :
else
    mkdir -p "$ui_dir"
    printf '%s\n' "$new_content" > "$ui_file"
    changed=1
fi
chmod 0600 "$ui_file"

if ! has_include; then
    [ -z "$(tail -c 1 "$config_file")" ] || printf '\n' >> "$config_file"
    printf '%s\n' "$include_line" >> "$config_file"
    changed=1
fi

managed=0
head -n 3 "$config_file" | grep -q "Managed by roles/honk/templates/honk.dae.j2" && managed=1

if [ "$changed" = "1" ] && [ "$managed" = "1" ] && [ "$(uci -q get honk.config.enabled)" = "1" ]; then
    restart_honk
fi

if [ "$managed" = "1" ] && running && [ -n "$ui" ]; then
    hexip="$(printf '%s' "$ipaddr" | awk -F. '{printf "%02X%02X%02X%02X", $4, $3, $2, $1}')"
    grep -qi "$hexip:2537" /proc/net/tcp 2>/dev/null \
        || fail "honk is not listening on $ipaddr:9527; check 'logread -e honk'."
fi

if [ -n "$ui" ]; then
    echo "Doona UI: http://$ipaddr:9527/ (bearer token: honk_ui_secret in the per-host vault)"
else
    echo "Doona UI: http://127.0.0.1:9527/ (loopback only; use an SSH tunnel)"
fi
if [ "$managed" = "0" ] && [ "$changed" = "1" ]; then
    echo "the device configuration is not managed here; the fragment applies on the next honk restart"
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
