# Network & VLANs

Owned by the `network` role (`roles/network/templates/network.j2` for the UCI
config and `roles/network/files/preflight.py` for the read-only topology probe);
see [architecture.md](architecture.md) for the convergence contract. `network`
is a [dangerous slice](../AGENTS.md): it rebuilds the management IP.

## VLAN table

`network_vlans` is the per-zone store: each entry has `id` (the 802.1Q tag), an
`ipv4` address and three flags. `enabled` gates whether the
network/dhcp/wireless/firewall slices configure the VLAN (`lan` is always on);
`ipv6` and `roaming` opt a VLAN into the global `network_ipv6_enabled` /
`wifi_roaming_enabled` switches. A disabled VLAN is never configured, so it
leaves no stale address, zone or rule behind.

Each entry also carries the wireless policy: `wifi` (create SSIDs), `isolate`
(Wi-Fi and bridge client isolation) and `2g_only` (2.4 GHz only). Firewall
policy is not expressed here; it lives only in `firewall_custom_rules` (see
[firewall.md](firewall.md)).

## Reserved VLAN IDs

- **VLAN 1** stays out of the plan: it is the default untagged VLAN on switches
  and bridges.
- **VLAN 999** is reserved for the switch-side parking PVID and is the default
  `network_blackhole_vlan`. Never assign it to a business VLAN and never tag it
  on an inter-switch link.
- `network_blackhole_vlan` must be in 2-4094 and must not collide with an active
  VLAN. Active VLAN IDs must be unique in 1-4094. `playbooks/validate_knobs.yml`
  rejects any violation, including a business VLAN 999.

The switch configuration is external to this repository; the validator reserves
the number but cannot inspect the switch itself.

## WAN

`network_wan_proto` is `pppoe | dhcp | static | none`:

- `pppoe` — the main router; `vault_pppoe_username` / `vault_pppoe_password` (vault)
  are then REQUIRED (the `secrets` slice asserts this for a `router`).
- `static` — uses `network_wan_ipaddr` / `network_wan_netmask` /
  `network_wan_gateway` / `network_wan_dns`.
- `dhcp` — the typical bypass-router WAN.
- `none` — no routed WAN (forced in AP mode).

## AP uplink gateway

A pure AP is an L2 device: `network_mode: ap` forces `network_wan_proto: none`,
so no WAN interface exists to install a default route or a resolver. In AP mode
`network_wan_gateway` is written as `gateway` on the `lan` management VLAN, and
`network_wan_dns` provides the resolvers (empty = the gateway, since the main
router is the only DNS server on an AP). Without a gateway the AP still serves
its bridges, but `apk update`, NTP and Attended Sysupgrade cannot reach the
internet.

## IPv6

`network_ipv6_enabled` (default `true`) is a single global switch: it gates the
WAN6 DHCPv6 + prefix-delegation client, the per-VLAN `ip6assign` (only for VLANs
whose `ipv6` flag is true) and router advertisements, and sets
`firewall.disable_ipv6` plus the kernel sysctls. There is no separate per-WAN6
toggle. On PPPoE it also sets the link's IPv6CP option: without IPv6CP the
`pppoe-wan` device has no IPv6 link-local address and the WAN6 client cannot
run. `network_wan6_prefix_length` sets the minimum accepted PD length;
`network_require_wan` / `network_require_ipv6` choose fail vs warn when the
uplink does not come up.

## Port topology

`network_ports` declares the Ethernet port roles for a router and an AP alike:
`wan` (the routed WAN device, router only, at most one), `trunk` (tagged for
every active VLAN, exactly one when the list is declared — on an AP it is the
cable to the main router), `access` (untagged for one active VLAN; `vlan` is
required) and `parked` (explicitly unassigned). Empty `network_ports` keeps the
auto-detection from `/etc/board.json`; a declared list must list each port once
and parks every undeclared Ethernet port on `network_blackhole_vlan`. The
`preflight` slice rejects a Wi-Fi session, a single-arm router, legacy
`swconfig`, an unknown or duplicate port, and an access port on a disabled
VLAN. In AP mode the bridge is the trunk plus the access ports, and the former
WAN port is the trunk rather than a routed interface. The older
`network_wan_device` / `network_lan_ports` / `network_ap_access_ports` knobs map
onto the `wan` / `trunk` / `access` roles.

```yaml
# Router: a routed WAN and a trunk to the switch
network_ports:
  - { port: eth1, role: wan }
  - { port: eth0, role: trunk }
# AP: the cable to the main router plus untagged access ports
network_ports:
  - { port: eth1, role: trunk }
  - { port: lan1, role: access, vlan: lan }
  - { port: lan2, role: access, vlan: kid }
```

Packet steering is sized from
`network_steering_ram_percent`; `network_dnsmasq_port` and
`network_domain_suffix` feed the DHCP/DNS slice. Internal service zones are
operator knobs, not resolver rewrites: `dhcp_zone_addresses` renders one
`list address '<domain>/<address>'` per entry into every dnsmasq instance, which
covers the apex and every subdomain, and AdGuard Home forwards each zone to
`127.0.0.1:54` instead of synthesizing answers.

## Management address change

The role applies `network_vlans.lan.ipv4` and does **not** follow the management
address mid-play: it never rewrites `ansible_host`, never resets the connection
and never edits `known_hosts`. A run that moves the LAN address away from
`ansible_host` therefore ends with the network restart step unreachable, and the
play fails with one actionable message: set `ansible_host` to the new address in
the gitignored `inventory/hosts.yml`, then re-run. The controller needs a route
to the new subnet.

`known_hosts` is keyed by host and port, so the new address needs its own entry
even though the device key does not change: run `make hostkeys` once the
inventory carries the new address.
