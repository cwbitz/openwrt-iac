# Architecture: role layout, slices & convergence

One role per slice under `roles/`, plus a small playbook set.
`playbooks/openwrt.yml` imports `playbooks/connectivity_probe.yml` (which selects
the per-host credential) and then applies the roles, in order, to `hosts:
openwrt`:

| Role | Tag | Toggle | Owns |
| --- | --- | --- | --- |
| `bootstrap` | `always` | — | installs the minimal Python runtime and records it for rollback |
| `secrets` | `always` | — | provisions the per-host vault through `roles/helpers` |
| `network` | `network` | `network.enable` | link/switch preflight, VLAN bridge, WAN, IPv4/IPv6 |
| `system` | `system` | `system_enable` | hostname, timezone, NTP, dropbear, root key, LuCI theme |
| `packages` | `packages` | `packages_enable` | AdGuard Home/extra packages, SQM shaping |
| `wireless` | `wireless` | `wireless.enable` | radio Device Configuration, per-band SSID/security/advanced/roaming |
| `usteer` | `usteer` | `usteer.enable` | 802.11k/v/BTM client and band steering; requires a full wpad |
| `adguardhome` | `adguardhome` | `adguardhome_enable` | converges `.config/adguardhome/AdGuardHome.yaml` to `/etc/adguardhome/adguardhome.yaml` on every run (device edits overwritten), merging dnsmasq-backed local-zone upstream routes derived from the DHCP plan; owns the AGH service state and the resolver switch |
| `dhcp` | `dhcp` | `dhcp.enable` | per-zone dnsmasq instances; renders the resolver port when it owns `/etc/config/dhcp` |
| `firewall` | `firewall` | `firewall.enable` | default-deny zones + `firewall.rule` |
| `mdns_repeater` | `mdns_repeater` | `mdns_repeater.enable` | installs `mdns-repeater` and repeats mDNS between the selected VLANs |
| `honk` | `honk` | `honk.enable` | honk install + geo data; deploys the split per-host `.config/honk/*.dae` configuration (converge); runs the shared resolver switch and the DNS failover watcher |
| `opennds` | `opennds` | `opennds.enable` | captive portal, local/remote FAS |
| `monitoring` | `monitoring` | `monitoring_enable` | prometheus-node-exporter-lua, configured collectors, optional remote syslog and Snort3 engine metrics |
| `snort3` | `snort3` | `snort3.enable` | passive IDS: package, config, Snort rules, alert forwarding and metrics |
| `external_proxy` | `external_proxy` | `external_proxy.enable` | policy route selected VLANs through an external proxy, with failover watcher, DNS fallback and optional ntfy alerts |
| `traffic` | `traffic` | `traffic.enable` | local `nlbwmon` + `vnstat2` accounting and LuCI pages |

`snort3` includes the shared `roles/fluent_bit` role when its
`forward.enable` is set; it is not a slice (no toggle of its own) and runs the
package `fluent-bit` procd service with the Snort3 instance configuration. It
has no operator defaults: the engine role passes its instance parameters. The
node exporter helper that publishes `snort3_*` lives in
`roles/monitoring/files/engine-metrics.py`. `usteer` requires `wireless.enable`
and a full wpad; it runs after the wireless role so it can read the detected
features.

The enable toggle is the `when:` of the role entry in `playbooks/openwrt.yml`, so
disabling a slice skips every task it owns; the `network` role's topology
preflight carries the tag `always` and therefore still runs when other tags are
selected.

The `dhcp`, `adguardhome` and `honk` roles share
`roles/helpers/tasks/dns_resolver.yml`, so the `adguardhome_enable` switch (AGH
service state and the dnsmasq 53/54 port) stays correct even when the `dhcp`
slice is disabled.

Roles are listed statically in the play, so every role's `defaults/` and `vars/`
load before the first task. The operator surface is nested per UCI package, and
the committed `inventory/group_vars/all/` files derive the flat names the roles
consume: a role may read another family's derived names (e.g. `dhcp`,
`firewall`, `wireless` and `opennds` read `network_vlans`), while the defaults
live in one place. Each role follows the same layout:

- `defaults/main.yml` — the role's operator-knob fallbacks (mirrored by
  `inventory/host_vars/example/main.yml`, audited by
  `scripts/audit_example_knobs.py`); the `network` and `dhcp` defaults live in
  `inventory/group_vars/all/` like the other nested families.
- `vars/main.yml` — secret bridges (`vault_*` → de-prefixed name) and
  role-internal constants.
- `tasks/main.yml` — the slice's tasks; extra task files are `import_tasks`-ed
  from it (`network` preflight).
- `files/*.py` — a target-side Python helper for logic that does not map to a
  declarative module (network preflight, wireless radio/iface layout). The
  remaining `*.sh` files are device-runtime helpers, not control-path scripts.
- `templates/` and `handlers/` — rendered UCI config and service restarts.
- `library/openwrt_uci.py` — the shared Python module for idempotent per-key UCI
  changes.

Adding a slice = create `roles/<name>/` with `defaults/main.yml` and
`tasks/main.yml` (plus `files/`, `templates/`, `vars/` as needed), add its knobs
to `inventory/host_vars/example/main.yml` and `inventory/knob_schema.yml`, and
add one role entry (`role`, `tags`, `when: <name>_enable`) to
`playbooks/openwrt.yml`.

## apk mirror

`apk_mirror` points the device feeds at a local mirror. The
`helpers` task `apk_mirror` rewrites `/etc/apk/repositories.d/distfeeds.list`
and is included by every role that installs apk packages before it refreshes
an index, upgrades, or installs (`packages`, `honk`, `monitoring`,
`mdns_repeater`, `traffic`, `snort3`, `usteer`, `external_proxy`, `fluent_bit`);
`bootstrap`'s raw first-boot runtime install is the deliberate pre-Python
exception. The default
`https://mirrors.ustc.edu.cn/openwrt` measured fastest from the control LAN
(lowest time-to-first-byte and ~3 MB/s on the 25.12 package index); NJU and
Tencent were the runners-up. Set the knob per host to override it; an empty
value leaves the feeds untouched.

## Convergence contract

`roles/bootstrap` installs the Python runtime once and records the packages it
added in `/etc/openwrt-iac/python-packages`; every later task uses a standard
Ansible Python module or `openwrt_uci`. Whole owned configs (`network`, `dhcp`,
`firewall`) are rendered as a single template, so a converged device reports no
change. Per-key changes (`system`, `packages`, `monitoring`, `opennds`, `sqm`)
compare the current UCI value before writing and commit only on a difference. An
initial run is disruptive by design — it owns the device — and the original
configs are backed up once to `/etc/config/<name>.orig`.

`make dry-run` previews templates and the Python modules; package installs,
the bootstrap `raw` task and the state-changing Python helpers (`wireless`,
`honk`, `opennds`, `adguardhome`) are skipped, so the Python runtime must
already be installed.
