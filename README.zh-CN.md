# openwrt-iac

[English](README.md) | [简体中文](README.zh-CN.md)

面向一台或多台 OpenWrt 设备（例如主路由、旁路由和纯 AP）的 Infrastructure-as-Code，
通过单一 inventory 管理。它是原始交互式配置 shell 脚本的 Ansible 直接移植版，负责配置：

- **network** —— 支持 VLAN 的 `br-lan` 网桥、802.1Q VLAN、参数化 WAN
  （`pppoe`/`dhcp`/`static`/`none`）、全局 IPv6 开关（WAN6 DHCPv6 + 前缀委派、
  按 VLAN 的 IPv6 与 RA）、按 VLAN 的静态 IPv4 与数据包分流；
  `network_mode: ap` 会把上联口桥接进 `br-lan`，用于纯接入点；
- **system** —— 主机名、时区、NTP 同步、仅密钥登录的 dropbear、LuCI 主题；
- **packages** —— apk 镜像源、SQM（cake）、AdGuard Home、daede（dae/daed eBPF
  代理 + LuCI 应用，通过其上游一行命令安装）、openNDS（访客门户 / captive
  portal）、Attended Sysupgrade，以及任意额外软件包列表
  （`openwrt_extra_packages`）；dnsmasq/wpad 采用哪个变体由运维者通过
  ImageBuilder 决定（角色会探测实际能力）；
- **wireless** —— 管制域、按频段的发射功率、带客户端隔离的多 SSID AP，
  以及可选的 802.11r/k/v 漫游（`wifi_roaming_enabled` 主开关加上每个 VLAN 的
  `network_vlans[].roaming` 标志）；
- **dhcp/dns** —— 每个 zone 一个 dnsmasq 实例、按 zone 的 DHCP、跨 zone 名称
  解析、以 AdGuard Home 作为上游解析器；
- **firewall** —— 加固的默认策略、按 zone 的策略、转发矩阵，以及显式的
  WAN/KID/GUEST/PROD/DEV/IOT 规则（AP 模式下为仅 LAN 的宽松策略）。

OpenWrt 镜像不带 Python，因此本角色只通过 `ansible.builtin.script` /
`ansible.builtin.raw` 与设备交互（详见 `AGENTS.md`）。

## 环境要求

- 版本管理器（**mise** 或 **asdf**），用于安装 `.tool-versions` 中声明的固定
  控制端工具链（Python + Ansible core）：

  ```sh
  mise install     # 或：asdf install
  ```

- `sshpass`（仅 root 密码登录时需要）与固定的 Keychain 3 agent 均由
  `make install` 安装（`sshpass`：可免密 `sudo apt-get` 时直接安装，否则以非
  root 方式装到 `~/.local/bin`；Keychain：经 SHA256 校验后装到 `~/.local/bin`）；
  缺少任何必需依赖时 `make install` 会直接报错。
  `openssl`（用于自动生成 vault 密钥）来自操作系统包管理器。
- `ansible-lint` + `yamllint` 固定在 `.tool-versions`（mise 的 pipx 后端），
  本地与 CI 版本一致；缺失时 `make lint` 仍会告警并跳过（asdf 用户可
  `pipx install ansible-lint yamllint`）。
- 每台 OpenWrt 设备都可通过**以太网**访问（preflight 会拒绝 Wi-Fi 会话），
  且至少有两个以太网口和 DSA（或普通网卡）交换。

## 快速开始

```sh
# 0. 安装固定的控制端工具链（mise 或 asdf）。
mise install

# 1. 生成 vault 密码（位于仓库之外；幂等）。
make vault-init

# 2. 从已提交的示例创建本地运维文件。
cp inventory/hosts.yml.example inventory/hosts.yml
cp inventory/group_vars/openwrt/vars.yml.example \
   inventory/group_vars/openwrt/vars.yml
# 每台设备各自保留一份 vault（为每台要管理的主机复制一份）：
cp inventory/host_vars/example/vault.yml.example \
   inventory/host_vars/<host>/vault.yml

# 3. 填写 hosts.yml 与 vars.yml 中的运维开关，然后编辑每台主机的 vault，
#    设置 vault_root_password / vault_pppoe_username / vault_pppoe_password。
make vault-edit VAULT_FILE=inventory/host_vars/<host>/vault.yml

# 4. 配置设备。
make deploy

# 5. （可选）只针对单台设备。
make deploy ANS_LIMIT=openwrt-bypass
```

Wi-Fi 密钥会在首次运行时自动生成并打印一次；随后存入加密 vault，永不轮换。
若想使用自己的值，请提前写入 vault。

## 固件引导 vs Ansible

定制固件只需让设备可达、可认证，并带上无法在运行时替换的软件包。**应固化进镜像的内容：**

1. **首次启动即已启用的管理 IP/接口**（例如 `lan` 上的 `192.168.10.1/24`）——
   这里之所以必需，是因为 LAN 使用 `192.168.0.0/16` 而非默认的 `192.168.1.1`。
2. **运维者选定的软件包**（例如 `luci`、`dnsmasq-full`、
   `wpad-mbedtls`）。dnsmasq/wpad 变体由 ImageBuilder/ASU 决定；本角色会探测
   所需能力，并在不可用时给出告警。
3. 假定 **LuCI** 已存在（它随 ImageBuilder 的 `base` 集和官方镜像一起提供）；
   若你的镜像缺失，请把 `luci` 加入 `openwrt_extra_packages`。

管理凭据**不**固化进镜像：请提供 `vault_root_password`（在原生 OpenWrt 上通过
LuCI/控制台设置一次）和/或 `vault_root_ssh_pubkey_file`，由 `system` slice 安装；
连接探测会使用它们。`vault_root_ssh_privkey_file` 记录控制端的私钥路径（需显式
设置，绝不从公钥推导），内部的 `make ssh-agent-load` 会把它加载进 agent
（`make deploy` 在需要时会自动调用）。

其余一切都属于本项目：PPPoE、VLAN、主机名/时区、IPv6、防火墙、无线、DHCP/DNS、
AdGuard Home、daede、openNDS，以及任意额外软件包。固化进镜像的值是静态的，在
`sysupgrade` 选择 "keep configuration" 时会保留；通过 ASU/`owut` 的在线升级会保留
`/etc/config` 与 overlay。

## 多设备（主路由 + 旁路由 + AP）

一个 inventory 可以容纳多台设备。共享设置位于
`inventory/group_vars/openwrt/vars.yml`；仅把每台设备的差异放入
`inventory/host_vars/<host>/main.yml`：

| 设置 | 主路由 | 旁路由 | 纯 AP |
| --- | --- | --- | --- |
| `network_mode` | `router` | `router` | `ap` |
| `network_wan_proto` | `pppoe` | `dhcp`（或 `static`） | 强制为 `none` |
| `network_vlans` | `192.168.x.1` | 各自的子网 | `192.168.x.2`（相同 VLAN） |
| `network_ipv6_enabled` | `true` | `false` | `false` |
| `dhcp_enabled` | `true` | `false` | `false` |
| `firewall_enabled` | `true` | `true` | `true`（宽松，仅 LAN） |
| 仅路由器的额外项 | SQM/AdGuard | 按需 | 全部关闭 |

每个 slice 都有一个启用开关（`network_enabled`、`system_enabled`、
`packages_enabled`、`wireless_enabled`、`dhcp_enabled`、`firewall_enabled`、
`adguardhome_enabled`、`daede_enabled`、`opennds_enabled`），可按主机覆盖。
现成模板：
`inventory/host_vars/example/`（主路由）、`inventory/host_vars/example-bypass/`
（旁路由）和 `inventory/host_vars/example-ap/`（纯 AP）。自动生成的密钥始终写入
`host_vars/<host>/vault.yml`（没有共享的 group vault）。为实现无缝漫游，AP 必须
携带与主路由**相同**的 Wi-Fi 密钥：把这些密钥复制进 AP 自己的 vault（或在首次运行前
手动设置它们）。

## 目录结构

```
.
├── .tool-versions                        # 固定工具链（唯一事实来源）
├── mise.toml                             # mise 任务（不重复工具版本）
├── keychain.pin                          # 固定的 Keychain 3 版本 + SHA256
├── ansible.cfg
├── .ansible-lint / .yamllint / requirements.yml / renovate.json
├── release-please-config.json / .release-please-manifest.json / VERSION
├── .github/workflows/{ci,release-please}.yml  # 无 vault inventory 上做 lint；发布
├── ci/{ansible-ci.cfg,inventory.yml}     # 仅 CI 使用的配置（无 vault、无设备）
├── inventory/
│   ├── hosts.yml.example                 # 设备（真实的 hosts.yml 已 gitignore）
│   ├── group_vars/openwrt/vars.yml.example
│   ├── host_vars/example/                # 主路由覆盖项
│   ├── host_vars/example-bypass/         # 旁路由覆盖项
│   └── host_vars/example-ap/             # 纯 AP 覆盖项
├── playbooks/openwrt.yml                 # 导入连接探测，再应用角色
├── playbooks/connectivity_probe.yml      # 按主机的凭据探测
├── playbooks/ssh_agent_load.yml          # 加载各主机 root 密钥（stdin 回退）
└── roles/openwrt/
    ├── defaults/main.yml                 # 运维开关的回退默认值
    ├── vars/main.yml                     # vault_* -> 去前缀的密钥桥接
    ├── tasks/{main,preflight,secrets,ensure_secrets,network,system,packages,wireless,dhcp,firewall,adguardhome,daede,opennds}.yml
    └── files/*.sh                        # 目标端脚本（通过 `script` 运行）
```

## 密钥

敏感值只存放在每台设备的加密 vault（`host_vars/<host>/vault.yml`）中，键名以
`vault_` 为前缀。任务文件引用去前缀后的名称（例如 `{{ pppoe_password }}`）；映射
在唯一的 `roles/openwrt/vars/main.yml` 桥接中。`ensure_secrets` slice 复用自
`proxmox-iac`。vault 密码保存在仓库之外，位于
`~/.config/projects/openwrt-iac/ansible_vault_password`（由
`make vault-init` 创建）。

## SSH agent 与 Keychain

连接探测先尝试 `root` 密码，再尝试 `root` 的 SSH agent 密钥（不传 `-i` 密钥
路径，因此 Ansible 使用 `SSH_AUTH_SOCK`）。

- **常规情况**（私钥权限可修正）：无需任何 agent 管理器。用 `ssh-add` 把密钥加载
  进任意运行中的 agent，或直接使用 root 密码。
- **WSL `/mnt/c` 或其他无法修正的权限（mode 0777）**：使用固定的
  Keychain 3 作为常驻 agent（`make install` 会确保它装到 `~/.local/bin`，并把它
  写入 `~/.bashrc`，幂等）；
  内部的 `make ssh-agent-load` 启动/复用该 agent，并加载每台主机显式配置的
  `vault_root_ssh_privkey_file`。

Keychain 仅作兜底：所有走 SSH 的目标都经由共享脚本
`scripts/run-with-ssh-agent.sh` 执行。其内部的 `agent-fallback` 仅在
`agent-needed` 检测到某个已配置私钥的权限会被 OpenSSH 拒绝时才准备 agent
（`agent-ensure` 为无条件变体），随后加载密钥；runner 在私钥被拒时自动重试一次。
密钥加载逻辑位于 `playbooks/ssh_agent_load.yml`：它先尝试 `ssh-add <key>`，当
OpenSSH 因文件权限拒绝时，回退到 `ssh-add - < <key>`（stdin），从而跳过权限检查。
Keychain 本身无法绕过该检查，这正是加载器是一个 playbook 的原因。agent 在与
playbook 相同的 shell 中启动，使 Ansible 及其 localhost 任务继承
`SSH_AUTH_SOCK`。因此 `make deploy` 是自包含的：共享 runner（按需准备 agent +
重试）→ `playbooks/openwrt.yml`。

## CI

`.github/workflows/ci.yml` 在 GitHub 上运行，不使用任何密钥，也从不接触真实设备：
它安装相同的 `.tool-versions` 工具链
（`jdx/mise-action`），安装固定的 collections，然后针对无 vault 的 `ci/`
inventory 运行 `sh -n`、内部 `make lint` 和 `make verify-keychain-pin`。
因此本地与 CI 使用完全相同的工具版本。

## 版本与发布

版本由 release-please 依据 `main` 上的 Conventional Commits 自动发布
（`.github/workflows/release-please.yml`、`release-please-config.json`、
`.release-please-manifest.json`、`VERSION`），tag 形如 `vX.Y.Z`。发布 PR
（版本号 + `CHANGELOG.md`）会自动创建/更新，待必需的 `ci` 检查通过后由人工合并。
`VERSION`、manifest 与 `CHANGELOG.md` 归 release-please 所有——仅在引导时手动编辑。

## Make 目标

| 目标 | 用途 |
| --- | --- |
| `make install` | 安装固定工具链、前置条件与 collections |
| `make deploy` | 配置设备；`ANS_LIMIT=<host>` 只针对一台 |
| `make vault-init` | 生成 vault 密码（幂等） |
| `make vault-edit` | 编辑某台主机的 vault（`HOST=` 或 `VAULT_FILE=`；单主机自动） |
| `make vault-view` | 查看某台主机的 vault（只读；`HOST=` 或 `VAULT_FILE=`） |
| `make host-init` | 依据角色模板生成 `host_vars/<HOST>`，vault 直接加密 |
| `make dry-run` | `--check --diff` 预览（粗略：`raw`/`script` 任务会被跳过） |
| `make print` | 打印解析后的主机变量（vault 已解密）；非单主机时用 `HOST=` |

内部辅助目标（`ensure-*`、`install-sshpass-local`、`keychain-fetch`、
`verify-keychain-pin`、`lint`、`agent-needed`、`agent-fallback`、`agent-ensure`、
`agent-check`、`agent-setup`、`ssh-agent-load`、`check-deps`、
`check-ansible-collections`）不属于公开 API，也不会出现在 `make help` 中。
其中 `lint`（语法检查 + `ansible-lint` + `yamllint`）是 CI 调用的内部入口，
开发者仍可直接执行。不再提供 `make clean`：如确需清理，请自行删除 `.cache`、
`collections` 和 `.ansible`。
