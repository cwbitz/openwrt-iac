#!/bin/sh
# Keep the LAN resolver in step with honk. The honk endpoint is discovered from
# the kernel's socket-to-process mapping (`netstat -lnup -p`), never guessed from
# a position in an upstream list. While honk answers a foreign DNS probe, AdGuard
# Home points at that endpoint and dnsmasq stays local-only; while honk is down
# or fails the probe, AdGuard Home uses AliDNS and a dnsmasq that is the LAN
# resolver uses the same marker.

cfg=${AGH_CONFIG:-/etc/adguardhome/adguardhome.yaml}
agh_init=${AGH_INIT:-/etc/init.d/adguardhome}
dnsmasq_cfg=${DNSMASQ_CONFIG:-/etc/config/dhcp}
dnsmasq_init=${DNSMASQ_INIT:-/etc/init.d/dnsmasq}
state=${HONK_FAILOVER_STATE:-/etc/honk/dns-upstream.endpoints}
honk_cfg=${HONK_CONFIG:-/etc/honk/config.dae}
direct_agh=223.5.5.5:53
direct_dnsmasq=223.5.5.5#53
agh_aliases='223.5.5.5 223.5.5.5:53 119.29.29.29 119.29.29.29:53'
dnsmasq_aliases='223.5.5.5 223.5.5.5#53 119.29.29.29 119.29.29.29#53'
interval=${POLL_SECONDS:-5}
limit=2
fail_limit=3
once=0

[ "${1:-}" = --once ] && once=1 && limit=1 && fail_limit=1

honk_running() {
    pidof honk-core >/dev/null 2>&1 && return 0
    ubus call service list '{"name":"honk"}' 2>/dev/null \
        | jsonfilter -q -e '@.honk.instances[*].running' 2>/dev/null \
        | grep -q true
}

honk_dns_endpoints() {
    port=$(sed -n "s/^[[:space:]]*bind:[[:space:]]*'[^']*:\([0-9][0-9]*\)'.*/\1/p" "$honk_cfg" 2>/dev/null | head -1)
    netstat -lnup 2>/dev/null | awk -v port="$port" '
        $1 ~ /^udp/ && $NF ~ /\/honk-core$/ && $4 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+:[0-9]+$/ && (port == "" || $4 ~ (":" port "$")) {
            split($4, part, ":")
            host = part[1]
            if (host == "0.0.0.0")
                host = "127.0.0.1"
            seen[host ":" part[2]] = 1
        }
        END { for (endpoint in seen) print endpoint }' | sort
}

honk_healthy() {
    command -v python3 >/dev/null 2>&1 || return 0
    python3 - "$1" "$2" <<'PY' >/dev/null 2>&1
import socket
import sys

host, port = sys.argv[1], int(sys.argv[2])
qid = b"\xab\xcd"
query = (
    qid
    + b"\x01\x00\x00\x01\x00\x00\x00\x00\x00\x00"
    + b"\x03www\x07gstatic\x03com\x00"
    + b"\x00\x01\x00\x01"
)
sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
sock.settimeout(2)
sock.sendto(query, (host, port))
data, _ = sock.recvfrom(2048)
if data[:2] != qid:
    raise SystemExit(1)
raise SystemExit(0 if (data[3] & 0x0F) != 2 else 1)
PY
}

read_endpoint() {
    [ -f "$state" ] || return 0
    # BusyBox tr treats [:space:] as a literal set (colon included), so strip
    # the whitespace with sed instead of tr.
    sed -n '1p' "$state" | sed 's/[[:space:]]//g'
}

write_endpoint() {
    [ -n "$1" ] || return 0
    [ "$(read_endpoint)" = "$1" ] && return 0
    printf '%s\n' "$1" > "$state.tmp.$$" \
        && chmod 600 "$state.tmp.$$" \
        && mv "$state.tmp.$$" "$state"
}

dnsmasq_form() {
    [ -n "$1" ] || return 0
    printf '%s#%s\n' "${1%:*}" "${1##*:}"
}

render() {
    awk -v target="$1" -v known="$2" '
        /^[^[:space:]]/ {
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
            match($0, /^[[:space:]]*-[[:space:]]*/)
            prefix = substr($0, 1, RLENGTH)
            value = substr($0, RLENGTH + 1)
            sub(/[[:space:]]+$/, "", value)
            if (index(" " known " ", " " value " "))
                print prefix target
            else
                print
            next
        }
        in_up { in_up = 0 }
        { print }
    ' "$cfg" > "$tmp"
}

render_dnsmasq() {
    awk -v mode="$1" -v target="$2" -v known="$3" '
        function section_end() {
            if (!in_dnsmasq)
                return
            if (!saw_noresolv)
                print "\toption noresolv " sq "1" sq
            if (mode == "add" && general == 0 && target != "")
                print "\tlist server " sq target sq
        }
        BEGIN { sq = sprintf("%c", 39); in_dnsmasq = 0; general = 0; saw_noresolv = 0 }
        /^[[:space:]]*config[[:space:]]/ {
            section_end()
            in_dnsmasq = ($0 ~ /^[[:space:]]*config[[:space:]]+dnsmasq([[:space:]]|$)/)
            general = 0
            saw_noresolv = 0
            print
            next
        }
        in_dnsmasq && /^[[:space:]]*option[[:space:]]+noresolv([[:space:]]|$)/ {
            print "\toption noresolv " sq "1" sq
            saw_noresolv = 1
            next
        }
        in_dnsmasq && /^[[:space:]]*list[[:space:]]+server[[:space:]]/ {
            match($0, /^[[:space:]]*list[[:space:]]+server[[:space:]]+/)
            prefix = substr($0, 1, RLENGTH)
            value = substr($0, RLENGTH + 1)
            quote = substr(value, 1, 1)
            if (quote == sq || quote == "\"") {
                value = substr(value, 2)
                if (substr(value, length(value), 1) == quote)
                    value = substr(value, 1, length(value) - 1)
            } else
                quote = ""
            sub(/[[:space:]]+$/, "", value)
            if (substr(value, 1, 1) != "/") {
                general++
                if (index(" " known " ", " " value " ")) {
                    if (mode == "add" && target != "") {
                        if (quote != "")
                            print prefix quote target quote
                        else
                            print prefix target
                    }
                    next
                }
            }
            print
            next
        }
        { print }
        END { section_end() }
    ' "$dnsmasq_cfg" > "$tmp"
}

replace_file() {
    # The base OpenWrt userland has no stat, so clone the target and overwrite
    # its content: cp -p keeps the mode and owner, mv keeps the replace atomic.
    meta="$tmp.meta.$$"
    if ! cp -p "$1" "$meta" 2>/dev/null || ! cat "$tmp" > "$meta" 2>/dev/null; then
        rm -f "$meta" "$tmp"
        return 1
    fi
    rm -f "$tmp"
    mv "$meta" "$1" || { rm -f "$meta"; return 1; }
}

switch_agh() {
    [ -f "$cfg" ] || return 1
    tmp="$cfg.new.$$"
    render "$1" "$2" || { rm -f "$tmp"; return 1; }
    cmp -s "$cfg" "$tmp" && { rm -f "$tmp"; return 1; }
    replace_file "$cfg" || return 1
    logger -t honk-dns-failover "AGH upstream set to $1"
    return 0
}

switch_dnsmasq() {
    [ -f "$dnsmasq_cfg" ] || return 1
    tmp="$dnsmasq_cfg.new.$$"
    render_dnsmasq "$1" "$2" "$3" || { rm -f "$tmp"; return 1; }
    cmp -s "$dnsmasq_cfg" "$tmp" && { rm -f "$tmp"; return 1; }
    replace_file "$dnsmasq_cfg" || return 1
    if [ "$1" = "remove" ]; then
        logger -t honk-dns-failover "dnsmasq general upstream removed"
    else
        logger -t honk-dns-failover "dnsmasq upstream set to $2"
    fi
    return 0
}

clean_dnsmasq() {
    clean_known=$dnsmasq_aliases
    if [ -n "$previous_endpoint" ]; then
        clean_known="$clean_known $(dnsmasq_form "$previous_endpoint")"
    fi
    if [ -n "$live_endpoint" ]; then
        clean_known="$clean_known $(dnsmasq_form "$live_endpoint")"
    fi
    if [ -n "$1" ] && [ "$1" != "$direct_agh" ]; then
        clean_known="$clean_known $(dnsmasq_form "$1")"
    fi
    switch_dnsmasq remove "" "$clean_known" && restart_dnsmasq
}

agh_running() {
    pidof AdGuardHome >/dev/null 2>&1
}

restart_agh() {
    pidof AdGuardHome >/dev/null 2>&1 || return 0
    "$agh_init" restart >/dev/null 2>&1 || {
        logger -t honk-dns-failover "AdGuard Home restart failed"
        return 1
    }
}

restart_dnsmasq() {
    pidof dnsmasq >/dev/null 2>&1 || return 0
    "$dnsmasq_init" restart >/dev/null 2>&1 || {
        logger -t honk-dns-failover "dnsmasq restart failed"
        return 1
    }
}

apply_target() {
    target=$1
    if [ "$target" = "$direct_agh" ]; then
        known=$previous_endpoint
        if [ -n "$live_endpoint" ] && [ "$live_endpoint" != "$previous_endpoint" ]; then
            known="$known $live_endpoint"
        fi
        switch_agh "$target" "$known" && restart_agh
        if agh_running; then
            clean_dnsmasq "$target"
        else
            dns_known=$(dnsmasq_form "$previous_endpoint")
            if [ -n "$live_endpoint" ] && [ "$live_endpoint" != "$previous_endpoint" ]; then
                dns_known="$dns_known $(dnsmasq_form "$live_endpoint")"
            fi
            switch_dnsmasq add "$direct_dnsmasq" "$dns_known" && restart_dnsmasq
        fi
    else
        agh_known=$agh_aliases
        dnsmasq_known=$dnsmasq_aliases
        if [ -n "$previous_endpoint" ] && [ "$previous_endpoint" != "$target" ]; then
            agh_known="$agh_known $previous_endpoint"
            dnsmasq_known="$dnsmasq_known $(dnsmasq_form "$previous_endpoint")"
        fi
        switch_agh "$target" "$agh_known" && restart_agh
        if agh_running; then
            clean_dnsmasq "$target"
        else
            switch_dnsmasq add "$(dnsmasq_form "$target")" "$dnsmasq_known" && restart_dnsmasq
        fi
    fi
}

target=
last_target=
live_endpoint=
previous_endpoint=
ok_count=0
fail_count=0
unhealthy_logged=0

while :; do
    live=
    running=0
    previous_endpoint=$(read_endpoint)
    live_endpoint=

    if honk_running; then
        running=1
        live=$(honk_dns_endpoints | sed -n '1p')
        live_endpoint=$live
    fi

    if [ "$running" = 1 ] && [ -n "$live" ]; then
        if honk_healthy "${live%:*}" "${live##*:}"; then
            ok_count=$((ok_count + 1))
            fail_count=0
            unhealthy_logged=0
            [ "$ok_count" -ge "$limit" ] && target=$live
        else
            fail_count=$((fail_count + 1))
            ok_count=0
            if [ "$fail_count" -ge "$fail_limit" ]; then
                target=$direct_agh
                if [ "$unhealthy_logged" = 0 ]; then
                    logger -t honk-dns-failover "honk is up at $live but its DNS probe fails; using AliDNS"
                    unhealthy_logged=1
                fi
            fi
        fi
    elif [ "$running" = 0 ]; then
        fail_count=$((fail_count + 1))
        ok_count=0
        [ "$fail_count" -ge "$limit" ] && target=$direct_agh
    else
        ok_count=0
    fi

    if [ -n "$target" ]; then
        apply_target "$target"
        if [ "$target" = "$live_endpoint" ]; then
            write_endpoint "$live_endpoint"
        elif [ "$target" = "$direct_agh" ] && [ "$last_target" != "$direct_agh" ]; then
            [ -n "$live_endpoint" ] && write_endpoint "$live_endpoint"
        fi
        last_target=$target
    fi
    [ "$once" = 1 ] && exit 0
    sleep "$interval"
done
