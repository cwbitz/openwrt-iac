# Network & VLANs

Owned by the `network` role (`roles/network/templates/network.j2` for the UCI
config and `roles/network/files/preflight.py` for the read-only topology probe);
see [architecture.md](architecture.md) for the convergence contract.

## VLAN table

`network.interface` mirrors `/etc/config/network`: one key per logical
interface (`lan`, `kid`, ..., `wan`). Every non-WAN entry with a
`device: br-lan.<id>` carries the 802.1Q tag `<id>` in its raw device name and
its own raw options: `proto: static`, `ipaddr`, `netmask` and `ip6assign`
(`0`/`none` turns IPv6 off for that VLAN, any other value enables it when the
global switch is on). `enable` is the per-zone project gate: it controls
whether the network/dhcp/wireless/firewall slices configure the VLAN (`lan` is
always on). A disabled VLAN is never configured, so it leaves no stale address,
zone or rule behind. The optional `dhcp`/`dhcpv4` raw options pass through to
the same interface planner.

`network.interface.wan` is the routed uplink, not a VLAN. `proto` is
`pppoe | dhcp | static | none`; `ipaddr` / `netmask` / `gateway` / `dns` are its
raw options.

The wireless policy (SSIDs, bands, WPA mode, client isolation, roaming) is not
expressed here; it lives in `wireless.wifi-iface` (see [wireless.md](wireless.md)).
Firewall policy is not expressed here either; it lives only in
`firewall.rule` (see [firewall.md](firewall.md)).

## External proxy policy routing (`external_proxy`)

`external_proxy` sends internet-bound traffic from selected VLANs to an external
transparent proxy gateway (honk, sing-box, or any gateway that forwards the
traffic without terminating it at the router). The service marks TCP/UDP
packets in the `prerouting` hook with `fwmark 1`, installs
`ip rule fwmark 0x1 lookup 100`, and puts a default route in table 100 via the
gateway's transit address. `external_proxy.enable` and `honk.enable` are
mutually exclusive on the same host: both intercept forwarded LAN traffic, and
the knob validation plus both roles reject the combination.

Only a connection a client opens is marked (`ct state new`); the mark is also
stored in the connection tracking entry, and later packets of that connection
reuse it. A connection opened from outside — the reply of a port forward — has
no conntrack mark, so it stays on the main table and the WAN NAT state keeps
matching. That is what lets a forwarded port still work when its VLAN is
policy-routed. ICMP is not marked: transparent proxies generally do not forward
it, so ping and `tracert` stay on the main table.

`external_proxy.sources` names VLANs; `external_proxy.exclude_sources` lists
addresses that are never marked. The proxy's own egress address must stay in
`exclude_sources` when it forwards without SNAT, because the preserved client
source would otherwise be routed back to the proxy. Private destinations,
multicast (`224.0.0.0/4`), limited broadcast (`255.255.255.255/32`) and the
transit network are never marked, so IPv4 mDNS stays on the local bridge and
reaches the mDNS repeater instead of the proxy gateway.

A marked packet that becomes local after DNAT falls through to the main table
through `throw` routes in table 100, so NAT reflection and other local
destinations do not take the proxy default.

`external_proxy.enable: false` stops and disables the service and removes the
rule, the table and the nft table.

### Failover, DNS fallback and alerts

When `external_proxy` is enabled, `external_proxy.failover` installs the
`external-proxy-failover` procd watcher. It probes the proxy gateway (or
`failover.monitor` when set) every `interval` seconds and changes state after
`failures` consecutive failed probes or `successes` consecutive successful ones:

- It rewrites the policy table's IPv4 and IPv6 default route. On failure it
  copies the WAN's current main-table default gateway into table `table`, so
  clients keep internet access through WAN (fail-open) instead of blackholing;
  when the proxy answers again it restores the route via `gateway` / `gateway6`.
- While `failover.dns.enable` is true, it switches the proxy DNS upstream entry
  (`failover.dns.proxy`, defaulting to `gateway:53535` in `host:port` form) to
  `failover.dns.fallback` in AdGuard Home's `dns.upstream_dns` and in each
  dnsmasq `list server`, then restarts the affected resolver. It restores the
  proxy upstream when the proxy returns. Unrelated forwarders and local zones
  stay untouched. The switch matches `host:port` for AGH and `host#port` for
  dnsmasq.
- When `failover.alert.enable` is true, state transitions POST a notification
  to `https://<alert.url>/<alert.topic>` through `curl` (the role installs
  `curl` and `ca-bundle` only for this path). `alert.username` is optional; when
  set, the password comes from `vault_external_proxy_ntfy_password` in the host
  vault. Logs also go to `logread` with tag `external-proxy-failover`.

`failover.monitor`, `gateway`, the DNS endpoints and the alert URL/topic are
validated before a run. The watcher and its configuration are removed when the
slice or failover is disabled.

```yaml
external_proxy:
  enable: true
  gateway: 192.168.254.2
  # ...
  failover:
    enable: true
    monitor: ""              # empty probes the proxy gateway
    interval: 5
    failures: 3
    successes: 2
    dns:
      enable: true
      proxy: ""              # empty derives 192.168.254.2:53535
      fallback: 223.5.5.5:53
    alert:
      enable: false
      url: ""
      topic: ""
      username: ""
```

This is the OpenWrt counterpart of OPNsense's gateway group, Unbound
`forward-first` and Monit ntfy alert. Ansible only configures it; probing,
route/DNS switching and notifications run continuously on the device without
another deployment.

IPv6 enters the proxy only through `external_proxy.sources6`, and the LAN
resolver has to match that choice. One of two layouts, never a mix:

- **IPv6 through the proxy** (`sources6` names the client VLANs): the client
  VLANs keep their native prefix, every v6 packet is marked like IPv4, and the
  gateway decides per flow. Only this layout may answer AAAA.
- **IPv6 direct** (`sources6: []`, the default): the client VLANs keep their
  native IPv6 default route, which bypasses the proxy, so the LAN resolver must
  answer no AAAA record (`dns.aaaa_disabled: true` in the AdGuard Home
  configuration). An AAAA answer then moves a dual-stack client off the proxied
  IPv4 path, and every dual-stack foreign destination fails closed — region
  block, connection reset or blackhole — while the IPv4-proxied traffic stays
  healthy.

`playbooks/validate_knobs.yml` fails the run when the two disagree. Carrying the
marked v6 traffic needs a gateway built for it: the transit address, the v6
egress path and the IPv6 routing rules on the gateway are outside this project,
so prove that path before filling `sources6`.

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

`network.interface.wan.proto` is `pppoe | dhcp | static | none`:

- `pppoe` — the main router; `vault_pppoe_username` / `vault_pppoe_password`
  (vault) are then REQUIRED (the `secrets` slice asserts this for a `router`).
- `static` — uses `network.interface.wan.ipaddr` / `.netmask` / `.gateway` /
  `.dns`.
- `dhcp` — the typical bypass-router WAN.
- `none` — no routed WAN (forced in AP mode).

## AP uplink gateway

A pure AP is an L2 device: `network.mode: ap` forces
`network.interface.wan.proto: none`, so no WAN interface exists to install a
default route or a resolver. In AP mode `network.interface.wan.gateway` is
written as `gateway` on the `lan` management VLAN, and `.dns` provides the
resolvers (empty = the gateway, since the main router is the only DNS server on
an AP). Without a gateway the AP still serves its bridges, but `apk update`, NTP
and Attended Sysupgrade cannot reach the internet.

The slice keeps that route converged: it re-installs it when the kernel route
table lost it while netifd still reports it, and fails the run when the route
cannot be restored. A silently lost default route breaks every off-subnet
management path (syslog, Prometheus scrape, NTP, Attended Sysupgrade) while SSH
from the AP's own subnet keeps working.

## IPv6

`network.ipv6.enable` (default `true`) is a single global switch: it gates the
WAN6 DHCPv6 + prefix-delegation client, the per-VLAN `ip6assign` (only for
interfaces whose `ip6assign` is not `0`) and router advertisements, and sets
`firewall.disable_ipv6` plus the kernel sysctls. There is no separate per-WAN6
toggle. On PPPoE it also sets the link's IPv6CP option: without IPv6CP the
`pppoe-wan` device has no IPv6 link-local address and the WAN6 client cannot
run. `network.ipv6.wan6_prefix_length` sets the minimum accepted PD length;
`network.checks.require_wan` / `.require_ipv6` choose fail vs warn when the
uplink does not come up.

A VLAN keeps `ip6assign: '0'` when its access control is IPv4-only. The guest
VLAN is the case that matters: openNDS authorises a client by its IPv4 address,
so a global IPv6 address would carry the traffic past the portal entirely. An
interface with `ip6assign 0` gets no global address and no router
advertisement, so no client on it ever receives a global address.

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

A trunk may additionally name one active VLAN as `native`. That VLAN is then an
untagged member of the trunk with the PVID (an 802.1Q native VLAN) while every
other active VLAN stays tagged, which matches a switch port that carries the
management VLAN untagged:

```yaml
network:
  devices:
    ports:
      - { port: eth1, role: wan }
      - { port: eth0, role: trunk, native: lan }
```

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

Packet steering mode is fixed at `2`; `network.globals.steering_ram_percent`
sizes the `steering_flows` table. `dhcp.dnsmasq.port` and
`dhcp.dnsmasq.domain` feed the DHCP/DNS slice. Internal
service zones are operator knobs, not resolver rewrites:
`dhcp.dnsmasq.address` renders one raw `list address '/<domain>/<address>'` per
entry into every dnsmasq instance, which covers the apex and every subdomain;
the `adguardhome` role merges each such zone into AdGuard Home's
`dns.upstream_dns` as `[/<domain>/]127.0.0.1:<dnsmasq port>` automatically
instead of synthesizing answers. `dhcp.dnsmasq.domain_search` renders
`list dhcp_option_force
'119,<comma-separated domains>'` in every `config dhcp` section, so clients
receive the internal DNS search list (option 119) in addition to their own
VLAN's option 15 domain.

## Management address change

The role applies `network.interface.lan.ipaddr` and does **not** follow the
management address mid-play: it never rewrites `ansible_host`, never resets the
connection and never edits `known_hosts`. A run that applies a LAN address
different from `ansible_host` schedules the network restart and then fails with
one actionable message: set `ansible_host` to the new address in the gitignored
`inventory/hosts.yml`, then re-run. The controller needs a route to the new
subnet.

`known_hosts` is keyed by host and port, so the new address needs its own entry
even though the device key does not change: run `make hostkeys` once the
inventory carries the new address.
