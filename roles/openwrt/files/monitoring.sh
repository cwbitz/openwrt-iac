#!/bin/sh
# Monitoring slice: OpenWrt's prometheus-node-exporter-lua (the collector the
# OpenWrt feed ships: a Go node_exporter is NOT packaged), pinned to ONE listen
# address so the central Prometheus can scrape it over the LAN.
#
# The exporter is served by the init script's own uhttpd instance; the listen
# address is UCI (`prometheus-node-exporter-lua.main.listen_interface`), where an
# *interface name* such as "lan" makes it bind that interface's address(es) —
# i.e. the single explicit address we want (the default is `loopback`, which only
# serves 127.0.0.1).
#
# Package manager: apk on OpenWrt >= 25.x (24.10 and older ship opkg); both are
# supported here.
set -eu

changed=0

# --- package manager ----------------------------------------------------------
if command -v apk >/dev/null 2>&1; then
    pkg_update() { apk update >/dev/null 2>&1 || true; }
    pkg_add() { apk add "$@" >/dev/null; }
    # `^<name>-<digit>` so a collector package never satisfies the base name.
    pkg_have() { apk list --installed 2>/dev/null | grep -q "^$1-[0-9]"; }
elif command -v opkg >/dev/null 2>&1; then
    pkg_update() { opkg update >/dev/null 2>&1 || true; }
    pkg_add() { opkg install "$@" >/dev/null; }
    pkg_have() { opkg list-installed 2>/dev/null | grep -q "^$1 "; }
else
    echo "no apk or opkg on this system" >&2
    exit 1
fi

ensure_pkg() {
    pkg_have "$1" && return 0
    pkg_add "$1"
    changed=1
}

pkg_update
ensure_pkg prometheus-node-exporter-lua
for c in ${OWRT_MONITORING_COLLECTORS:-}; do
    ensure_pkg "prometheus-node-exporter-lua-$c"
done

# --- pin the single listen address (UCI) --------------------------------------
port="${OWRT_MONITORING_PORT:-9100}"
iface="${OWRT_MONITORING_INTERFACE:-lan}"
cfg=prometheus-node-exporter-lua.main
before="$(uci export prometheus-node-exporter-lua 2>/dev/null | md5sum)"
if ! uci -q get "$cfg" >/dev/null 2>&1; then
    uci set "$cfg"=prometheus-node-exporter-lua
fi
uci set "$cfg".listen_interface="$iface"
uci set "$cfg".listen_port="$port"
after="$(uci export prometheus-node-exporter-lua 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit prometheus-node-exporter-lua
    changed=1
else
    uci revert prometheus-node-exporter-lua 2>/dev/null || true
fi

service prometheus-node-exporter-lua enable >/dev/null 2>&1 || true
if [ "$changed" = "1" ]; then
    service prometheus-node-exporter-lua restart >/dev/null 2>&1 || true
elif ! service prometheus-node-exporter-lua running >/dev/null 2>&1; then
    service prometheus-node-exporter-lua start >/dev/null 2>&1 || true
    changed=1
fi

# --- verify the bind (loud failure, never a silent 127.0.0.1-only exporter) ---
# uhttpd binds asynchronously (and the init script has an interface trigger), so
# poll instead of checking once.
i=0
while ! netstat -lnt 2>/dev/null | grep -q ":$port "; do
    i=$((i + 1))
    if [ "$i" -ge 15 ]; then
        echo "node-exporter is not listening on :$port after the restart" >&2
        exit 1
    fi
    sleep 1
done
if [ "$iface" = "loopback" ]; then
    echo "WARNING: listen_interface=loopback serves 127.0.0.1 only; the central Prometheus cannot scrape it" >&2
fi

# --- forward logd to the central syslog receiver ------------------------------
# OpenWrt cannot run Alloy; the central stack's Alloy listens for syslog
# (loki.source.syslog) and turns it into Loki streams, deriving `host` from the
# syslog HOSTNAME field (lowercased, so RT-Main-1 -> rt-main-1, matching the
# inventory/peer name the metrics use). Empty target = no forwarding.
target="${OWRT_MONITORING_SYSLOG_TARGET:-}"
if [ -n "$target" ]; then
    logport="${OWRT_MONITORING_SYSLOG_PORT:-5514}"
    logproto="${OWRT_MONITORING_SYSLOG_PROTO:-udp}"
    before_log="$(uci export system 2>/dev/null | md5sum)"
    uci set system.@system[0].log_remote='1'
    uci set system.@system[0].log_ip="$target"
    uci set system.@system[0].log_port="$logport"
    uci set system.@system[0].log_proto="$logproto"
    after_log="$(uci export system 2>/dev/null | md5sum)"
    if [ "$before_log" != "$after_log" ]; then
        uci commit system
        changed=1
    else
        uci revert system 2>/dev/null || true
    fi
    /etc/init.d/log restart >/dev/null 2>&1 || true
    [ "$(uci -q get system.@system[0].log_ip)" = "$target" ] || {
        echo "logd did not accept log_ip=$target" >&2
        exit 1
    }
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
