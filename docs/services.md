# Services

Opt-in services are `<service>_enabled` toggles (default off) whose slice
installs the package and injects/commits its config.

## Package vs service toggle (MANDATORY)

`openwrt_extra_packages` is ONLY for packages installed via `apk` and used
verbatim; it installs them and does **NOT** configure them. Every package
installed by any other means (e.g. the upstream `daede` installer script) or that
needs automated configuration after an `apk` install MUST be a service with a
`<service>_enabled` toggle whose matching slice installs it and, when it has
managed configuration, injects/commits that config. Never list such a package in
`openwrt_extra_packages`.

## No package-variant assumptions (MANDATORY)

Which `dnsmasq`/`wpad` variant the image ships is the operator's ImageBuilder/ASU
choice and is NOT preset here. The role probes capabilities where it uses them
(e.g. `wireless.sh` checks for `wpad-mbedtls` before enabling 802.11k/v) and
degrades with an explicit warning instead of hard-failing.

## AdGuard Home (`adguardhome_enabled`)

Installs AdGuard Home and injects `templates/AdGuardHome.yaml.j2`, putting AGH on
`:53` and pointing local-domain lookups at the per-zone dnsmasq instances
(`127.0.0.1:<network_dnsmasq_port>`). Enable it together with `dhcp_enabled` (the
dhcp slice must hand `:53` to AGH and expose dnsmasq on that port).
`adguardhome_schema_version` (role constant in `roles/adguardhome/vars/main.yml`)
MUST be >= the schema the installed AGH ships, or it crash-loops on startup.

## daede (`daede_enabled`)

Installs the `dae`/`daed` eBPF proxy + `luci-app-daede` via the upstream
one-liner (`roles/daede/files/daede.sh`). It is NOT served by the apk feeds, so
it has its own toggle and never belongs in `openwrt_extra_packages`.
`daede_core` selects the backend (`dae | daed | both`); `daede_reinstall: true`
upgrades an existing install. The script is idempotent (skips once the requested
core binary exists) and prints `__CHANGED__` / `__OK__`.

## honk (`honk_enabled`)

Installs honk from the signed daeuniverse apk feed
(`https://openwrt.daeuniverse.org/`): the slice adds the feed signing key, writes
`/etc/apk/repositories.d/daeuniverse.list`, and installs `honk` +
`luci-app-honk` (which pulls `luci-lib-daeuniverse`). `apk` is required, so the
device must run OpenWrt 25.12 or newer on Linux 6.12+.

The feed is tagged `@daeuniverse` in `repositories.d`, so the system feed keeps
precedence for everything else. The kmods repository (which ships `vmlinux-btf`)
is only added when the kernel has no BTF of its own: ImmortalWrt and self-built
kernels with `CONFIG_DEBUG_INFO_BTF=y` need no kmods. The official OpenWrt
images do, which the slice handles.

`geosite.dat`/`geoip.dat` are required by every `geosite:`/`geoip:` rule. Some
`v2ray-geo*` builds install only dangling links, so the slice resolves them
against `/usr/share/xray`, and downloads both files from
`honk_geodata_base_url` into `/usr/share/v2ray` when the device has none; the
`/usr/share/honk` links are then repointed at them.

**Doona is part of the package.** The feed builds `honk-core` with the
`native-ui` feature, so the pinned Doona dashboard is embedded in the binary and
served by honk itself; no separate Doona package or service exists.

### Managed configuration

With `vault_honk_subscription_url` set, the slice owns three files:

- `/etc/honk/config.dae` from `templates/honk.dae.j2` — groups, DNS, routing and
  the `global` section. Replace it through the role, never by hand.
- `/etc/honk/managed.d/subscription.dae` (mode `0600`) — the `subscription {}`
  block with the provider URL from the vault.
- `/etc/honk/managed.d/ui.dae` (mode `0600`) — the `native_api` listener.

honk merges included files after the main file, so the two fragments override
the template's defaults. Every run renders both a real and a validation variant
and, before touching the running service, boots the validation variant in
**mock mode** (`honk-core --mock-ebpf`, no eBPF, no data plane) and requires that
it reaches `running`, logs no error, loads at least one node and resolves the
`HK` fallback group. Only then is the live config replaced, the service
restarted and connectivity probed (`running`, WAN ping, LAN DNS, CN HTTPS,
proxied HTTPS); any failure stops honk and restores the previous config with
`honk.config.enabled=0`.

Without `vault_honk_subscription_url` the slice only installs the software and
leaves `/etc/honk/config.dae` alone (install-only hosts, e.g. a secondary
router). `honk_config_enabled` does not exist: the URL is the switch.

### Doona knobs

`honk_ui_listen_interface` selects where the UI/API listens:

- empty (default) — the loopback listener `127.0.0.1:9527` with anonymous
  loopback access; reach it through an SSH tunnel
  (`ssh -L 9527:127.0.0.1:9527 root@<router>`);
- an interface name (e.g. `lan`) — the slice resolves that interface's IPv4
  (from `network.<name>.ipaddr`, else from its device) and binds `<ip>:9527`
  with a generated bearer token (`vault_honk_ui_secret`, created by the
  `secrets` slice while `honk_enabled` and the interface are both set).

`honk_ui_config_write` (default true) lets Doona edit the configuration, nodes,
node sources and geodata. It needs the bearer token, so it is only written when
an interface is selected; with the loopback default the fragment leaves it off.

`honk_ui_record_flows` (default true) pins runtime flow recording to `on`
instead of Doona's on-demand default, so connections are recorded without an
open dashboard. The pin is runtime state: the slice re-applies it on every run,
but honk falls back to on-demand recording after a restart outside Ansible.

### Local DNS zones

The managed DNS section sends CN names to AliDNS and non-CN names to Google or
Cloudflare over the HK group. Names the router itself answers - dnsmasq DHCP
hosts (`*.lan`) and local `address=` overrides - would otherwise turn into
NODATA, because public DNS has no such record. `honk_local_dns_suffixes`
(e.g. `[lan, example.com]`) forwards those zones to `honk_local_dns_server`
(default `udp://127.0.0.1:53`, the router's dnsmasq) with `-> direct`; without
that suffix the upstream would follow the traffic rules and be routed through
the proxy. The operator declares the list per host, so a local override keeps
working for every LAN client, including one that queries an external resolver
(honk answers it from the same local upstream).

The listener is plain HTTP: a non-loopback bind is only for a trusted LAN (the
token travels in clear text). Terminate TLS at a reverse proxy before exposing it
beyond that, and read the token with `make vault-view HOST=<host>`.

honk and dae (the `daede` slice) create the same `dae0`/`daens` datapath and
refuse to run together, so the slice asserts that `daede_enabled` is false and
fails with an actionable message if `dae`/`daed` is still running. Upgrades
arrive through the feed (`apk upgrade honk`); the LuCI page is `Services → honk`.

honk is still alpha and attaches TC/cgroup hooks to the forwarding path on its
first start, so keep console or LuCI access available while enabling it on a
router that carries the management path.

## openNDS (`opennds_enabled`)

A guest captive portal on `opennds_interface` (must be an enabled VLAN): the
`packages` slice installs `opennds` (plus `lighttpd` + `php8-cgi` for a local
FAS), and the `opennds` slice rebuilds the UCI options, deploys the local FAS
assets and restarts only when the rendered config changed. `opennds_fas_mode` is
`local` (a PHP FAS on the router, `fas_secure 2`) or `remote` (an external HTTPS
FAS, `fas_secure 3`; also set `opennds_fas_host`, `opennds_fas_port: 443`).
`vault_opennds_faskey` is auto-generated when the slice is enabled, and the
firewall/dhcp slices skip a captive-portal zone's blanket allows (see
[firewall.md](firewall.md)).
