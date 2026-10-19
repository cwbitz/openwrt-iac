# Architecture: role layout, slices & convergence

One role (`roles/openwrt`) plus a small playbook set. `playbooks/openwrt.yml`
imports `playbooks/connectivity_probe.yml` (which selects the per-host
credential) and then applies the role to `hosts: openwrt`. `tasks/main.yml`
dispatches per-concern task files via static `import_tasks` + tags:

- `preflight` (tag `always`) — link type, switch mode and WAN/LAN port topology.
- `secrets` (tag `always`) — provisions the per-host vault through the shared
  `roles/helpers` role.
- `network` / `system` / `packages` / `wireless` / `dhcp` / `firewall` /
  `adguardhome` / `daede` / `opennds` / `monitoring` — one slice each.

Adding a slice = add one `tasks/<name>.yml` (+ optional `files/<name>.sh`) and one
`import_tasks` line in `main.yml`.

## Convergence contract

Each slice rebuilds its managed `uci` sections and commits only when the rendered
config differs (the scripts compare `uci export` hashes), so re-runs are
idempotent. An initial run is disruptive by design — it owns the device — and the
original configs are backed up once to `/etc/config/<name>.orig`. The target has
no Python (see the Target Constraint in `../AGENTS.md`), so every slice runs as a
`script` or `raw` task.

`--check` only previews tasks that support check mode; `raw`/`script` tasks are
skipped, so `make dry-run` is coarse.
