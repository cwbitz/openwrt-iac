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
