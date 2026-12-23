#!/bin/sh
set -eu

cfg=${EXTERNAL_PROXY_FAILOVER_CONF:-/etc/external-proxy/failover.conf}
if [ ! -f "$cfg" ]; then
    logger -t external-proxy-failover "missing configuration $cfg" 2>/dev/null || true
    exit 1
fi
. "$cfg"

AGH_CONFIG=${AGH_CONFIG:-/etc/adguardhome/adguardhome.yaml}
AGH_INIT=${AGH_INIT:-/etc/init.d/adguardhome}
DNSMASQ_CONFIG=${DNSMASQ_CONFIG:-/etc/config/dhcp}
DNSMASQ_INIT=${DNSMASQ_INIT:-/etc/init.d/dnsmasq}
STATE_FILE=${EXTERNAL_PROXY_FAILOVER_STATE:-/etc/external-proxy/failover.state}

MONITOR=${MONITOR:-$GW}
INTERVAL=${INTERVAL:-5}
FAILURES=${FAILURES:-3}
SUCCESSES=${SUCCESSES:-2}
DNS_ENABLED=${DNS_ENABLED:-0}
DNS_PROXY=${DNS_PROXY:-}
DNS_FALLBACK=${DNS_FALLBACK:-}
ALERT_ENABLED=${ALERT_ENABLED:-0}
ALERT_URL=${ALERT_URL:-}
ALERT_TOPIC=${ALERT_TOPIC:-}
ALERT_USER=${ALERT_USER:-}
ALERT_PASSWORD_FILE=${ALERT_PASSWORD_FILE:-/etc/external-proxy/failover.password}
sq="'"

log() {
    logger -t external-proxy-failover "$*" 2>/dev/null || true
}

once=0
[ "${1:-}" = --once ] && once=1

read_state() {
    [ -f "$STATE_FILE" ] || return 0
    sed -n '1p' "$STATE_FILE" | sed 's/[[:space:]]//g'
}

write_state() {
    state_dir=${STATE_FILE%/*}
    [ -n "$state_dir" ] && [ ! -d "$state_dir" ] && mkdir -p "$state_dir"
    tmp="$STATE_FILE.tmp.$$"
    printf '%s\n' "$1" > "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$STATE_FILE"
}

probe_up() {
    ping -c 1 -W 1 "$MONITOR" >/dev/null 2>&1
}

parse_route() {
    printf '%s\n' "$1" | awk '
        $1 == "default" {
            via = ""
            dev = ""
            for (i = 1; i <= NF; i++) {
                if ($i == "via") via = $(i + 1)
                if ($i == "dev") dev = $(i + 1)
            }
            if (dev != "") {
                print (via == "" ? "-" : via), dev
            }
            exit
        }
    '
}

route_up() {
    ip route replace default via "$GW" table "$TABLE"
    if [ -n "${GW6:-}" ]; then
        ip -6 route replace default via "$GW6" table "$TABLE"
    fi
}

route_down() {
    line=$(ip route show table main default 2>/dev/null | awk '$1 == "default" { print; exit }' || true)
    if [ -n "$line" ]; then
        set -- $(parse_route "$line")
        via=${1:--}
        dev=${2:-}
        if [ -n "$dev" ]; then
            if [ "$via" = "-" ]; then
                ip route replace default dev "$dev" table "$TABLE"
            else
                ip route replace default via "$via" dev "$dev" table "$TABLE"
            fi
        else
            ip route del default table "$TABLE" 2>/dev/null || true
        fi
    else
        ip route del default table "$TABLE" 2>/dev/null || true
    fi

    line6=$(ip -6 route show table main default 2>/dev/null | awk '$1 == "default" { print; exit }' || true)
    if [ -n "$line6" ]; then
        set -- $(parse_route "$line6")
        via6=${1:--}
        dev6=${2:-}
        if [ -n "$dev6" ]; then
            if [ "$via6" = "-" ]; then
                ip -6 route replace default dev "$dev6" table "$TABLE"
            else
                ip -6 route replace default via "$via6" dev "$dev6" table "$TABLE"
            fi
        else
            ip -6 route del default table "$TABLE" 2>/dev/null || true
        fi
    else
        ip -6 route del default table "$TABLE" 2>/dev/null || true
    fi
}

apply_route() {
    if [ "$1" = down ]; then
        route_down
    else
        route_up
    fi
}

replace_file() {
    meta="$tmp.meta.$$"
    if ! cp -p "$1" "$meta" 2>/dev/null || ! cat "$tmp" > "$meta" 2>/dev/null; then
        rm -f "$meta" "$tmp"
        return 1
    fi
    rm -f "$tmp"
    mv "$meta" "$1" || { rm -f "$meta"; return 1; }
}

restart_if_running() {
    proc=$1
    init=$2
    if pidof "$proc" >/dev/null 2>&1; then
        "$init" restart >/dev/null 2>&1 || log "$proc restart failed"
    fi
}

switch_agh() {
    old=$1
    new=$2
    [ -f "$AGH_CONFIG" ] || return 0
    tmp="$AGH_CONFIG.new.$$"
    awk -v old="$old" -v new="$new" -v sq="$sq" '
        /^[^[:space:]]/ {
            in_up = 0
            if ($0 ~ /^dns:[[:space:]]*$/) in_dns = 1
            else in_dns = 0
            print
            next
        }
        in_dns && /^[[:space:]]+upstream_dns:[[:space:]]*$/ {
            in_up = 1
            print
            next
        }
        in_up && /^[[:space:]]+-[[:space:]]/ {
            match($0, /^[[:space:]]+-[[:space:]]*/)
            prefix = substr($0, 1, RLENGTH)
            value = substr($0, RLENGTH + 1)
            quote = substr(value, 1, 1)
            if (quote == sq || quote == "\"") {
                value = substr(value, 2)
                if (substr(value, length(value), 1) == quote)
                    value = substr(value, 1, length(value) - 1)
            } else {
                quote = ""
            }
            sub(/[[:space:]]+$/, "", value)
            if (value == old) {
                if (quote != "") print prefix quote new quote
                else print prefix new
                next
            }
            print
            next
        }
        in_up {
            in_up = 0
        }
        { print }
    ' "$AGH_CONFIG" > "$tmp" || { rm -f "$tmp"; return 0; }
    if cmp -s "$AGH_CONFIG" "$tmp"; then
        rm -f "$tmp"
        return 0
    fi
    replace_file "$AGH_CONFIG" || return 0
    log "AGH upstream $old -> $new"
    restart_if_running AdGuardHome "$AGH_INIT"
}

dnsmasq_form() {
    printf '%s#%s' "${1%:*}" "${1##*:}"
}

switch_dnsmasq() {
    old=$1
    new=$2
    [ -f "$DNSMASQ_CONFIG" ] || return 0
    tmp="$DNSMASQ_CONFIG.new.$$"
    awk -v old="$old" -v new="$new" -v sq="$sq" '
        /^[[:space:]]*list[[:space:]]+server[[:space:]]/ {
            match($0, /^[[:space:]]*list[[:space:]]+server[[:space:]]+/)
            prefix = substr($0, 1, RLENGTH)
            value = substr($0, RLENGTH + 1)
            quote = substr(value, 1, 1)
            if (quote == sq || quote == "\"") {
                value = substr(value, 2)
                if (substr(value, length(value), 1) == quote)
                    value = substr(value, 1, length(value) - 1)
            } else {
                quote = ""
            }
            sub(/[[:space:]]+$/, "", value)
            if (value == old) {
                if (quote != "") print prefix quote new quote
                else print prefix new
                next
            }
        }
        { print }
    ' "$DNSMASQ_CONFIG" > "$tmp" || { rm -f "$tmp"; return 0; }
    if cmp -s "$DNSMASQ_CONFIG" "$tmp"; then
        rm -f "$tmp"
        return 0
    fi
    replace_file "$DNSMASQ_CONFIG" || return 0
    log "dnsmasq upstream $old -> $new"
    restart_if_running dnsmasq "$DNSMASQ_INIT"
}

apply_dns() {
    [ "$DNS_ENABLED" = "1" ] || return 0
    [ -n "$DNS_PROXY" ] && [ -n "$DNS_FALLBACK" ] || return 0
    proxy_dm=$(dnsmasq_form "$DNS_PROXY")
    fallback_dm=$(dnsmasq_form "$DNS_FALLBACK")
    if [ "$1" = down ]; then
        switch_agh "$DNS_PROXY" "$DNS_FALLBACK"
        switch_dnsmasq "$proxy_dm" "$fallback_dm"
    elif [ "$previous_state" = down ]; then
        switch_agh "$DNS_FALLBACK" "$DNS_PROXY"
        switch_dnsmasq "$fallback_dm" "$proxy_dm"
    fi
}

send_alert() {
    [ "$ALERT_ENABLED" = "1" ] || return 0
    [ -n "$ALERT_URL" ] && [ -n "$ALERT_TOPIC" ] || return 0
    host=$(uname -n 2>/dev/null || echo router)
    if [ "$1" = down ]; then
        title="xproxy failover: $host proxy unreachable"
        body="Proxy gateway $MONITOR failed $FAILURES consecutive probes; traffic uses the WAN backup route and DNS fallback."
    else
        title="xproxy failover: $host proxy restored"
        body="Proxy gateway $MONITOR is reachable again; traffic returned to the proxy route and DNS upstream."
    fi
    url="${ALERT_URL%/}/$ALERT_TOPIC"
    set -- curl -fsS --max-time 10 \
        -H "Title: $title" \
        -H "Priority: high" \
        -H "Tags: rotating_light" \
        --data-binary "$body"
    if [ -n "$ALERT_USER" ]; then
        password=""
        if [ -s "$ALERT_PASSWORD_FILE" ]; then
            password=$(cat "$ALERT_PASSWORD_FILE")
        fi
        set -- "$@" -u "$ALERT_USER:$password"
    fi
    set -- "$@" "$url"
    "$@" >/dev/null 2>&1 || log "ntfy alert failed"
}

previous_state=$(read_state)
target=
ok_count=0
fail_count=0

while :; do
    if probe_up; then
        ok_count=$((ok_count + 1))
        fail_count=0
        if [ "$ok_count" -ge "$SUCCESSES" ]; then
            target=up
        fi
    else
        fail_count=$((fail_count + 1))
        ok_count=0
        if [ "$fail_count" -ge "$FAILURES" ]; then
            target=down
        fi
    fi

    if [ -n "$target" ]; then
        apply_route "$target"
        apply_dns "$target"
        if [ "$target" != "$previous_state" ]; then
            if [ "$target" = down ]; then
                log "gateway $MONITOR unreachable; using WAN fallback route"
                send_alert down
            elif [ "$previous_state" = down ]; then
                log "gateway $MONITOR reachable; restored proxy route"
                send_alert up
            else
                log "gateway $MONITOR reachable; proxy route active"
            fi
            write_state "$target"
            previous_state=$target
        fi
    fi

    [ "$once" = 1 ] && exit 0
    sleep "$INTERVAL"
done
