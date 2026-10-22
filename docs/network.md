# Network & VLANs

Owned by the `network` slice (`roles/openwrt/files/network.sh`); see
[architecture.md](architecture.md) for the convergence contract. `network` is a
[dangerous slice](../AGENTS.md): it rebuilds the management IP.

## VLAN table

`network_vlans` is the per-zone store: each entry has `id` (the 802.1Q tag), an
`ipv4` address and three flags. `enabled` gates whether the
network/dhcp/wireless/firewall slices configure the VLAN (`lan` is always on);
`ipv6` and `roaming` opt a VLAN into the global `network_ipv6_enabled` /
`wifi_roaming_enabled` switches. A disabled VLAN is never configured, so it
leaves no stale address, zone or rule behind.

## WAN

`network_wan_proto` is `pppoe | dhcp | static | none`:

- `pppoe` — the main router; `pppoe_username` (main.yml) / `vault_pppoe_password` are
  then REQUIRED (the `secrets` slice asserts this for a `router`).
- `static` — uses `network_wan_ipaddr` / `network_wan_netmask` /
  `network_wan_gateway` / `network_wan_dns`.
- `dhcp` — the typical bypass-router WAN.
- `none` — no routed WAN (forced in AP mode).

## IPv6

`network_ipv6_enabled` (default `true`) is a single global switch: it gates the
WAN6 DHCPv6 + prefix-delegation client, the per-VLAN `ip6assign` (only for VLANs
whose `ipv6` flag is true) and router advertisements, and sets
`firewall.disable_ipv6` plus the kernel sysctls. There is no separate per-WAN6
toggle. `network_wan6_prefix_length` sets the minimum accepted PD length;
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

`network.sh` may move the LAN management address during a run. The role reads the
device's currently applied `network.lan.ipaddr` before the script and only
switches when `ansible_host` is that same IPv4 literal and
`network_vlans.lan.ipv4` (prefix stripped) is different. It then waits on the
control node for the new address and `ansible_port` (default 22) to accept TCP,
switches `ansible_host` for the rest of the run, resets the SSH connection and
prints the change. The wait fails with an actionable message when the new address
stays unreachable. The role never edits `inventory/hosts.yml`: update
`ansible_host` there before the next run.

`network_follow_management_ip` (default `true`) opts out of the switch for
public, VPN or port-forwarded management, where `ansible_host` is deliberately
not the LAN address. Automatic switching also requires an IPv4 literal in
`ansible_host`; a hostname (or an IPv6 literal) leaves the connection untouched,
so the remainder of that run still uses the old address — update the inventory
yourself in that case. The controller must have a route to the new subnet. Check
mode skips the switch, because the `script` task does not apply the new network
configuration.

Before the switch the old management address must already be trusted in
`known_hosts` (`make hostkey-init`). The role scans the new address and refuses
to switch unless its key matches the old address's key; on success it records the
new address atomically. This prevents silently trusting a reused address that
still has an old, different key. If the old entry is missing, run
`make hostkey-init` while the old address is still reachable.
