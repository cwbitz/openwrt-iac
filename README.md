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
- **dhcp** — per-zone dnsmasq, per-zone DHCP and cross-zone name resolution.
- **firewall** — hardened defaults, per-zone policies, a forwarding matrix and
  explicit WAN/KID/GUEST/PROD/DEV/IOT rules (permissive LAN-only in AP mode).
- **adguardhome / honk / opennds** — opt-in services. `adguardhome` installs its
  package and seeds a per-host configuration once
  (`inventory/host_vars/<host>/.config/adguardhome/AdGuardHome.yaml`), leaving
  the device file to the operator afterwards; `honk` deploys the split per-host
  configuration from `inventory/host_vars/<host>/.config/honk/*.dae` on every
  run (managed, `config.dae` is the include manifest); `opennds` injects/commits
  its config. The hidden `.config/<application>/` layout keeps Ansible from
  loading these application files as inventory variables. `honk` (with the
  embedded Doona UI) comes from the signed daeuniverse apk feed and needs
  OpenWrt 25.12+ and Linux 6.12+.
- **monitoring** — `prometheus-node-exporter-lua` (the collector the OpenWrt feed
  ships; a Go node_exporter is not packaged) with its single listen address pinned
  to the LAN interface via UCI, for the central Prometheus. The slice uses the
  OpenWrt 25.x `apk` package manager.
- **snort3 / suricata** — opt-in passive IDS slices. `snort3` installs its
  package and seeds a per-host `snort.lua`; `suricata` requires the
  [gromfeeds](https://github.com/Grommish/gromfeeds) Suricata 8 package built
  into the firmware — the feed is a source feed, not an apk repository, so it
  cannot be added with `apk` (see [docs/firmware.md](docs/firmware.md)). It
  converges a per-host `suricata.yaml`, refreshes the selected Emerging Threats
  tier, can ship EVE off the RAM-backed log (`suricata.forward`) and keep a
  forensic packet ring (`suricata.pcap`). Both validate the engine
  configuration and enable their service; neither wires inline IPS/NFQUEUE, and
  the knob validation gate rejects both being enabled on one device.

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

## Quick start

```sh
mise install                     # pinned toolchain

make prep                  # vault password, kept outside the repo

cp inventory/hosts.yml.example inventory/hosts.yml
cp -r inventory/host_vars/example \
   inventory/host_vars/<host>

# Fill in hosts.yml and host_vars/<host>/main.yml, then set vault_root_password
# and (for PPPoE) vault_pppoe_username / vault_pppoe_password:
make edit HOST=<host>

make deploy                      # configure the device(s)
make deploy HOST=<host>          # ...or a single device
```

`make prep HOST=<host> IP=<ip>` scaffolds `host_vars/<host>/` from
the example and registers the host, as an alternative to copying it by hand.

Devices marked `is_test_host: true` are skipped by `make deploy`/`dry-run`
unless named explicitly with `HOST=<host>`.
`HOST` may be omitted on `prep`, `edit`, `view` and `print` when the inventory
holds exactly one device; an explicit `HOST` always wins, and a multi-host
inventory without `HOST` fails instead of guessing.

Wi-Fi keys are generated on the first run and printed once; they are then stored
in the encrypted vault and never rotated. Set them in the vault beforehand to
choose your own values.

## Multiple devices

One inventory can manage a main router, a bypass router and pure APs. Shared
settings live in each device's `inventory/host_vars/<host>/main.yml` (see
[docs/device-roles.md](docs/device-roles.md)):

| Setting | Main router | Bypass router | Pure AP |
| --- | --- | --- | --- |
| `network.mode` | `router` | `router` | `ap` |
| `network.interfaces.wan.proto` | `pppoe` | `dhcp` (or `static`) | forced `none` |
| `network.interfaces` | `192.168.x.1` | own subnets | `192.168.x.2` (same VLANs) |
| `network.ipv6.enabled` | `true` | `false` | `false` |
| `dhcp.enabled` | `true` | `false` | `false` |
| `firewall.enabled` | `true` | `true` | `true` (permissive, LAN-only) |
| Router-only extras | SQM/AdGuard | as needed | all off |

Every slice has an enable toggle, overridable per host (see
[docs/device-roles.md](docs/device-roles.md)). Ready templates:
`inventory/host_vars/example/`.

For seamless roaming an AP must carry the **same** Wi-Fi keys as the main router:
copy them into the AP's own vault before the first run (auto-generated keys are
per-host).

## Secrets

Per-host application files live under `host_vars/<host>/.config/<application>/` (for example `.config/adguardhome/`, `.config/honk/`); move any older top-level `AdGuardHome.yaml` / `config.dae` into those subdirectories before deploying.

Every device keeps its secrets in its own encrypted vault
(`host_vars/<host>/vault.yml`); there is no shared group vault. Keys are
`vault_`-prefixed, and each consuming role exposes de-prefixed names to its task
files through its own `roles/<name>/vars/main.yml` bridge (e.g. `wifi_*_key` in
`roles/wireless`, `pppoe_password` in `roles/network`). The shared `roles/helpers`
role generates missing secrets with `openssl` on the control node and never
rotates existing values. The vault password lives outside the repo at
`~/.config/projects/openwrt-iac/ansible_vault_password` (created by
`make prep`). See `AGENTS.md` for the full contract.

## SSH access

The connection probe tries the host's configured `root_ssh_privkey_file` first,
then a `root` SSH-agent/default key, then the `root` password
(`vault_root_password`); `hosts.yml` never sets a connection user. A usable key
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
password once via LuCI/console, then put the same value in `vault_root_password`
if Ansible should fall back to password auth. The `system` slice installs only
the root SSH public key (`root_ssh_pubkey_file`); it never writes the root
password to the device. Everything else
— PPPoE, VLANs, hostname/timezone, IPv6, firewall, wireless, DHCP/DNS, AdGuard
Home, honk, openNDS and extra packages — is owned by the slice roles. See
[docs/firmware.md](docs/firmware.md).

## Validation & Make targets

`make help` lists the public targets; internal helpers are hidden from it.

| Target | Purpose |
| --- | --- |
| `make install` | Install the pinned toolchain, prerequisites and collections |
| `make deploy` | Configure the device(s); `HOST=<name>`, `TAGS=<tags>` |
| `make dry-run` | `--check --diff` preview (templates and modules; bootstrap/Python service helpers are skipped) |
| `make prep` | Scaffold `host_vars/<HOST>` from `example/` and its inventory entry (`IP=`); `HOST` is implied when the inventory holds one device; creates the vault password on first use |
| `make edit` / `make view` | Edit / view a per-host vault (`HOST=`, implied when the inventory holds one device) |
| `make hostkeys` | Trust/refresh every inventory host's SSH host key in `~/.ssh/known_hosts` |
| `make print` | Print the resolved host vars (vault decrypted); `HOST=` if not single-host |

Validation is the internal `make lint` (playbook syntax check + `ansible-lint`
in the production profile + `yamllint`) and the internal `make test` (the helper
unit suite), plus `sh -n roles/*/files/*.sh` and `python3 -m py_compile
library/*.py roles/*/files/*.py`. CI
(`.github/workflows/ci.yml`) installs the same `.tool-versions` with
`jdx/mise-action` and runs the same checks plus `make verify-keychain-pin`,
against the vault-free `ci/` inventory, so local and CI share one toolchain and
never touch a real device.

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
│   ├── honk/                                   # slice: honk install + geo data
│   ├── opennds/                                # slice: captive portal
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

## Dangerous slices

`network`, `dhcp` and `firewall` rebuild the management path (VLANs/IP, DNS/DHCP,
zones) and `system` can disable SSH password auth, so each can lock you out.
`system` refuses to disable password auth unless `root_ssh_pubkey_file` is set.
The `network` slice applies `network.interfaces.lan.ipv4` and does **not** follow a
changed LAN management IP: the run fails with an actionable message, you set
`ansible_host` in the gitignored `inventory/hosts.yml` and re-run (`make
hostkeys` then trusts the new address). The roles never edit the
inventory. An initial run is disruptive by design; the `network` slice always
runs, so for test devices keep `dhcp.enabled` and `firewall.enabled` off until
you have physical or console access.
