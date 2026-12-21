# LuCI functional hierarchy and knob mapping

This page records the LuCI (OpenWrt 25.12) menu/tab tree this project follows,
and maps the parts that are exposed as operator knobs. Operator knobs use the
raw `/etc/config/*` package/section/option names and hierarchy; Wireless,
Interfaces, DHCP/DNS and Firewall map their UCI sections into the LuCI tabs
below. The remaining families and tabs are marked role-internal or future.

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
`wireless.wifi-device.<band>` and `iface.<network>.<band>` means
`wireless.wifi-iface.<network>.<band>`; the names are the raw UCI section
options.

### Device Configuration (per radio)

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General → Wireless network is enabled | `radio.disabled` (inverted) | implemented |
| General → Mode + Width | `radio.htmode` (`HT`/`VHT`/`HE` + 20..160) | implemented |
| General → Channel | `radio.channel` (`auto`/1..233) | implemented |
| General → Exclude DFS channels | `radio.acs_exclude_dfs` | implemented (5 GHz, `channel: auto` only) |
| ACS channel bias (hostapd, not a LuCI field) | `radio.acs_chan_bias` | implemented (ACS only) |
| General → Allow legacy 802.11b rates | `radio.legacy_rates` | implemented |
| General → Maximum transmit power | `radio.txpower` | implemented |
| General → Country Code | `wireless.country` | implemented |
| Advanced → Coverage cell density | `radio.cell_density` (`0`..`3`) | implemented |
| Advanced → Distance Optimization | `radio.distance` | implemented |
| Advanced → Fragmentation Threshold | `radio.frag` | implemented |
| Advanced → RTS/CTS Threshold | `radio.rts` | implemented |
| Advanced → Force 40MHz mode | `radio.noscan` | implemented |
| Advanced → Beacon Interval | `radio.beacon_int` | implemented |
| Advanced → Rx LDPC | `radio.rxldpc` | implemented |
| Advanced → Tx LDPC | `radio.ldpc` | implemented |

`channel: auto` selects the channel through ACS, so the two channel-selection
options apply: `radio.acs_exclude_dfs` (LuCI's *Exclude DFS channels*, rejected on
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
| General → Mode | fixed to AP | role-internal |
| Security → Encryption | `.encryption` (raw UCI mode, optional `+cipher`) | implemented |
| Security → Cipher | `.encryption` suffix (`+ccmp` etc.) | implemented |
| Security → Key | `vault_wifi_key.<network>.<band>` | implemented (vault only) |
| Security → Enable Private PSK (PPSK) | — | not exposed: needs a RADIUS server |
| Security → QR Code | — | presentation helper, no device state |
| Security → 802.11w Management Frame Protection | `.ieee80211w` (`0`/`1`/`2`) | implemented |
| Security → Key reinstallation (KRACK) countermeasures | `.wpa_disable_eapol_key_retries` | implemented |
| Security → WPS pushbutton | `.wps_pushbutton` | implemented |
| MAC-Filter → MAC Address Filter | `.macfilter` (`""`/`allow`/`deny`) | implemented |
| MAC-Filter → MAC-List | `.maclist` | implemented |
| Advanced → Multi To Unicast | `.multicast_to_unicast_all` | implemented |
| Advanced → Isolate Clients | `.isolate` | implemented |
| Advanced → Isolate Bridge Port | `.bridge_isolate` | implemented |
| Advanced → Interface name | `.ifname` | implemented |
| Advanced → MAC address | `.macaddr` | implemented |
| Advanced → Short Preamble | `.short_preamble` | implemented |
| Advanced → DTIM Interval | `.dtim_period` | implemented |
| Advanced → Time interval for rekeying GTK | `.wpa_group_rekey` | implemented |
| Advanced → Disable Inactivity Polling | `.skip_inactivity_poll` | implemented |
| Advanced → Station inactivity limit | `.max_inactivity` | implemented |
| Advanced → Maximum allowed Listen Interval | `.max_listen_interval` | implemented |
| Advanced → Disassociate On Low Acknowledgement | `.disassoc_low_ack` | implemented |
| WLAN roaming → 802.11r Fast Transition | `.ieee80211r` | implemented (per band) |
| WLAN roaming → Mobility Domain | `.mobility_domain` | implemented (empty = derived) |
| WLAN roaming → FT protocol | `.ft_over_ds` | implemented |
| WLAN roaming → Generate PMK locally | `.ft_psk_generate_local` | implemented |
| WLAN roaming → R0 Key Lifetime | — | not exposed: only with an external R0KH (EAP) |
| WLAN roaming → R1 Key Holder | — | not exposed: derived per AP from the PSK |
| WLAN roaming → PMK R1 Push | — | not exposed: only with an external R0KH (EAP) |
| WLAN roaming → Reassociation Deadline | `.reassociation_deadline` | implemented |
| WLAN roaming → 802.11k RRM | `.ieee80211k` | implemented |
| WLAN roaming → Neighbour Report | `.rrm_neighbor_report` | implemented |
| WLAN roaming → Beacon Report | `.rrm_beacon_report` | implemented |
| WLAN roaming → Time advertisement | `.time_advertisement` (`0`/`2`) | implemented |
| WLAN roaming → Time zone | `.time_zone` | implemented |
| WLAN roaming → WNM Sleep Mode | `.wnm_sleep_mode` | implemented |
| WLAN roaming → WNM Sleep Mode Fixes | `.wnm_sleep_mode_no_keys` | implemented |
| WLAN roaming → BSS Transition | `.bss_transition` | implemented |
| WLAN roaming → ProxyARP | `.proxy_arp` | implemented |
| WLAN roaming → NAS ID / R0KH / R1KH | — | not exposed: EAP/802.1X only |
| General → Mode (STA / adhoc / mesh / WDS) | — | out of project scope (AP only) |

### usteer (not a LuCI core page)

| LuCI/usteer field | Knob | Status |
| --- | --- | --- |
| package + service | `usteer.enabled` | implemented |
| network | `usteer.usteer.network` | implemented |
| syslog / debug | `usteer.usteer.syslog`, `usteer.usteer.debug_level` | implemented |
| BTM aggressiveness | `usteer.usteer.aggressiveness` | implemented |
| band steering interval | `usteer.usteer.band_steering_interval` | implemented |
| band steering min SNR / signal delta | `usteer.usteer.band_steering_min_snr`, `usteer.usteer.band_steering_signal_threshold` | implemented |
| min connect/keep SNR, roam trigger | `usteer.usteer.min_connect_snr`, `usteer.usteer.min_snr`, `usteer.usteer.roam_trigger_snr` | implemented |
| SSID filter | `usteer.usteer.ssid_list` | implemented |

## Other LuCI families: LuCI field → knob

`implemented` means an operator knob renders the field (nested under its UCI
package); `role-internal` means the role derives the field from other knobs or
fixed policy; `future` means the field is planned but not exposed; `not exposed`
means it is deliberately outside the operator surface; `not managed` means the
device keeps its firmware-generated value.

### Interfaces

`network.interface` mirrors the `/etc/config/network` interface sections (VLAN
blocks plus the WAN uplink); `network.devices` holds the bridge/port roles and
`network.globals` the packet steering. `roles/network/templates/network.j2`
renders the whole `/etc/config/network`.

#### Interfaces → Interfaces

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Interfaces list (`lan`, `kid`, ..., `wan`, `wan6`) | `network.interface` keys (VLANs plus `wan`; `wan6` is role-managed) | implemented |
| General Settings → Protocol | `network.interface.wan.proto` (`pppoe`/`dhcp`/`static`/`none`; `none` is forced in AP mode) | implemented |
| General Settings → Device | `network.devices.ports` (`role: wan`; auto-detected when empty) | implemented |
| General Settings → PAP/CHAP username / password | `vault_pppoe_username` / `vault_pppoe_password` | implemented (vault only) |
| General Settings → IPv4 address / netmask / gateway | `network.interface.wan.ipaddr` / `.netmask` / `.gateway` | implemented (`static` WAN and AP uplink) |
| General Settings → Use custom DNS servers | `network.interface.wan.dns` | implemented |
| General Settings → IPv4 address / netmask (per VLAN) | `network.interface.<zone>.ipaddr` / `.netmask` | implemented |
| General Settings → Delegate IPv6 prefixes (WAN6) | `network.ipv6.enabled` | implemented |
| General Settings → IPv6 assignment length / hint / suffix | role-managed (`ip6assign`, `ip6hint`, `ip6ifaceid`) | role-internal |
| Advanced Settings → Use built-in IPv6-management (WAN6) | `network.ipv6.enabled` | implemented |
| Advanced Settings → IPv6 prefix filter | — | not exposed; `network.ipv6.wan6_prefix_length` only enforces the received PD limit |
| Advanced Settings → Use gateway metric / MTU / MAC address / DNS weight | — | not exposed |
| Post-connect uplink checks (no LuCI field) | `network.checks.require_wan` / `.require_ipv6` | implemented |

#### Interfaces → Devices

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| Device list (`br-lan`, `br-lan.<vlan>`, WAN device) | role-managed from `network.interface` / `network.devices.ports` | role-internal |
| General device options → Bridge ports | `network.devices.ports` (`trunk` / `access` roles) | implemented |
| General device options → Enable VLAN filtering | role-managed (`vlan_filtering` is always on) | role-internal |
| Bridge VLAN filtering → VLAN ID / Local / Ports | `network.interface.<zone>.device` (`br-lan.<id>`) plus `network.devices.ports` roles | implemented |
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
| Static Leases | `dhcp.host` and `dhcp.lease` | implemented |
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
| Address (UCI `address`, no LuCI field) | `dhcp.dnsmasq.address` | implemented |
| Address as local (UCI `address_as_local`) | role-managed (`1`: `address` domains are authoritative and non-A/AAAA types get NODATA) | role-internal |
| DNS forwardings / resolver options | role-managed (`noresolv`, rebind protection, cache size, EDNS) | role-internal |

#### DHCP Server (per-interface tab)

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General Settings → Start / Limit / Lease time | role-managed (`100`/`101`/`4000s`, matching the OPNsense Dnsmasq ranges `.100`–`.200`) | role-internal |
| IPv6 Settings / IPv6 RA Settings | role-managed from `network.ipv6.enabled` and `network.interface.<zone>.ip6assign` | role-internal |

#### odhcpd

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General → Lease file / Lease trigger / Hosts file / PIO directory / Log level | role-managed | role-internal |
| IPv6 RA / DHCPv6 service (per interface) | role-managed from `network.ipv6.enabled` and `network.interface.<zone>.ip6assign` | role-internal |
| PXE over IPv6 | — | not exposed |

### Routing

No routing knobs exist yet: the rendered `network` config has no `config route`
or `config rule` section. In AP mode `network.interface.wan.gateway` writes a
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
| Zones (`wan` plus one per active VLAN) | role-managed from `network.interface` and `network.mode` | role-internal |
| General Settings → Input / Output / Forward | role-managed (default-deny on a router, permissive on an AP) | role-internal |
| General Settings → Masquerading / MSS clamping (wan) | role-managed | role-internal |
| Advanced Settings → Covered networks | role-managed from `network.interface.<zone>.enabled` | role-internal |
| Advanced Settings → Restrict to address family / conntrack helpers | — | not exposed |

#### Port Forwards

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General Settings → Name / Protocol / Source zone / External port / Internal zone / Internal IP / Internal port | `firewall.redirect` | implemented |
| Advanced Settings → SNAT / reflection / helper | — | not exposed |

#### Traffic Rules

| LuCI (tab → field) | Knob | Status |
| --- | --- | --- |
| General Settings → Name / Protocol / Source zone / Source address / Destination zone / Destination address / Destination port / Action / Family / Limit / ICMP type | `firewall.rule` | implemented |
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

The raw UCI trees above are the reference for how a LuCI tab maps to a nested
`main.yml` block; Routing and the remaining DHCP/DNS/firewall tabs are the
future work.
