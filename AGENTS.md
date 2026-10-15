# AGENTS.md

Guidelines for AI coding agents working in this repository.

## Commit Policy (Mandatory)

- **NEVER commit automatically.** Do not run `git add` / `git commit` / `git push`
  (or amend/rebase/force-push) unless the user explicitly asks.
- After every change, **stop and present it for review**: summarize what changed
  and why, and show `git diff` / `git status`. Wait for explicit approval.

## Commit Messages & Releases (Mandatory)

Commits follow **Conventional Commits**; release-please derives the next SemVer
version and `CHANGELOG.md` from them. Config lives in `release-please-config.json`
+ `.release-please-manifest.json`; the current version is `VERSION` (baseline
`0.1.0`).

- Format: `<type>(<scope>)?: <description>`; types: `feat`, `fix`, `chore`,
  `docs`, `refactor`, `test`, `ci`, `build`, `perf`.
- Version mapping: `fix:` → patch; `feat:` → minor; `feat!:` /
  `BREAKING CHANGE:` → major (while `<1.0.0` a breaking change bumps the minor,
  per `bump-minor-pre-major`). Renovate's `chore(deps):` commits map to patch.
- Flow: merges to `main` → release-please opens/updates a **release PR**
  (version + `CHANGELOG.md`) → merge it **only after the required CI checks pass**
  → release-please tags `vX.Y.Z` and cuts the GitHub Release
  (`.github/workflows/release-please.yml` runs on `main` pushes only).
- `VERSION`, the manifest and `CHANGELOG.md` are owned by release-please; edit
  them only to bootstrap.

## Workflow

1. Make the change — match the surrounding style and keep it minimal.
2. Validate: the internal `make lint` (playbook syntax check + `ansible-lint` +
   `yamllint`) and `sh -n roles/openwrt/files/*.sh`.
3. Stop and report the diff for review — do not commit.

All source files, comments and markdown docs are **English**.

## Project Scope (Mandatory)

This project manages EXACTLY ONE layer: the **OpenWrt device(s)** listed in
`inventory/hosts.yml` under the `openwrt` group. It configures the network/VLANs
(router or pure-AP mode), system, packages, wireless, DHCP/DNS, firewall and the
opt-in services (AdGuard Home, daede, openNDS). The repo root IS the Ansible
project root (there is no nested `ansible/` directory); paths here are relative
to the repo root.

One inventory can hold several devices: shared defaults in
`inventory/group_vars/openwrt/vars.yml`, per-device differences in
`inventory/host_vars/<host>/main.yml`, per-device secrets in
`inventory/host_vars/<host>/vault.yml` (always per-host; there is no shared group
vault).

Out of scope (managed elsewhere): the Proxmox hypervisor and its VMs
(`proxmox-iac`), container stacks, and any non-OpenWrt device. Do NOT add
non-OpenWrt roles/playbooks here.

## Target Constraint: No Python on OpenWrt (Mandatory)

Stock OpenWrt images do **not** ship Python, so modules that execute on the
target (`copy`, `template`, `file`, `lineinfile`, `service`, `command`, `shell`,
...) are unavailable. The role therefore connects with `become: false`
(`remote_user = root`) and performs all target-side work with
**`ansible.builtin.script`** (a local script transferred to the device and run by
`sh`) and **`ansible.builtin.raw`** (for the small file-deploy helpers).

Consequences to respect when editing:

- Pass slice values through the task-level `environment:` keyword (supported by
  `script`; **not** supported by `raw`).
- Pass secrets only as environment variables on `script` tasks, with
  `no_log: true`. Never interpolate a secret into a `raw` command string or into
  a task `name`.
- Give every `raw`/`script` task an explicit `changed_when` (the scripts print
  `__CHANGED__` / `__OK__` markers; `.ansible-lint` treats
  `command-instead-of-shell` as a false positive here).

## Control-node Toolchain & Version Managers (Mandatory)

The pinned control-node toolchain is declared once in **`.tool-versions`** (asdf
format; read by mise, asdf and compatible managers).

- **Single source of truth**: never repeat tool versions. `mise.toml` holds only
  mise tasks and MUST NOT have a `[tools]` section.
- **Manager-agnostic code**: resolve tools from `PATH` (`command -v`) so mise,
  asdf, pipx and a system install all work. `make install` is the single setup
  entry point and installs the pins with whichever manager is present
  (`mise install` / `asdf install`).
- **Prerequisites**: `check-deps` (internal, called only by `install`) treats
  `ansible-core` as fatal and `openssl` / `ansible-lint` / `yamllint` as
  advisory; `ensure-sshpass` installs `sshpass` (passwordless `sudo apt-get`,
  else a rootless install into `~/.local/bin`) and `ensure-keychain`
  SHA256-verifies the pinned Keychain against `keychain.pin` and installs it into
  `~/.local/bin`. Keep these helpers internal (not in `make help`, not in the
  public `.PHONY`).
- **CI**: `.github/workflows/ci.yml` installs the same `.tool-versions` with
  `jdx/mise-action` and runs `sh -n`, the internal `make lint` and
  `make verify-keychain-pin` against the vault-free `ci/` inventory, so local ==
  CI tool versions. Never point CI at a real device or vault.

## SSH Agent & Keychain (Mandatory)

The connection probe tries a `root` SSH-agent key first, then the `root`
password; no `-i` key path is passed, so Ansible relies on `SSH_AUTH_SOCK`.

- **Default (permissions fixable)**: no agent manager is needed. Load the private
  key into any running agent (`ssh-add`, a desktop keyring, ...); the alternative
  is the root password.
- **Fallback (permissions NOT fixable, e.g. WSL `/mnt/c` mode 0777)**: the pinned
  **Keychain 3** (`keychain.pin`) is the long-running agent. `make install` wires
  it into `~/.bashrc`; the internal `make ssh-agent-load` loads each host's
  explicitly configured `vault_root_ssh_privkey_file` (the private-key path is
  never derived from `vault_root_ssh_pubkey_file`).
- Every SSH-consuming target runs through the shared
  `scripts/run-with-ssh-agent.sh`: it prepares the agent only when a configured
  key has permissions OpenSSH would refuse (`agent-needed` probe; `agent-ensure`
  forces it) and retries once on a refused-key failure. The agent is started in
  the same shell as the playbook so `SSH_AUTH_SOCK` reaches Ansible and its
  localhost `shell` tasks.
- Keys whose mode OpenSSH rejects are loaded via stdin (`ssh-add - < key`) by
  `playbooks/ssh_agent_load.yml` — Keychain itself cannot bypass that check.
- `keychain.pin` is bumped only by Renovate (version + digest together);
  `make verify-keychain-pin` (also run in CI) confirms the digest.

## Role Layout & Slices (Mandatory)

One role + a small playbook set. `playbooks/openwrt.yml` imports
`playbooks/connectivity_probe.yml` (which selects the per-host credential) and
then applies `roles/openwrt` to `hosts: openwrt`. `tasks/main.yml` dispatches
per-concern task files via static `import_tasks` + tags:

- `preflight` (tag `always`) — rejects Wi-Fi sessions / single-arm routers /
  legacy `swconfig`, resolves the WAN/LAN port topology into facts.
- `secrets` (tag `always`) — provisions the per-host vault through the shared
  `roles/helpers` role.
- `network` / `system` / `packages` / `wireless` / `dhcp` / `firewall` /
  `adguardhome` / `daede` / `opennds` — one slice each.

Adding a slice = add one `tasks/<name>.yml` (+ optional `files/<name>.sh`) and one
`import_tasks` line in `main.yml`.

Each slice converges by **rebuilding its managed `uci` sections and committing
only when the rendered config differs** (the scripts compare `uci export`
hashes). An initial run is disruptive by design (it owns the device), but re-runs
are idempotent. Original configs are backed up once to `/etc/config/<name>.orig`.

## Devices & Device Roles (Mandatory conventions)

- **Device role**: `network_mode` is `router` (default) or `ap`. In `ap` mode the
  role bridges the former WAN port into `br-lan` as the VLAN trunk (the cable to
  the main router) and forces `network_wan_proto: none` (no routed WAN); the
  firewall slice then applies a permissive LAN-only firewall. An AP must use
  DIFFERENT management IPs than the main router (`192.168.x.2`).
- **Slice toggles** (per-host overridable): `network_enabled`, `system_enabled`,
  `packages_enabled`, `wireless_enabled`, `dhcp_enabled`, `firewall_enabled`.
  `tasks/main.yml` gates each `import_tasks` with
  `when: <slice>_enabled | default(true) | bool`. A bypass router or AP typically
  sets `dhcp_enabled: false` (the main router serves DHCP).
- **WAN is parameterized**: `network_wan_proto` is `pppoe | dhcp | static | none`
  (`network_wan_ipaddr`/`netmask`/`gateway`/`dns` for `static`). The `secrets`
  slice only requires `vault_pppoe_*` for a `router` with a `pppoe` WAN.
- **IPv6 is a global switch**: `network_ipv6_enabled` (default `true`) gates the
  WAN6 DHCPv6/PD client, the per-VLAN `ip6assign` (only for VLANs whose `ipv6`
  flag is true) and router advertisements, and sets `firewall.disable_ipv6`.
  There is no separate per-WAN6 toggle.
- **Wi-Fi roaming is a global switch + per-VLAN flag**: `wifi_roaming_enabled`
  (default `true`) is the master 802.11r/k/v switch; each VLAN's
  `network_vlans[].roaming` (default `true`) opts it in. Roaming applies only
  when BOTH are true. 802.11k/v additionally require full `wpad-mbedtls`; only
  802.11r is applied otherwise (with a warning).
- **Per-device secrets**: the `secrets` slice always targets
  `host_vars/<host>/vault.yml`, so auto-generated Wi-Fi keys differ per device.
  For roaming an AP must carry the SAME Wi-Fi keys as the main router (copy them
  into the AP's own vault).
- **Services are `<service>_enabled` toggles** whose slice installs the package
  and injects/commits its config: `adguardhome_enabled` (AGH on `:53`, per-zone
  dnsmasq on `network_dnsmasq_port`; enable together with `dhcp_enabled`),
  `daede_enabled` (dae/daed eBPF proxy + `luci-app-daede`; NOT an apk-feed
  package, so it never goes through `openwrt_extra_packages`),
  `opennds_enabled` (guest captive portal; `opennds_fas_mode: local | remote`).

## Variables & Secrets (Mandatory)

- Operator knobs live in `inventory/group_vars/openwrt/vars.yml` (template
  `vars.yml.example`, gitignored). `roles/openwrt/defaults/main.yml` mirrors them
  as fallbacks so the role still runs when a knob is absent.
- Secret bridge variables and role-internal constants (path bases, the derived
  VLAN set, `wifi_encryption`, `adguardhome_schema_version`) live in
  `roles/openwrt/vars/main.yml`. Vault keys are `vault_`-prefixed; task files
  reference only the **de-prefixed** name (e.g. `{{ pppoe_password }}`), and this
  bridge is the single place that mentions the prefix.
- The shared `roles/helpers` role generates missing secrets with `openssl` on the
  control node, never rotates existing values, encrypts them into the per-host
  vault (`read_vault` / `write_vault` / `dispatch_secrets` / `generate_secrets`)
  and loads them into the run. Generate a secret only when its consumer is
  active: a VLAN's `vault_wifi_<vlan>_key` only when that VLAN is `enabled` (lan
  is always on), and `vault_opennds_faskey` only when `opennds_enabled`. This
  mirrors the runtime gating — the per-VLAN knobs (e.g. `firewall_iot_ha_dest_ip`,
  `wifi_iot_2g_only`) also only take effect for enabled VLANs.
- Operator-set keys: `vault_root_password`, `vault_root_ssh_pubkey_file`,
  `vault_root_ssh_privkey_file`, `vault_pppoe_username`, `vault_pppoe_password`.
- The vault password lives OUTSIDE the repo at
  `~/.config/projects/openwrt-iac/ansible_vault_password`, generated by
  `make vault-init` (exported as `ANSIBLE_VAULT_PASSWORD_FILE` and set in
  `ansible.cfg`). Real `vault*.yml` files are gitignored; only the committed
  examples are not. Use `make vault-edit` / `make vault-view` (`HOST=` or
  `VAULT_FILE=`); if you call `ansible-vault` directly, make sure a globally
  exported `ANSIBLE_VAULT_PASSWORD_FILE` from another project does not override
  this project's `ansible.cfg` (env vars win).
- **Package vs service toggles (MANDATORY)**: `openwrt_extra_packages` is ONLY
  for packages installed via `apk` and used verbatim; it installs them and does
  **NOT** configure them. Every package installed by any other means (e.g. an
  upstream installer script, like daede) or that needs automated configuration
  after an `apk` install MUST be defined as a service with a `<service>_enabled`
  toggle whose matching slice installs it and, when it has managed
  configuration, injects/commits that config. Never put those packages in
  `openwrt_extra_packages`.
- **No package-variant assumptions**: which `dnsmasq`/`wpad` variant the image
  ships is the operator's ImageBuilder/ASU choice and is NOT preset here. The
  role probes capabilities where it uses them (e.g. `wireless.sh` checks for
  `wpad-mbedtls` before enabling 802.11k/v) and degrades with an explicit warning
  instead of hard-failing.
- `system_manage_dropbear`, `system_password_auth` and `vault_root_ssh_pubkey_file`
  control dropbear hardening + root key installation. The qemu guest agent is
  auto-detected and installed/started only when the device is a VM (internal, not
  a user knob). The dropbear restart is a deferred end-of-play handler (detached)
  so it can never kill the connection of a running task.

## Firmware Bootstrap (image vs Ansible)

The image must only (1) bring up a management IP/interface on first boot, (2)
ship the packages the operator chose (dnsmasq/wpad variants are an
ImageBuilder/ASU decision; the role probes capabilities), and (3) ship LuCI. The
management credential is user-provided (`vault_root_password` /
`vault_root_ssh_pubkey_file`), not baked. Everything else is owned by this role
and exposed as variables, and the baked values are static and survive
`sysupgrade` with "keep configuration". Do NOT add per-device service
configuration back into the image.

## Dangerous Slices (Explicit Approval Required) — MANDATORY

The following slices can cause a **permanent loss of management access** and may
require reinstalling the device. An agent MUST NOT run them against a device
unless the operator **explicitly asks for them in the current conversation**:

- `network` — rebuilds the VLANs, bridge, WAN/IPv6 and the management IP.
- `dhcp` — rebuilds dnsmasq/odhcpd (DNS + DHCP for the whole LAN).
- `firewall` — rebuilds zones/forwarding/rules (can lock out SSH/LuCI).
- `system` SSH hardening — disabling password auth without a working key
  (`system_password_auth: false` with an empty `vault_root_ssh_pubkey_file`).

Safe to run without extra approval: `packages`, `wireless` (no radios = no-op),
and `system` while `system_password_auth: true`.

Before an approved network/firewall run, confirm the operator has physical or
console access to the device. For test devices, keep `network_enabled`,
`dhcp_enabled` and `firewall_enabled` set to `false` in
`host_vars/<host>/main.yml` until the operator lifts those toggles.

## Ansible conventions: probe & bootstrap host targeting

Shared by the `*-iac` repos; keep this chain statically resolvable so
`--syntax-check` stays clean:

- **Control-node-only plays** (preflight, the SSH probe, `host_keys`,
  `ssh_agent_load`) use `hosts: localhost` + `connection: local` — never
  `hosts: all` + `connection: local`.
- **The action play that follows a probe** targets a host/group that resolves
  from the static inventory. Never target a dynamic-only group: it forces either
  an empty-group declaration in the inventory or a `--syntax-check`
  "Could not match supplied host pattern" warning.
- **Single-host bootstrap** targets the probed host **by name**, with a safe
  default — `hosts: "{{ bootstrap_host | default(groups['<group>'] | default([]) | first | default('', true)) }}"` —
  and `make <target> HOST=<name>` passes `-e bootstrap_host=<name>`.
- **Multi-host bootstrap** targets the real inventory group. `add_host` only
  injects the probed identity/vars onto a host already present in the inventory;
  it never creates a play target.

## Validation Commands

- `make install` — install the pinned toolchain (mise/asdf), prerequisites and
  Ansible collections; fails loudly on any missing required dependency.
- The internal `make lint` — playbook syntax check (temp copy of the example
  inventory) + `ansible-lint` (production profile) + `yamllint` (run by CI;
  hidden from `make help`).
- `sh -n roles/openwrt/files/*.sh` — shell syntax check.
- `make dry-run` — `--check --diff` preview (coarse: `raw`/`script` tasks are
  skipped, since OpenWrt has no Python).
- `make deploy` — configure the device(s); `ANS_LIMIT=<host>` targets one. It is
  self-contained: the shared `scripts/run-with-ssh-agent.sh` prepares the
  Keychain agent (probe-gated by `agent-needed`) and the per-host private keys
  only when a key's permissions would be refused, then applies
  `playbooks/openwrt.yml` (whose probe selects the per-host credential).
