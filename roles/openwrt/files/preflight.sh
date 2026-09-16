#!/bin/sh
# OpenWrt preflight: verify the SSH session is over Ethernet, detect the switch
# mode (DSA / none) and resolve the WAN/LAN port topology from /etc/board.json.
# Runs with raw/script (no target Python). Emits key=value lines on stdout and
# exits non-zero with a message on stderr when the device is unsupported.
set -eu

fail() {
    echo "ERROR: $*" >&2
    exit 1
}

# --- 1. Refuse to run over Wi-Fi (a VLAN re-apply would drop the session) ------
client_ip="$(echo "${SSH_CONNECTION:-}" | awk '{print $1}')"
[ -n "$client_ip" ] || fail "SSH_CONNECTION is not set; run this role over SSH."

client_mac="$(ip neigh show "$client_ip" 2>/dev/null | awk '{print $5}' || true)"
if [ -z "$client_mac" ]; then
    ping -c1 -W1 "$client_ip" >/dev/null 2>&1 || true
    client_mac="$(ip neigh show "$client_ip" 2>/dev/null | awk '{print $5}' || true)"
fi

if [ -n "$client_mac" ] && command -v iw >/dev/null 2>&1; then
    for path in /sys/class/net/*; do
        iface="${path##*/}"
        iw dev "$iface" info >/dev/null 2>&1 || continue
        if iw dev "$iface" station dump 2>/dev/null | grep -qi "$client_mac"; then
            fail "SSH is over Wi-Fi ($iface). Connect via Ethernet and re-run."
        fi
        if command -v ubus >/dev/null 2>&1 \
           && ubus call "hostapd.$iface" get_clients 2>/dev/null | grep -qi "$client_mac"; then
            fail "SSH is over Wi-Fi ($iface). Connect via Ethernet and re-run."
        fi
    done
fi

# --- 2. Detect the switch mode -----------------------------------------------
sw_mode="none"
if ls /sys/class/net/*/dsa >/dev/null 2>&1; then
    sw_mode="dsa"
elif [ -d /sys/class/net/switch0 ] || ls /sys/class/net/*/swconfig >/dev/null 2>&1; then
    sw_mode="swconfig"
fi

# --- 3. Enumerate physical Ethernet ports -------------------------------------
eth_ports=""
for path in /sys/class/net/*; do
    iface="${path##*/}"
    devpath="$(readlink -f "$path")"
    case "$devpath" in
        */devices/virtual/*) continue ;;
    esac
    upath="$path/uevent"
    if [ -f "$upath" ]; then
        devtype="$(grep -m1 '^DEVTYPE=' "$upath" 2>/dev/null | cut -d= -f2 || true)"
        case "$devtype" in
            wlan*) continue ;;
        esac
    fi
    eth_ports="$eth_ports $iface"
done
eth_ports="$(echo $eth_ports)"
port_count="$(printf '%s\n' $eth_ports | grep -c . || true)"

[ "$port_count" -gt 1 ] || fail "single-arm routers (one ethernet port) are not supported."
[ "$sw_mode" != "swconfig" ] || fail "legacy swconfig switch mode is not supported."

# --- 4. Resolve WAN/LAN port topology -----------------------------------------
board_json="/etc/board.json"
wan_device="${OWRT_WAN_DEVICE:-}"
lan_ports=""
lan_access_port=""
blackhole_ports=""

if [ "$sw_mode" = "dsa" ]; then
    [ -n "$wan_device" ] || wan_device="$(jsonfilter -i "$board_json" -e '@.network.wan.device' 2>/dev/null || true)"
    explicit_lan="${OWRT_LAN_PORTS:-}"
    if [ -n "$explicit_lan" ]; then
        lan_ports="$explicit_lan"
    else
        lan_ports="$(jsonfilter -i "$board_json" -e '@.network.lan.ports[*]' 2>/dev/null \
            | sed 's/\([a-zA-Z]*\)\([0-9]\+\)/\2 \1\2/' \
            | sort -n | awk '{print $2}')"
    fi
    trunk_port="$(echo "$lan_ports" | awk '{print $1}')"
    lan_access_port="$(echo "$lan_ports" | awk '{print $2}')"
    blackhole_ports="$(echo "$lan_ports" | awk '{for (i=3; i<=NF; i++) printf "%s%s", $i, (i<NF ? " " : "")}')"
else
    [ -n "$wan_device" ] || wan_device="$(jsonfilter -i "$board_json" -e '@.network.wan.device' 2>/dev/null || true)"
    if [ -n "${OWRT_LAN_PORTS:-}" ]; then
        lan_ports="$OWRT_LAN_PORTS"
    else
        lan_ports="$(jsonfilter -i "$board_json" -e '@.network.lan.device' 2>/dev/null || true)"
    fi
    trunk_port="$lan_ports"
fi

[ -n "$wan_device" ] || fail "could not determine the WAN device from $board_json."
[ -n "$trunk_port" ] || fail "could not determine the LAN trunk port from $board_json."

# --- 5. Pure-AP mode: bridge the uplink into br-lan ---------------------------
# In AP mode there is no routed WAN: the former WAN port becomes the trunk that
# carries every VLAN to the main router, and all LAN ports join br-lan.
mode="${OWRT_MODE:-router}"
if [ "$mode" = "ap" ]; then
    filtered="$(echo "$lan_ports" | tr ' ' '\n' | grep -vx "$wan_device" | tr '\n' ' ')"
    lan_ports="$(echo ${wan_device} ${filtered})"
    trunk_port="$(echo "$lan_ports" | awk '{print $1}')"
    lan_access_port="$(echo "$lan_ports" | awk '{print $2}')"
    blackhole_ports="$(echo "$lan_ports" | awk '{for (i=3; i<=NF; i++) printf "%s%s", $i, (i<NF ? " " : "")}')"
    wan_device=""
fi

# --- 6. Emit the resolved topology -------------------------------------------
cat <<EOF
mode=$mode
switch_mode=$sw_mode
wan_device=$wan_device
lan_ports=$lan_ports
trunk_port=$trunk_port
lan_access_port=$lan_access_port
blackhole_ports=$blackhole_ports
EOF
