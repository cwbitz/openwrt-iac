#!/bin/sh
# OpenWrt network configuration: VLAN-aware br-lan bridge, 802.1Q VLANs,
# PPPoE WAN + DHCPv6 WAN6, per-VLAN static IPv4/IPv6 and packet steering.
# Converges by rebuilding the managed /etc/config/network sections and only
# commits + restarts when the resulting configuration actually differs.
# Runs with the script module (no target Python); parameters come from env.
set -eu

cfg=/etc/config/network
fail() { echo "ERROR: $*" >&2; exit 1; }
ipv6_enabled="${OWRT_IPV6_ENABLED:-true}"

# --- Back up the original network config once ---------------------------------
[ -f "$cfg.orig" ] || cp -p "$cfg" "$cfg.orig"

# --- Packet steering budget ---------------------------------------------------
cpu_cores="$(grep -c '^processor' /proc/cpuinfo 2>/dev/null || true)"
[ -n "$cpu_cores" ] || cpu_cores=1
mem_kb="$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null || true)"
[ -n "$mem_kb" ] || mem_kb=131072
flow_per_core=$(( mem_kb * ${OWRT_STEERING_RAM_PERCENT:-1} / 100 ))
steering_flows=$(( cpu_cores * flow_per_core ))

# --- Snapshot, then rebuild the managed sections ------------------------------
before="$(uci export network 2>/dev/null | md5sum)"

for section in $(uci show network 2>/dev/null | cut -d'=' -f1 | cut -d. -f1,2 | sort -u); do
    uci -q delete "$section" 2>/dev/null || true
done

uci set network.globals=globals
uci set network.globals.packet_steering='2'
uci set network.globals.steering_flows="$steering_flows"

uci set network.loopback=interface
uci set network.loopback.device='lo'
uci set network.loopback.proto='static'
uci set network.loopback.ipaddr='127.0.0.1'
uci set network.loopback.netmask='255.0.0.0'

uci set network.brlan=device
uci set network.brlan.name='br-lan'
uci set network.brlan.type='bridge'
uci set network.brlan.vlan_filtering='1'
for port in $OWRT_LAN_PORTS; do
    uci add_list network.brlan.ports="$port"
done

# --- VLANs + per-VLAN interfaces ----------------------------------------------
for rec in $OWRT_VLANS; do
    name="${rec%%:*}"
    rest="${rec#*:}"
    id="${rest%%:*}"
    rest="${rest#*:}"
    ipv4="${rest%%:*}"
    ipv6="${rest##*:}"

    index=$(( id / 10 ))

    entry="${name}${id}"
    uci set "network.${entry}=bridge-vlan"
    uci set "network.${entry}.device=br-lan"
    uci set "network.${entry}.vlan=$id"
    uci add_list "network.${entry}.ports=${OWRT_TRUNK_PORT}:t"
    if [ -n "${OWRT_LAN_ACCESS_PORT:-}" ]; then
        uci add_list "network.${entry}.ports=${OWRT_LAN_ACCESS_PORT}:u*"
    fi
    uci set "network.${entry}.local=1"

    uci set "network.${name}=interface"
    uci set "network.${name}.device=br-lan.${id}"
    uci set "network.${name}.proto=static"
    uci set "network.${name}.ipaddr=$ipv4"
    uci set "network.${name}.netmask=${OWRT_NETMASK}"
    if [ "$ipv6_enabled" = "true" ] && [ "$ipv6" = "1" ]; then
        uci set "network.${name}.ip6assign=64"
        uci set "network.${name}.ip6hint=$index"
        uci set "network.${name}.ip6ifaceid=random"
    else
        uci set "network.${name}.ip6assign=0"
    fi
done

# --- Blackhole VLAN for unused access ports -----------------------------------
if [ -n "${OWRT_BLACKHOLE_PORTS:-}" ]; then
    uci set network.blackhole666=bridge-vlan
    uci set network.blackhole666.device='br-lan'
    uci set network.blackhole666.vlan="${OWRT_BLACKHOLE_VLAN:-666}"
    for port in $OWRT_BLACKHOLE_PORTS; do
        uci add_list "network.blackhole666.ports=${port}:u*"
    done
    uci set network.blackhole666.local='0'
fi

# --- WAN (pppoe / dhcp / static / none) ---------------------------------------
wan_proto="${OWRT_WAN_PROTO:-pppoe}"
if [ "$wan_proto" != "none" ]; then
    uci set network.wan=interface
    uci set network.wan.device="$OWRT_WAN_DEVICE"
    case "$wan_proto" in
        pppoe)
            uci set network.wan.proto=pppoe
            uci set network.wan.username="$OWRT_PPPOE_USERNAME"
            uci set network.wan.password="$OWRT_PPPOE_PASSWORD"
            uci set network.wan.peerdns=1
            uci set network.wan.ipv6=0
            ;;
        dhcp)
            uci set network.wan.proto=dhcp
            ;;
        static)
            uci set network.wan.proto=static
            uci set network.wan.ipaddr="$OWRT_WAN_IPADDR"
            uci set network.wan.netmask="$OWRT_WAN_NETMASK"
            if [ -n "${OWRT_WAN_GATEWAY:-}" ]; then
                uci set network.wan.gateway="$OWRT_WAN_GATEWAY"
            fi
            for dns in ${OWRT_WAN_DNS:-}; do
                uci add_list network.wan.dns="$dns"
            done
            ;;
        *)
            fail "unknown network_wan_proto '${wan_proto}'."
            ;;
    esac
fi

# --- WAN6 (DHCPv6 + prefix delegation) ----------------------------------------
if [ "$wan_proto" != "none" ] && [ "$ipv6_enabled" = "true" ]; then
    uci set network.wan6=interface
    uci set network.wan6.device='@wan'
    uci set network.wan6.proto='dhcpv6'
    uci set network.wan6.reqaddress='try'
    uci set network.wan6.reqprefix='60'
    uci set network.wan6.release='0'
    uci set network.wan6.delegate='1'
    uci set network.wan6.peerdns='0'
fi

# --- Commit + restart only when the configuration changed ---------------------
after="$(uci export network 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit network
    service network restart
    changed=1
else
    uci revert network
    changed=0
fi

# --- Verify the uplink --------------------------------------------------------
wait_iface() {
    iface="$1"
    tries="$2"
    i=0
    while [ "$i" -lt "$tries" ]; do
        up="$(ubus call "network.interface.${iface}" status 2>/dev/null \
              | jsonfilter -e '@.up' 2>/dev/null || true)"
        [ "$up" = "true" ] && return 0
        sleep 1
        i=$(( i + 1 ))
    done
    return 1
}

if [ "$changed" = "1" ] && [ "$wan_proto" != "none" ]; then
    if wait_iface wan 30; then
        wan_ipv4="$(ubus call network.interface.wan status 2>/dev/null \
                    | jsonfilter -e '@["ipv4-address"][0].address' 2>/dev/null || true)"
        echo "WAN (${wan_proto}) is up (IPv4 ${wan_ipv4:-none})."
    elif [ "${OWRT_REQUIRE_WAN:-true}" = "true" ]; then
        fail "WAN (${wan_proto}) did not come up within 30s."
    else
        echo "WARNING: WAN (${wan_proto}) did not come up within 30s." >&2
    fi
fi

if [ "$changed" = "1" ] && [ "$wan_proto" != "none" ] && [ "$ipv6_enabled" = "true" ]; then
    if wait_iface wan6 20; then
        prefix="$(ubus call network.interface.wan6 status 2>/dev/null \
                  | jsonfilter -e '@["ipv6-prefix"][0].address' 2>/dev/null || true)"
        prefix_mask="$(ubus call network.interface.wan6 status 2>/dev/null \
                       | jsonfilter -e '@["ipv6-prefix"][0].mask' 2>/dev/null || true)"
        min_len="${OWRT_WAN6_PREFIX_LENGTH:-62}"
        if [ -z "$prefix_mask" ] || [ "$prefix_mask" -gt "$min_len" ]; then
            msg="delegated IPv6 prefix /${prefix_mask:-none} is shorter than /${min_len}; cannot allocate per-VLAN subnets"
            if [ "${OWRT_REQUIRE_IPV6:-true}" = "true" ]; then
                fail "WAN6 ${msg}."
            fi
            echo "WARNING: WAN6 ${msg}." >&2
        else
            echo "WAN6 prefix delegation available (${prefix:-unknown}/${prefix_mask})."
        fi
    elif [ "${OWRT_REQUIRE_IPV6:-true}" = "true" ]; then
        fail "WAN6 did not receive an IPv6 address/prefix within 20s."
    else
        echo "WARNING: WAN6 did not receive IPv6 within 20s." >&2
    fi
fi

# --- Kernel-level IPv6 toggle (tied to the global switch) ---------------------
# When the global IPv6 switch is off, disable IPv6 in the kernel too (ports the
# ImageBuilder disable-ipv6 module's sysctl behaviour); remove the file when on.
sysctl_conf=/etc/sysctl.d/99-disable-ipv6.conf
if [ "$ipv6_enabled" = "true" ]; then
    if [ -f "$sysctl_conf" ]; then
        rm -f "$sysctl_conf"
        changed=1
    fi
else
    desired="net.ipv6.conf.all.disable_ipv6=1
net.ipv6.conf.default.disable_ipv6=1
net.ipv6.conf.lo.disable_ipv6=1"
    if [ ! -f "$sysctl_conf" ] || [ "$(cat "$sysctl_conf" 2>/dev/null)" != "$desired" ]; then
        printf '%s\n' "$desired" > "$sysctl_conf"
        sysctl -p "$sysctl_conf" >/dev/null 2>&1 || true
        changed=1
    fi
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
