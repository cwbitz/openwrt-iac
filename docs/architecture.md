# Architecture: role layout, slices & convergence

One role per slice under `roles/`, plus a small playbook set.
`playbooks/openwrt.yml` imports `playbooks/connectivity_probe.yml` (which selects
the per-host credential) and then applies the roles, in order, to `hosts:
openwrt`:

| Role | Tag | Toggle | Owns |
| --- | --- | --- | --- |
| `secrets` | `always` | — | provisions the per-host vault through `roles/helpers` |
| `network` | `network` | `network_enabled` | link/switch preflight, VLAN bridge, WAN, IPv4/IPv6 |
| `system` | `system` | `system_enabled` | hostname, timezone, NTP, dropbear, root key, LuCI theme |
| `packages` | `packages` | `packages_enabled` | apk mirror, AdGuard Home/extra packages, SQM shaping |
| `storage_resize` | `storage_resize` | `storage_resize_enabled` | opt-in storage growth (currently x86 ext4 root; online resize unsupported on the 25.12 kernel) |
| `storage_data` | `storage_data` | `storage_data_enabled` | creates a data partition in the free space and mounts it at `/data` |
| `wireless` | `wireless` | `wireless_enabled` | radios, regulatory domain, SSIDs, roaming |
| `dhcp` | `dhcp` | `dhcp_enabled` | per-zone dnsmasq instances |
| `firewall` | `firewall` | `firewall_enabled` | zones, forwarding, per-zone rules |
| `adguardhome` | `adguardhome` | `adguardhome_enabled` | `AdGuardHome.yaml` + service restart |
| `honk` | `honk` | `honk_enabled` | honk, Doona UI, managed node configuration |
| `opennds` | `opennds` | `opennds_enabled` | captive portal, local/remote FAS |
| `monitoring` | `monitoring` | `monitoring_enabled` | prometheus-node-exporter-lua |

The enable toggle is the `when:` of the role entry in `playbooks/openwrt.yml`, so
disabling a slice skips every task it owns; the `network` role's topology
preflight carries the tag `always` and therefore still runs when other tags are
selected.

Roles are listed statically in the play, so every role's `defaults/` and `vars/`
load before the first task and the knob namespace stays flat: a role may consume
a knob another role declares (e.g. `dhcp`, `firewall`, `wireless` and `opennds`
read `network_vlans`), while exactly one role declares each default. Each role
follows the same layout:

- `defaults/main.yml` — the operator-knob fallbacks (mirrored by
  `inventory/host_vars/example/main.yml`, audited by
  `scripts/audit_example_knobs.py`).
- `vars/main.yml` — secret bridges (`vault_*` → de-prefixed name) and
  role-internal constants.
- `tasks/main.yml` — the slice's tasks; extra task files are `import_tasks`-ed
  from it (`network` preflight, `honk` config/settings).
- `files/*.sh` — the target-side script, transferred and run via
  `ansible.builtin.script`.
- `templates/` and `handlers/` — only where the slice renders config or needs a
  handler.

Adding a slice = create `roles/<name>/` with `defaults/main.yml` and
`tasks/main.yml` (plus `files/`, `templates/`, `vars/` as needed), add its knobs
to `inventory/host_vars/example/main.yml` and `inventory/knob_schema.yml`, and
add one role entry (`role`, `tags`, `when: <name>_enabled`) to
`playbooks/openwrt.yml`.

## Convergence contract

Each slice rebuilds its managed `uci` sections and commits only when the rendered
config differs (the scripts compare `uci export` hashes), so re-runs are
idempotent. An initial run is disruptive by design — it owns the device — and the
original configs are backed up once to `/etc/config/<name>.orig`. The target has
no Python (see the Target Constraint in `../AGENTS.md`), so every slice runs as a
`script` or `raw` task.

`--check` only previews tasks that support check mode; `raw`/`script` tasks are
skipped, so `make dry-run` is coarse.
