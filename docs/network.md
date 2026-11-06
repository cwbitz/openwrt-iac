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

## WAN

`network_wan_proto` is `pppoe | dhcp | static | none`:

- `pppoe` — the main router; `vault_pppoe_username` / `vault_pppoe_password` (vault)
  are then REQUIRED (the `secrets` slice asserts this for a `router`).
- `static` — uses `network_wan_ipaddr` / `network_wan_netmask` /
  `network_wan_gateway` / `network_wan_dns`.
- `dhcp` — the typical bypass-router WAN.
- `none` — no routed WAN (forced in AP mode).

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

The `preflight` slice resolves the WAN/LAN ports from `/etc/board.json` (or from
`network_wan_device` / `network_lan_ports` when set) and rejects a Wi-Fi session,
a single-arm router and legacy `swconfig`. In AP mode the uplink (trunk) is taken
first and the first remaining port becomes the untagged `lan` access port; extra
LAN ports are parked on `network_blackhole_vlan`. Packet steering is sized from
`network_steering_ram_percent`; `network_dnsmasq_port` and
`network_domain_suffix` feed the DHCP/DNS slice.

## Management address change

The role applies `network_vlans.lan.ipv4` and does **not** follow the management
address mid-play: it never rewrites `ansible_host`, never resets the connection
and never edits `known_hosts`. A run that moves the LAN address away from
`ansible_host` therefore ends with the network restart step unreachable, and the
play fails with one actionable message: set `ansible_host` to the new address in
the gitignored `inventory/hosts.yml`, then re-run. The controller needs a route
to the new subnet.

`known_hosts` is keyed by host and port, so the new address needs its own entry
even though the device key does not change: run `make hostkey-init` once the
inventory carries the new address.
