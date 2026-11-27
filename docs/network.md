# Network & VLANs

Owned by the `network` role (`roles/network/templates/network.j2` for the UCI
config and `roles/network/files/preflight.py` for the read-only topology probe);
see [architecture.md](architecture.md) for the convergence contract. `network`
is a [dangerous slice](../AGENTS.md): it rebuilds the management IP.

## VLAN table

`network.interfaces` is the per-zone store: each entry with an `id` is a VLAN
and carries the 802.1Q tag, an `ipv4` address and two flags. `enabled` gates
whether the network/dhcp/wireless/firewall slices configure the VLAN (`lan` is
always on); `ipv6` opts a VLAN into the global `network.ipv6.enabled` switch.
`network.netmask` is shared by every VLAN interface. A disabled VLAN is never
configured, so it leaves no stale address, zone or rule behind.

`network.interfaces.wan` is the routed uplink, not a VLAN: it has no `id`, so it
is not part of the VLAN set.

The wireless policy (SSIDs, bands, WPA mode, client isolation, roaming) is not
expressed here; it lives in `wireless.interfaces` (see [wireless.md](wireless.md)).
Firewall policy is not expressed here either; it lives only in
`firewall.custom_rules` (see [firewall.md](firewall.md)).

## Reserved VLAN IDs

- **VLAN 1** stays out of the plan: it is the default untagged VLAN on switches
  and bridges.
- **VLAN 999** is reserved for the switch-side parking PVID and is the default
  `network.devices.blackhole_vlan`. Never assign it to a business VLAN and never
  tag it on an inter-switch link.
- `network.devices.blackhole_vlan` must be in 2-4094 and must not collide with
  an active VLAN. Active VLAN IDs must be unique in 1-4094.
  `playbooks/validate_knobs.yml` rejects any violation, including a business
  VLAN 999.

The switch configuration is external to this repository; the validator reserves
the number but cannot inspect the switch itself.

## WAN

`network.interfaces.wan.proto` is `pppoe | dhcp | static | none`:

- `pppoe` — the main router; `vault_pppoe_username` / `vault_pppoe_password`
  (vault) are then REQUIRED (the `secrets` slice asserts this for a `router`).
- `static` — uses `network.interfaces.wan.ipv4` / `.netmask` / `.gateway` /
  `.dns`.
- `dhcp` — the typical bypass-router WAN.
- `none` — no routed WAN (forced in AP mode).

## AP uplink gateway

A pure AP is an L2 device: `network.mode: ap` forces
`network.interfaces.wan.proto: none`, so no WAN interface exists to install a
default route or a resolver. In AP mode `network.interfaces.wan.gateway` is
written as `gateway` on the `lan` management VLAN, and `.dns` provides the
resolvers (empty = the gateway, since the main router is the only DNS server on
an AP). Without a gateway the AP still serves its bridges, but `apk update`, NTP
and Attended Sysupgrade cannot reach the internet.

## IPv6

`network.ipv6.enabled` (default `true`) is a single global switch: it gates the
WAN6 DHCPv6 + prefix-delegation client, the per-VLAN `ip6assign` (only for VLANs
whose `ipv6` flag is true) and router advertisements, and sets
`firewall.disable_ipv6` plus the kernel sysctls. There is no separate per-WAN6
toggle. On PPPoE it also sets the link's IPv6CP option: without IPv6CP the
`pppoe-wan` device has no IPv6 link-local address and the WAN6 client cannot
run. `network.ipv6.wan6_prefix_length` sets the minimum accepted PD length;
`network.checks.require_wan` / `.require_ipv6` choose fail vs warn when the
uplink does not come up.

## Port topology

`network.devices.ports` declares the Ethernet port roles for a router and an AP
alike: `wan` (the routed WAN device, router only, at most one), `trunk` (tagged
for every active VLAN, exactly one when the list is declared — on an AP it is
the cable to the main router), `access` (untagged for one active VLAN; `vlan` is
required) and `parked` (explicitly unassigned). Empty list keeps the
auto-detection from `/etc/board.json`; a declared list must list each port once
and parks every undeclared Ethernet port on
`network.devices.blackhole_vlan`. The `preflight` slice rejects a Wi-Fi session,
a single-arm router, legacy `swconfig`, an unknown or duplicate port, and an
access port on a disabled VLAN. In AP mode the bridge is the trunk plus the
access ports, and the former WAN port is the trunk rather than a routed
interface.

```yaml
network:
  devices:
    # Router: a routed WAN and a trunk to the switch
    ports:
      - { port: eth1, role: wan }
      - { port: eth0, role: trunk }
```

```yaml
network:
  devices:
    # AP: the cable to the main router plus untagged access ports
    ports:
      - { port: eth1, role: trunk }
      - { port: lan1, role: access, vlan: lan }
      - { port: lan2, role: access, vlan: kid }
```

Packet steering is sized from `network.globals.steering_ram_percent`;
`dhcp.dnsmasq.port` and `dhcp.dnsmasq.domain` feed the DHCP/DNS slice. Internal
service zones are operator knobs, not resolver rewrites:
`dhcp.dnsmasq.addresses` renders one `list address '<domain>/<address>'` per
entry into every dnsmasq instance, which covers the apex and every subdomain,
and AdGuard Home forwards each zone to `127.0.0.1:54` instead of synthesizing
answers.

## Management address change

The role applies `network.interfaces.lan.ipv4` and does **not** follow the
management address mid-play: it never rewrites `ansible_host`, never resets the
connection and never edits `known_hosts`. A run that moves the LAN address away
from `ansible_host` therefore ends with the network restart step unreachable, and
the play fails with one actionable message: set `ansible_host` to the new address
in the gitignored `inventory/hosts.yml`, then re-run. The controller needs a route
to the new subnet.

`known_hosts` is keyed by host and port, so the new address needs its own entry
even though the device key does not change: run `make hostkeys` once the
inventory carries the new address.

## Migrating an existing host file

The flat `network_*`/`dhcp_*` keys were replaced by the nested block. Move them
as follows (values are unchanged):

| Old key | New key |
| --- | --- |
| `network_enabled` | `network.enabled` |
| `network_mode` | `network.mode` |
| `network_vlans.<zone>` | `network.interfaces.<zone>` |
| `network_netmask` | `network.netmask` |
| `network_ports` | `network.devices.ports` |
| `network_blackhole_vlan` | `network.devices.blackhole_vlan` |
| `network_steering_ram_percent` | `network.globals.steering_ram_percent` |
| `network_wan_proto` | `network.interfaces.wan.proto` |
| `network_wan_ipaddr` | `network.interfaces.wan.ipv4` |
| `network_wan_netmask` | `network.interfaces.wan.netmask` |
| `network_wan_gateway` | `network.interfaces.wan.gateway` |
| `network_wan_dns` | `network.interfaces.wan.dns` |
| `network_ipv6_enabled` | `network.ipv6.enabled` |
| `network_wan6_prefix_length` | `network.ipv6.wan6_prefix_length` |
| `network_require_wan` | `network.checks.require_wan` |
| `network_require_ipv6` | `network.checks.require_ipv6` |
| `dhcp_enabled` | `dhcp.enabled` |
| `network_dnsmasq_port` | `dhcp.dnsmasq.port` |
| `network_domain_suffix` | `dhcp.dnsmasq.domain` |
| `dhcp_zone_addresses` | `dhcp.dnsmasq.addresses` |
