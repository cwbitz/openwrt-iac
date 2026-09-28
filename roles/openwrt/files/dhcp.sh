#!/bin/sh
# OpenWrt DHCP/DNS configuration: one dnsmasq instance per network zone, a DHCP
# server per zone (with router/DNS/domain options) and cross-zone name
# resolution from the LAN zone. odhcpd handles stateful/stateless IPv6. Also
# enables and starts AdGuard Home (the upstream resolver on 127.0.0.1).
set -eu

[ -f /etc/config/dhcp.orig ] || cp -p /etc/config/dhcp /etc/config/dhcp.orig
ipv6_enabled="${OWRT_IPV6_ENABLED:-true}"

vlan_field() {
    for rec in $OWRT_VLANS; do
        n="${rec%%:*}"
        rest="${rec#*:}"
        id="${rest%%:*}"
        rest="${rest#*:}"
        ipv4="${rest%%:*}"
        ipv6="${rest##*:}"
        if [ "$n" = "$1" ]; then
            case "$2" in
                ipv4) echo "$ipv4" ;;
                ipv6) echo "$ipv6" ;;
            esac
            return 0
        fi
    done
    return 0
}

before="$(uci export dhcp 2>/dev/null | md5sum)"

# --- Rebuild the managed sections ---------------------------------------------
for section in $(uci show dhcp 2>/dev/null | cut -d'=' -f1 | cut -d. -f1,2 | sort -u); do
    uci -q delete "$section" 2>/dev/null || true
done

uci set dhcp.odhcpd=odhcpd
uci set dhcp.odhcpd.maindhcp='0'
uci set dhcp.odhcpd.leasefile='/tmp/hosts/odhcpd'
uci set dhcp.odhcpd.leasetrigger='/usr/sbin/odhcpd-update'
uci set dhcp.odhcpd.piodir='/tmp/odhcpd-piodir'
uci set dhcp.odhcpd.enable_tz='1'
uci set dhcp.odhcpd.loglevel='4'

suffix="$OWRT_DOMAIN_SUFFIX"

for iface in $OWRT_ENABLED_VLANS; do
    ip_addr="$(vlan_field "$iface" ipv4)"
    ipv6="$(vlan_field "$iface" ipv6)"
    domain="${iface}.${suffix}"
    instance="dnsmasq_${iface}"

    uci set "dhcp.${instance}=dnsmasq"
    uci add_list "dhcp.${instance}.interface=${iface}"
    uci set "dhcp.${instance}.nonwildcard=1"
    uci add_list "dhcp.${instance}.listen_address=${ip_addr}"
    # The lan instance is the resolver AdGuard Home reaches for local names and
    # private PTR, so it must also listen on loopback (AGH forwards
    # [/<suffix>/] and local_ptr_upstreams to 127.0.0.1:<dnsmasq_port>). The
    # other zones keep loopback excluded to avoid several instances fighting
    # over 127.0.0.1:<dnsmasq_port>.
    if [ "$iface" = "lan" ]; then
        uci add_list "dhcp.${instance}.listen_address=127.0.0.1"
    else
        uci add_list "dhcp.${instance}.notinterface=loopback"
    fi
    uci set "dhcp.${instance}.port=${OWRT_DNSMASQ_PORT}"
    uci set "dhcp.${instance}.authoritative=1"
    uci set "dhcp.${instance}.leasefile=/tmp/dhcp.leases.${iface}"
    uci set "dhcp.${instance}.dhcpleasemax=512"
    uci set "dhcp.${instance}.readethers=0"
    uci set "dhcp.${instance}.domain=${domain}"
    uci set "dhcp.${instance}.expandhosts=1"
    uci set "dhcp.${instance}.add_local_domain=1"
    uci set "dhcp.${instance}.cachelocal=1"
    uci set "dhcp.${instance}.fqdn=1"
    uci set "dhcp.${instance}.localuse=0"
    uci set "dhcp.${instance}.local=/${domain}/"
    # No upstream: AdGuard Home fronts clients on :53 and only queries this
    # local-zone instance for local names/PTR. Pointing dnsmasq at AGH here
    # would loop `.internal` queries (AGH forwards `*.<suffix>` straight back).
    uci set "dhcp.${instance}.noresolv=1"
    uci set "dhcp.${instance}.domainneeded=1"
    uci set "dhcp.${instance}.rapidcommit=0"
    uci set "dhcp.${instance}.boguspriv=1"
    uci set "dhcp.${instance}.localise_queries=1"
    uci set "dhcp.${instance}.rebind_protection=1"
    uci set "dhcp.${instance}.filter_a=0"
    uci set "dhcp.${instance}.cachesize=1000"
    uci set "dhcp.${instance}.nonegcache=0"
    uci set "dhcp.${instance}.ednspacket_max=1232"
    uci set "dhcp.${instance}.enable_tftp=0"

    uci set "dhcp.${iface}=dhcp"
    uci set "dhcp.${iface}.interface=${iface}"
    uci set "dhcp.${iface}.networkid=${iface}"
    uci set "dhcp.${iface}.instance=${instance}"
    uci set "dhcp.${iface}.leasetime=12h"
    uci set "dhcp.${iface}.dhcpv4=server"
    uci add_list "dhcp.${iface}.dhcp_option=3,${ip_addr}"
    uci add_list "dhcp.${iface}.dhcp_option=6,${ip_addr}"
    uci add_list "dhcp.${iface}.dhcp_option=15,${iface}.${suffix}"
    uci set "dhcp.${iface}.dhcpv6=disabled"

    # RFC 8910 captive-portal identification (option 114) for the openNDS zone.
    # openNDS would manage this itself through dhcp_option_force, but this slice
    # owns /etc/config/dhcp, so the role sets it (openNDS dhcp_default_url_enable
    # is disabled) to keep the two from fighting over the same option. The CPD
    # FQDN is resolved explicitly because non-LAN instances set nohosts=1.
    if [ "$iface" = "${OWRT_OPENNDS_IFACE:-guests}" ] && [ "${OWRT_OPENNDS_ENABLED:-false}" = "true" ]; then
        uci add_list "dhcp.${iface}.dhcp_option_force=114,${OWRT_OPENNDS_CPD_URL:-http://status.client}"
        uci add_list "dhcp.${instance}.address=/${OWRT_OPENNDS_GATEWAY_FQDN:-status.client}/${ip_addr}"
    fi

    if [ "$iface" = "lan" ]; then
        uci set "dhcp.${instance}.localservice=1"
        uci set "dhcp.${instance}.add_local_fqdn=1"
        uci set "dhcp.${instance}.nohosts=0"
        uci set "dhcp.${instance}.filterwin2k=0"
        uci set "dhcp.${instance}.filter_aaaa=0"
        for other in $OWRT_ENABLED_VLANS; do
            [ "$other" = "lan" ] && continue
            other_ip="$(vlan_field "$other" ipv4)"
            uci add_list "dhcp.${instance}.server=/${other}.${suffix}/${other_ip}#${OWRT_DNSMASQ_PORT}"
        done
    else
        uci set "dhcp.${instance}.localservice=0"
        uci set "dhcp.${instance}.add_local_fqdn=0"
        uci set "dhcp.${instance}.nohosts=1"
        uci set "dhcp.${instance}.filterwin2k=1"
        uci set "dhcp.${instance}.filter_aaaa=1"
    fi

    if [ "$iface" = "dev" ]; then
        uci set "dhcp.${instance}.rebind_localhost=1"
    else
        uci set "dhcp.${instance}.rebind_localhost=0"
    fi

    if [ "$iface" = "iot" ]; then
        uci set "dhcp.${iface}.start=2"
        uci set "dhcp.${iface}.limit=254"
    else
        uci set "dhcp.${iface}.start=100"
        uci set "dhcp.${iface}.limit=150"
    fi

    if [ "$ipv6_enabled" = "true" ] && [ "$ipv6" = "1" ]; then
        uci set "dhcp.${iface}.ra=server"
        uci set "dhcp.${iface}.ra_slaac=1"
        uci set "dhcp.${iface}.ra_dns=0"
        uci set "dhcp.${iface}.ra_flags=none"
        uci set "dhcp.${iface}.ra_default=0"
        uci set "dhcp.${iface}.ra_hoplimit=0"
        uci set "dhcp.${iface}.ra_lifetime=1800"
        uci set "dhcp.${iface}.ra_offlink=0"
        uci set "dhcp.${iface}.ra_preference=high"
        uci set "dhcp.${iface}.ra_reachabletime=0"
        uci set "dhcp.${iface}.ra_retranstime=0"
        uci set "dhcp.${iface}.ra_useleasetime=0"
    else
        uci set "dhcp.${iface}.ra=disabled"
    fi
done

after="$(uci export dhcp 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit dhcp
    service odhcpd restart
    service dnsmasq restart
    changed=1
else
    uci revert dhcp 2>/dev/null || true
    changed=0
fi

if [ "$changed" = "1" ]; then
    echo "__CHANGED__"
else
    echo "__OK__"
fi
