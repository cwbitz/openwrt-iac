# LuCI functional hierarchy and knob mapping

This page records the LuCI (OpenWrt 25.12) menu/tab tree this project follows,
and maps the parts that are exposed as operator knobs. The wireless hierarchy is
implemented; the DHCP/DNS, Routing and Firewall families are listed for the
incremental migration described in `AGENTS.md`.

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

## Other LuCI families (current / future)

| LuCI family | Current project knob | Migration |
| --- | --- | --- |
| Interfaces → Interfaces | `network_vlans`, `network_ports`, `network_mode`, WAN knobs | flat, partial |
| Interfaces → Devices | `network_ports`, `network_vlans` | flat, partial |
| Interfaces → Global network options | `network_steering_ram_percent` | partial |
| Wireless | `wireless.*` | **implemented, LuCI-shaped** |
| DHCP/DNS → Leases | — | future: static leases |
| DHCP/DNS → dnsmasq | `dhcp_zone_addresses`, resolver knobs | flat, partial |
| DHCP/DNS → odhcpd | role-managed | role-internal |
| Routing → Static IPv4/IPv6 | — | future |
| Routing → IPv4/IPv6 Rules | — | future |
| Firewall → General Settings | `firewall.enabled` | flat |
| Firewall → Zones | role-managed from `network_vlans` | role-internal |
| Firewall → Port Forwards | `firewall.custom_redirects` | implemented |
| Firewall → Traffic Rules | `firewall.custom_rules` | implemented |
| Firewall → NAT Rules | — | future |
| Firewall → IP Sets | — | future |

The remaining flat families are migrated incrementally; the wireless tree is the
reference for how a LuCI tab maps to a nested `main.yml` block.
