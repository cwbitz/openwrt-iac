# AGENTS.md

Guidelines for AI coding agents working in this repository (an OpenWrt-only
Ansible project). Topic deep dives live in `docs/` — see
[Detailed documentation](#detailed-documentation).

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
- Auto-merge: the `release-please` workflow enables auto-merge for a patch
  release and, once the project is at `1.0.0` or later, a minor release; a major
  release — and a pre-1.0 minor, where `feat` and a breaking change both bump the
  minor — waits for a manual merge.
- `VERSION`, the manifest and `CHANGELOG.md` are owned by release-please; edit
  them only to bootstrap.

## Code hygiene (Mandatory)

- A one-time rename, removal or migration is executed once in the live state.
  The codebase must not carry a compatibility shim, legacy cleanup task, old
  alias, deprecated variable, or a comment describing the removed concept,
  unless a durable compatibility requirement exists. Delete the old name
  everywhere and keep the code as if it had never existed.
- When a feature is retired, remove its code, variables, docs, comments and
  configuration in the same change. Do not leave `retired`, `legacy`,
  `previous` or `deprecated` tasks behind.

## Workflow

1. Make the change — match the surrounding style and keep it minimal.
2. Validate: the internal `make lint` (playbook syntax check + `ansible-lint` +
   `yamllint` + `scripts/audit_example_knobs.py` + `scripts/check_host_keys.py` +
   `scripts/check_repo_privacy.py` + `scripts/check_script_modes.py` +
   `python3 -m py_compile library/*.py roles/*/files/*.py` + the `gitleaks` tree
   scan) and `sh -n roles/*/files/*.sh`; `make test` runs the helper suite
   (`tests/`). The audit keeps
   `host_vars/example/main.yml` a complete mirror of every knob; the host-key
   check rejects disabled SSH host-key verification; the privacy check rejects
   tracked local-only trees, credential files and real addresses or host names
   (allowlist in `.privacy-allowlist`).
3. Stop and report the diff for review — do not commit.

All source files, comments and markdown docs are **English**.

## Project Scope (Mandatory)

This project manages EXACTLY ONE layer: the **OpenWrt device(s)** listed in
`inventory/hosts.yml` under the `openwrt` group. It configures the network/VLANs
(router or pure-AP mode), system, packages, wireless, DHCP/DNS, firewall and the
opt-in services (AdGuard Home, honk, openNDS and Snort3). The repo
root IS the Ansible project root (there is no nested `ansible/` directory);
paths here are relative to the repo root.

One inventory can hold several devices: each keeps its complete knob set in
`inventory/host_vars/<host>/main.yml`, and its own secrets in
`inventory/host_vars/<host>/vault.yml` (always per-host; there is no shared group
vault). See [docs/device-roles.md](docs/device-roles.md).

Out of scope (managed elsewhere): the Proxmox hypervisor and its VMs
(`proxmox-iac`), container stacks, and any non-OpenWrt device. Do NOT add
non-OpenWrt roles/playbooks here.

## Target Runtime: Python on OpenWrt (Mandatory)

The project provisions a Python runtime on every managed device before any
target-side module runs. `roles/bootstrap` installs the minimal set with
`ansible.builtin.raw` (the only task that must run before Python exists),
records exactly the packages it added in `/etc/openwrt-iac/python-packages`,
and verifies the interpreter with `ping`.

Runtime packages (role `vars`, never operator knobs): `python3-light`,
`python3-codecs`, `python3-decimal`, `python3-logging`, `python3-email`,
`python3-urllib`, `python3-openssl`, `python3-multiprocessing`.

Consequences to respect when editing:

- Every other target-side operation uses a standard Ansible Python module
  (`copy`, `template`, `file`, `lineinfile`, `command`, `authorized_key`,
  `community.general.apk`, ...) or the project module `openwrt_uci`
  (`library/openwrt_uci.py`).
- Complex owned configs (`network`, `dhcp`, `firewall`) are rendered whole with
  `template`; per-key changes use `openwrt_uci`, which compares the current
  value and commits only when it differs.
- `raw` is reserved for bootstrap, the `python-remove` rollback, and the
  dropbear restart handler (which must survive the SSH session). Do not
  reintroduce `ansible.builtin.script` tasks.
- Pass secrets as module arguments or task-level `environment:` values with
  `no_log: true`. Never interpolate a secret into a `raw` command string or a
  task `name`.
- Rollback: `make python-remove` removes only the packages recorded in the
  marker; the per-slice `/etc/config/<name>.orig` backups remain untouched.

## Operator Knob Layout (Mandatory)

Group operator knobs by the `/etc/config` UCI package they configure, using the
raw UCI section and option names and hierarchy, not invented semantic names or
flat `<package>_<key>` names. `filter_plugins/uci_plan.py` converts the raw tree
into the semantic `*_cfg` values the roles consume and rejects unknown keys:

- `system:` — `/etc/config/system` plus `/etc/config/dropbear`:
  `system.enable` (slice gate), `system.system` (`hostname`, `zonename`,
  `timezone`), `system.ntp.server` (list), `system.luci.mediaurlbase` and
  `system.dropbear` (`manage` project gate, `PasswordAuth`; the role writes both
  dropbear `PasswordAuth` and `RootPasswordAuth` from that single derived value).
- `network:` — slice gate/topology extensions (`enable`, `mode`, `devices`,
  `globals`, `ipv6`, `checks`) plus raw `network.interface.<zone>` sections.
  A VLAN carries `device: br-lan.<id>`, `proto: static`, `ipaddr`, `netmask`,
  `ip6assign` and the per-zone `enable` gate; `wan` carries `proto`, `ipaddr`,
  `netmask`, `gateway`, `dns` (`none` is forced in AP mode). `devices` holds
  `ports`/`blackhole_vlan` (`port`/`role`/`vlan`/`native`, where `native` is a
  trunk-only VLAN name), `globals.steering_ram_percent`, `ipv6.enable`/
  `wan6_prefix_length` and `checks.require_wan`/`require_ipv6`.
- `dhcp:` — slice gate `enable`, raw dnsmasq options (`port`, `domain`,
  `server`, `address`) and raw `host`/`lease` section lists (`name`, `ip`,
  `domain`/`mac`, `interface`, `dns`, `leasetime`).
- `firewall:` — slice gate `enable` plus raw `rule` and `redirect` section
  lists (`sid`, `name`, `src`, `dest`, `proto`, `dest_port`, `target`,
  `family`, `enabled`, `icmp_type`, `limit`, `src_ip`, `dest_ip`;
  `redirect` uses `src_dport`, `dest_ip`, `dest_port`).
- `wireless:` — slice gate `enable`, `country`, raw `wifi-device.<band>`
  options (`disabled`, `htmode`, `channel`, `acs_exclude_dfs`, `acs_chan_bias`,
  `legacy_rates`, `txpower`, `cell_density`, `distance`, `frag`, `rts`,
  `noscan`, `beacon_int`, `rxldpc`, `ldpc`) and raw
  `wifi-iface.<network>.<band>` options (`disabled`, `ssid`, `hidden`, `wmm`,
  `encryption`, `ieee80211w`, `wpa_disable_eapol_key_retries`,
  `wps_pushbutton`, `macfilter`, `maclist`, `multicast_to_unicast_all`,
  `isolate`, `bridge_isolate`, `ifname`, `macaddr`, `short_preamble`,
  `dtim_period`, `wpa_group_rekey`, `skip_inactivity_poll`, `max_inactivity`,
  `max_listen_interval`, `disassoc_low_ack`, `ieee80211r`, `mobility_domain`,
  `ft_over_ds`, `ft_psk_generate_local`, `reassociation_deadline`,
  `ieee80211k`, `rrm_neighbor_report`, `rrm_beacon_report`,
  `time_advertisement`, `time_zone`, `wnm_sleep_mode`,
  `wnm_sleep_mode_no_keys`, `bss_transition`, `proxy_arp`).
- UCI service slices use their package/section layout: `opennds.setup`,
  `usteer.usteer`, `mdns_repeater.main`, `monitoring.system` +
  `monitoring.prometheus-node-exporter-lua.main`; `traffic` groups nlbwmon/vnstat package
  options. Project-only services without a UCI config (`honk`, `snort3`,
  `sqm`, `external_proxy`) keep their own project-level keys, with `enable`
  as the slice gate.

The defaults and the adapter calls live in a committed
`inventory/group_vars/all/<category>.yml`; the flat names the roles already use
(`system_enable`, `firewall_custom_rules`, ...) are derived there, so a role
keeps its stable internals while the operator only edits the raw nested
mapping. Every sub-knob of a service takes effect only through that service's
`enable: true` gate. New knobs MUST follow this layout.

## Secrets & Local Files (Mandatory)

- Operator knobs live in `inventory/host_vars/<host>/main.yml` (template
  `inventory/host_vars/example/main.yml`; every device keeps the FULL set, so a
  host file is self-describing). The nested family defaults live in
  `inventory/group_vars/all/`; a slice role's `defaults/main.yml` mirrors the
  remaining standalone knobs as fallbacks so the role still runs when a knob is
  absent.
- User-owned application configs live under
  `inventory/host_vars/<host>/.config/<application>/` (e.g.
  `.config/adguardhome/AdGuardHome.yaml`, `.config/honk/*.dae`; template
  `inventory/host_vars/example/.config/`). The hidden `.config/` directory keeps
  Ansible's host_vars loader from reading them as inventory variables and is
  excluded from YAML linting. Ansible-facing files (`main.yml`, `vault.yml`) stay
  at the host directory root.
- Secret bridge variables and role-internal constants live in the consuming
  role's `vars/main.yml`: `pppoe_password` + the derived `openwrt_vlans_active`
  in `roles/network`, `openwrt_script_dir` in `roles/wireless`,
  `opennds_faskey`/`opennds_accounts`/`opennds_vouchers` in
  `roles/opennds`, `adguardhome_schema_version` in `roles/adguardhome`. Vault
  keys are `vault_`-prefixed; task files reference only the **de-prefixed** name
  (e.g. `{{ pppoe_password }}`), and that role's bridge is the single place its
  task files mention the prefix.
- Every device keeps its secrets in its own encrypted vault at
  `inventory/host_vars/<host>/vault.yml` (no shared group vault). The shared
  `roles/helpers` role generates missing secrets with `openssl` on the control
  node, never rotates existing values and loads them into the run. Generate a
  secret only when its consumer is active: an interface's
  `vault_wifi_key.<interface>.<band>` only when `wireless.enable` is true, the
  interface is active, that band is enabled in
  `wireless.wifi-iface.<interface>.<band>` (`disabled: false`) and
  `wireless.wifi-device.<band>.disabled` is false (lan is always on), and its
  vault entry is still empty,
  `vault_opennds_faskey` only when
  `opennds.enable`, and `vault_honk_ui_secret` only when `honk.enable` — see
  [docs/wireless.md](docs/wireless.md) and [docs/services.md](docs/services.md).
  Explicit rotation is policy-driven by `rotate_policy.yml`: only project-owned
  `delete-redeploy` keys are eligible by default, while operator-supplied keys are
  `rotate: never` and refused.
- Configuration deployment goes through `roles/helpers/tasks/seed_config.yml` in
  one mode, `converge`: every managed artifact is rebuilt from the per-host
  source on every run, so the project owns it and device/UI edits are overwritten.
  Use `format: file` for a single file (AdGuard Home, Snort3), `format:
  copy` for a directory of operator files (honk's split `*.dae`), and `format:
  text`/`yaml` for a rendered artifact (`experimental.dae`). Do not hand-roll
  stat/copy/stamp blocks in a role. The `adguardhome` role merges the
  local-zone `[/<domain>/]127.0.0.1:<dnsmasq port>` upstream entries derived
  from the parsed `dhcp` mapping into the operator AdGuardHome YAML before
  passing it to `seed_config`.
- Operator-set keys: `vault_user_root_pam_password`, `vault_pppoe_username` and
  `vault_pppoe_password`. The root SSH key PATHS are non-secret and live in
  `inventory/host_vars/<host>/main.yml` (`users.root.ssh.public_key`,
  `users.root.ssh.private_key`).
- The vault password lives OUTSIDE the repo at
  `~/.config/projects/openwrt-iac/ansible_vault_password`, generated by
  `make prep` (exported as `ANSIBLE_VAULT_PASSWORD_FILE` and set in
  `ansible.cfg`). Real `vault*.yml` files are gitignored; only the committed
  examples are not. Use `make edit` / `make view` (`HOST=` or
  `HOST=<name>`; `HOST` is implied when the inventory holds one device; `view`
  without `HOST=` prints every inventory host's vault and accepts a
  comma-separated host list; `edit`
  re-sorts the keys alphabetically on save); if you
  call `ansible-vault` directly, make sure a globally exported
  `ANSIBLE_VAULT_PASSWORD_FILE` from another project does not override this
  project's `ansible.cfg` (env vars win).

## Ansible conventions: probe & bootstrap host targeting

Shared by the `*-iac` repos; keep this chain statically resolvable so
`--syntax-check` stays clean:

- **Control-node-only plays** (preflight, the SSH probe,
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
- **The probe must verify escalation, not just login.** An identity other than
  `root` is usable only when it can actually become root: proven with
  `sudo -n true` for a password-less (NOPASSWD) identity, while a password-sudo
  identity proves it at deploy time via `ansible_become_password`. A
  half-provisioned account (login OK, sudoers not yet written) must never be
  chosen, or the bootstrap can no longer repair that host.

## SSH host-key verification (Mandatory)

`ansible.cfg` enables `host_key_checking` and passes
`-o StrictHostKeyChecking=accept-new`: the first connection to a device trusts
its key and records it in `~/.ssh/known_hosts`, while a key that changes
afterwards fails the connection. NEVER set `host_key_checking = False` or
`StrictHostKeyChecking=no` for the managed connection, and never export
`ANSIBLE_HOST_KEY_CHECKING` from the Makefile.

After a firmware reflash or any deliberate host-key change, run
`make hostkeys`. It resolves the selected host/port set from
`ansible-inventory -i $(INV) --list` (narrowed by `HOST=<name>` via `ansible --list-hosts`), prints the scanned fingerprints, and
replaces the entry (`host` for port 22, `[host]:port` otherwise). A key that
differs from the trusted one is refused until `FORCE=1` is passed, so a changed
device cannot be trusted silently. It fails loudly for an empty inventory or a
scan that returns no key, and `make deploy`/`make dry-run` run it before
connecting. Do not edit the inventory automatically.

## Validation Commands

- `make install` — install the pinned toolchain (mise/asdf), prerequisites and
  Ansible collections; fails loudly on any missing required dependency.
- The internal `make lint` — playbook syntax check (temp copy of the example
  inventory) + `ansible-lint` (production profile) + `yamllint` +
  `scripts/audit_example_knobs.py` (keeps `host_vars/example/main.yml` a complete
  mirror of every knob) + `scripts/check_host_keys.py` (rejects disabled SSH
  host-key verification) + `scripts/check_repo_privacy.py` and a `gitleaks` tree
  scan (CI repeats it over the full history); run by CI; hidden from `make help`.
- The internal `make test` — helper unit suite (`tests/`, pytest); CI runs it as
  its own step; hidden from `make help`.
- `sh -n roles/*/files/*.sh` — shell syntax check for the remaining device-side
  runtime helpers (`wifi-autotune`, `nfqueue-guard`, `php-cgi`).
- `python3 -m py_compile library/*.py roles/*/files/*.py` — target-side Python
  helper syntax check.
- `make dry-run` — `--check --diff` preview. Templates, `openwrt_uci` and the
  standard modules preview normally; bootstrap (raw) and the state-changing
  Python helpers (`wireless`, `honk`, `opennds`, `adguardhome`) are skipped, so
  the first Python runtime must already be installed.
- The internal `make python-install` — provision only the target Python runtime;
  hidden from `make help`.
- The internal `make python-remove` — rollback: remove only the Python packages
  recorded by the bootstrap role (`HOST=<host>` targets one or more
  comma-separated devices); hidden from `make help`.
- `make deploy` — configure the device(s); `HOST=<name>` (or `HOST=a,b`) targets a
  subset. It is
  self-contained: the shared `scripts/run-with-ssh-agent.sh` prepares the
  Keychain agent (probe-gated by `agent-needed`) and the per-host private keys
  only when a key's permissions would be refused, then applies
  `playbooks/openwrt.yml` (whose probe selects the per-host credential).

## Testing and verification

Two layers, and only one of them is executable:

- **Automated** — the internal `make lint` (playbook syntax check,
  `ansible-lint`, the knob-schema/example audit, the host-key and
  repository-privacy checks, `gitleaks`) and the internal `make test` (the helper
  suite under `tests/`). Both run in CI on every change.
- **Manual** — the cases that need a disposable host and destructive steps; they
  are a checklist in `docs/RUNBOOK.md` and are re-run when a role, the bootstrap
  or the backup path changes. `tests/` covers the helpers, not a live SSH session
  or a running stack.

### Environment and safety boundaries

- **Live hosts are read-only.** Inspect them with `make print`, `make print
  HOST=<name>`, `docker inspect`, `systemctl status` and external probes. No
  deploy, bootstrap, backup, restore or hardening run targets a live host.
- **Every state-changing or destructive case runs on a disposable OpenWrt device**
  reachable over SSH **and** the console (serial or LuCI fallback), with a copy of
  `/etc/config` taken beforehand: a wrong VLAN or firewall slice can end the
  network path for good, and only the console recovers it.
- **Isolate the test environment**: its own inventory (never the real
  `inventory/hosts.yml`) and its own vault password file.
- **Ask before creating resources** — hosts, DNS records, storage paths — and
  before anything that costs money or touches a system outside the test host.
- **Order of work**: read-only checks first, then state-changing cases, then
  destructive ones; snapshot or back up before every destructive step.
- **Never print, paste or commit secrets.** Redact evidence before quoting it; a
  secret in a log or a report is itself a defect to record.

### Execution rules

- Write the expected result before running a case; never backfill it.
- Cases are independently runnable; declare prerequisites where order matters.
- A defect gets a reproducing case before anything else happens.
- Separate product defects from environment failures, and state the evidence for
  that call.
- Skip only with a recorded reason; never count an unexecuted case as a pass.
- No change to the product to make a case pass; no drive-by fixes.

### Recording and defects

- Keep raw logs, `-vvv` output, `docker inspect`, `systemctl status` and probe
  responses under `/tmp/opencode/test-run-<UTC stamp>/artifacts/<case>/`; never
  store a decrypted vault, and redact before quoting.
- Severity: `blocker` (data loss, outage, security), `major` (feature unusable, or
  docs contradict behaviour), `minor`, `nit`. Each entry carries a minimal
  reproduction, expected vs actual, impact, evidence path and a suggested fix;
  merge entries that share a root cause.

### Definition of done

- the internal `make lint` and `make test` green;
- the manual checklist passes on the disposable host, and a second run at the
  same desired state reports `changed=0` outside the documented non-idempotent
  steps;
- every destructive path fails safely with an actionable message;
- no unexplained high-severity security finding;
- every conclusion points at evidence, and every unexecuted check names the
  reason and what would unblock it.

## Detailed documentation

Topic guides under `docs/`; the mandatory rules above win on conflict.

- [docs/RUNBOOK.md](docs/RUNBOOK.md) — manual verification checklist for a
  disposable device.
- [docs/architecture.md](docs/architecture.md) — role layout, slices, tags and the
  convergence contract.
- [docs/control-node.md](docs/control-node.md) — pinned toolchain, version
  managers, prerequisites and the SSH-agent/Keychain fallback.
- [docs/device-roles.md](docs/device-roles.md) — main router / bypass router /
  pure AP, slice toggles and per-device secrets.
- [docs/network.md](docs/network.md) — VLANs, WAN types (PPPoE/DHCP/static/none),
  the IPv6 switch and port topology.
- [docs/wireless.md](docs/wireless.md) — radio/interface knobs, SSIDs, fast
  roaming, feature probing and the Wi-Fi keys.
- [docs/luci-hierarchy.md](docs/luci-hierarchy.md) — LuCI menu/tab topology and
  the knob mapping.
- [docs/firewall.md](docs/firewall.md) — zones, forwarding matrix and the
  per-zone rule blocks.
- [docs/services.md](docs/services.md) — AdGuard Home, honk, openNDS, Snort3
  and usteer; the package-vs-service toggle rule.
- [docs/firmware.md](docs/firmware.md) — what the image bakes vs what Ansible
  owns.

## Rebuilt hosts

A reinstalled host changes its SSH host key, and the cached facts belong to the
old machine. Run the first deploy with `FORCE=1`: `deploy` and `dry-run` then accept the
changed key (printing the fingerprint), drop `.cache/facts` and print the reminder
to delete host-returned secrets (tokens, setup keys) from `vault.yml`. The vault is
never touched; `FORCE=1` is the single, fingerprint-verified override. The
convention is documented in `ansible-scaffold/docs/rebuild.md`.
