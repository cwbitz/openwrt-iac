# AGENTS.md

Guidelines for AI coding agents working in this repository.

## Commit Policy (Mandatory)

- **NEVER commit automatically.** Do not run `git add` / `git commit` / `git push`
  (or amend/rebase/force-push) unless the user explicitly asks you to.
- After finishing every code change, **stop and present the change for review**:
  summarize what was modified and why, and show `git diff` / `git status`.
- Wait for the user's explicit approval before committing.

## Workflow

1. Make changes.
2. Run validation: `make ans-syntax`, `make ans-lint` (ansible-lint + yamllint),
   and `sh -n` on every script under `roles/openwrt/files/`.
3. Stop and report the diff for review — do not commit.

## Language Convention

- All source files, comments, and markdown docs must be **English**.

## Project Scope (Mandatory)

This project manages EXACTLY ONE layer: the **OpenWrt device(s)** listed in
`inventory/hosts.yml` under the `openwrt` group. It configures the
network/VLANs (router or pure-AP mode), system, packages, wireless, DHCP/DNS and
firewall. It is a direct Infrastructure-as-Code port of the original
interactive provisioning shell script.

The repo root IS the Ansible project root (there is no nested `ansible/`
directory); paths in this document are relative to the repo root.

Multiple devices (e.g. a main router + a bypass router) are supported by one
inventory. `group_vars/openwrt/vars.yml` holds the shared defaults; per-device
differences go in `host_vars/<host>/main.yml` and per-device secrets in
`host_vars/<host>/vault.yml` (`secrets_per_host: true`).

Out of scope (managed elsewhere): the Proxmox hypervisor and its VMs
(`proxmox-iac`), container stacks (`ansible-docker-stack-deployer`), and any
other device. Do NOT add non-OpenWrt roles/playbooks here.

## Target Constraint: No Python on OpenWrt (Mandatory)

Stock OpenWrt images do **not** ship Python, so Ansible modules that execute on
the target (`copy`, `template`, `file`, `lineinfile`, `service`, `command`,
`shell`, ...) are unavailable. This role therefore:

- connects with `become: false` (`remote_user = root`), and
- performs all target-side work with **`ansible.builtin.script`** (a local
  script transferred to the device and run by `sh`) and **`ansible.builtin.raw`**
  (for the small file-deploy helpers).

Consequences to respect when editing:

- Parameterize a slice by passing values through the task-level `environment:`
  keyword (supported by `script`; **not** supported by `raw`).
- Secrets are passed only as environment variables on `script` tasks and those
  tasks set `no_log: true`. Never interpolate a secret into a `raw` command
  string or into a task `name`.
- Every `raw`/`script` task must carry an explicit `changed_when` (the scripts
  print `__CHANGED__` / `__OK__` markers; `.ansible-lint` treats
  `command-instead-of-shell` as a false positive here).

## Role Layout & Slices (Mandatory)

One playbook + one role: `playbooks/openwrt.yml` (`hosts: openwrt`) +
`roles/openwrt`. `tasks/main.yml` dispatches per-concern task files via static
`import_tasks` + tags:

- `preflight` (tag `always`) — rejects Wi-Fi sessions / single-arm routers /
  legacy `swconfig`, resolves the WAN/LAN port topology into facts.
- `secrets` (tag `always`) — reuses `ensure_secrets.yml`; auto-generates the
  Wi-Fi keys, asserts the operator-set secrets exist.
- `network` / `system` / `packages` / `wireless` / `dhcp` / `firewall` — one
  slice each.

Adding a slice = add one `tasks/<name>.yml` (+ optional `files/<name>.sh`) and
one `import_tasks` line in `main.yml`.

Each slice converges by **rebuilding its managed sections and committing only
when the rendered config differs** (the scripts compare `uci export` hashes).
An initial run is disruptive by design (it owns the device), but re-runs are
idempotent. Original configs are backed up once to `/etc/config/<name>.orig`.

## Multi-Device: Main + Bypass (Mandatory conventions)

One inventory can manage several devices with different roles. The shared
defaults live in `group_vars/openwrt/vars.yml`; **only differences** go in
`host_vars/<host>/main.yml` (templates: `host_vars/example/` = main router,
`host_vars/example-bypass/` = bypass router, `host_vars/example-ap/` = pure AP).

- **Device role**: `network_mode` is `router` (default) or `ap`. In `ap` mode the
  role bridges the former WAN port into `br-lan` as the VLAN trunk and forces
  `network_wan_proto: none` (no routed WAN); the firewall slice then applies a
  permissive LAN-only firewall. The AP must use DIFFERENT management IPs than the
  main router (`192.168.x.2`) and must share the main router's Wi-Fi keys (leave
  `secrets_per_host: false`) so clients roam.
- **Slice toggles** (per-host overridable): `network_enabled`, `system_enabled`,
  `packages_enabled`, `wireless_enabled`, `dhcp_enabled`, `firewall_enabled`.
  `tasks/main.yml` gates each `import_tasks` with
  `when: <slice>_enabled | default(true) | bool`. A bypass router or AP typically
  sets `dhcp_enabled: false` (the main router serves DHCP).
- **WAN is parameterized**: `network_wan_proto` is `pppoe | dhcp | static | none`
  (`network_wan_ipaddr`/`netmask`/`gateway`/`dns` for `static`). A bypass router
  uses `dhcp`/`static` and may set `network_wan6_enabled: false`. The `secrets`
  slice only requires `vault_pppoe_*` for a `router` with `pppoe` WAN.
- **Per-device secrets**: `secrets_per_host` (default `false`) selects
  `host_vars/<host>/vault.yml` instead of the shared group vault, so the Wi-Fi
  keys differ per device. The `secrets` slice passes `ensure_secrets_vault_file`
  / `ensure_secrets_per_host` accordingly.
- **AdGuard Home** is enabled/started by the `packages` slice (not `dhcp`), so a
  bypass can run DNS without serving DHCP.
- Wi-Fi keys, AdGuard Home, etc. still come from the same variable names; the
  playbook probe and the role run per host, so no other change is needed.

## Secrets & Vault (Mandatory)

- Vault keys live in `inventory/group_vars/openwrt/vault.yml` (gitignored; per-host
  overrides in `host_vars/<host>/vault.yml`). **Every key is prefixed `vault_`.**
- Role task files reference only the **de-prefixed** placeholder: the mapping
  lives in `roles/openwrt/vars/main.yml`
  (e.g. `pppoe_password: "{{ vault_pppoe_password | default('') }}"`), so
  `vault_*` never appears in task code. Keep this bridge the single place that
  mentions the prefix.
- `ensure_secrets.yml` is reused verbatim from `proxmox-iac`
  (`ansible/roles/pve/tasks/ensure_secrets.yml`): it generates missing secrets
  with `openssl` on the control node, never rotates existing values, encrypts
  them into the vault, loads them into the run, and prints them once.
- Auto-generated keys: `vault_wifi_{lan,kid,guest,iot}_key`. Operator-set keys:
  `vault_root_pass`, `vault_pppoe_username`, `vault_pppoe_password`,
  `vault_netbird_management_url`, `vault_netbird_setup_key`.
- The vault password lives OUTSIDE the repo at
  `~/.config/projects/openwrt-iac/vault_pass`, generated by
  `make ans-vault-init` (exported as `ANSIBLE_VAULT_PASSWORD_FILE` and set in
  `ansible.cfg`). Real `vault*.yml` files are gitignored; only `*.example`
  templates are committed.

## Variables

- Operator knobs live in `inventory/group_vars/openwrt/vars.yml` (template
  `vars.yml.example`, gitignored). The role's `defaults/main.yml` mirrors them
  as fallbacks so the role still runs when a knob is absent.
- Secret bridge variables live in `roles/openwrt/vars/main.yml` (see above).
- Connection credentials are selected per host by the playbook probe: `root`
  password (`vault_root_pass`), then a `root` SSH-agent key. `hosts.yml` never
  sets a connection user.

## Validation Commands

- `make ans-syntax` — `ansible-playbook --syntax-check` (uses a temp copy of the
  example inventory).
- `make ans-lint` — syntax check + `ansible-lint` (production profile) +
  `yamllint`.
- `sh -n roles/openwrt/files/*.sh` — shell syntax check.
- `make ans-openwrt` — configure the device(s); `ANS_LIMIT=<host>` targets one.
