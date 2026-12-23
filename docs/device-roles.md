# Device roles

One inventory can drive three kinds of device; the difference is the per-host
knobs, not a separate role. Every device keeps its complete
knob set in `inventory/host_vars/<host>/main.yml`; the three roles below differ
only in the values shown. Ready template: `inventory/host_vars/example/`
(`make prep` copies it).

| Setting | Main router | Bypass router | Pure AP |
| --- | --- | --- | --- |
| `network.mode` | `router` | `router` | `ap` |
| `network.interface.wan.proto` | `pppoe` | `dhcp` (or `static`) | forced `none` |
| `network.interface` | `192.168.x.1` | own subnets | `192.168.x.2` (same VLANs) |
| `network.ipv6.enabled` | `true` | `false` | `false` |
| `dhcp.enabled` | `true` | `false` | `false` |
| `firewall.enabled` | `true` | `true` | `true` (permissive, LAN-only) |
| Router-only extras | SQM/AdGuard | as needed | all off |

- **Main router** — the internet edge: terminates the WAN, routes/NATs every
  VLAN and is the only DHCP/DNS server.
- **Bypass router** — routes with a non-PPPoE WAN and leaves DHCP/DNS to the main
  router.
- **Pure AP (`network.mode: ap`)** — an L2 access point: the former WAN port is
  bridged into `br-lan` as the VLAN trunk (the cable to the main router),
  `network.interface.wan.proto` is forced to `none` and the firewall slice
  applies a permissive LAN-only firewall. An AP MUST use DIFFERENT management IPs than the
  main router (`192.168.x.2`). See [network.md](network.md) for the port topology.
  With `dhcp.enabled: false` the `dhcp` slice still runs on a pure AP to stop
  and disable `dnsmasq` and `odhcpd` and to disable DHCPv4, DHCPv6, RA and NDP
  on the LAN; the main router is the only DHCP/DNS server.

## Slice toggles

Every slice is its own role and has a per-host enable toggle, applied as the
`when: <slice>_enabled | default(...) | bool` of its role entry in
`playbooks/openwrt.yml`. The toggles are `network.enabled`,
`system_enabled`, `packages_enabled`, `wireless.enabled`, `dhcp.enabled`,
`firewall.enabled` (core) and `adguardhome_enabled`, `honk.enabled`,
`mdns_repeater.enabled`, `opennds.enabled`, `monitoring_enabled`,
`snort3.enabled`, `usteer.enabled`, `traffic.enabled`, `external_proxy.enabled`
(services). See [services.md](services.md). Turn `network.enabled` off while the
device is being
migrated to other hardware or its VLAN topology is unknown, so a full deploy
keeps the running network; the other core toggles stay independent.

Disabling a slice never reverts the device. A disabled **service** slice
(`adguardhome`, `honk`, `mdns_repeater`, `opennds`, `monitoring`, `snort3`,
`usteer`, `traffic`, `external_proxy`) stops and disables its service(s) through
the `teardown` role. A disabled **core** slice
(`network`, `system`, `packages`, `wireless`, `dhcp`, `firewall`) is no longer
managed and keeps its last applied state; that is what makes
`network.enabled: false` a safe way to preserve the running network while
migrating. A service slice whose required core slice is disabled (for example
openNDS while `network.enabled` is false) is skipped too, preserving its
running state instead of failing the run.

## Per-device secrets

The `secrets` slice always targets `host_vars/<host>/vault.yml`, so
auto-generated Wi-Fi keys differ per device. For seamless roaming an AP must
carry the SAME `vault_wifi_key` entries as the main router: copy them into the
AP's own vault before the first run. See [wireless.md](wireless.md) and the Secrets & Local
Files section of `../AGENTS.md`.

`vault_user_root_pam_password` is the root credential. When the device has no root
password (an empty, locked or `*` hash in `/etc/shadow`), the `system` slice sets
it from this value. When a password already exists it is left untouched; set
`vault_user_root_pam_password` to that existing password so the connectivity probe's
password fallback can use it. This closes the password-auth hole of an image that ships root with an
empty hash, where dropbear accepts any password.
