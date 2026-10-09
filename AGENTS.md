# AGENTS.md

Guidelines for AI coding agents working in this repository.

## Commit Policy (Mandatory)

- **NEVER commit automatically.** Do not run `git add` / `git commit` / `git push`
  (or amend/rebase/force-push) unless the user explicitly asks you to.
- After finishing every code change, **stop and present the change for review**:
  summarize what was modified and why, and show `git diff` / `git status`.
- Wait for the user's explicit approval before committing.

## Commit Messages & Releases (Mandatory)

Commits must follow **Conventional Commits**; release-please derives the next
SemVer version and the CHANGELOG from them. Config lives in
`release-please-config.json` + `.release-please-manifest.json`; the current
version is `VERSION` (bootstrapped at `0.1.0`).

- Format: `<type>(<scope>)?: <description>`; types: `feat`, `fix`, `chore`,
  `docs`, `refactor`, `test`, `ci`, `build`, `perf`.
- Version mapping: `fix:` → patch; `feat:` → minor; `feat!:` /
  `BREAKING CHANGE:` → major (while `<1.0.0`, breaking bumps the minor, per
  `bump-minor-pre-major`). Renovate's `chore(deps):` commits map to patch.
- Release flow: merges to `main` → release-please opens/updates a **release PR**
  (version + `CHANGELOG.md`) → merge it **only after the required CI checks pass**
  (branch protection; `ci` runs on every PR) → release-please tags `vX.Y.Z` and
  creates the GitHub Release (`.github/workflows/release-please.yml` runs on
  `main` pushes only).
- `VERSION`, the manifest and `CHANGELOG.md` are owned by release-please; only
  edit them manually to bootstrap. The baseline is `0.1.0`
  (`initial-version: "0.1.0"` + `.release-please-manifest.json` recording
  `{".": "0.1.0"}`).

## Workflow

1. Make changes.
2. Run validation: the internal `make lint`
   (syntax check + ansible-lint + yamllint), and `sh -n` on every script under
   `roles/openwrt/files/`.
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
`host_vars/<host>/vault.yml` (always per-host; there is no shared group vault).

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

## Control-node Toolchain & Version Managers (Mandatory)

The pinned control-node toolchain is declared once in **`.tool-versions`** (the
asdf format, read natively by mise, asdf and other asdf-compatible managers).

- **Single source of truth**: never repeat tool versions. `mise.toml` holds only
  mise-specific config (tasks/env) and MUST NOT have a `[tools]` section.
- **Manager-agnostic code**: the Makefile and role code resolve tools from
  `PATH` (`command -v`) and must work with mise, asdf, pipx or a system install.
  `make install` installs the pins with whichever manager is present
  (`mise install` / `asdf install`).
- **Prerequisites**: `make install` is the single setup entry point and fails
  loudly on any missing required dependency. `check-deps` (internal, only called
  by `install`) treats `ansible-core` as fatal and `openssl` / `ansible-lint` /
  `yamllint` as advisory; `ensure-sshpass` installs `sshpass` (passwordless
  `sudo apt-get`, else the rootless `install-sshpass-local` into
  `~/.local/bin`, which fails with an actionable message when `apt-get`/
  `dpkg-deb` are absent); `ensure-keychain` SHA256-verifies the pinned Keychain 3
  against `keychain.pin` and installs it into `~/.local/bin` (a download failure
  is fatal: fetch the asset manually and re-run). These helpers are internal —
  not in `help` and not in the public `.PHONY`. The lint tools (`ansible-lint` /
  `yamllint`) are pinned in `.tool-versions` via mise's pipx backend; the
  internal `make lint` still warns and skips when absent.
- **CI**: `.github/workflows/ci.yml` installs the same `.tool-versions` with
  `jdx/mise-action` and runs the internal `make lint` / `make verify-keychain-pin`
  (`verify-keychain-pin` is internal) against the vault-free `ci/` inventory, so
  local == CI tool versions. Never point CI at a real device or vault.

## SSH Agent & Keychain (Mandatory)

The connection probe tries the `root` password first, then a `root` SSH-agent
key; no `-i` key path is passed, so Ansible relies on `SSH_AUTH_SOCK`.

- **Default (permissions fixable)**: no agent manager is needed. The operator
  loads the private key into any running agent (`ssh-add`, a desktop keyring,
  ...). The alternative is the root password (auto-used by the probe).
- **Fallback (permissions NOT fixable, e.g. WSL `/mnt/c` mode 0777)**: use the
  pinned Keychain 3 (`keychain.pin`) as the long-running agent. `make install`
  ensures it into `~/.local/bin` and wires it into `~/.bashrc`;
  the internal `make ssh-agent-load` starts/reuses the agent and loads each
  host's explicitly configured `vault_root_ssh_privkey_file` (the private-key
  path is never derived from `vault_root_ssh_pubkey_file`).
- Every SSH-consuming target runs through the shared, project-agnostic
  `scripts/run-with-ssh-agent.sh` (driven by the `SSH_AGENT_*` environment
  variables). The internal `agent-fallback` prepares the agent only when
  `agent-needed` detects a configured key whose permissions OpenSSH would refuse
  (`agent-ensure` is the unconditional variant), loads the keys, and the runner
  retries once on a refused-key failure. `make deploy` therefore does NOT load
  the agent unconditionally; the agent is started in the same shell as the
  playbook so `SSH_AUTH_SOCK` reaches Ansible and its localhost `shell` tasks.
- Key loading lives in `playbooks/ssh_agent_load.yml` (not Keychain) so a key
  whose mode OpenSSH rejects can still be loaded via stdin (`ssh-add - < key`).
- The Keychain helpers (`ensure-keychain`, `keychain-fetch`,
  `verify-keychain-pin`), the `agent-*` helpers (`agent-needed`,
  `agent-fallback`, `agent-ensure`, `agent-check`) and the `ssh-agent-load` key
  loader are internal: not in `help` and not in the public `.PHONY`.
  `agent-setup` is run by `make install` and is not a public target.
- `keychain.pin` is bumped only by Renovate (version + digest together);
  `make verify-keychain-pin` (also run in CI) confirms the digest.

## Role Layout & Slices (Mandatory)

One role + a small playbook set. `playbooks/openwrt.yml` imports
`playbooks/connectivity_probe.yml` (which selects the per-host credential) and
then applies `roles/openwrt` to `hosts: openwrt`. `tasks/main.yml` dispatches
per-concern task files via static `import_tasks` + tags:

- `preflight` (tag `always`) — rejects Wi-Fi sessions / single-arm routers /
  legacy `swconfig`, resolves the WAN/LAN port topology into facts.
- `secrets` (tag `always`) — reuses `ensure_secrets.yml`; auto-generates the
  Wi-Fi keys, asserts the operator-set secrets exist.
- `network` / `system` / `packages` / `wireless` / `dhcp` / `firewall` /
  `adguardhome` / `daede` / `opennds` — one slice each.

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
  main router (`192.168.x.2`) and must use the main router's Wi-Fi keys (copy them
  into the AP's own `host_vars/<host>/vault.yml`) so clients roam.
- **Slice toggles** (per-host overridable): `network_enabled`, `system_enabled`,
  `packages_enabled`, `wireless_enabled`, `dhcp_enabled`, `firewall_enabled`.
  `tasks/main.yml` gates each `import_tasks` with
  `when: <slice>_enabled | default(true) | bool`. A bypass router or AP typically
  sets `dhcp_enabled: false` (the main router serves DHCP).
- **WAN is parameterized**: `network_wan_proto` is `pppoe | dhcp | static | none`
  (`network_wan_ipaddr`/`netmask`/`gateway`/`dns` for `static`). A bypass router
  uses `dhcp`/`static` and sets `network_ipv6_enabled: false`. The `secrets`
  slice only requires `vault_pppoe_*` for a `router` with `pppoe` WAN.
- **IPv6 is a global switch**: `network_ipv6_enabled` (default `true`) gates the
  WAN6 DHCPv6/PD client, the per-VLAN `ip6assign` (only for VLANs whose `ipv6`
  flag is true) and router advertisements, and sets `firewall.disable_ipv6`
  accordingly. There is no separate per-WAN6 toggle.
- **Wi-Fi roaming is a global switch + per-VLAN flag**: `wifi_roaming_enabled`
  (default `true`) is the master 802.11r/k/v switch; each VLAN's
  `network_vlans[].roaming` (default `true`) opts it in. Roaming is applied only
  when BOTH are true (same pattern as IPv6). 802.11k/v additionally require the
  full `wpad-mbedtls`; only 802.11r is applied otherwise (with a warning).
- **Per-device secrets**: every device keeps its secrets in its own
  `host_vars/<host>/vault.yml`; there is no shared group vault. The `secrets`
  slice always targets that file (`ensure_secrets_vault_file`), so auto-generated
  Wi-Fi keys differ per device. For roaming, an AP must carry the SAME Wi-Fi keys
  as the main router (copy them into the AP's own vault).
- **AdGuard Home**: `adguardhome_enabled` (default false) makes the `packages`
  slice install `adguardhome` + `luci-app-adguardhome` and the `adguardhome`
  slice inject `templates/AdGuardHome.yaml.j2` (AGH on `:53`, local lookups to
  the per-zone dnsmasq on `network_dnsmasq_port`). Enable it together with
  `dhcp_enabled` (dnsmasq must be moved off `:53`).
- **daede**: `daede_enabled` (default false) runs the `daede` slice, which
  installs the dae/daed eBPF proxy + `luci-app-daede` with the upstream
  one-liner (`wget -O - .../scripts/install.sh | ash`; `daede_core: dae | daed |
  both`). It is NOT an apk feed package, so it never goes through
  `openwrt_extra_packages`; `daede_reinstall` forces a re-run to upgrade.
- **openNDS**: `opennds_enabled` (default false) runs the `opennds` slice on the
  guest VLAN. `opennds_fas_mode: local` serves a PHP FAS from the router
  (lighttpd + php8-cgi, credentials from `vault_opennds_accounts` /
  `vault_opennds_vouchers`); `remote` points openNDS at an external HTTPS FAS
  (the FAS/RADIUS itself is out of scope). When enabled, the `firewall` slice
  stops forwarding guest→WAN and the `dhcp` slice sends RFC 8910 option 114, so
  internet access is granted per client by openNDS after login. The `faskey` is
  auto-generated (`vault_opennds_faskey`).
- Wi-Fi keys, AdGuard Home, daede, openNDS, etc. still come from the same
  variable names; the playbook probe and the role run per host, so no other
  change is needed.

## Secrets & Vault (Mandatory)

- Vault keys live in `host_vars/<host>/vault.yml` (one per device; gitignored).
  There is no shared group vault. **Every key is prefixed `vault_`.**
- Role task files reference only the **de-prefixed** placeholder: the mapping
  lives in `roles/openwrt/vars/main.yml`
  (e.g. `pppoe_password: "{{ vault_pppoe_password | default('') }}"`), so
  `vault_*` never appears in task code. Keep this bridge the single place that
  mentions the prefix.
- `ensure_secrets.yml` is reused verbatim from `proxmox-iac`
  (`ansible/roles/pve/tasks/ensure_secrets.yml`): it generates missing secrets
  with `openssl` on the control node, never rotates existing values, encrypts
  them into the vault, loads them into the run, and prints them once.
- Auto-generated keys, each generated only when its consumer is active: a
  VLAN's `vault_wifi_<vlan>_key` only when that VLAN is `enabled` (lan is always
  on), and `vault_opennds_faskey` only when `opennds_enabled`. This mirrors the
  runtime gating — the network/wireless/dhcp/firewall slices and the per-VLAN
  knobs (e.g. `firewall_iot_ha_dest_ip`, `wifi_iot_2g_only`) only take effect for
  enabled VLANs. Operator-set keys:
  `vault_root_password`, `vault_root_ssh_pubkey_file`,
  `vault_root_ssh_privkey_file`, `vault_pppoe_username`, `vault_pppoe_password`.
- The vault password lives OUTSIDE the repo at
  `~/.config/projects/openwrt-iac/ansible_vault_password`, generated by
  `make vault-init` (exported as `ANSIBLE_VAULT_PASSWORD_FILE` and set in
  `ansible.cfg`). Real `vault*.yml` files are gitignored; only `*.example`
  templates are committed.
- Invoke vault operations via `make vault-edit` / `make vault-view`
  (they export the correct password file). They default to
  `inventory/host_vars/<HOST>/vault.yml`: `HOST=` wins, otherwise the single
  inventory host is auto-detected; pass `VAULT_FILE=<path>` for an arbitrary
  path, e.g. `make vault-edit HOST=<host>` or
  `make vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml`.
  If you call `ansible-vault` directly,
  make sure a globally exported `ANSIBLE_VAULT_PASSWORD_FILE` from another
  project does not override this project's `ansible.cfg` (env vars win).

## Variables

- Operator knobs live in `inventory/group_vars/openwrt/vars.yml` (template
  `vars.yml.example`, gitignored). The role's `defaults/main.yml` mirrors them
  as fallbacks so the role still runs when a knob is absent.
- Secret bridge variables and role-internal constants (path bases, the derived
  VLAN set, `wifi_encryption`, `adguardhome_schema_version`) live in
  `roles/openwrt/vars/main.yml` (see above).
- Connection credentials are selected per host by the playbook probe: `root`
  password (`vault_root_password`), then a `root` SSH-agent key. `hosts.yml` never
  sets a connection user.
- **Package vs service toggles (MANDATORY)**: `openwrt_extra_packages` is ONLY
  for packages installed via `apk` and used verbatim (the ImageBuilder
  base/extras/LuCI-i18n/statistics sets go here); it installs them and does
  **NOT** configure them. Every package installed by any other means (e.g. an
  upstream installer script, like daede) or that needs automated configuration
  after an `apk` install MUST be defined as a service with a `<service>_enabled`
  toggle (e.g. `adguardhome_enabled`, `daede_enabled`, `opennds_enabled`) whose
  matching slice installs it and, when it has managed configuration,
  injects/commits that config. Never put those packages in
  `openwrt_extra_packages`.
- **No package-variant assumptions**: which `dnsmasq`/`wpad` variant the image
  ships is the operator's ImageBuilder/ASU choice and is NOT preset here. The
  role probes capabilities where it uses them (e.g. `wireless.sh` checks for
  `wpad-mbedtls` before enabling 802.11k/v) and degrades with an explicit
  warning instead of hard-failing.
- `system_manage_dropbear`, `system_password_auth` and `root_ssh_pubkey_file`
  (`vault_root_ssh_pubkey_file`) control dropbear hardening + root key
  installation. The qemu guest agent is auto-detected and installed/started only
  when the device is a VM (internal, not a user knob). The dropbear restart is a
  deferred end-of-play handler so it can never kill the connection of a running
  task.

## Firmware Bootstrap (image vs Ansible)

The image must only (1) bring up a management IP/interface on first boot, (2)
ship the packages the operator chose (dnsmasq/wpad variants are an
ImageBuilder/ASU decision; the role probes capabilities), and (3) ship LuCI. The
management credential is user-provided (`vault_root_password` /
`vault_root_ssh_pubkey_file`), not baked. Everything else (PPPoE, VLANs,
hostname/timezone, IPv6, firewall, wireless, DHCP/DNS, AdGuard Home, extra
packages) is owned by this role and exposed as variables. The baked values are
static and survive `sysupgrade` with "keep configuration". Do NOT add per-device
service configuration back into the image.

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

## Validation Commands

- `make install` — install the pinned toolchain (mise/asdf), prerequisites and
  Ansible collections; fails loudly on any missing required dependency.
- The internal `make lint` — syntax check (temp copy of the example inventory) +
  `ansible-lint` (production profile) + `yamllint` (run by CI; hidden from
  `make help`).
- `sh -n roles/openwrt/files/*.sh` — shell syntax check.
- `make dry-run` — `--check --diff` preview (coarse: `raw`/`script` tasks are
  skipped, since OpenWrt has no Python).
- `make deploy` — configure the device(s); `ANS_LIMIT=<host>` targets one. It is
  self-contained: the shared `scripts/run-with-ssh-agent.sh` prepares the
  Keychain agent (probe-gated by `agent-needed`) and the per-host private keys
  only when a key's permissions would be refused, then applies
  `playbooks/openwrt.yml` (whose probe selects the per-host credential).
  Internal helpers (`ensure-*`, `install-sshpass-local`, `keychain-fetch`,
  `verify-keychain-pin`, `agent-needed`, `agent-fallback`, `agent-ensure`,
  `agent-check`, `agent-setup`, `ssh-agent-load`, `check-deps`,
  `ensure-ansible-collections`) are not part of the public API;
  `make verify-keychain-pin` is only run directly by CI.
