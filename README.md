# openwrt-iac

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
  explicit WAN/KIDS/GUESTS/PROD/DEV/IOT rules (permissive LAN-only in AP mode).

OpenWrt images ship no Python, so the role talks to the device with
`ansible.builtin.script` / `ansible.builtin.raw` only (see `AGENTS.md`).

## Requirements

- A version manager (**mise** or **asdf**) to install the pinned control-node
  toolchain declared in `.tool-versions` (Python + Ansible core):

  ```sh
  mise install     # or: asdf install
  ```

- `sshpass` (only for root-password logins) is auto-installed by
  `make check-deps` (passwordless `sudo apt-get`, else rootless into
  `~/.local/bin`). `openssl` (auto-generates the vault secrets) comes from the
  OS package manager.
- `ansible-lint` + `yamllint` (optional; `make ans-lint` warns and skips them
  when absent), e.g. `pipx install ansible-lint yamllint`.
- Each OpenWrt device reachable over **Ethernet** (the preflight refuses a Wi-Fi
  session) with at least two Ethernet ports and DSA (or plain-NIC) switching.

## Quick start

```sh
# 0. Install the pinned control-node toolchain (mise or asdf).
mise install

# 1. Generate the vault password (outside the repo; idempotent).
make ans-vault-init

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
make ans-vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml

# 4. Configure the device(s).
make ans-openwrt

# 5. (Optional) target a single device.
make ans-openwrt ANS_LIMIT=openwrt-bypass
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
public key) that `make ssh-agent-load` loads into the agent.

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
├── .github/workflows/ci.yml              # lint/syntax on a vault-free inventory
├── ci/{ansible-ci.cfg,inventory.yml}     # CI-only config (no vault, no device)
├── inventory/
│   ├── hosts.yml.example                 # device(s) (real hosts.yml is gitignored)
│   ├── group_vars/openwrt/vars.yml.example
│   ├── host_vars/example/                # main-router overrides
│   ├── host_vars/example-bypass/         # bypass-router overrides
│   └── host_vars/example-ap/             # pure-AP overrides
├── playbooks/openwrt.yml                 # connection probe + role
├── playbooks/ssh-agent-load.yml          # load host root keys (stdin fallback)
└── roles/openwrt/
    ├── defaults/main.yml                 # fallbacks for the operator knobs
    ├── vars/main.yml                     # vault_* -> de-prefixed secret bridge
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
`make ans-vault-init`).

## SSH agent & Keychain

The connection probe tries the `root` password first, then a `root` SSH-agent
key (no `-i` key path, so Ansible uses `SSH_AUTH_SOCK`).

- **Normal case** (the private key's permissions can be fixed): no agent manager
  is required. Load the key into any running agent with `ssh-add`, or just use
  the root password.
- **WSL `/mnt/c` or other unfixable permissions (mode 0777)**: use the pinned
  Keychain 3 as the long-running agent. `make agent-setup` wires it into
  `~/.bashrc` (idempotent); `make ssh-agent-load` starts/reuses the agent and
  loads each host's explicitly configured `vault_root_ssh_privkey_file`;
  `make check-ssh-agent` verifies identities are loaded.

Key loading lives in `playbooks/ssh-agent-load.yml`: it first tries
`ssh-add <key>` and, when OpenSSH rejects the file mode, falls back to
`ssh-add - < <key>` (stdin), which skips the permission check. Keychain itself
cannot bypass that check, which is why the loader is a playbook.
`make ans-openwrt` runs `ssh-agent-load` first and re-evaluates the agent in the
same shell, so Ansible and its localhost tasks inherit `SSH_AUTH_SOCK`.

## CI

`.github/workflows/ci.yml` runs on GitHub with no secrets and never touches a
real device: it installs the same `.tool-versions` toolchain
(`jdx/mise-action`), installs the pinned collections, then runs `sh -n`,
`make ans-syntax`, `make ans-lint` and `make verify-keychain-pin` against the
vault-free `ci/` inventory. Local and CI therefore use identical tool versions.

## Make targets

| Target | Purpose |
| --- | --- |
| `make ans-vault-init` | Generate the vault password (idempotent) |
| `make check-deps` | Verify prerequisites; auto-installs sshpass |
| `make ans-deps-tools` | Install the pinned toolchain (mise/asdf) |
| `make ans-vault-edit` | Edit the project vault (`FILE=` to override) |
| `make ans-vault-view` | View the project vault (read-only) |
| `make agent-setup` | Wire the Keychain agent into `~/.bashrc` (idempotent) |
| `make ssh-agent-load` | Load the host root keys into the Keychain agent |
| `make check-ssh-agent` | Ensure the agent has identities loaded |
| `make verify-keychain-pin` | Verify the pinned Keychain asset SHA256 |
| `make ans-syntax` | Ansible syntax check |
| `make ans-lint` | Syntax check + ansible-lint + yamllint |
| `make ans-openwrt` | Configure the device(s); `ANS_LIMIT=<host>` targets one |
| `make deploy-all` | Alias for `make ans-openwrt` |
| `make clean` | Remove caches/collections |
