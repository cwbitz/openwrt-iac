# Services

Opt-in services are `<service>_enabled` toggles (default off) whose slice
installs the package and injects/commits its config.

## Package vs service toggle (MANDATORY)

`openwrt_extra_packages` is ONLY for packages installed via `apk` and used
verbatim; it installs them and does **NOT** configure them. Every package
installed by any other means or that needs automated configuration after an
`apk` install MUST be a service with a `<service>_enabled` toggle whose matching
slice installs it and, when it has managed configuration, injects/commits that
config. Never list such a package in `openwrt_extra_packages`.

## No package-variant assumptions (MANDATORY)

Which `dnsmasq`/`wpad` variant the image ships is the operator's ImageBuilder/ASU
choice and is NOT preset here. The role probes capabilities where it uses them
(e.g. `wireless.py` checks for `wpad-mbedtls` before enabling 802.11k/v) and
degrades with an explicit warning instead of hard-failing.

## AdGuard Home (`adguardhome_enabled`)

Installs AdGuard Home and **seeds** `/etc/adguardhome/adguardhome.yaml` from
`inventory/host_vars/<host>/.config/adguardhome/AdGuardHome.yaml` once (template:
`inventory/host_vars/example/.config/adguardhome/AdGuardHome.yaml`). A file the device already has
is never overwritten, so the UI owns it afterwards: upstreams, private PTR
resolver, filters, rewrites and the admin account all live in that file. The
seeded YAML's `schema_version` MUST be >= the schema the installed AGH ships, or
it crash-loops on startup. Enable it together with `dhcp_enabled` (the dhcp
slice moves dnsmasq off `:53`).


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
`/usr/share/honk` links are then repointed at them. The slice also keeps the
`v2ray-geoip`/`v2ray-geosite` packages on the feed versions: a package added
from a local file carries an identity-hash (`><`) world constraint that blocks
ordinary `apk upgrade` until the constraint is replaced.

**Doona is part of the package.** The feed builds `honk-core` with the
`native-ui` feature, so the pinned Doona dashboard is embedded in the binary and
served by honk itself; no separate Doona package or service exists.

### Operator-owned configuration

The slice never renders `/etc/honk/config.dae`: the file belongs to the
operator, because installations differ and because the Doona UI edits it in
place (`native_api.config_write`). Put the complete per-host configuration in
`inventory/host_vars/<host>/.config/honk/config.dae` (template:
`inventory/host_vars/example/.config/honk/config.dae`, placeholders for the
subscription URL); the role **seeds** it into `/etc/honk/config.dae` only when
the device has no configuration yet, or still carries the package's own default.
A file the device owns is never overwritten, so a deploy after a Doona edit
leaves it alone; delete it on the device to re-seed from the inventory copy.

The native API block lives in a separate `secrets.dae` include
(`inventory/host_vars/<host>/.config/honk/secrets.dae`, mode 0600) so the main
`config.dae` stays editable: honk marks credential-bearing sources read-only,
and a `secret` inline in `config.dae` would make the whole file read-only. The
role seeds `secrets.dae` and syncs `vault_honk_ui_secret` into it; the main
file includes it with `include { secrets.dae }`.

Merging the fragments into that single file is supported: `include` is plain
file composition, so the `subscription {}` and `experimental { native_api {} }`
sections can live in `config.dae` itself (the seeded file does exactly that).

LuCI's **Configuration** tab edits the main file and every file it pulls in with
`include` — one tab per file, each saved to its own file — so a `.dae` file that
is not included gets no tab. The tab labels are the paths relative to
`/etc/honk` (`config.dae`, `managed.d/ui.dae`, ...). Saving while the service is
on reloads it.

### Configuration diagnostics

The Doona **Configuration** page lists honk's diagnostics for the accepted
configuration. Two of the codes come from the provider's subscription body and
never mean a mistake in `config.dae`:

- `duplicate-subscription-entry` — the provider repeats one endpoint under
  several names. These lists inject banner entries (`拉取于-><time>`,
  `订阅链接可能已泄露`, `请注意流量使用`, `如被盗用请重置订阅链接`) that all point at
  one throwaway endpoint, so honk keeps the first and discards the rest.
- `subscription-profile-entry` (`sing-box non-proxy profile outbound`,
  `subscription profile metadata`) — informational only: a full sing-box profile
  carries `selector`/`urltest`/`direct`/`dns` outbounds, and a Surge-style list
  carries `REMARKS=`/`STATUS=` lines. honk imports the nodes and ignores the
  rest, so asking a provider for a whole-client profile only adds report noise.

Every banner entry is a dead node, so the group name filters exclude them from
the score and final selections. A subscription that asks for the plain
share-link list (a `ua` such as `'Shadowrocket/2.2.9'`) returns nodes without the
profile outbounds, which keeps those rows out of the report; a provider that
repeats a real endpoint still reports one duplicate warning per extra copy,
which is informational and needs no action.

### WAN re-dial

honk resolves the WAN source address and default route at startup and keeps
them, so a PPPoE re-dial leaves its `direct` outbound on a dead source
(`Network unreachable`) until the next restart. The slice installs
`/etc/hotplug.d/iface/99-honk-reload`: it reloads honk (which is a restart) when
the `wan` interface comes up, and only while `honk-core` is already running, so
a service the operator stopped stays stopped. The interface name is the fixed
`wan` logical interface the network slice writes, not a knob.

### Kernel flow tracing

honk's native API records flows in the kernel. The optional UDP receive trace is
an fentry/fexit pair on `udp_recvmsg`, `udpv6_recvmsg` and `__skb_recv_udp`, used
when UDP receive-priority ancillary metadata is unavailable. It needs the
kernel's own BTF and ftrace; OpenWrt images normally ship neither, so honk logs
`kernel UDP trace attach unavailable` on every UDP listener start and keeps
running. UDP and TCP traffic are unaffected and only the kernel flow evidence is
missing. Enabling it needs an image built with `CONFIG_DEBUG_INFO_BTF`,
`CONFIG_FUNCTION_TRACER` and `CONFIG_DYNAMIC_FTRACE` (OpenWrt menus:
`CONFIG_KERNEL_DEBUG_INFO_BTF`, `CONFIG_KERNEL_FUNCTION_TRACER`,
`CONFIG_KERNEL_DYNAMIC_FTRACE`); no device or `config.dae` setting changes it.
`vmlinux-btf` installs `/usr/lib/debug/boot/vmlinux`, which the init accepts in
place of `/sys/kernel/btf/vmlinux`; the ImageBuilder pipeline only assembles a
prebuilt kernel.

### DNS egress

A transparent proxy can resolve a domain from one region and carry its traffic
from another. A DoH resolver never sees the client, so its answer follows the
resolver's own POP: an upstream bound to a group (`googledns_us:
'https://8.8.8.8/dns-query' -> US`) resolves from that group's region. To keep
GeoDNS/CDN answers consistent with the traffic exit, `dns.routing.request`
mirrors `routing`: every group rule gets a `qname(...) -> googledns_<group>`
line, direct domains resolve through AliDNS, and the two lists are kept in sync
by hand. The cost is the duplication; a group with no live node also fails its
domains' resolution (fail closed), which matches the traffic behaviour.

### IPv6 and DNS leaks

Enabling IPv6 on the main router does not by itself leak DNS. The DHCP slice
leaves `ra_dns` off and `dhcpv6` disabled, so a LAN client keeps the resolver it
got over DHCPv4 (AdGuard Home) and honk still answers every non-local name
through the proxy groups. IPv6 forwarding goes through honk like IPv4; a group
with no IPv6-capable node logs `no IPv6 alive node; falling back to IPv4 alive
candidates` and carries dual-stack destinations over IPv4.

A leak appears only when one of these is changed:

- an IPv6 resolver other than AdGuard Home is advertised (or RA DNS is enabled
  without making AdGuard Home listen on `::`);
- IPv6 is routed direct (`ipversion(6) -> direct`, or a `dip(geoip:cn)` rule
  placed before an IPv6 guard);
- honk stops intercepting IPv6 while a public prefix is still handed out.

For an IPv4-only node pool, keep LAN IPv6 off (`network_vlans.*.ipv6: false`)
and set AdGuard Home's `aaaa_disabled: true` so the first resolver never returns
an AAAA answer. If LAN IPv6 is handed out while the pool stays IPv4-only, add
`ipversion(6) -> block` to the honk routing section as a fail-closed guard; it is
an ordinary rule, so it goes below every `(must)` rule (honk rejects a routing
block whose ordinary rules precede a `must` one, and the Doona UI then reports
`An ordinary rule comes before a must rule in the routing block` and refuses to
change the outbound mode). `dns.ipversion_prefer: 4` only prefers A when an A
answer is already known and is not a hard guarantee. IPv6-only destinations need
at least one IPv6-capable node per group; dual-stack destinations do not.

### AdGuard Home as the first resolver

By default the example intercepts port 53, so honk answers the LAN directly. To
keep the router's AdGuard Home as the first resolver (its ad-blocking and query
log see every client), let private destinations stay native:

```
dip(geoip:private) -> direct(must)
```

`must` is what keeps :53 away from honk's DNS module. honk then gets a loopback
listener (`dns { bind: '127.0.0.1:5353' }`) and AGH uses it as the
upstream for non-local names (`adguardhome_upstream_dns: [127.0.0.1:5353]`),
while `*.<domain_suffix>` keeps going to dnsmasq on
`network_dnsmasq_port`. Any local zone that still reaches honk (e.g. `lan` when
AGH has no explicit server for it) must point at dnsmasq, not AGH, or the query
loops AGH -> honk -> AGH. AGH therefore depends on honk for external
resolution, so its `fallback_dns` carries direct resolvers (`223.5.5.5`,
`119.29.29.29`): a stopped or crashed honk (a refused connection) then degrades
to direct resolution instead of taking DNS down for the whole LAN. AGH only
uses the fallback when the upstream does not answer at all, so a honk that
answers `SERVFAIL` because every proxy node is down still fails closed;
`honk-dns-failover` treats that as unavailable and moves the resolver to AliDNS
after three failed probes. The fallback is a liveness net only — while honk
answers, DNS still follows the proxy groups, and a proxied name resolved through
the fallback can return a direct (possibly polluted) answer, so it does not
replace the proxy path.

### LAN resolver failover

`honk-dns-failover` is a procd watcher installed with `honk_enabled`. It
identifies honk's DNS endpoint from the kernel's socket-to-process mapping
(`netstat -lnup -p`): an IPv4 UDP listener whose program is `honk-core`, with
a wildcard bind normalized to loopback. That address+port is persisted in
`/etc/honk/dns-upstream.endpoints` and is the only value it replaces — no
position in an upstream list is assumed. It manages the LAN resolver:

- AdGuard Home: the matching entry in `dns.upstream_dns`
  (`127.0.0.1:5353`), replaced by the direct marker `223.5.5.5:53` while honk
  is unavailable.
- dnsmasq, only while AdGuard Home is not running: a general `list server`
  entry in each `config dnsmasq` section, added when the section has none and
  replaced when it matches the endpoint or the marker (`127.0.0.1#5353` /
  `223.5.5.5#53`). This is the path when `adguardhome_enabled` is false and the
  LAN resolves through dnsmasq alone (set `network_dnsmasq_port: 53` so dnsmasq
  owns the LAN port); a section with a different general upstream is left
  alone.

The watcher probes the discovered endpoint with a foreign DNS query
(`www.gstatic.com`) every 5 seconds. A running honk that answers `SERVFAIL` for
three consecutive probes is treated as unavailable even though its process is
alive, so the LAN moves to AliDNS; two consecutive good probes move it back.
A stopped honk switches after two polls (about 10 seconds). Only values that
exactly match a confirmed endpoint, the marker, or a known AliDNS entry are
touched — `[/zone/]` entries and any other upstream the operator chose by hand
stay untouched — and a stopped service is never started. Each switch costs one
restart of the affected resolver (~1 second without DNS), which `fallback_dns`
covers. The watcher learns the endpoint from a live socket, so until honk has
run once after installation no endpoint is confirmed and the upstreams are left
alone (`fallback_dns` covers that window). Without the target Python runtime
the probe is skipped and the watcher falls back to process state.

`native_api.listen` is plain HTTP: bind it to loopback (reach it through an SSH
tunnel) or keep it on a trusted LAN with a nonempty `secret` (static token) or
`password_auth: true` (first visit creates the admin account), and terminate TLS
at a reverse proxy before exposing it beyond that.

### DNS for local zones

The shipped configuration sends CN names to AliDNS and non-CN names to Google or
Cloudflare over the HK group, and routing keeps port 53 out of `direct` so LAN
clients are answered by honk. Names the router itself answers (dnsmasq DHCP
hosts, local `address=` overrides) are not in public DNS, so they need an
explicit route back to the local resolver (`udp://127.0.0.1:53` — AdGuard Home
when `adguardhome_enabled`, else dnsmasq):

```
        local: 'udp://127.0.0.1:53' -> direct
        ...
        qname(suffix: internal, suffix: lan) -> local
```

There is no "all local domains" form: suffix matching needs every zone spelled
out, so add one `suffix:` per zone the router answers. With the file owned by
the operator this is an edit to the per-host file, not a variable; the
template ships `internal` and `lan` and expects your extra zones to be added
there.

Upgrades arrive through the feed (`apk upgrade honk`); the LuCI page is
`Services → honk`.

### NFQUEUE cleanup

`global.nfqueue_enable` (honk's own default is `true`) holds ambiguous
forwarded LAN UDP in NFQUEUE — honk owns the `inet honk_nfqueue` table (queue
320). The table is reclaimed when honk starts, but a stopped or crashed honk
leaves it behind and queued LAN UDP is dropped while no listener exists. While
`honk_enabled`, the role also installs `honk-nfqueue-guard`: a procd service
that watches the `honk-core` process, procd's service state and the kernel's
NFQUEUE listener list. It deletes the table once honk is gone (both signals
down for two 5-second polls, ~10 seconds) or once a live honk has not consumed
queue 320 for 30 seconds (a wedged process). Stopping honk therefore costs at
most ~10 seconds of those packets, and neither a crash nor a stuck process
leaves the table blackholing LAN UDP. The guard is harmless when
`nfqueue_enable` is `false` (the table never exists).

honk is still alpha and attaches TC/cgroup hooks to the forwarding path on its
first start, so keep console or LuCI access available while enabling it on a
router that carries the management path.

## Snort3 IDS (`snort3_enabled`)

Installs the `snort3` and `libdaq3` packages, seeds
`inventory/host_vars/<host>/.config/snort3/snort.lua` into
`/etc/snort/snort.lua` once (operator-owned afterwards), optionally refreshes
the Snort rules from `snort3_rule_url` into the assembled
`/etc/snort/rules/snort3.rules`, validates the configuration with
`snort -T`, and enables the `snort` service. The seeded configuration is
passive IDS (`afpacket`) on `br-lan` with `HOME_NET 10.0.0.0/8`; edit the
per-host config to change the interface or networks. IPS/NFQUEUE is not wired
by the role. The default `snort3_rule_url` is the free Snort community rules.
For the VRT registered/subscriber ruleset, set `snort3_rule_url` to the
versioned snapshot URL (`https://www.snort.org/rules/snortrules-snapshot-<code>.tar.gz`,
where the 3.10 feed is `31000`) and put the Oinkcode in
`vault_snort3_oinkcode`; the role appends `?oinkcode=<value>` at download time.
The snapshot must match the installed `snort3` version. `snort3_enabled` and
`suricata_enabled` are mutually exclusive: the knob validation gate rejects a
host that enables both.

## Suricata IDS (`suricata_enabled`)

Requires the `suricata` package built into the firmware from the
[gromfeeds](https://github.com/Grommish/gromfeeds) **source** feed (Suricata 8
with AF_PACKET). gromfeeds is a build-time feed, not an apk repository:
`apk add suricata` against the official feeds or a custom binary feed does not
install it, and the slice never tries. Build the image with the package
selected — see [firmware.md](firmware.md), which recommends
[cwbitz/openwrt-source-builder-iac](https://github.com/cwbitz/openwrt-source-builder-iac)
for the build. The slice then seeds
`inventory/host_vars/<host>/.config/suricata/suricata.yaml` into
`/etc/suricata/suricata.yaml` once (operator-owned afterwards), writes the
`/etc/config/suricata` UCI section, refreshes the selected Emerging Threats
Open tier into `/etc/suricata/rules`, validates with `suricata -T`, and enables
the `suricata` service.

`suricata_interface` is a UCI interface name (`lan`, `guest`, ...) resolved to
its kernel device through `uci get network.<name>.device`, or a kernel device
such as `br-lan`. The slice runs passively (`af-packet`) on that device; IPS /
NFQUEUE is not wired.

`suricata_rules_tier` selects the rule set: `0` built-in event rules only, `1`
minimal (exploit, malware, trojan, mobile malware, web server), `2` standard
(adds DoS, DNS, scan, worm, user-agent, compromised and botnet rules), `3` the
full ET Open archive. Tier 1 is the default. `suricata_update_rules` refreshes
the set from `suricata_rule_base_url` on every run; the base path must match the
installed Suricata major.minor (`.../open/suricata-8.0` for this package).
Tier 3 needs overlay space for the full archive, so keep tier 1 or 2 on a device
with a small overlay.
Rules live in `/etc/suricata/rules` so they survive a reboot: the package's
`suricata-rules` helper writes to the tmpfs `/var/lib/suricata/rules`, so the
slice disables its daily cron (`rules_autoupdate 0`) and owns the rule set
instead. A shrinking tier prunes only the managed `emerging-*.rules` files, so
private rules left in that directory survive.

The seeded configuration keeps the package's `threshold.config` and
`classification.config`, and `suricata.yaml` continues the package's syslog
alert output; edit `/etc/suricata/threshold.config` on the device for
suppressions. `/var/log` is tmpfs, so local logs do not survive a reboot — use
`monitoring_syslog_target` to forward them, or repoint the EVE output at
persistent storage. `suricata_enabled` and `snort3_enabled` are mutually
exclusive; the knob validation gate rejects a host that enables both.

## openNDS (`opennds_enabled`)

A guest captive portal on `opennds_interface` (must be an enabled VLAN): the
`packages` slice installs `opennds` (plus `lighttpd` with `lighttpd-mod-cgi`,
`-access`, `-accesslog`, `php8-cgi` + `php8-cli` for a local
FAS), and the `opennds` slice rebuilds the UCI options, deploys the local FAS
assets and restarts only when the rendered config changed. `opennds_fas_mode` is
`local` (a PHP FAS on the router, `fas_secure 2`) or `remote` (an external HTTPS
FAS, `fas_secure 3`; also set `opennds_fas_host`, `opennds_fas_port: 443`).
`vault_opennds_faskey` is auto-generated when the slice is enabled, and the
firewall/dhcp slices skip a captive-portal zone's blanket allows (see
[firewall.md](firewall.md)). openNDS hooks the kernel device behind
`opennds_interface` (resolved through UCI, e.g. `lan` -> `br-lan`), and a local
FAS also needs its port allowed for unauthenticated clients, so the slice adds
`allow tcp port <opennds_fas_port>` to `users_to_router`. A port-based
`opennds_walled_garden_ports` entry works with the stock resolver; an
FQDN-based `opennds_walled_garden_fqdn` needs a dnsmasq built with
`nftset`/`ipset` (the `dnsmasq-full` package), so the slice refuses to run when
that list is set and the resolver cannot feed the set.
