# LuCI functional hierarchy and knob mapping

This page records the LuCI (OpenWrt 25.12) menu/tab tree this project follows,
and maps the parts that are exposed as operator knobs. Wireless, Interfaces,
DHCP/DNS and Firewall are implemented LuCI-shaped; the remaining families and
tabs below are marked role-internal or future.

## Main menu topology

```mermaid
graph TD
  L[LuCI] --> ST[Status]
  L --> SY[System]
  L --> NW[Network]
  L --> SV[Services]
  L --> VP[VPN]

  SY --> SY1[System]
  SY --> SY2[Administration]
  SY --> SY3[Software]
  SY --> SY4[Startup]
  SY --> SY5[Scheduled Tasks]
  SY --> SY6[Mount Points]
  SY --> SY7[LED Configuration]
  SY --> SY8[Backup / Flash Firmware]
  SY --> SY9[Reboot]

  NW --> NI[Interfaces]
  NW --> NWI[Wireless]
  NW --> NDH[DHCP / DNS]
  NW --> NR[Routing]
  NW --> NF[Firewall]
  NW --> ND[Diagnostics]
  NW --> NS[SQM]
  NW --> NH[Hostnames]

  NI --> NI1[Interfaces]
  NI --> NI2[Devices]
  NI --> NI3[Global network options]

  NWI --> DEV[Device Configuration]
  NWI --> IF[Interface Configuration]

  DEV --> DG[General Setup]
  DEV --> DA[Advanced Settings]

  IF --> IG[General Setup]
  IF --> IS[Wireless Security]
  IF --> IM[MAC-Filter]
  IF --> IA[Advanced Settings]
  IF --> IR[WLAN roaming]

  NDH --> NDH1[Leases]
  NDH --> NDH2[dnsmasq]
  NDH --> NDH3[odhcpd]
  NR --> NR1[Static IPv4 Routes]
  NR --> NR2[Static IPv6 Routes]
  NR --> NR3[IPv4 Rules]
  NR --> NR4[IPv6 Rules]
  NF --> NF1[General Settings]
  NF --> NF2[Port Forwards]
  NF --> NF3[Traffic Rules]
  NF --> NF4[NAT Rules]
  NF --> NF5[IP Sets]
```

## Wireless: LuCI field → knob

Every field below is validated by `playbooks/validate_knobs.yml` and rendered by
`roles/wireless/files/wireless.py`. `radio.<band>` means
`wireless.radios.<band>` and `iface.<network>.<band>` means
`wireless.interfaces.<network>.<band>`.

### Device Configuration (per radio)

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General → Wireless network is enabled | `radio.enabled` | implemented |
| General → Mode | `radio.mode` (`legacy`/`N`/`AC`/`AX`) | implemented |
| General → Channel | `radio.channel` (`auto`/1..233) | implemented |
| General → Exclude DFS channels | `radio.exclude_dfs` | implemented (5 GHz, `channel: auto` only) |
| ACS channel bias (hostapd `acs_chan_bias`, not a LuCI field) | `radio.acs_chan_bias` | implemented (ACS only) |
| General → Width | `radio.width` (20/40/80/160) | implemented |
| General → Allow legacy 802.11b rates | `radio.legacy_rates` | implemented |
| General → Maximum transmit power | `radio.txpower` | implemented |
| General → Country Code | `wireless.country` | implemented |
| Advanced → Coverage cell density | `radio.advanced.cell_density` | implemented |
| Advanced → Distance Optimization | `radio.advanced.distance` | implemented |
| Advanced → Fragmentation Threshold | `radio.advanced.fragmentation_threshold` | implemented |
| Advanced → RTS/CTS Threshold | `radio.advanced.rts_threshold` | implemented |
| Advanced → Force 40MHz mode | `radio.advanced.force_40mhz` | implemented |
| Advanced → Beacon Interval | `radio.advanced.beacon_interval` | implemented |
| Advanced → Rx LDPC | `radio.advanced.rx_ldpc` | implemented |
| Advanced → Tx LDPC | `radio.advanced.tx_ldpc` | implemented |

`channel: auto` selects the channel through ACS, so the two channel-selection
knobs apply: `radio.exclude_dfs` (LuCI's *Exclude DFS channels*, rejected on
bands other than 5 GHz) and `radio.acs_chan_bias` (hostapd's interference weight
per candidate channel, e.g. `["36:0.8", "149:1.2"]`; below 1 favours a channel).
A pinned channel bypasses ACS and makes both inert.

### Interface Configuration (per band / SSID)

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General → Mode | `iface.<network>.<band>.mode` | fixed to AP |
| General → ESSID | `.ssid` | implemented (per band) |
| General → Network | interface key (`lan`/`kid`/`guest`/`iot`) | implemented |
| General → Hide ESSID | `.hidden` | implemented |
| General → WMM Mode | `.wmm` | implemented |
| Security → Encryption | `.security.encryption` | implemented |
| Security → Cipher | `.security.cipher` | implemented |
| Security → Key | `vault_wifi_key.<network>.<band>` | implemented (vault only) |
| Security → Enable Private PSK (PPSK) | — | not exposed: needs a RADIUS server |
| Security → QR Code | — | presentation helper, no device state |
| Security → 802.11w Management Frame Protection | `.security.pmf` | implemented |
| Security → Key reinstallation (KRACK) countermeasures | `.security.krack` | implemented |
| Security → WPS pushbutton | `.security.wps` | implemented |
| MAC-Filter → MAC Address Filter | `.mac_filter.policy` | implemented |
| MAC-Filter → MAC-List | `.mac_filter.list` | implemented |
| Advanced → Multi To Unicast | `.advanced.multicast_to_unicast` | implemented |
| Advanced → Isolate Clients | `.advanced.isolate_clients` | implemented |
| Advanced → Isolate Bridge Port | `.advanced.isolate_bridge_port` | implemented |
| Advanced → Interface name | `.advanced.ifname` | implemented |
| Advanced → MAC address | `.advanced.macaddr` | implemented |
| Advanced → Short Preamble | `.advanced.short_preamble` | implemented |
| Advanced → DTIM Interval | `.advanced.dtim_period` | implemented |
| Advanced → Time interval for rekeying GTK | `.advanced.gtk_rekey` | implemented |
| Advanced → Disable Inactivity Polling | `.advanced.disable_inactivity_poll` | implemented |
| Advanced → Station inactivity limit | `.advanced.inactivity_limit` | implemented |
| Advanced → Maximum allowed Listen Interval | `.advanced.max_listen_interval` | implemented |
| Advanced → Disassociate On Low Acknowledgement | `.advanced.disassoc_low_ack` | implemented |
| WLAN roaming → 802.11r Fast Transition | `.roaming.enabled` | implemented (per band) |
| WLAN roaming → Mobility Domain | `.roaming.mobility_domain` | implemented (empty = derived) |
| WLAN roaming → FT protocol | `.roaming.ft_over_ds` | implemented |
| WLAN roaming → Generate PMK locally | `.roaming.ft_psk_generate_local` | implemented |
| WLAN roaming → R0 Key Lifetime | — | not exposed: only with an external R0KH (EAP) |
| WLAN roaming → R1 Key Holder | — | not exposed: derived per AP from the PSK |
| WLAN roaming → PMK R1 Push | — | not exposed: only with an external R0KH (EAP) |
| WLAN roaming → Reassociation Deadline | `.roaming.reassociation_deadline` | implemented |
| WLAN roaming → 802.11k RRM | `.roaming.k` | implemented |
| WLAN roaming → Neighbour Report | `.roaming.neighbor_report` | implemented |
| WLAN roaming → Beacon Report | `.roaming.beacon_report` | implemented |
| WLAN roaming → Time advertisement | `.roaming.time_advertisement` | implemented |
| WLAN roaming → Time zone | `.roaming.time_zone` | implemented |
| WLAN roaming → WNM Sleep Mode | `.roaming.wnm_sleep_mode` | implemented |
| WLAN roaming → WNM Sleep Mode Fixes | `.roaming.wnm_sleep_mode_no_keys` | implemented |
| WLAN roaming → BSS Transition | `.roaming.bss_transition` | implemented |
| WLAN roaming → ProxyARP | `.roaming.proxy_arp` | implemented |
| WLAN roaming → NAS ID / R0KH / R1KH | — | not exposed: EAP/802.1X only |
| General → Mode (STA / adhoc / mesh / WDS) | — | out of project scope (AP only) |

### usteer (not a LuCI core page)

| LuCI/usteer field | Knob | Status |
| --- | --- | --- |
| package + service | `usteer.enabled` | implemented |
| network | `usteer.network` | implemented |
| syslog / debug | `usteer.syslog`, `usteer.debug_level` | implemented |
| BTM aggressiveness | `usteer.aggressiveness` | implemented |
| band steering interval | `usteer.band_steering_interval` | implemented |
| band steering min SNR / signal delta | `usteer.band_steering_min_snr`, `usteer.band_steering_signal_threshold` | implemented |
| min connect/keep SNR, roam trigger | `usteer.min_connect_snr`, `usteer.min_snr`, `usteer.roam_trigger_snr` | implemented |
| SSID filter | `usteer.ssid_list` | implemented |

## Other LuCI families: LuCI field → knob

`implemented` means an operator knob renders the field (nested under its UCI
package); `role-internal` means the role derives the field from other knobs or
fixed policy; `future` means the field is planned but not exposed; `not exposed`
means it is deliberately outside the operator surface; `not managed` means the
device keeps its firmware-generated value.

### Interfaces

`network.interfaces` holds the VLAN blocks and the WAN uplink,
`network.devices` the bridge/port roles and `network.globals` the packet
steering; `roles/network/templates/network.j2` renders the whole
`/etc/config/network`.

#### Interfaces → Interfaces

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Interfaces list (`lan`, `kid`, ..., `wan`, `wan6`) | `network.interfaces` keys (VLANs plus `wan`; `wan6` is role-managed) | implemented |
| General Settings → Protocol | `network.interfaces.wan.proto` (`pppoe`/`dhcp`/`static`/`none`; `none` is forced in AP mode) | implemented |
| General Settings → Device | `network.devices.ports` (`role: wan`; auto-detected when empty) | implemented |
| General Settings → PAP/CHAP username / password | `vault_pppoe_username` / `vault_pppoe_password` | implemented (vault only) |
| General Settings → IPv4 address / netmask / gateway | `network.interfaces.wan.ipv4` / `.netmask` / `.gateway` | implemented (`static` WAN and AP uplink) |
| General Settings → Use custom DNS servers | `network.interfaces.wan.dns` | implemented |
| General Settings → IPv4 address / netmask (per VLAN) | `network.interfaces.<zone>.ipv4` / `network.netmask` | implemented |
| General Settings → Delegate IPv6 prefixes (WAN6) | `network.ipv6.enabled` | implemented |
| General Settings → IPv6 assignment length / hint / suffix | role-managed (`ip6assign`, `ip6hint`, `ip6ifaceid`) | role-internal |
| Advanced Settings → Use built-in IPv6-management (WAN6) | `network.ipv6.enabled` | implemented |
| Advanced Settings → IPv6 prefix filter | — | not exposed; `network.ipv6.wan6_prefix_length` only enforces the received PD limit |
| Advanced Settings → Use gateway metric / MTU / MAC address / DNS weight | — | not exposed |
| Post-connect uplink checks (no LuCI field) | `network.checks.require_wan` / `.require_ipv6` | implemented |

#### Interfaces → Devices

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Device list (`br-lan`, `br-lan.<vlan>`, WAN device) | role-managed from `network.interfaces` / `network.devices.ports` | role-internal |
| General device options → Bridge ports | `network.devices.ports` (`trunk` / `access` roles) | implemented |
| General device options → Enable VLAN filtering | role-managed (`vlan_filtering` is always on) | role-internal |
| Bridge VLAN filtering → VLAN ID / Local / Ports | `network.interfaces.<zone>.id` plus `network.devices.ports` roles | implemented |
| Bridge VLAN filtering → Reserved parking VLAN | `network.devices.blackhole_vlan` | implemented |
| Advanced device options → MTU / MAC address / TX queue length | — | not exposed |

#### Interfaces → Global network options

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Packet Steering | role-managed (`packet_steering` is always `2`) | role-internal |
| Packet steering flows | `network.globals.steering_ram_percent` | implemented |
| IPv6 ULA-Prefix | — | not managed |

### DHCP/DNS

`dhcp.enabled` gates the slice; `roles/dhcp/templates/dhcp.j2` renders
`/etc/config/dhcp` whole. There is one dnsmasq instance per active VLAN and one
shared odhcpd section.

#### Leases

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Static Leases | — | future: no `config host` section is rendered |
| Active Leases (IPv4 / IPv6) | — | read-only runtime state |

#### dnsmasq

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General → Local domain | `dhcp.dnsmasq.domain` | implemented |
| General → Authoritative / Max. DHCP leases | role-managed (`1` / `512`) | role-internal |
| Devices & Ports → Listen interfaces / addresses | role-managed (one non-wildcard instance per active VLAN) | role-internal |
| Port (UCI `port`, no LuCI field) | `dhcp.dnsmasq.port` | implemented |
| Files → Lease file | role-managed (`/tmp/dhcp.leases.<zone>`) | role-internal |
| PXE/TFTP → Enable TFTP server | role-managed (disabled) | role-internal |
| Address (UCI `address`, no LuCI field) | `dhcp.dnsmasq.addresses` | implemented |
| Address as local (UCI `address_as_local`) | role-managed (`1`: `address` domains are authoritative and non-A/AAAA types get NODATA) | role-internal |
| DNS forwardings / resolver options | role-managed (`noresolv`, rebind protection, cache size, EDNS) | role-internal |

#### DHCP Server (per-interface tab)

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General Settings → Start / Limit / Lease time | role-managed (`100`/`150`/`12h`; `iot` uses `10`/`240`) | role-internal |
| IPv6 Settings / IPv6 RA Settings | role-managed from `network.ipv6.enabled` and `network.interfaces.<zone>.ipv6` | role-internal |

#### odhcpd

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General → Lease file / Lease trigger / Hosts file / PIO directory / Log level | role-managed | role-internal |
| IPv6 RA / DHCPv6 service (per interface) | role-managed from `network.ipv6.enabled` and `network.interfaces.<zone>.ipv6` | role-internal |
| PXE over IPv6 | — | not exposed |

### Routing

No routing knobs exist yet: the rendered `network` config has no `config route`
or `config rule` section. In AP mode `network.interfaces.wan.gateway` writes a
gateway on the `lan` interface, not a static route.

#### Routing → Static IPv4 / IPv6 Routes

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Static IPv4 Routes | — | future |
| Static IPv6 Routes | — | future |

#### Routing → IPv4 / IPv6 Rules

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| IPv4 Rules | — | future |
| IPv6 Rules | — | future |

### Firewall

`roles/firewall/templates/firewall.j2` renders `/etc/config/firewall` whole;
`firewall.enabled` gates the slice. Router mode is default-deny per zone, AP
mode is fully permissive.

#### General Settings

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Enable firewall | `firewall.enabled` | implemented (gates the slice) |
| Enable IPv6 | `network.ipv6.enabled` | implemented |
| Input / Output / Forward | role-managed per mode | role-internal |
| Enable SYN-flood protection / Drop invalid packets / Flow offloading / TCP hardening | role-managed per mode | role-internal |

#### Zones

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Zones (`wan` plus one per active VLAN) | role-managed from `network.interfaces` and `network.mode` | role-internal |
| General Settings → Input / Output / Forward | role-managed (default-deny on a router, permissive on an AP) | role-internal |
| General Settings → Masquerading / MSS clamping (wan) | role-managed | role-internal |
| Advanced Settings → Covered networks | role-managed from `network.interfaces.<zone>.enabled` | role-internal |
| Advanced Settings → Restrict to address family / conntrack helpers | — | not exposed |

#### Port Forwards

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General Settings → Name / Protocol / Source zone / External port / Internal zone / Internal IP / Internal port | `firewall.custom_redirects` | implemented |
| Advanced Settings → SNAT / reflection / helper | — | not exposed |

#### Traffic Rules

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General Settings → Name / Protocol / Source zone / Source address / Destination zone / Destination address / Destination port / Action / Family / Limit / ICMP type | `firewall.custom_rules` | implemented |
| Advanced Settings → Direction / Device / IP set / Set helper | — | not exposed |
| Time Restrictions | — | not exposed |

#### NAT Rules

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| SNAT / DNAT entries | — | future |

#### IP Sets

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| IP set definitions | — | future |

The wireless tree above is the reference for how a LuCI tab maps to a nested
`main.yml` block; Routing and the remaining DHCP/DNS/firewall tabs are the
future work.
