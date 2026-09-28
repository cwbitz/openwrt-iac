#!/bin/sh
# OpenWrt firewall configuration: hardened defaults, per-zone policies, zone
# forwarding matrix and the explicit rules (WAN/KIDS/GUESTS/PROD/DEV/IOT).
# Rebuilds the managed sections and only commits + restarts when they differ.
set -eu

[ -f /etc/config/firewall.orig ] || cp -p /etc/config/firewall /etc/config/firewall.orig

# IPv6 filtering is disabled entirely when the global IPv6 switch is off.
if [ "${OWRT_IPV6_ENABLED:-true}" = "true" ]; then
    ipv6_disable=0
else
    ipv6_disable=1
fi

# --- Pure AP mode: permissive LAN-only firewall ------------------------------
# An AP bridges at L2 (the main router enforces policy), so it needs no zones.
if [ "${OWRT_MODE:-router}" = "ap" ]; then
    before="$(uci export firewall 2>/dev/null | md5sum)"
    for section in $(uci show firewall 2>/dev/null | cut -d'=' -f1 | cut -d. -f1,2 | sort -u); do
        uci -q delete "$section" 2>/dev/null || true
    done
    uci set firewall.defaults=defaults
    uci set firewall.defaults.input=ACCEPT
    uci set firewall.defaults.output=ACCEPT
    uci set firewall.defaults.forward=ACCEPT
    uci set firewall.defaults.drop_invalid=0
    uci set firewall.defaults.disable_ipv6="$ipv6_disable"
    after="$(uci export firewall 2>/dev/null | md5sum)"
    if [ "$before" != "$after" ]; then
        uci commit firewall
        service firewall restart
        echo "__CHANGED__"
    else
        uci revert firewall 2>/dev/null || true
        echo "__OK__"
    fi
    exit 0
fi

rule() {
    sid="$1"; name="$2"; src="$3"; dest="$4"; proto="$5"; dport="$6"; target="$7"
    uci set "firewall.$sid=rule"
    uci set "firewall.$sid.name=$name"
    uci set "firewall.$sid.src=$src"
    [ -n "$dest" ] && uci set "firewall.$sid.dest=$dest"
    for p in $(echo "$proto" | tr ',' ' '); do
        uci add_list "firewall.$sid.proto=$p"
    done
    [ -n "$dport" ] && uci set "firewall.$sid.dest_port=$dport"
    uci set "firewall.$sid.target=$target"
}

fwd() {
    uci set "firewall.fwd_$1_$2=forwarding"
    uci set "firewall.fwd_$1_$2.src=$1"
    uci set "firewall.fwd_$1_$2.dest=$2"
}

# True when a VLAN is enabled (see network_vlans[].enabled). Only enabled VLANs
# get zones / forwardings / rules. `lan` is always enabled.
vlan_enabled() {
    for v in $OWRT_ENABLED_VLANS; do
        [ "$v" = "$1" ] && return 0
    done
    return 1
}

before="$(uci export firewall 2>/dev/null | md5sum)"
for section in $(uci show firewall 2>/dev/null | cut -d'=' -f1 | cut -d. -f1,2 | sort -u); do
    uci -q delete "$section" 2>/dev/null || true
done

# --- Defaults -----------------------------------------------------------------
uci set firewall.defaults=defaults
uci set firewall.defaults.input='ACCEPT'
uci set firewall.defaults.output='ACCEPT'
uci set firewall.defaults.forward='REJECT'
uci set firewall.defaults.drop_invalid='1'
uci set firewall.defaults.synflood_protect='1'
uci set firewall.defaults.synflood_rate='100/s'
uci set firewall.defaults.synflood_burst='200'
uci set firewall.defaults.tcp_syncookies='1'
uci set firewall.defaults.tcp_ecn='1'
uci set firewall.defaults.tcp_window_scaling='1'
uci set firewall.defaults.accept_redirects='0'
uci set firewall.defaults.accept_source_route='0'
uci set firewall.defaults.custom_chains='1'
uci set firewall.defaults.disable_ipv6="$ipv6_disable"
uci set firewall.defaults.flow_offloading='0'
uci set firewall.defaults.flow_offloading_hw='0'
uci set firewall.defaults.tcp_reject_code='0'
uci set firewall.defaults.any_reject_code='1'
uci set firewall.defaults.auto_helper='0'
uci set firewall.defaults.auto_includes='1'

# --- Zones --------------------------------------------------------------------
uci set firewall.wan=zone
uci set firewall.wan.name='wan'
uci add_list firewall.wan.network='wan'
uci add_list firewall.wan.network='wan6'
uci set firewall.wan.masq='1'
uci set firewall.wan.masq6='0'
uci set firewall.wan.masq_allow_invalid='0'
uci set firewall.wan.mtu_fix='1'
uci set firewall.wan.input='REJECT'
uci set firewall.wan.output='ACCEPT'
uci set firewall.wan.forward='REJECT'
uci set firewall.wan.log='0'

for zone in lan kids prod dev; do
    vlan_enabled "$zone" || continue
    uci set "firewall.$zone=zone"
    uci set "firewall.$zone.name=$zone"
    uci add_list "firewall.$zone.network=$zone"
    uci set "firewall.$zone.input=ACCEPT"
    uci set "firewall.$zone.output=ACCEPT"
    uci set "firewall.$zone.forward=REJECT"
    uci set "firewall.$zone.log=0"
done

for zone in guests iot; do
    vlan_enabled "$zone" || continue
    uci set "firewall.$zone=zone"
    uci set "firewall.$zone.name=$zone"
    uci add_list "firewall.$zone.network=$zone"
    uci set "firewall.$zone.input=REJECT"
    uci set "firewall.$zone.output=ACCEPT"
    uci set "firewall.$zone.forward=REJECT"
    uci set "firewall.$zone.log=0"
done

# --- Forwarding matrix --------------------------------------------------------
for src in $OWRT_ENABLED_VLANS; do
    # A captive-portal zone is authorised by openNDS (nftables fwmark), not by an
    # fw4 forwarding; adding it here would let clients bypass the portal login.
    if [ "${OWRT_OPENNDS_ENABLED:-false}" = "true" ] && [ "$src" = "${OWRT_OPENNDS_IFACE:-guests}" ]; then
        continue
    fi
    fwd "$src" wan
done
for dest in $OWRT_ENABLED_VLANS; do
    [ "$dest" = "lan" ] && continue
    fwd lan "$dest"
done
if vlan_enabled kids && vlan_enabled prod; then
    fwd kids prod
fi
if vlan_enabled iot; then
    fwd iot lan
fi

# --- WAN rules ----------------------------------------------------------------
rule wan_allow_icmp 'WAN-Allow-ICMP' wan '' icmp '' ACCEPT
uci set firewall.wan_allow_icmp.icmp_type='echo-request'
uci set firewall.wan_allow_icmp.family='ipv4'

rule wan_allow_icmpv6_control 'WAN-Allow-ICMPv6-Control' wan '' ipv6-icmp '' ACCEPT
for t in echo-request echo-reply destination-unreachable packet-too-big time-exceeded \
         bad-header unknown-header-type router-solicitation router-advertisement \
         neighbour-solicitation neighbour-advertisement; do
    uci add_list "firewall.wan_allow_icmpv6_control.icmp_type=$t"
done
uci set firewall.wan_allow_icmpv6_control.limit='1000/sec'
uci set firewall.wan_allow_icmpv6_control.family='ipv6'

rule wan_allow_icmpv6_mld 'WAN-Allow-ICMPv6-MLD' wan '' ipv6-icmp '' ACCEPT
uci set firewall.wan_allow_icmpv6_mld.src_ip='fe80::/10'
for t in 130/0 131/0 132/0 143/0; do
    uci add_list "firewall.wan_allow_icmpv6_mld.icmp_type=$t"
done
uci set firewall.wan_allow_icmpv6_mld.family='ipv6'

rule wan_allow_igmp 'WAN-Allow-IGMP' wan '' igmp '' ACCEPT
uci set firewall.wan_allow_igmp.family='ipv4'

rule wan_allow_dhcp_client 'WAN-Allow-DHCP-Client' wan '' udp '68' ACCEPT
uci set firewall.wan_allow_dhcp_client.family='ipv4'

rule wan_allow_dhcpv6_client 'WAN-Allow-DHCPv6-Client' wan '' udp '546' ACCEPT
uci set firewall.wan_allow_dhcpv6_client.family='ipv6'

rule wan_to_all_allow_icmpv6 'WAN-to-ALL-Allow-ICMPv6' wan '*' ipv6-icmp '' ACCEPT
for t in echo-request echo-reply destination-unreachable packet-too-big \
         time-exceeded bad-header unknown-header-type; do
    uci add_list "firewall.wan_to_all_allow_icmpv6.icmp_type=$t"
done
uci set firewall.wan_to_all_allow_icmpv6.limit='1000/sec'
uci set firewall.wan_to_all_allow_icmpv6.family='ipv6'

# --- KIDS rules ---------------------------------------------------------------
if vlan_enabled kids; then
rule kids_block_ssh 'KIDS-Block-SSH' kids '' tcp '22' REJECT
uci set firewall.kids_block_ssh.enabled='1'
rule kids_deny_luci_http 'KIDS-Deny-LuCI-HTTP' kids '' tcp '80' REJECT
uci set firewall.kids_deny_luci_http.enabled='1'
rule kids_deny_luci_https 'KIDS-Deny-LuCI-HTTPS' kids '' tcp '443' REJECT
uci set firewall.kids_deny_luci_https.enabled='1'
fi

# --- GUESTS rules -------------------------------------------------------------
if vlan_enabled guests; then
rule guests_allow_icmpv4 'GUESTS-Allow-ICMPv4' guests '' icmp '' ACCEPT
uci set firewall.guests_allow_icmpv4.family='ipv4'
uci set firewall.guests_allow_icmpv4.enabled='1'
rule guests_allow_dhcp_server 'GUESTS-Allow-DHCP-Server' guests '' udp '67-68' ACCEPT
uci set firewall.guests_allow_dhcp_server.family='ipv4'
uci set firewall.guests_allow_dhcp_server.enabled='1'
# With the captive portal enabled, guest internet access is granted per client by
# openNDS after login; these blanket allows would bypass that and are skipped.
if [ "${OWRT_OPENNDS_ENABLED:-false}" != "true" ] || [ "${OWRT_OPENNDS_IFACE:-guests}" != "guests" ]; then
rule guests_to_wan_allow_ntp 'GUESTS-to-WAN-Allow-NTP' guests wan udp '123' ACCEPT
rule guests_to_wan_allow_do53 'GUESTS-to-WAN-Allow-Do53' guests wan 'udp,tcp' '53' ACCEPT
rule guests_to_wan_allow_doh 'GUESTS-to-WAN-Allow-DoH' guests wan tcp '443' ACCEPT
rule guests_to_wan_allow_dot 'GUESTS-to-WAN-Allow-DoT' guests wan tcp '853' ACCEPT
rule guests_to_wan_allow_doq 'GUESTS-to-WAN-Allow-DoQ' guests wan udp '784' ACCEPT
rule guests_to_wan_allow_http 'GUESTS-to-WAN-Allow-HTTP' guests wan tcp '80' ACCEPT
rule guests_to_wan_allow_https 'GUESTS-to-WAN-Allow-HTTPS' guests wan tcp '443' ACCEPT
fi
fi

# --- PROD rules ---------------------------------------------------------------
if vlan_enabled prod; then
rule prod_block_ssh 'PROD-Block-SSH' prod '' tcp '22' REJECT
uci set firewall.prod_block_ssh.enabled='1'
rule prod_deny_luci_http 'PROD-Deny-LuCI-HTTP' prod '' tcp '80' REJECT
uci set firewall.prod_deny_luci_http.enabled='1'
rule prod_deny_luci_https 'PROD-Deny-LuCI-HTTPS' prod '' tcp '443' REJECT
uci set firewall.prod_deny_luci_https.enabled='1'
fi

# --- DEV rules ----------------------------------------------------------------
if vlan_enabled dev; then
rule dev_block_ssh 'DEV-Block-SSH' dev '' tcp '22' REJECT
uci set firewall.dev_block_ssh.enabled='1'
rule dev_deny_luci_http 'DEV-Deny-LuCI-HTTP' dev '' tcp '80' REJECT
uci set firewall.dev_deny_luci_http.enabled='1'
rule dev_deny_luci_https 'DEV-Deny-LuCI-HTTPS' dev '' tcp '443' REJECT
uci set firewall.dev_deny_luci_https.enabled='1'
fi

# --- IOT rules ----------------------------------------------------------------
if vlan_enabled iot; then
rule iot_allow_icmpv4 'IOT-Allow-ICMPv4' iot '' icmp '' ACCEPT
uci set firewall.iot_allow_icmpv4.family='ipv4'
uci set firewall.iot_allow_icmpv4.enabled='1'
rule iot_allow_dhcp_server 'IOT-Allow-DHCP-Server' iot '' udp '67-68' ACCEPT
uci set firewall.iot_allow_dhcp_server.family='ipv4'
uci set firewall.iot_allow_dhcp_server.enabled='1'

rule iot_to_wan_allow_ntp 'IOT-to-WAN-Allow-NTP' iot wan udp '123' ACCEPT
rule iot_to_wan_allow_do53 'IOT-to-WAN-Allow-Do53' iot wan 'udp,tcp' '53' ACCEPT
rule iot_to_wan_allow_doh 'IOT-to-WAN-Allow-DoH' iot wan tcp '443' ACCEPT
rule iot_to_wan_allow_dot 'IOT-to-WAN-Allow-DoT' iot wan tcp '853' ACCEPT
rule iot_to_wan_allow_doq 'IOT-to-WAN-Allow-DoQ' iot wan udp '784' ACCEPT
rule iot_to_wan_allow_http 'IOT-to-WAN-Allow-HTTP' iot wan tcp '80' ACCEPT
rule iot_to_wan_allow_https 'IOT-to-WAN-Allow-HTTPS' iot wan tcp '443' ACCEPT

rule iot_to_lan_allow_ha 'IOT-to-LAN-Allow-HA' iot lan tcp '8123' ACCEPT
uci set firewall.iot_to_lan_allow_ha.dest_ip="${OWRT_IOT_HA_DEST_IP}"
uci set firewall.iot_to_lan_allow_ha.enabled='1'
rule iot_to_lan_allow_mdns 'IOT-to-LAN-Allow-mDNS' iot lan udp '5353' ACCEPT
uci set firewall.iot_to_lan_allow_mdns.enabled='1'
rule iot_to_lan_allow_ssdp 'IOT-to-LAN-Allow-SSDP' iot lan udp '1900' ACCEPT
uci set firewall.iot_to_lan_allow_ssdp.enabled='1'
rule iot_to_lan_allow_mqtt 'IOT-to-LAN-Allow-MQTT' iot lan tcp '1883' ACCEPT
uci set firewall.iot_to_lan_allow_mqtt.enabled='1'
rule iot_to_lan_allow_mqtt_tls 'IOT-to-LAN-Allow-MQTT-TLS' iot lan tcp '8883' ACCEPT
uci set firewall.iot_to_lan_allow_mqtt_tls.enabled='1'
rule iot_to_lan_allow_coap 'IOT-to-LAN-Allow-CoAP' iot lan udp '5683' ACCEPT
uci set firewall.iot_to_lan_allow_coap.enabled='1'
rule iot_to_lan_allow_coap_dtls 'IOT-to-LAN-Allow-CoAP-DTLS' iot lan udp '5684' ACCEPT
uci set firewall.iot_to_lan_allow_coap_dtls.enabled='1'
rule iot_to_lan_allow_homekit 'IOT-to-LAN-Allow-HomeKit' iot lan 'tcp,udp' '51826-51827' ACCEPT
uci set firewall.iot_to_lan_allow_homekit.enabled='1'
rule iot_to_lan_allow_zigbee_1 'IOT-to-LAN-Allow-Zigbee-1' iot lan udp '19788' ACCEPT
uci set firewall.iot_to_lan_allow_zigbee_1.enabled='1'
rule iot_to_lan_allow_zigbee_2 'IOT-to-LAN-Allow-Zigbee-2' iot lan udp '48899' ACCEPT
uci set firewall.iot_to_lan_allow_zigbee_2.enabled='1'
fi

after="$(uci export firewall 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit firewall
    service firewall restart
    echo "__CHANGED__"
else
    uci revert firewall 2>/dev/null || true
    echo "__OK__"
fi
