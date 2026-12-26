<div align="center">

# OpenWrt IaC

Infrastructure-as-Code for one or more OpenWrt devices (a main router, a bypass
router and/or a pure AP) managed from a single inventory. Ansible converges each
device to declarative config. A bootstrap role installs a minimal Python runtime
on the device; the slice roles then drive it with standard Ansible modules and
the project's idempotent UCI module. Small runtime helpers remain on the device,
but no slice is driven by a transferred shell script.

One inventory, every OpenWrt device converged

[![License](https://img.shields.io/badge/license-MIT-blue.svg?style=flat-square)](LICENSE)

</div>

## What it configures

Each concern is a slice with its own enable toggle and `--tags` value:

- **network** — VLAN-aware `br-lan` bridge, 802.1Q VLANs, a parameterized WAN
  (`pppoe`/`dhcp`/`static`/`none`), a global IPv6 switch (WAN6 DHCPv6 + prefix
  delegation, per-VLAN IPv6 and RA), per-VLAN static IPv4 and packet steering;
  `network.mode: ap` bridges the uplink into `br-lan` for a pure access point.
- **system** — hostname, timezone, NTP sync, key-only dropbear, LuCI theme.
- **packages** — apk mirror, AdGuard Home, openNDS, Attended Sysupgrade, SQM
  (cake) and an arbitrary extra-package list (`openwrt_extra_packages`). The
  dnsmasq/wpad variant is the operator's ImageBuilder choice (the wireless
  role probes capabilities instead of requiring one).
- **wireless** — regulatory domain, per-band txpower, multi-SSID APs with client
  isolation and optional 802.11r/k/v roaming.
- **usteer** — optional 802.11k/v/BTM client and band steering; requires
  `wireless.enable` and a full wpad.
- **dhcp** — per-zone dnsmasq, per-zone DHCP and cross-zone name resolution.
- **firewall** — hardened defaults, per-zone policies, a forwarding matrix and
  explicit WAN/KID/GUEST/PROD/DEV/IOT rules (permissive LAN-only in AP mode).
- **mdns_repeater** — installs `mdns-repeater` and repeats mDNS between 2–5
  selected enabled VLANs.
- **traffic** — local `nlbwmon` + `vnstat2` accounting with their LuCI pages;
  each sub-slice has its own enable toggle.
- **external_proxy** — policy-routes selected VLANs through an external proxy
  gateway with a failover watcher, DNS fallback and optional ntfy alerts.
- **adguardhome / honk / opennds** — opt-in services. `adguardhome` installs its
  package and converges `/etc/adguardhome/adguardhome.yaml` from
  `inventory/host_vars/<host>/.config/adguardhome/AdGuardHome.yaml` on every run
  (device-side edits are overwritten), merging local-zone upstream routes
  derived from `dhcp.dnsmasq.*`; `honk` deploys the split per-host
  configuration from `inventory/host_vars/<host>/.config/honk/*.dae` on every
  run (managed, `config.dae` is the include manifest); `opennds` injects/commits
  its config. The hidden `.config/<application>/` layout keeps Ansible from
  loading these application files as inventory variables. `honk` (with the
  embedded Doona UI) comes from the signed daeuniverse apk feed and needs
  OpenWrt 25.12+ and Linux 6.12+.
- **monitoring** — `prometheus-node-exporter-lua` (the collector the OpenWrt feed
  ships; a Go node_exporter is not packaged) with its listen interface/port
  pinned via UCI, the configured `monitoring.collectors`, optional remote syslog
  forwarding (`monitoring.system.log_ip`/`log_proto`, port 5514) and optional
  Snort3 engine metrics (`snort3.metrics` via `engine-metrics.py`). The slice
  uses the OpenWrt 25.x `apk` package manager.
- **snort3** — opt-in passive IDS slice. It installs the engine, converges a
  per-host `snort.lua`, refreshes the selected rule set, validates with
  `snort -T` and enables the service; it does not wire inline IPS/NFQUEUE.
  Alerts can leave the RAM-backed log through the shared Fluent Bit forwarder
  (`snort3.forward`), and the slice publishes engine metrics through the node
  exporter.

## Requirements

- **mise** or **asdf** to install the pinned control-node toolchain from
  `.tool-versions` (Python + ansible-core):

  ```sh
  mise install     # or: asdf install
  ```

- Each device reachable over **Ethernet** (the preflight refuses a Wi-Fi session),
  with at least two Ethernet ports and DSA (or plain-NIC) switching.
- **OpenWrt 25.x with `apk`** and enough free overlay space for the Python
  runtime (about 10 MiB). The `bootstrap` role installs `python3-light` plus the
  codec, decimal, logging, email, urllib, openssl and multiprocessing modules on
  first use and records what it added for rollback.
- `make install` installs the rest on the control node: the pinned Ansible
  collections, `sshpass` (root-password logins) and the pinned Keychain 3 agent
  (permissions fallback). It fails loudly when a required dependency cannot be
  installed. `openssl` (auto-generates vault secrets) comes from the OS package
  manager.

## Quick Start

Run `make help` for the public target list. A minimal first deployment:

```sh
make install                     # pinned toolchain, collections, sshpass, Keychain

make prep HOST=<host> IP=<ip>    # scaffold host_vars/<host>/ (encrypted vault, .config)
                                 # and write the inventory entry

# Fill in host_vars/<host>/main.yml, then set vault_user_root_pam_password
# and (for PPPoE) vault_pppoe_username / vault_pppoe_password:
make edit HOST=<host>

make dry-run HOST=<host>         # optional --check --diff preview
make deploy                      # configure the device(s)
make deploy HOST=<host>          # ...or a single device
```

`make prep` creates `inventory/hosts.yml` from the example when absent and keeps
existing files; `FORCE=1` overwrites a differing inventory entry. The vault
password file lives outside the repo and is created on first use.

Devices marked `is_test_host: true` are skipped by `make deploy`/`dry-run`
unless named explicitly with `HOST=<host>`.
`HOST` may be omitted on `prep`, `edit` and `print` when the inventory holds
exactly one device; an explicit `HOST` always wins, and a multi-host inventory
without `HOST` fails instead of guessing. `make view` shows every inventory
host's vault when `HOST` is omitted, or only the named host(s).

Wi-Fi keys are generated on the first run and printed once; they are then stored
in the encrypted vault and are not rotated implicitly. Set them in the vault
beforehand to choose your own values, or rotate policy-eligible keys explicitly
with `make rotate [SECRET...] HOST=<host>`.

## Multiple devices

One inventory can manage a main router, a bypass router and pure APs. Shared
settings live in each device's `inventory/host_vars/<host>/main.yml` (see
[docs/device-roles.md](docs/device-roles.md)):

| Setting | Main router | Bypass router | Pure AP |
| --- | --- | --- | --- |
| `network.mode` | `router` | `router` | `ap` |
| `network.interface.wan.proto` | `pppoe` | `dhcp` (or `static`) | forced `none` |
| `network.interface` | `192.168.x.1` | own subnets | `192.168.x.2` (same VLANs) |
| `network.ipv6.enable` | `true` | `false` | `false` |
| `dhcp.enable` | `true` | `false` | `false` |
| `firewall.enable` | `true` | `true` | `true` (permissive, LAN-only) |
| Router-only extras | SQM/AdGuard | as needed | all off |

Every slice has an enable toggle, overridable per host (see
[docs/device-roles.md](docs/device-roles.md)). Ready templates:
`inventory/host_vars/example/`.

For seamless roaming an AP must carry the **same** Wi-Fi keys as the main router:
copy them into the AP's own vault before the first run (auto-generated keys are
per-host).

## Secrets

Per-host application files live under
`host_vars/<host>/.config/<application>/` (for example
`.config/adguardhome/`, `.config/honk/`).

Every device keeps its secrets in its own encrypted vault
(`host_vars/<host>/vault.yml`); there is no shared group vault. Keys are
`vault_`-prefixed, and each consuming role exposes de-prefixed names to its task
files through its own `roles/<name>/vars/main.yml` bridge (e.g. `wifi_*_key` in
`roles/wireless`, `pppoe_password` in `roles/network`). The shared `roles/helpers`
role generates missing secrets with `openssl` on the control node and never
rotates existing values implicitly. `make rotate` follows `rotate_policy.yml`:
project-generated `vault_wifi_key`, `vault_opennds_faskey` and
`vault_honk_ui_secret` may be deleted/redeployed; operator-supplied keys are
`rotate: never` and refused. The vault password lives outside the repo at
`~/.config/projects/openwrt-iac/ansible_vault_password` (created by
`make prep`). See `AGENTS.md` for the full contract.

## SSH access

The connection probe tries the host's configured `users.root.ssh.private_key` first,
then a `root` SSH-agent/default key, then the `root` password
(`vault_user_root_pam_password`); `hosts.yml` never sets a connection user. A usable key
path needs no agent manager; a passphrase-protected key is loaded with
`make ssh-agent-load` (pinned **Keychain 3**, wired into `~/.bashrc` by
`make install`), which is also the escape hatch when the key's permissions
cannot be fixed (e.g. the WSL `/mnt/c` mount, mode 0777).
See [docs/control-node.md](docs/control-node.md).

SSH host keys are verified. The first connection to a device trusts its key and
records it in `~/.ssh/known_hosts`; a key that changes afterwards is rejected.
`make deploy` and `make dry-run` refresh the trusted entry first, or run `make
hostkeys` alone; it prints the scanned fingerprints and refuses a changed
key until `FORCE=1` is passed, so verify them before overriding.

## Firmware vs Ansible

Bake into the image only a first-boot management IP/interface, the packages the
operator chose and LuCI. The management credential is not baked: set the root
password once via LuCI/console, then put the same value in
`vault_user_root_pam_password` if Ansible should fall back to password auth.
The `system` slice installs the root SSH public key when
`users.root.ssh.public_key` is set, or accepts an already-installed key named by
`users.root.ssh.private_key`; it sets the root password from
`vault_user_root_pam_password` only when the device has none (empty, locked or
`*` hash in `/etc/shadow`) and no root key path is configured. An existing root
password is left untouched. `users.root` itself is optional (`users: {}`).
Everything else
— PPPoE, VLANs, hostname/timezone, IPv6, firewall, wireless, DHCP/DNS, AdGuard
Home, honk, openNDS and extra packages — is owned by the slice roles. See
[docs/firmware.md](docs/firmware.md).

## Makefile Targets

`make help` lists the public targets below; internal and maintenance targets
are hidden from it and documented in `AGENTS.md` / the runbooks.

| Target | Purpose |
| --- | --- |
| `make install` | Install the pinned toolchain, prerequisites and collections |
| `make prep` | Scaffold `host_vars/<HOST>` from `example/` and its inventory entry (`IP=`); `HOST` is implied when the inventory holds one device; creates the vault password on first use |
| `make edit` / `make view` | Edit / view a per-host vault (`view` shows all inventory hosts when `HOST=` is omitted; `edit` implies the host when the inventory holds one device) |
| `make rotate [SECRET...]` | Rotate policy-eligible vault secrets (`rotate_policy.yml`), backing up the vault first; `HOST=<name>` required for multi-host inventories |
| `make set <VAULT>... HOST=<name>` | Replace vault secrets from a hidden prompt, back up and atomically write the vault, then deploy; keys declared `set: manual` (including persistent state) are refused |
| `make deploy` | Configure the device(s); `HOST=<name>`, `TAGS=<tags>` |
| `make dry-run` | `--check --diff` preview (templates and modules; bootstrap/package installs/Python service helpers are skipped) |
| `make print` | Print the resolved host vars (vault decrypted); `HOST=` if not single-host |
| `make help` | Show the public target list |

## Validation

Validation is the internal `make lint` (playbook syntax check + `ansible-lint`
in the production profile + `yamllint`) and the internal `make test` (the helper
unit suite), plus `sh -n roles/*/files/*.sh` and `python3 -m py_compile
library/*.py roles/*/files/*.py`; both make targets are hidden from `make help`
and run in CI. CI (`.github/workflows/ci.yml`) installs the same
`.tool-versions` with `jdx/mise-action` and runs the same checks plus
`make verify-keychain-pin`, against the vault-free `ci/` inventory, so local and
CI share one toolchain and never touch a real device.

## Layout

```
.
├── .tool-versions / mise.toml / keychain.pin   # pinned toolchain + Keychain
├── ansible.cfg / .ansible-lint / .yamllint / requirements.yml
├── .github/workflows/{ci,release-please}.yml   # lint on a vault-free inventory; releases
├── ci/                                         # CI-only config (no vault, no device)
├── docs/                                       # topic guides (indexed from AGENTS.md)
├── inventory/
│   ├── hosts.yml.example                       # device(s) (real hosts.yml is gitignored)
│   └── host_vars/example/                      # the per-device template (every knob)
├── playbooks/openwrt.yml                       # imports the probe, then the slice roles
├── playbooks/{connectivity_probe,ssh_agent_load}.yml
├── playbooks/{python_bootstrap,python_remove}.yml  # runtime rollback pair
├── roles/
│   ├── bootstrap/                              # Python runtime bootstrap + rollback marker
│   ├── helpers/                                # shared vault/secret + control-node helpers
│   ├── secrets/                                # per-host vault provisioning
│   ├── network/                                # slice: preflight, VLAN bridge, WAN, IPv4/IPv6
│   ├── system/                                 # slice: hostname, timezone, SSH, LuCI
│   ├── packages/                               # slice: apk mirror, packages, SQM
│   ├── wireless/                               # slice: radios, SSIDs, roaming
│   ├── dhcp/                                   # slice: per-zone dnsmasq
│   ├── firewall/                               # slice: zones, forwarding, rules
│   ├── adguardhome/                            # slice: AdGuard Home
│   ├── external_proxy/                         # slice: external proxy policy routing + failover
│   ├── fluent_bit/                             # slice: IDS log forwarder
│   ├── honk/                                   # slice: honk install + geo data
│   ├── mdns_repeater/                          # slice: mDNS repeater
│   ├── opennds/                                # slice: captive portal
│   ├── snort3/                                 # slice: passive IDS
│   ├── teardown/                               # teardown for disabled slices
│   ├── traffic/                                # slice: nlbwmon + vnstat2 accounting
│   ├── usteer/                                 # slice: 802.11k/v/BTM client steering
│   └── monitoring/                             # slice: node-exporter-lua
│       ├── defaults/main.yml                   # operator-knob fallbacks
│       ├── vars/main.yml                       # secret bridge + role constants (where needed)
│       ├── tasks/main.yml                      # the slice's tasks
│       ├── templates/                          # rendered UCI config (where needed)
│       └── files/*.py, *.sh                     # target-side Python + runtime shell helpers
├── library/openwrt_uci.py                      # idempotent UCI option module
└── scripts/                                    # ssh-agent runner + host scaffolding
```

## Releases

Release-please derives the next version from Conventional Commits on `main`
(`release-please-config.json`, `.release-please-manifest.json`, `VERSION`); tags
are `vX.Y.Z`. The release PR (version + `CHANGELOG.md`) is opened/updated
automatically and merged by a human once the required `ci` checks pass. `VERSION`,
the manifest and `CHANGELOG.md` are owned by release-please.

## Management path

The `network` slice applies `network.interface.lan.ipaddr` and does **not** follow a
changed LAN management IP: the run fails with an actionable message, you set
`ansible_host` in the gitignored `inventory/hosts.yml` and re-run (`make
hostkeys` then trusts the new address). The roles never edit the inventory.
`system` refuses to disable password auth unless `users.root.ssh.public_key` or `users.root.ssh.private_key` is set.
