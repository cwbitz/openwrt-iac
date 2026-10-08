# openwrt-iac

[English](README.md) | [简体中文](README.zh-CN.md)

Infrastructure-as-Code for one or more OpenWrt devices (e.g. a main router, a
bypass router and a pure AP) from a single inventory. It is a direct Ansible
port of the original interactive provisioning shell script and configures:

- **network** — VLAN-aware `br-lan` bridge, 802.1Q VLANs, a parameterized WAN
  (`pppoe`/`dhcp`/`static`/`none`), a global IPv6 switch (WAN6 DHCPv6 + prefix
  delegation, per-VLAN IPv6 and RA), per-VLAN static IPv4 and packet steering;
  `network_mode: ap` bridges the uplink into `br-lan` for a pure access point;
- **system** — hostname, timezone, NTP sync, key-only dropbear, LuCI theme;
- **packages** — apk mirror, SQM (cake), AdGuard Home, daede (dae/daed eBPF
  proxy + LuCI app, installed via its upstream one-liner), openNDS (guest splash
  / captive portal), Attended Sysupgrade and an arbitrary extra-package list
  (`openwrt_extra_packages`); the dnsmasq/wpad variant is the operator's
  ImageBuilder choice (the role probes capabilities);
- **wireless** — regulatory domain, per-band txpower, multi-SSID APs with
  client isolation and optional 802.11r/k/v roaming (`wifi_roaming_enabled`
  master switch plus the per-VLAN `network_vlans[].roaming` flag);
- **dhcp/dns** — one dnsmasq instance per zone, per-zone DHCP, cross-zone name
  resolution, AdGuard Home as the upstream resolver;
- **firewall** — hardened defaults, per-zone policies, forwarding matrix and
  explicit WAN/KID/GUEST/PROD/DEV/IOT rules (permissive LAN-only in AP mode).

OpenWrt images ship no Python, so the role talks to the device with
`ansible.builtin.script` / `ansible.builtin.raw` only (see `AGENTS.md`).

## Requirements

- A version manager (**mise** or **asdf**) to install the pinned control-node
  toolchain declared in `.tool-versions` (Python + Ansible core):

  ```sh
  mise install     # or: asdf install
  ```

- `sshpass` (only for root-password logins) and the pinned Keychain 3 agent are
  installed by `make install` (`sshpass`: passwordless `sudo apt-get`, else
  rootless into `~/.local/bin`; Keychain: SHA256-verified into `~/.local/bin`);
  `make install` fails loudly when a required dependency cannot be installed.
  `openssl` (auto-generates the vault secrets) comes from the OS package
  manager.
- `ansible-lint` + `yamllint` are pinned in `.tool-versions` (mise's pipx
  backend) so local and CI match; `make lint` still warns and skips them when
  absent (with asdf, install them via `pipx install ansible-lint yamllint`).
- Each OpenWrt device reachable over **Ethernet** (the preflight refuses a Wi-Fi
  session) with at least two Ethernet ports and DSA (or plain-NIC) switching.

## Quick start

```sh
# 0. Install the pinned control-node toolchain (mise or asdf).
mise install

# 1. Generate the vault password (outside the repo; idempotent).
make vault-init

# 2. Create the local operator files from the committed examples.
cp inventory/hosts.yml.example inventory/hosts.yml
cp inventory/group_vars/openwrt/vars.yml.example \
   inventory/group_vars/openwrt/vars.yml
# Every device keeps its own vault (copy for each host you manage):
cp inventory/host_vars/example/vault.yml.example \
   inventory/host_vars/<host>/vault.yml

# 3. Fill in hosts.yml and the operator knobs in vars.yml, then edit the
#    per-host vault and set vault_root_password / vault_pppoe_username /
#    vault_pppoe_password.
make vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml

# 4. Configure the device(s).
make deploy

# 5. (Optional) target a single device.
make deploy ANS_LIMIT=openwrt-bypass
```

The Wi-Fi keys are generated automatically on the first run and printed once;
they are then stored in the encrypted vault and never rotated. Set them in the
vault beforehand to choose your own values.

## Firmware bootstrap vs Ansible

The custom firmware only needs to get the device reachable, authenticated and
running the packages that cannot be swapped at runtime. **Bake into the image:**

1. **A management IP/interface that is up on first boot** (e.g. `192.168.10.1/24`
   on `lan`) — required here because the LAN uses `192.168.0.0/16` rather than the
   stock `192.168.1.1`.
2. **The packages the operator chose** (e.g. `luci`, `dnsmasq-full`,
   `wpad-mbedtls`). The dnsmasq/wpad variant is an ImageBuilder/ASU decision; the
   role probes the capabilities it needs and warns when one is unavailable.
3. **LuCI** is assumed present (it ships with the ImageBuilder `base` set and the
   official images); add `luci` to `openwrt_extra_packages` if your image lacks it.

The management credential is **not** baked: provide `vault_root_password` (set once
via LuCI/console on stock OpenWrt) and/or `vault_root_ssh_pubkey_file`, which the
`system` slice installs; the connection probe uses them. `vault_root_ssh_privkey_file`
records the control-node private key path (set explicitly, never derived from the
public key) that the internal `make ssh-agent-load` loads into the agent
(`make deploy` invokes it automatically when needed).

Everything else belongs in this project: PPPoE, VLANs, hostname/timezone, IPv6,
firewall, wireless, DHCP/DNS, AdGuard Home, daede, openNDS and arbitrary extra
packages. The baked values are static and survive `sysupgrade` with "keep
configuration"; online upgrades via ASU/`owut` preserve `/etc/config` and the
overlay.

## Multiple devices (main + bypass + AP)

One inventory can hold several devices. Shared settings live in
`inventory/group_vars/openwrt/vars.yml`; only per-device differences go in
`inventory/host_vars/<host>/main.yml`:

| Setting | Main router | Bypass router | Pure AP |
| --- | --- | --- | --- |
| `network_mode` | `router` | `router` | `ap` |
| `network_wan_proto` | `pppoe` | `dhcp` (or `static`) | forced `none` |
| `network_vlans` | `192.168.x.1` | own subnets | `192.168.x.2` (same VLANs) |
| `network_ipv6_enabled` | `true` | `false` | `false` |
| `dhcp_enabled` | `true` | `false` | `false` |
| `firewall_enabled` | `true` | `true` | `true` (permissive, LAN-only) |
| Router-only extras | SQM/AdGuard | as needed | all off |

Each slice has an enable toggle (`network_enabled`, `system_enabled`,
`packages_enabled`, `wireless_enabled`, `dhcp_enabled`, `firewall_enabled`,
`adguardhome_enabled`, `daede_enabled`, `opennds_enabled`) that can be
overridden per host. Ready templates:
`inventory/host_vars/example/` (main), `inventory/host_vars/example-bypass/`
(bypass) and `inventory/host_vars/example-ap/` (pure AP). Auto-generated secrets
are always written to `host_vars/<host>/vault.yml` (there is no shared group
vault). For seamless roaming an AP must carry the SAME Wi-Fi keys as the main
router: copy those keys into the AP's own vault (or set them by hand before the
first run).

## Layout

```
.
├── .tool-versions                        # pinned toolchain (single source of truth)
├── mise.toml                             # mise tasks (never repeats tool versions)
├── keychain.pin                          # pinned Keychain 3 version + SHA256
├── ansible.cfg
├── .ansible-lint / .yamllint / requirements.yml / renovate.json
├── release-please-config.json / .release-please-manifest.json / VERSION
├── .github/workflows/{ci,release-please}.yml  # lint on a vault-free inventory; releases
├── ci/{ansible-ci.cfg,inventory.yml}     # CI-only config (no vault, no device)
├── inventory/
│   ├── hosts.yml.example                 # device(s) (real hosts.yml is gitignored)
│   ├── group_vars/openwrt/vars.yml.example
│   ├── host_vars/example/                # main-router overrides
│   ├── host_vars/example-bypass/         # bypass-router overrides
│   └── host_vars/example-ap/             # pure-AP overrides
├── playbooks/openwrt.yml                 # imports the probe, then the role
├── playbooks/connectivity_probe.yml      # per-host credential probe
├── playbooks/ssh_agent_load.yml          # load host root keys (stdin fallback)
└── roles/openwrt/
    ├── defaults/main.yml                 # fallbacks for the operator knobs
    ├── vars/main.yml                     # secret bridge + role-internal constants
    ├── tasks/{main,preflight,secrets,ensure_secrets,network,system,packages,wireless,dhcp,firewall,adguardhome,daede,opennds}.yml
    └── files/*.sh                        # target-side scripts (run via `script`)
```

## Secrets

Sensitive values live only in each device's encrypted vault
(`host_vars/<host>/vault.yml`), under `vault_`-prefixed keys. Task files
reference the de-prefixed name (e.g. `{{ pppoe_password }}`); the mapping is the
single `roles/openwrt/vars/main.yml` bridge. The `ensure_secrets` slice is
reused from `proxmox-iac`. The vault password stays outside the repo at
`~/.config/projects/openwrt-iac/ansible_vault_password` (created by
`make vault-init`).

## SSH agent & Keychain

The connection probe tries the `root` password first, then a `root` SSH-agent
key (no `-i` key path, so Ansible uses `SSH_AUTH_SOCK`).

- **Normal case** (the private key's permissions can be fixed): no agent manager
  is required. Load the key into any running agent with `ssh-add`, or just use
  the root password.
- **WSL `/mnt/c` or other unfixable permissions (mode 0777)**: use the pinned
  Keychain 3 as the long-running agent (`make install` ensures it into
  `~/.local/bin` and wires it into `~/.bashrc`, idempotent);
  the internal `make ssh-agent-load` starts/reuses the agent and loads each
  host's explicitly configured `vault_root_ssh_privkey_file`.

Keychain is only a fallback: every SSH-consuming target runs through the shared
`scripts/run-with-ssh-agent.sh`. Its internal `agent-fallback` prepares the agent
only when `agent-needed` finds a configured key whose permissions OpenSSH would
refuse (`agent-ensure` is the unconditional variant), then loads the keys, and
the runner retries once on a refused-key failure. Key loading lives in
`playbooks/ssh_agent_load.yml`: it first tries `ssh-add <key>` and, when OpenSSH
rejects the file mode, falls back to `ssh-add - < <key>` (stdin), which skips the
permission check. Keychain itself cannot bypass that check, which is why the
loader is a playbook. The agent is started in the same shell as the playbook, so
Ansible and its localhost tasks inherit `SSH_AUTH_SOCK`. `make deploy` is
therefore self-contained: shared runner (probe-gated agent prepare + retry) →
`playbooks/openwrt.yml`.

## CI

`.github/workflows/ci.yml` runs on GitHub with no secrets and never touches a
real device: it installs the same `.tool-versions` toolchain
(`jdx/mise-action`), installs the pinned collections, then runs `sh -n`, the
internal `make lint` and `make verify-keychain-pin` against the vault-free `ci/`
inventory. Local and CI therefore use identical tool versions.

## Versioning & releases

Releases are cut by release-please from Conventional Commits on `main`
(`.github/workflows/release-please.yml`, `release-please-config.json`,
`.release-please-manifest.json`, `VERSION`); tags are `vX.Y.Z`. The release PR
(version bump + `CHANGELOG.md`) is opened/updated automatically and merged by a
human once the required `ci` checks pass. `VERSION`, the manifest and
`CHANGELOG.md` are owned by release-please — only edit them to bootstrap.

## Make targets

| Target | Purpose |
| --- | --- |
| `make install` | Install the pinned toolchain, prerequisites and collections |
| `make deploy` | Configure the device(s); `ANS_LIMIT=<host>` targets one |
| `make vault-init` | Generate the vault password (idempotent) |
| `make vault-edit` | Edit a per-host vault (`HOST=` or `VAULT_FILE=`; auto if one host) |
| `make vault-view` | View a per-host vault, read-only (`HOST=` or `VAULT_FILE=`) |
| `make host-init` | Scaffold `host_vars/<HOST>` from a role template, vault encrypted |
| `make dry-run` | `--check --diff` preview (coarse: `raw`/`script` tasks are skipped) |
| `make print` | Print the resolved host vars (vault decrypted); `HOST=` if not single-host |

Internal helpers (`ensure-*`, `install-sshpass-local`, `keychain-fetch`,
`verify-keychain-pin`, `lint`, `agent-needed`, `agent-fallback`, `agent-ensure`,
`agent-check`, `agent-setup`, `ssh-agent-load`, `check-deps`,
`check-ansible-collections`) are not part of the public API and do not appear in
`make help`. `lint` (syntax check + `ansible-lint` + `yamllint`) is the internal
entry invoked by CI; developers can still run it. There is no `make clean`:
remove `.cache`, `collections` and `.ansible` yourself if needed.
