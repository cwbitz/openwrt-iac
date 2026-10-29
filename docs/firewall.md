# Firewall

Owned by the `firewall` role (`roles/firewall/files/firewall.sh`), which rebuilds
the managed `/etc/config/firewall` sections and only commits + restarts when they
differ. `firewall` is a [dangerous slice](../AGENTS.md): a bad zone/forwarding
matrix can lock you out of SSH/LuCI.

## Modes

- **Router** — hardened defaults (drop invalid, SYN-flood protection, no flow
  offloading), a `wan` zone (masquerading, reject input/forward) and one zone per
  enabled VLAN. `lan kid prod dev` are trusted-in zones; `guest` and `iot` reject
  input. The forwarding matrix reaches `wan` from every enabled VLAN and lets
  `lan` reach the others.
- **AP** — no zones at all: a fully permissive LAN-only firewall, since the main
  router enforces policy at L2.

## Rule blocks

Only **enabled** VLANs get zones, forwardings and rules (a disabled zone carries
no stale config): WAN allow-lists (ICMP/ICMPv6/IGMP/DHCP clients),
`KID`/`PROD`/`DEV` SSH + LuCI blocks, `GUEST` (ICMP/DHCP, plus WAN NTP/Do53/DoH/
DoT/DoQ/HTTP/HTTPS unless openNDS authorises the zone), and `IOT` (ICMP/DHCP,
the same WAN allows, and explicit LAN allows for the smart-home protocols). The
IoT→LAN Home-Assistant allow rule targets `firewall_iot_ha_dest_ip` (derived from
the LAN subnet by default; set it explicitly or leave it unset to drop the dest
restriction).

When `network_ipv6_enabled` is false, IPv6 filtering is disabled entirely. When
openNDS manages a captive-portal zone, that zone is authorised by openNDS
(nftables fwmark) instead of an fw4 forwarding and its blanket guest allows are
skipped so clients cannot bypass the portal login (see [services.md](services.md)).
