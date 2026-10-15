# openwrt-iac

Infrastructure-as-Code for one or more OpenWrt devices (a main router, a bypass
router and/or a pure AP) managed from a single inventory. Ansible converges each
device to declarative config; stock OpenWrt ships no Python, so the role talks to
the device with `ansible.builtin.script` / `ansible.builtin.raw` only.

## What it configures

Each concern is a slice with its own enable toggle and `--tags` value:

- **network** — VLAN-aware `br-lan` bridge, 802.1Q VLANs, a parameterized WAN
  (`pppoe`/`dhcp`/`static`/`none`), a global IPv6 switch (WAN6 DHCPv6 + prefix
  delegation, per-VLAN IPv6 and RA), per-VLAN static IPv4 and packet steering;
  `network_mode: ap` bridges the uplink into `br-lan` for a pure access point.
- **system** — hostname, timezone, NTP sync, key-only dropbear, LuCI theme.
- **packages** — apk mirror, AdGuard Home, openNDS, Attended Sysupgrade, SQM
  (cake) and an arbitrary extra-package list (`openwrt_extra_packages`). The
  dnsmasq/wpad variant is the operator's ImageBuilder choice (the role probes
  capabilities instead of requiring one).
- **wireless** — regulatory domain, per-band txpower, multi-SSID APs with client
  isolation and optional 802.11r/k/v roaming.
- **dhcp** — per-zone dnsmasq, per-zone DHCP and cross-zone name resolution.
- **firewall** — hardened defaults, per-zone policies, a forwarding matrix and
  explicit WAN/KID/GUEST/PROD/DEV/IOT rules (permissive LAN-only in AP mode).
- **adguardhome / daede / opennds** — opt-in services, each installing its
  package and injecting/committing its config.

## Requirements

- **mise** or **asdf** to install the pinned control-node toolchain from
  `.tool-versions` (Python + ansible-core):

  ```sh
  mise install     # or: asdf install
  ```

- Each device reachable over **Ethernet** (the preflight refuses a Wi-Fi session),
  with at least two Ethernet ports and DSA (or plain-NIC) switching.
- `make install` installs the rest: the pinned Ansible collections, `sshpass`
  (root-password logins) and the pinned Keychain 3 agent (permissions fallback).
  It fails loudly when a required dependency cannot be installed. `openssl`
  (auto-generates vault secrets) comes from the OS package manager.

## Quick start

```sh
mise install                     # pinned toolchain

make vault-init                  # vault password, kept outside the repo

cp inventory/hosts.yml.example inventory/hosts.yml
cp inventory/group_vars/openwrt/vars.yml.example \
   inventory/group_vars/openwrt/vars.yml
cp inventory/host_vars/example-main/vault.yml.example \
   inventory/host_vars/<host>/vault.yml

# Fill in hosts.yml and vars.yml, then set vault_root_password and (for PPPoE)
# vault_pppoe_username / vault_pppoe_password:
make vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml

make deploy                      # configure the device(s)
make deploy ANS_LIMIT=<host>     # ...or a single device
```

`make host-init ROLE=main|ap HOST=<host> HOST_IP=<ip>` scaffolds
`host_vars/<host>/` from a template and registers the host, as an alternative to
copying the examples by hand.

Wi-Fi keys are generated on the first run and printed once; they are then stored
in the encrypted vault and never rotated. Set them in the vault beforehand to
choose your own values.

## Multiple devices

One inventory can manage a main router, a bypass router and pure APs. Shared
settings live in `inventory/group_vars/openwrt/vars.yml`; only per-device
differences go in `inventory/host_vars/<host>/main.yml`:

| Setting | Main router | Bypass router | Pure AP |
| --- | --- | --- | --- |
| `network_mode` | `router` | `router` | `ap` |
| `network_wan_proto` | `pppoe` | `dhcp` (or `static`) | forced `none` |
| `network_vlans` | `192.168.x.1` | own subnets | `192.168.x.2` (same VLANs) |
| `network_ipv6_enabled` | `true` | `false` | `false` |
| `dhcp_enabled` | `true` | `false` | `false` |
| `firewall_enabled` | `true` | `true` | `true` (permissive, LAN-only) |
| Router-only extras | SQM/AdGuard | as needed | all off |

Every slice has an enable toggle (`network_enabled`, `system_enabled`,
`packages_enabled`, `wireless_enabled`, `dhcp_enabled`, `firewall_enabled`,
`adguardhome_enabled`, `daede_enabled`, `opennds_enabled`) overridable per host.
Ready templates: `inventory/host_vars/example-main/` and `example-ap/`.

For seamless roaming an AP must carry the **same** Wi-Fi keys as the main router:
copy them into the AP's own vault before the first run (auto-generated keys are
per-host).

## Secrets

Every device keeps its secrets in its own encrypted vault
(`host_vars/<host>/vault.yml`); there is no shared group vault. Keys are
`vault_`-prefixed, and the role exposes de-prefixed names to task files through
the single bridge in `roles/openwrt/vars/main.yml`. The shared `roles/helpers`
role generates missing secrets with `openssl` on the control node, merges them
into the encrypted vault and loads them into the run; existing values are never
rotated. A secret is generated only when its consumer is active: a VLAN's Wi-Fi
key only when that VLAN is enabled, and `vault_opennds_faskey` only when openNDS
is enabled.

The vault password lives outside the repo at
`~/.config/projects/openwrt-iac/ansible_vault_password` (created by
`make vault-init`).

## SSH access

The connection probe tries a `root` SSH-agent key first, then the `root` password
(`vault_root_password`); `hosts.yml` never sets a connection user. In the normal
case no agent manager is required — load your key with `ssh-add`, or just use the
root password.

When the private key's permissions cannot be fixed (e.g. the WSL `/mnt/c` mount,
mode 0777), `make install` wires the pinned **Keychain 3** into your shell as a
long-running agent, and `make ssh-agent-load` loads each host's configured
`vault_root_ssh_privkey_file` (set explicitly; never derived from the public key).
Every SSH-consuming target runs through `scripts/run-with-ssh-agent.sh`, which
prepares the agent only when it is needed and retries once on a refused key.

## Firmware vs Ansible

Bake into the image only what is needed to reach and authenticate the device:

1. **A management IP/interface that is up on first boot** (a static address on
   `lan`).
2. **The packages the operator chose** (e.g. `luci`, a `dnsmasq`/`wpad` variant).
3. **LuCI** (assumed present; add `luci` to `openwrt_extra_packages` if not).

The management credential is not baked: `vault_root_password` (set once via
LuCI/console) and/or `vault_root_ssh_pubkey_file` are installed by the `system`
slice. Everything else — PPPoE, VLANs, hostname/timezone, IPv6, firewall,
wireless, DHCP/DNS, AdGuard Home, daede, openNDS and extra packages — is owned by
this role. Baked values are static and survive `sysupgrade` with "keep
configuration"; ASU/`owut` upgrades preserve `/etc/config` and the overlay.

## Validation & Make targets

`make help` lists the public targets; internal helpers are hidden from it.

| Target | Purpose |
| --- | --- |
| `make install` | Install the pinned toolchain, prerequisites and collections |
| `make deploy` | Configure the device(s); `ANS_LIMIT=<host>`, `ANS_EXTRA=<vars>`, `HOST_KEY=1` |
| `make dry-run` | `--check --diff` preview (coarse: `raw`/`script` tasks are skipped) |
| `make vault-init` | Generate the vault password (idempotent) |
| `make vault-edit` / `make vault-view` | Edit / view a per-host vault (`HOST=` or `VAULT_FILE=`) |
| `make host-init` | Scaffold `host_vars/<HOST>` and its inventory entry (`ROLE=`, `HOST_IP=`) |
| `make print` | Print the resolved host vars (vault decrypted); `HOST=` if not single-host |

Validation is the internal `make lint` (playbook syntax check + `ansible-lint`
in the production profile + `yamllint`) and `sh -n roles/openwrt/files/*.sh`. CI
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
├── inventory/
│   ├── hosts.yml.example                       # device(s) (real hosts.yml is gitignored)
│   ├── group_vars/openwrt/vars.yml.example     # shared operator knobs
│   └── host_vars/example-{main,ap}/            # main-router / pure-AP overrides
├── playbooks/openwrt.yml                       # imports the probe, then the role
├── playbooks/{connectivity_probe,ssh_agent_load,host_keys}.yml
├── roles/
│   ├── helpers/                                # shared vault/secret + control-node helpers
│   └── openwrt/                                # the device role
│       ├── defaults/main.yml                   # operator-knob fallbacks
│       ├── vars/main.yml                       # secret bridge + role constants
│       ├── tasks/*.yml                         # one file per slice
│       ├── templates/                          # AdGuardHome.yaml, openNDS FAS
│       └── files/*.sh                          # target-side scripts (run via `script`)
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
zones) and `system` can disable SSH password auth, so each can lock you out. An
initial run is disruptive by design; for test devices keep `network_enabled`,
`dhcp_enabled` and `firewall_enabled` off until you have physical or console
access.
