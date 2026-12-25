# Services

Opt-in services are `<service>_enable` toggles (default off) whose slice
installs the package and injects/commits its config.

A disabled service slice is converged off: the `teardown` role stops and
disables its service(s) without deleting their data or configuration, so a
listener cannot stay behind after the operator turns the slice off. Re-enabling
the slice starts it again.

## Package vs service toggle (MANDATORY)

`openwrt_extra_packages` is ONLY for packages installed via `apk` and used
verbatim; it installs them and does **NOT** configure them. Every package
installed by any other means or that needs automated configuration after an
`apk` install MUST be a service with a `<service>_enable` toggle whose matching
slice installs it and, when it has managed configuration, injects/commits that
config. Never list such a package in `openwrt_extra_packages`.

## No package-variant assumptions (MANDATORY)

Which `dnsmasq`/`wpad` variant the image ships is the operator's ImageBuilder/ASU
choice and is NOT preset here. The role probes capabilities where it uses them
(e.g. `wireless.py` checks for a full `wpad-mbedtls` and disables 802.11k/v with
an explicit warning when it is absent). A requested WPA mode that genuinely
cannot work (SAE without a SAE-capable wpad) still fails loudly.

## SQM (`sqm.enable`)

Installs `sqm-scripts` and `luci-app-sqm` and shapes the WAN interface with
`cake` (`piece_of_cake.qos`). The interface is the kernel device of the default
IPv4 route, so a PPPoE uplink is shaped on `pppoe-wan` rather than on the raw
Ethernet port. Ingress is shaped through an IFB device; egress on the interface
itself. The service is configured only when both
`sqm.download_mbps` and `sqm.upload_mbps` carry a measured baseline; an empty
list skips SQM instead of guessing a rate.

The `packages` role renders the `/etc/init.d/sqm` wrapper: `start`, `stop` and
`reload` delegate to `/usr/lib/sqm/run.sh`, and `status` checks the configured
queues and reports `running (<iface>)` or `inactive` instead of procd's
`active with no instances`.

The SQM knobs are project controls rather than raw `/etc/config/sqm` options:
the role computes the raw queue options (`interface`, `download`, `upload`,
`qdisc`, `script`, `linklayer`, `overhead`, ...) from the measured baselines and
profile knobs below. The same applies to the project-only `honk`, `snort3` and
`external_proxy` slices, which manage files/scripts rather than a UCI package.

Knobs (defaults are in `inventory/group_vars/all/services.yml`):

| Key | Default | Meaning |
| --- | --- | --- |
| `sqm.enable` | `false` | install and run SQM |
| `download_mbps` / `upload_mbps` | `[]` | measured line rates; the minimum of the list is used |
| `shaping_factor` | `0.95` | share of the measured rate the shaper may use (0 < x <= 1) |
| `link_type` | `ftth` | `ftth`, `vdsl2` or `adsl`; selects the per-packet overhead preset and the link layer |
| `isp_vlan` | `single` | `none`, `single` (+4 bytes) or `qinq` (+8 bytes) for the WAN VLAN tags |
| `overhead_override` | `""` | exact per-packet overhead; wins over the preset when set |

The per-packet overhead follows the OpenWrt SQM recommendations:
`ftth` 44, `vdsl2` 34, `adsl` 44 bytes, plus 4 bytes per WAN VLAN tag. The
presets assume a PPPoE uplink; set `overhead_override` when the actual
encapsulation differs. When the ONT performs the ISP VLAN tagging, `pppoe-wan`
does not show the tag, but the access bottleneck still carries it; count those
tags in `isp_vlan` (one tag for the usual internet VLAN). Use `none` only when
the access path has no VLAN tag. Overestimating the overhead only lowers the usable
throughput slightly, while underestimating it leaves latency-under-load in
place, so the default is deliberately on the safe side. Ethernet shaping also
sets MPU 84; an ADSL link uses the `atm` link layer instead.

The active queue configuration is `cake` with `diffserv4`, per-host fairness
(`dual-srchost` egress and `dual-dsthost` ingress), `nat` for NATed traffic, and
ECN on both directions. `nat` relies on conntrack, which `firewall4` already
loads.

SQM and flow offload are mutually exclusive: a packet that bypasses the qdisc
cannot be shaped. Keep software/hardware flow offloading off in LuCI while SQM
is enabled; `network.globals.packet_steering` (RPS) is compatible. The
`sqm-scripts` + `cake` path is the OpenWrt standard for a NAT router at these
rates; `qosify` and `dscpclassify` are alternatives when per-DSCP policy is
required.

## usteer (`usteer.enable`)

Installs `usteer` from the system feed and renders `/etc/config/usteer`. usteer
is the client-steering daemon: it uses hostapd's 802.11k/v/BTM to move a client
to a better AP or band (for a single AP, from 2.4 GHz to 5 GHz) instead of
kicking it blindly.

Requirements:

- a full `wpad-mbedtls` (or `wpad-openssl`) and `wireless.wifi-iface.*.bss_transition: true`
  on the SSID. The role asserts the wireless role's detected `features.full`;
  `validate_knobs.yml` also requires `wireless.enable`;
- the steering network (`usteer.usteer.network`) must be a configured network,
  and every `usteer.usteer.ssid_list` entry must be one of the wireless SSIDs.

Raw `/etc/config/usteer` knobs under `usteer.usteer` (defaults are in
`inventory/group_vars/all/services.yml`):

| Key | Default | Meaning |
| --- | --- | --- |
| `usteer.enable` | `false` | install/run usteer (teardown stops it when false) |
| `usteer.usteer.network` | `lan` | interface used for inter-AP state exchange |
| `usteer.usteer.syslog` / `usteer.usteer.debug_level` | `true` / `2` | logging |
| `usteer.usteer.local_mode` / `usteer.usteer.ipv6` | `false` | no inter-AP exchange / IPv6 exchange |
| `usteer.usteer.aggressiveness` | `1` | 0 = no BTM, 1 = passive BTM, 2..4 = increasingly aggressive |
| `usteer.usteer.band_steering_interval` | `30000` | ms between band-steering decisions; 0 disables |
| `usteer.usteer.band_steering_min_snr` | `-60` | minimum signal to steer to a higher band |
| `usteer.usteer.band_steering_signal_threshold` | `5` | minimum signal delta before steering |
| `usteer.usteer.min_connect_snr` / `usteer.usteer.min_snr` | `0` | 0 disables the corresponding kick policy |
| `usteer.usteer.roam_trigger_snr` | `0` | 0 disables forced roaming |
| `usteer.usteer.ssid_list` | `[]` | empty = every SSID; restrict steering with a list |

`bss_transition` is a hostapd/interface option (`wireless.wifi-iface`), not a
usteer option; usteer's `aggressiveness` decides whether it sends BTM requests.
A client that ignores BTM simply keeps its current band.

## AdGuard Home (`adguardhome_enable`)

Installs AdGuard Home and **converges** `/etc/adguardhome/adguardhome.yaml` from
`inventory/host_vars/<host>/.config/adguardhome/AdGuardHome.yaml` on every run
(template: `inventory/host_vars/example/.config/adguardhome/AdGuardHome.yaml`).
The project owns the file, so static upstreams, the private PTR resolver,
filters, rewrites and the admin account are edited in the per-host source, not
in the UI. The role merges the dnsmasq-backed local zones from the parsed DHCP
plan (`dhcp.dnsmasq.address` domains, `dhcp.dnsmasq.domain`,
`dhcp.dnsmasq.domain_search` and `dhcp.host[].domain`) into `dns.upstream_dns`
as `[/<zone>/]127.0.0.1:<dnsmasq port>` entries before deploying; a
split-horizon zone therefore needs only its `dhcp.dnsmasq.address` declaration,
while static suffixes not backed by dnsmasq (`corp`, `home`, `lan`, `private`,
...) remain in the operator YAML. The seeded YAML's `schema_version` MUST be >=
the schema the installed AGH ships, or it crash-loops on startup. Enable it
together with `dhcp.enable` (the dhcp slice moves dnsmasq off `:53`).

With `adguardhome_enable: false` and `honk.enable: false`, dnsmasq owns `:53`
but has no public upstream. Set `dhcp.dnsmasq.server` (for example
`[223.5.5.5, 119.29.29.29]`, or the external resolver's `host#port`) so LAN
resolution keeps working; the dhcp slice fails the run when the list is empty.
When honk is enabled it owns the upstream and the list can stay empty.

`dhcp.dnsmasq.domain_search` is the internal DNS search-suffix list (for
example `[lan.internal, dev.internal, ...]`). When non-empty, the dhcp role
adds `list dhcp_option_force '119,<list>'` to every DHCP section so a client
whose primary DHCP suffix is one VLAN domain still resolves bare hostnames in
the other internal zones. The primary per-VLAN domain remains option 15
(`<iface>.<dhcp.dnsmasq.domain>`).


## honk (`honk.enable`)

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
`honk.geodata_base_url` into `/usr/share/v2ray` when the device has none; the
`/usr/share/honk` links are then repointed at them. The slice also keeps the
`v2ray-geoip`/`v2ray-geosite` packages on the feed versions: a package added
from a local file carries an identity-hash (`><`) world constraint that blocks
ordinary `apk upgrade` until the constraint is replaced.

`honk.geodata_base_url` is a required operator knob when `honk.enable` is true
and has no project default: `playbooks/validate_knobs.yml` fails without it,
and warns when it is unset on a disabled slice. The name is `base_url` because
the role appends `/geoip.dat` and `/geosite.dat` to it; it is the directory
base of a V2Ray geodata release, not a single file URL. The current release is
MetaCubeX's `meta-rules-dat` (`release` branch), which publishes V2Ray-format
`geoip.dat`/`geosite.dat` plus their `.sha256sum` files; v2fly's
`domain-list-community` + `geoip` and Loyalsoldier's `v2ray-rules-dat` publish
the same compatible format. The slice uses MetaCubeX because it publishes both
assets at one stable base URL, covers every `geosite:` category the repo uses
(including `oracle`, finance, AI and streaming categories) and matches honk's
own built-in geodata URLs. `honk_defaults` carries no default for this knob;
set it explicitly in `inventory/host_vars/<host>/main.yml`.

**Doona is part of the package.** The feed builds `honk-core` with the
`native-ui` feature, so the pinned Doona dashboard is embedded in the binary and
served by honk itself; no separate Doona package or service exists.

### Managed configuration

The slice deploys the complete per-host configuration from
`inventory/host_vars/<host>/.config/honk/` (template:
`inventory/host_vars/example/.config/honk/`) with `seed_config` in `converge`
mode: every top-level `*.dae` file is written into `/etc/honk/`, an undeclared
`*.dae` is pruned, and the device files are overwritten on every run. Edit the
inventory copies; a Doona/LuCI edit to `/etc/honk/*.dae` does not survive the
next deploy.

`config.dae` is the entry file (`honk.config.config_file`). It composes the
functional blocks, owns the loopback `dns.bind` listener, and owns the routing
prefix: honk merges the entry file's own sections before every included file,
and Doona can only write the main source, so the `(must)` rules and the
`fallback` live here and Doona's outbound-mode catch-all lands directly below
them.

```dae
include {
    global.dae
    experimental.dae
    subscription.dae
    00-default-routing.dae
    1*-routing.dae
    2*-routing.dae
    3*-routing.dae
    4*-routing.dae
    5*-routing.dae
    99-general-routing.dae
}

dns {
    bind: '127.0.0.1:53535'
}

routing {
    pname(netifd, sysntpd, odhcpd, dnsmasq) -> direct(must)
    ...
    fallback: Proxy
}
```

- `global.dae` — `global` (interfaces, `data_dir`, resolver) and `assets`
  (subscription/geodata download defaults).
- `experimental.dae` — `experimental` (native API, cache). The role renders this
  file from the inventory copy, filling `secret` from `vault_honk_ui_secret`, so
  it is mode 0600 and honk treats it as a credential-bearing source (read-only in
  Doona). Leave `secret` out only when `password_auth: true` or an explicitly
  anonymous loopback listener is used.
- `subscription.dae` — `subscription` sources and the `group` definitions built
  from their nodes.
- `00-default-routing.dae` — `dns` and the safety rules that must run before every
  fragment (private destinations, the router's own daemons). The broad
  domain/geoip catch-alls live in `99-general-routing.dae`.
- `1*-routing.dae` — the priority-rule slot (for example
  `10-priority-routing.dae`). It loads first after the safety rules, ahead of
  every domain/group fragment; put rules that must override the normal
  domain, finance, AI and IPTV policy here.
- `2*-routing.dae` — the operator's finance-rule slot (for example
  `20-finance-routing.dae`). It loads after the priority rules and before the
  exact-host and broad rules. Banking domains with per-country entities route
  to the country group; multi-country unified-domain institutions route to
  `FIN` and `googledns_fin`.
- `3*-routing.dae` — the operator's exact-host/AI slot (for example
  `30-ai-routing.dae`). It loads after the safety and finance rules and before
  the IPTV and broad rules, so a measured or AI host wins even when it is also
  in `geosite:cn`. DNS is optional: a `dns` block in this file is merged by
  honk; a `domain(full:)` without a `qname` is only a warning.
- `4*-routing.dae` and `5*-routing.dae` — the generated IPTV fragments:
  `4*-iptv-major-routing.dae` carries the major-country splits and
  `50-iptv-minor-routing.dae` the minor-country rules. They load before the
  broad catch-alls so an IPTV host wins over a generic category.
- `99-general-routing.dae` — the broad catch-alls. It loads last, so a rule in
  a `1*` through `5*` fragment overrides it. DNS is allowed here too; if
  omitted, the name follows the regular DNS fallback.

The role fails with an actionable message when a required file is missing;
`1*-routing.dae` through `5*-routing.dae` and `99-general-routing.dae` extension
files are optional.

### LAN interfaces

`global.lan_interface` lists the devices whose hooks intercept LAN-forwarded
traffic. The `network` slice builds a VLAN-filtering bridge, so every subnet
lives on its own `br-lan.<id>` device and a hook on `br-lan` alone sees no
tagged frame: that VLAN then connects directly, and every proxied site on it
times out while the router's own traffic still works. List every active VLAN
device (`network.interface` plus the always-on `lan`), comma separated. The slice
asserts the list covers the active VLANs before it deploys the configuration,
so a missing device fails the run instead of silently degrading the proxy.

`honk.lan_exclude` names the VLANs that carry no client traffic — the
external-proxy transit and its egress VLAN. They are the proxy's own path, so a
hook on them feeds the proxy's packets back into itself; the assertion skips
them while still failing on a client VLAN that is missing. Leave the list empty
on a host that runs honk itself.

The slice sets `honk.config.enabled` from `honk.start_at_boot` (default `true`):
the rc.d link alone does not start honk at boot, because the init script gates
`boot()` on that UCI option.

### Router-mode self-protection

When `network.mode` is `router` and `honk.enable` is true, the slice installs
`honk-self-protection` (a 60-second procd poll plus the `ifup`/`ifupdate`
hotplug) and seeds `/etc/honk/05-self-protection.dae`. The updater re-renders
that fragment from the router's own global IPv4/IPv6 addresses as the ISP
prefix delegation renews and reloads honk only when the content changes.
The committed example `config.dae` includes `05-self-protection.dae` before the
operator routing rules (`1*-routing.dae` / `2*-routing.dae` /
`3*-routing.dae` / `4*-routing.dae` / `5*-routing.dae` /
`99-general-routing.dae`); keep that
include on every router-mode host so the
gateway's own addresses stay `direct(must)` across a prefix change. The updater is not installed in AP mode or while honk is
disabled, and the generated file is excluded from the operator-config prune.

### Routing extensions

honk merges the entry file's own sections first, then the includes in
declaration order. Every routing-rule fragment ends in `-routing.dae`:

- `1*-routing.dae` is the priority slot (for example `10-priority-routing.dae`).
  It loads first after `00-default-routing.dae` (and `05-self-protection.dae`
  in router mode), ahead of every domain/group fragment. Put rules that must
  win over the normal domain, finance, AI and IPTV policy here.
- `2*-routing.dae` is the operator's finance-rule slot. It loads before the
  exact-host and broad slots and carries DNS pairing for every finance domain.
  Multi-country unified-domain institutions use the `FIN` group (manual select,
  `final: HK`) through `googledns_fin`; per-country banks and split-domain
  groups pin their country group.
- `3*-routing.dae` is the operator's exact-host/AI slot (for example
  `30-ai-routing.dae`). It may contain any routing rules, and it may carry a
  `dns` block or not. The operator chooses: if the DNS pairing is written, honk
  merges it and the name resolves through that region; if it is omitted, the
  name uses the normal DNS fallback. The checker only warns about a missing
  pairing.
- `4*-routing.dae` and `5*-routing.dae` are the IPTV slots: `4*-iptv-major-
  routing.dae` fragments for major-country splits and `50-iptv-minor-routing.dae`
  for minor-country rules. They load after the operator exact-host rules and
  before the broad catch-alls.
- `99-general-routing.dae` is the broad catch-all slot. It loads after every
  `1*` through `5*` fragment, so those rules override it. It may also carry
  DNS; the checker only verifies that any resolver named there is declared in
  `00-default-routing.dae`.

All are copied into `inventory/host_vars/<host>/.config/honk/` and deployed
like any other file. A new priority fragment starts with `1` (for example
`10-priority-routing.dae`); a new finance fragment starts with `2` (for example
`20-finance-routing.dae`); a new operator exact-host/AI fragment starts with
`3` (for example `30-ai-routing.dae`); a new generated IPTV fragment starts
with `4` (or `5` for the minor split); a new broad fragment starts with `99`
(for example `99-general-routing.dae`).

The IPTV fragments (`4*-iptv-major-routing.dae` and
`50-iptv-minor-routing.dae`) are generated by the Dispatcharr project from the
provider M3U: run its
`inventory/host_vars/<host>/.config/dispatcharr/tools/build_iptv_routing.py`
with `--m3u https://iptv-org.github.io/iptv/index.m3u --defaults <this host's
00-default-routing.dae> --major-minor --iptv-siblings`, and copy only the
produced `*.dae` files into `inventory/host_vars/<host>/.config/honk/` before
deploying. The generator's
input lists — `iptv-routing-exclude.txt`, `iptv-shared-hosts.txt`,
`iptv-direct-hosts.txt`, `iptv-group-hosts.txt` and `iptv-guide-hosts.txt` —
stay in that project's `.config/dispatcharr/honk/`, where they remain the
reference for the next generation: the role deploys `*.dae` only, so nothing
here reads or ships them. A country with a declared group has an `IPTV-<CC>`
sibling in `subscription.dae` (same node filter, `policy: score`, `final: IPTV`,
`idle_timeout: 1800`), and the generator routes that country's stream hosts to
the sibling; the qname still uses the plain `googledns_<cc>` upstream, because
both groups select from the same country nodes. Regenerate with
`--iptv-siblings` whenever the host declares the siblings; without it the next
generation targets the plain groups again. A country without a declared
group (including one with no nodes) takes the shared `IPTV` group and needs no
sibling. The configuration stays under honk's 250-group limit: it has 68 groups
with the 32 country siblings, so do not add a sibling per iptv-org country
without removing another group. A host shared by several countries
takes the `IPTV` group (`SHARED_GROUP`), because
one host cannot be split per channel;
`iptv-group-hosts.txt` pins such a host to an explicit group instead (one
`<host|*.suffix> <GROUP>` line, the group must exist here as `googledns_<name>`).
`CN` has no proxy group: Chinese channels are left to the existing `geosite:cn` /
`suffix:cn` / `dip(geoip:cn)` direct rules. Exact hosts listed in the exclude
file are omitted and delegated to their existing set (CBS, Google ad hosts,
category-dev). `--resolve` and `--resolve-all-urls` are optional network probes
for redirect and manifest hosts; the normal run reads the M3U directly and keeps
the catalog mapping when a probe fails.
A host that serves channels of several countries (Pluto's `jmp2.uk`, MTV, ...)
cannot be split per channel, so the Dispatcharr generator sends it to the
`IPTV` group: a `policy: select` group over the same node filter as
`ALL-MANUAL`, with its own selection. `00-default-routing.dae` declares
`googledns_iptv -> IPTV`, so the DoH query leaves through the node selected
there — switching that selection moves the DNS egress with the traffic. Channels
whose hosts serve one country keep their country group (or its `IPTV-<CC>`
sibling).

IP-literal hosts use `dip()` only (a DNS qname or a domain rule cannot match an
IP literal), and every domain is paired with its
`qname(full:) -> googledns_<group>` rule so its GeoDNS/CDN answer stays in the
region that carries the traffic. A host routed `direct` typically resolves
through `alidns`. This pairing is recommended, not mandatory:
`scripts/check_honk_pairing.py` (run by `make lint`) warns when a
`domain(full:)` has no `qname`, and fails only when a fragment names a resolver
that `00-default-routing.dae` does not declare, declares a `fallback`/`(must)`, or adds a
functional section. honk rejects a configuration that routes to an unknown
group, so add the resolver first when a new group appears.

The generator splits its output into `4*` chunks of at most 200 kB
(`--max-bytes`). rpcd's `file read` refuses any file of 256 KiB or more
(`RPC_FILE_MAX_SIZE`), and LuCI reads every `.dae` in the entry file's include
tree through it, so one oversized fragment makes the honk *Configuration* tab
report `Unable to read /etc/honk/config.dae: Not supported`. The first chunk
keeps the `--out` name and every later chunk increments the two-digit prefix
(`42-iptv-major-routing.dae`, `43-iptv-major-routing.dae`,
`44-iptv-major-routing.dae`, ...), which keeps the load order inside the
`4*-routing.dae` glob. Each chunk is a standalone file with its own `dns` and
`routing` blocks; honk merges them like any other include. A shrinking catalog
removes the stale chunks this generator wrote and leaves hand-written fragments
alone.

The `4*` slot is what makes an IPTV exact-host rule stick: a host the catalog
assigns to `TW` still wins even when its name is also listed in `geosite: cn`
(the fragment runs before `99-general-routing.dae`).

`1*-routing.dae` through `5*-routing.dae` have a short contract:

- No `fallback`. It is a field, so a fragment's `fallback` silently replaces the
  one in `config.dae`.
- No `(must)` rule. A `(must)` outside the entry file cannot restore precedence,
  and it makes Doona refuse an outbound-mode change because its catch-all would
  sit above it.
- No `group`, `global`, `subscription` or `include` section.
- Every `.dae` file must be reachable from `config.dae`. A copy under
  `config.d/` is not included by the current entry file and never takes effect.

`99-general-routing.dae` keeps the same no-fallback/no-must/no-functional-section
contract. It is the place for `geosite`/`geoip` catch-alls; a DNS block is
allowed but unnecessary unless the operator wants a region-specific answer.

### Proxied QUIC (UDP/443)

A subscription node that carries no UDP makes a proxied QUIC flow stall until
the client's own QUIC timer expires, which looks like "the whole network is
down" to a browser or app that tries HTTP/3 first. The node health exposes this
directly (`data`/`udp` unavailable in `/api/v1/nodes`), so when the pool has no
usable proxied UDP, block proxied QUIC ahead of the domain rules:

```dae
l4proto(udp) && dport(443) && !dip(geoip:cn) -> block
```

Clients then use TCP immediately, and CN destinations keep their native QUIC
because they are already direct. Do not block UDP/443 unconditionally when the
router itself carries CN QUIC (Douyin, live video) that works fine.

### Port-22 egress (SSH)

Not every subscription node carries outbound SSH. The `SSH` group in
`subscription.dae` holds the nodes verified to reach an HTTP service on port 22,
and `99-general-routing.dae` routes port 22 to it last:

```dae
l4proto(tcp) && dport(22) -> SSH
```

The rule sits after the CN direct rules, so domestic SSH keeps the native path;
private destinations stay direct through the `(must)` rules in `config.dae`.
`SSH` uses manual selection (`policy: select` with `default:` on one verified
node) and `final: direct`: honk never auto-switches to a node that starts
blocking port 22, and a missing selection degrades to a direct connection
instead of the HK fallback. Re-verify membership when the subscription's node
names change by probing through a temporary group whose `check_url` is
`http://portquiz.net:22/` and keeping the healthy leaves.

Doona's outbound-mode catch-all lands above every include, so an active Doona
mode overrides this rule together with the rest of the routing table.

### DNS and routing must agree

Some services resolve a regional edge through GeoDNS and then authorize the
client by its egress IP, or mint a token bound to that IP and region. Streaming
catalogues (BBC, Hulu, Disney, Netflix, Pluto), banks and fintechs (HSBC, N26,
iFAST, giffgaff), game stores (Steam, Epic, PlayStation) and region-gated AI
services all behave this way. Resolving those names through a different country
than the one carrying the traffic yields the wrong edge, the wrong catalogue,
or a rejected token.

`00-default-routing.dae` declares the DoH upstreams and the DNS fallback;
`1*-routing.dae`, `2*-routing.dae`, `3*-routing.dae` (including
`30-ai-routing.dae`), `4*-routing.dae`, `5*-routing.dae` and
`99-general-routing.dae` pair every
country, service or finance group that carries domain-routed traffic with its upstream
(`googledns_hk/us/uk/de/tw/sg/br/in/kr/my/ph/th/tr/ua/fin`) and mirror the
routing list in `dns.routing.request`. When adding a rule for such a site, add
both:

```dae
qname(geosite:n26) -> googledns_fin
domain(geosite:n26) -> FIN
```

`FIN` is the manual-select finance group with `final: HK`; `googledns_fin`
binds its DoH query to the same node group.

The pairing keeps a GeoDNS/CDN answer inside the region that carries the
traffic: the same name resolved through two configured upstreams returns
different edges (BBC's `vs-cmaf-pushb-uk-live.akamaized.net` answers with an
Akamai Hong Kong edge through `googledns_hk` and an Akamai London edge through
`googledns_uk`). A country-routed hostname without a DNS pairing is a defect even
when it is reachable, and a CN answer reached through a foreign resolver must
not be re-resolved with AliDNS: a response requery hands a country-routed name a
mainland address (as `pulltv1.wanfudaluye.com`, routed to TW, once did).

Country-gated live origins are usually third-party hosts outside the matching
`geosite` category (BBC's `*-uk-live.akamaized.net` is not in `geosite:bbc`), so
pair them explicitly. Rules that only repeat the fallback are dead weight: with
`fallback: googledns_hk`, a `qname(...) -> googledns_hk` line changes nothing.

**No public resolver is queried in plaintext.** AliDNS is reached over DoH
with an IP endpoint and an explicit SNI
(`https://223.5.5.5/dns-query?tls_server_name=dns.alidns.com`), every other
upstream is DoH through a proxy group, and the only plaintext upstream is the
loopback resolver. Name the AliDNS endpoint by IP, not by `dns.alidns.com`: an
upstream hostname is resolved through `global.bootstrap_resolver`, and with a
transparent DNS listener that bootstrap query can be routed back into honk and
fail (`bootstrap resolve 'dns.alidns.com'`). honk has no per-rule upstream
failover (one action names exactly one upstream declaration), so DNS resilience
comes from the pairing above — a flapping group affects only the names routed
through it — and from the group's own multi-node policy, not from a second
fallback entry. A group that carries a domain-routed name needs a live leaf;
honk never resolves that name through another region.

### Doona writes and the config layout

`experimental.native_api.config_write: true` is required for Doona to persist
changes such as the outbound-mode card; with it `false` the native API refuses
writes. honk's config provider stores the editable sources on disk and reports
their state. With the split deployed, `GET /api/v1/config` lists `config.dae`
as `kind: main`, `global.dae`, `subscription.dae`, `00-default-routing.dae`,
`40-iptv-major-routing.dae` and `99-general-routing.dae` as `kind: include`, with only
`experimental.dae` read-only (`listener_secret_source`).

`experimental.native_api.ui` must be `embedded`/`embedded-lite` or an existing
directory. A stale path such as `/usr/share/doona` makes honk exit with
`failed to inspect native UI directory: No such file or directory`, which
crash-loops the service and takes the LAN proxy down with it.

The broad routing catch-alls and their `qname` pairs live in
`99-general-routing.dae`, which loads after every operator fragment. The
upstreams, local-zone qnames and the DNS fallback stay in
`00-default-routing.dae`. The `fallback` is still a field in the entry file, not
a positional rule. Do not split the DNS fallback into a separate
`99-fallback-dns.dae`; a DNS block in `99-general-routing.dae` is for the broad
rules it carries, not a substitute for the DNS catch-alls or the fallback.

Reload semantics: `config.dae`, `subscription.dae`, `00-default-routing.dae` and every
`*-routing.dae` change notifies `Reload honk` (`/etc/init.d/honk reload` runs
`honk-core reload`/SIGHUP, which hot-reloads routing rules and groups).
`global.dae` and `experimental.dae` notify `Restart honk` because honk makes
their settings restart-owned. A restart-owned field such as `dns.bind` (kept in
the entry file) is rejected by SIGHUP and needs a manual restart; route rule
changes hot-reload.

Doona's outbound-mode card appends its catch-all
(`l4proto(tcp, udp) -> <outbound> # doona: outbound mode`) to the `routing`
section of the main source, and the native API marks only the entry file as
`kind: main` — every included file is `kind: include`. That is why `config.dae`
owns the `(must)` prefix and the `fallback`: a main source without a `routing`
section fails the write with `The main configuration has no routing section`,
and an ordinary rule above a `(must)` one fails it with `An ordinary rule comes
before a must rule in the routing block`. A hand-written Rule-mode catch-all
therefore belongs in the entry file, below its `(must)` rules. The write is
device-local: the next deploy restores the inventory copy.

LuCI's **Configuration** tab edits the main file and every file it pulls in with
`include` — one tab per file, each saved to its own file — so a `.dae` file that
is not included gets no tab. The tab labels are the paths relative to
`/etc/honk` (`config.dae`, `00-default-routing.dae`, `30-ai-routing.dae`, ...). Saving
while the service is on reloads it, but the next deploy overwrites the device
copies, so treat the inventory files as the source of truth.

### Configuration diagnostics

The Doona **Configuration** page lists honk's diagnostics for the accepted
configuration. Two of the codes come from the provider's subscription body and
never mean a mistake in the honk configuration:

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
`CONFIG_KERNEL_DYNAMIC_FTRACE`); no device or honk configuration setting changes it.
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

A dual-stack node pool needs none of that. `dns.ipversion_prefer: 0` in
`00-default-routing.dae` keeps both families in the answers — a preference of
`4` drops AAAA whenever an A answer exists — IPv6 is intercepted and routed like
IPv4, and a group without an IPv6-capable node still carries a dual-stack
destination over IPv4 (`no IPv6 alive node; falling back to IPv4 alive
candidates`). Never add `ipversion(6) -> block` to such a host: it drops every
IPv6 connection a client opens, including the ones honk cannot route by name.

Only an IPv4-only pool needs the fail-closed layout: keep LAN IPv6 off
(`network.interface.*.ip6assign: '0'`) and set AdGuard Home's `aaaa_disabled: true`
so the first resolver never returns an AAAA answer. If LAN IPv6 is handed out
while the pool stays IPv4-only, `ipversion(6) -> block` in
`00-default-routing.dae` is the guard; it is an ordinary rule, so it runs below
the entry file's `(must)` prefix. IPv6-only destinations need at least one
IPv6-capable node per group; dual-stack destinations do not.

The external-proxy path makes the same choice on the router side:
`external_proxy.sources6` empty keeps the client VLANs native, which then
requires `aaaa_disabled: true`, and `playbooks/validate_knobs.yml` fails the run
when the two disagree.

### AdGuard Home as the first resolver

The example keeps the router's AdGuard Home as the first resolver, so its
ad-blocking and query log see every client. Private destinations stay native:

```
dip(geoip:private) -> direct(must)
```

`must` is what keeps :53 away from honk's DNS module. honk listens on a loopback
address (`dns { bind: '127.0.0.1:53535' }`) and AGH forwards non-local names to
it (`dns.upstream_dns: [127.0.0.1:53535]`), while `*.<domain_suffix>` keeps
going to dnsmasq on `dhcp.dnsmasq.port`. Any local zone that still reaches
honk (e.g. `lan` when AGH has no explicit server for it) must point at dnsmasq,
not AGH, or the query loops AGH -> honk -> AGH. The watcher also keeps dnsmasq
free of a general public upstream, so it resolves only the zones AGH forwards
to it. The `adguardhome` and `honk` roles converge the switch: AGH enabled
keeps dnsmasq on `dhcp.dnsmasq.port` and starts AGH; AGH disabled stops it
and moves dnsmasq to 53, whether or not the `dhcp` slice is enabled. AGH
therefore depends on honk for external resolution, so its `fallback_dns`
carries direct resolvers (`223.5.5.5`, `119.29.29.29`): a stopped or crashed
honk (a refused connection) then degrades to direct resolution instead of
taking DNS down for the whole LAN. AGH only uses the
fallback when the upstream does not answer at all, so a honk that answers
`SERVFAIL` because every proxy node is down still fails closed;
`honk-dns-failover` treats that as unavailable and moves the resolver to AliDNS
after three failed probes. The fallback is a liveness net only — while honk
answers, DNS still follows the proxy groups, and a proxied name resolved
through the fallback can return a direct (possibly polluted) answer, so it
does not replace the proxy path.

Because AGH serves its own cache, honk does not see every query and cannot rely
on a DNS-derived domain. Keep `global.dial_mode` at `domain++` in this layout:
`domain` verifies each sniffed name against its own DNS answer first, and once
AGH answers from cache or a GeoDNS/CDN answer differs from the address the
client connected to, that reality check rejects the name and the service rules
silently fall back to the IP route (everything non-CN then exits the fallback
group). `domain++` routes on the sniffed SNI/Host instead.

Keep `dns.cache_optimistic` off (`false`): when a local-zone upstream such as
dnsmasq is restarting, AGH can fall back to a public resolver and cache a
negative `NXDOMAIN` for an internal hostname. Optimistic caching then keeps
serving that stale negative answer across retries even after dnsmasq is back,
whereas with the default TTL expiry the next lookup returns to the local
upstream.

### LAN resolver failover

`honk-dns-failover` is a procd watcher installed with `honk.enable`. It
identifies honk's DNS endpoint from the kernel's socket-to-process mapping
(`netstat -lnup -p`): an IPv4 UDP listener whose program is `honk-core`, with
a wildcard bind normalized to loopback. That address+port is persisted in
`/etc/honk/dns-upstream.endpoints` and is the only value it replaces — no
position in an upstream list is assumed. It manages the LAN resolver:

- AdGuard Home: the matching entry in `dns.upstream_dns`
  (`127.0.0.1:53535`), replaced by the direct marker `223.5.5.5:53` while honk
  is unavailable.
- dnsmasq: while AdGuard Home runs, dnsmasq is local-only — the watcher removes
  a general `list server` entry that matches the endpoint or the marker
  (`127.0.0.1#53535` / `223.5.5.5#53`) and sets `noresolv`, so a public name
  cannot bypass honk. While AdGuard Home does not run, the watcher adds the
  endpoint, or the marker when honk is unavailable, as a general `list server`
  entry in each `config dnsmasq` section (added when the section has none,
  replaced when it matches) and sets `noresolv`; this is the path when
  `adguardhome_enable` is false. A section with a different general upstream is
  left alone.

The `dhcp`, `adguardhome` and `honk` roles share the resolver task
(`roles/helpers/tasks/dns_resolver.yml`): it stops AGH when the slice is
disabled and, without the `dhcp` slice owning `/etc/config/dhcp`, moves dnsmasq
between 53 and `dhcp.dnsmasq.port`. The `dhcp` role renders the same port
when it manages the file.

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
Cloudflare over the HK group. LAN clients are answered by AdGuard Home, which
forwards non-local names to honk. Names the router itself answers (dnsmasq DHCP
hosts, local `address=` overrides) are not in public DNS, so they need an
explicit route back to dnsmasq (`udp://127.0.0.1:54` while AdGuard Home owns :53;
with AdGuard Home disabled, dnsmasq takes :53):

```
        local: 'udp://127.0.0.1:54' -> direct
        ...
        qname(suffix: internal, suffix: lan, suffix: home.arpa, ...) -> local
```

There is no "all local domains" form: suffix matching needs every zone spelled
out, so add one `suffix:` per zone the router answers. This is an edit to
`00-default-routing.dae` in the per-host inventory directory; the template
routes the special-use suffixes (`local`, `localdomain`, `localhost`, `invalid`,
`test`) there as well without claiming them in AdGuard Home. A query for a
special-use name that reaches honk therefore stays with dnsmasq instead of
going to a public resolver; AdGuard Home answers only the private zones it
forwards. For AdGuard Home, the local routes for zones declared in the DHCP
plan are generated automatically by the `adguardhome` role; static suffixes
(`corp`, `home`, `lan`, `private`, ...) remain explicit in the operator's
AdGuard YAML.

An internal service zone the operator owns (a public domain used split-horizon,
for example) belongs to dnsmasq as well: declare it in `dhcp.dnsmasq.address`,
which renders `address=/<domain>/<address>` into every dnsmasq instance; the
`adguardhome` role adds the matching `[/<domain>/]127.0.0.1:<dnsmasq port>`
route to AdGuard Home's upstreams automatically. Add one `suffix:` to the honk
`local` routing rule only when the zone must also be routed when a query reaches
honk directly; a dnsmasq address or host zone is answered before a query reaches
honk on both the AdGuard Home and dnsmasq-resolver paths, and must not be
duplicated in AdGuard Home's `upstream_dns`. A `$dnsrewrite` user rule is for a single ad-hoc pin, not a
zone — it carries one record type, duplicates addresses dnsmasq already owns,
and is easy to get subtly wrong (`||*.example.com^` does not match
`example.com`).

Upgrades arrive through the feed (`apk upgrade honk`); the LuCI page is
`Services → honk`.

### NFQUEUE cleanup

`honk.nfqueue_enable` (default `false`) is the operator gate. When enabled, the
role asserts `/etc/honk/global.dae` has `nfqueue_enable: true` and installs
`honk-nfqueue-guard`; with the knob off it removes the guard. NFQUEUE holds
ambiguous forwarded LAN UDP while honk owns the `inet honk_nfqueue` table
(queue 320). The table is reclaimed when honk starts, but a stopped or crashed
honk leaves it behind and queued LAN UDP is dropped while no listener exists.
The procd guard watches the `honk-core` process, procd's service state and the
kernel's NFQUEUE listener list: it deletes the table once honk is gone (both
signals down for two 5-second polls, ~10 seconds) or once a live honk has not
consumed queue 320 for 30 seconds (a wedged process). Stopping honk therefore
costs at most ~10 seconds of those packets, and neither a crash nor a stuck
process leaves the table blackholing LAN UDP.

honk is still alpha and attaches TC/cgroup hooks to the forwarding path on its
first start, so keep console or LuCI access available while enabling it on a
router that carries the management path.

## Monitoring (`monitoring.enable`)

Installs `prometheus-node-exporter-lua` plus one collector package per entry in
`monitoring.collectors` (for example `netstat`, `filesystem`, `openwrt`,
`ethtool`). The exporter's listen interface
(`monitoring.prometheus-node-exporter-lua.main.listen_interface`, default
`lan`) and port (9100) are rendered via UCI for the central Prometheus.

- `monitoring.system.log_ip` / `log_proto` (default `""` / `udp`) forward logd
  syslog to the central collector on port 5514 when `log_ip` is set.
- `snort3.metrics: true` with `snort3.enable` installs
  `/usr/lib/openwrt-iac/engine-metrics.py` and the `engine.lua` collector to
  publish Snort3 engine metrics through the node exporter; when unavailable the
  helper files are removed.
- The teardown slice stops/disables the exporter when `monitoring.enable` is
  false.

## Snort3 IDS (`snort3.enable`)

Installs the `snort3` and `libdaq3` packages, converges
`inventory/host_vars/<host>/.config/snort3/snort.lua` into
`/etc/snort/snort.lua` (the project owns the file, so a device-side edit is
overwritten on the next run), optionally refreshes the Snort rules selected by
`snort3.rules_source` into the assembled `/etc/snort/rules/snort3.rules`, validates
the configuration with `snort -T`, and enables the `snort` service. The seeded
configuration is passive IDS (`afpacket`) on `br-lan` with `HOME_NET
10.0.0.0/8`; edit the per-host config to change the interface or networks.
IPS/NFQUEUE is not wired by the role. `snort3.rules_source: community` uses the
free community rules; `snort3.rules_source: vrt` downloads the
registered/subscriber snapshot and keeps
only its text rules: only `rules/snort3-*.rules` are assembled, `soid:` rules
and `file_type:JAR` rules are dropped. That is **text-only VRT** (about 48k
rules); the compiled SO rules are not usable because the snapshot ships glibc
`.so` files and the OpenWrt package is musl with no compatible SO rules.
`snort3.rules_version` is the VRT snapshot matching the installed engine
(3.13 -> `31300`).

The registered and subscriber Oinkcode both live in
`vault_snort3_oinkcode`; there is no plaintext Oinkcode knob. With
`snort3.self_update: true` the role writes it to `/etc/snort/oinkcode` (0600)
and installs `/usr/sbin/snort3-rules-update` plus a daily cron entry; the
sensor refreshes its own rules and validates them with `snort -T` before
restarting Snort. The helper writes `/etc/snort/rules.update`
(`last_attempt`, `last_success`, `success`, `http_status`, `rules`), which
`engine-metrics.py` exposes as `snort3_rules_update_success`,
`snort3_rules_update_http_status`,
`snort3_rules_update_last_success_timestamp_seconds` and
`snort3_rules_age_seconds`; Grafana alerts on a rejected Oinkcode, a failed
update and stale rules. Keeping the code on the sensor is an explicit trade-off for
a single-admin setup: a compromised router or firmware backup exposes the
credential. Rotate it at snort.org if that happens.

For full VRT, a custom musl Snort build plus the SO rules compiled from
`so_rules/src` is required.

The official 25.12 feed has no `luci-app-snort`, so Snort3 has no LuCI page.
The seeded configuration enables `alert_json` (`/var/log/alert_json.txt`) and
`alert_syslog` (LuCI Status -> System Log), and the slice installs
`coreutils-sort` so `snort-mgr report` summarises incidents. A graphical view
needs an external collector or a third-party LuCI app.

`snort3.metrics: true` installs the same `engine-metrics.py` helper and reads
`perf_monitor_base.csv` (under `output.logdir`, `/var/log` in the seeded
configuration), which is why the seeded `snort.lua` enables `perf_monitor` at a
60 s interval. It publishes `snort3_packets_total`, `snort3_alerts_total`,
`snort3_drops_total` and `snort3_sessions_total` with `engine="snort3"`, plus
`snort3_engine_up` (1 while the process runs and the CSV is younger than 180 s),
`snort3_rules_info`/`snort3_rules_files`/`snort3_rules_count` from
`/etc/snort/rules.version`, and the forwarder counters.
`alert_json.txt` is rotated by `/etc/logrotate.d/snort3`; the CSV rolls at
`perf_monitor.max_file_size` (50 MiB in the seeded configuration).

### Shipping Snort3 alerts off the device (`snort3.forward`)

`/var/log` is tmpfs, so `snort3.forward.enable` runs the shared `fluent_bit`
role, which deploys Fluent Bit as the `fluent-bit` procd service. It tails
`alert_json.txt` with the JSON parser and sends `json_lines` (as
`application/json`, which the Fluent Bit HTTP input accepts) to `url` (Vector or
another NDJSON endpoint) or uses Fluent Bit's `loki` output. The tail database
lives in `/etc/fluent-bit/fluent-bit-snort3.db`; `max_pending_mb` maps to
Fluent Bit's `Mem_Buf_Limit`, and retry is unbounded. Fluent Bit's metrics
endpoint on `127.0.0.1:2021` feeds `snort3_forward_*`; the HTTP output sends
`vault_snort3_forward_token` as a bearer header when set. The Loki output uses
ingest time, while the OpenSearch path keeps the record's `seconds`/`alert_time`.
`alert_syslog` plus `monitoring.system.log_ip` remains the fallback path; see
[IDS observability stack](#ids-observability-stack) for the collector and
dashboard layout.

### IDS observability stack

Snort3 emits JSON-lines alert records: the forwarder POSTs them to a collector
(Vector, Loki, OpenObserve, VictoriaLogs, or an OpenSearch-compatible ingest
gateway), and Prometheus scrapes the node exporter `snort3_*` series. A
Vector -> OpenSearch -> OpenSearch Dashboards deployment maps the seeded alert
fields to the index schema (`timestamp`/`seconds` -> `@timestamp`, `src_addr` ->
`src_ip`, `sid` -> `signature_id`); Grafana is the metrics view, OpenSearch
Dashboards is for the alert documents.

`monitoring.system.log_ip` is the complementary path: it forwards `logd`
(dnsmasq, honk, firewall) to the same collector, which is what puts DNS and
system events on the IDS timeline.

## openNDS (`opennds.enable`)

A guest captive portal on `opennds.setup.gatewayinterface` (must be an enabled VLAN): the
`packages` slice installs `opennds` with `apk add --scripts=no` (plus
`lighttpd` with `lighttpd-mod-cgi`, `-access`, `-accesslog`, `php8-cgi` +
`php8-cli` for a local FAS), and the `opennds` slice rebuilds the UCI options,
deploys the local FAS assets and restarts only when the rendered config changed.
The package's post-install script otherwise enables and starts openNDS with the
default `br-lan` config before the guest interface exists, which blocks HTTP for
clients outside its DHCP leases (LuCI included); skipping the script keeps it
stopped until the slice has set `gatewayinterface` and the firewall hook. The
slice requires `network.enable`, `firewall.enable` and `dhcp.enable`, and
asserts the guest kernel device exists before it starts the service. The raw
`opennds.setup` options select a local FAS (a PHP FAS on the router,
`fas_secure_enabled: 2`) or a remote one (`fas_secure_enabled: 3`; set
`opennds.setup.fasremotefqdn` and `opennds.setup.fasport: 443`).
`vault_opennds_faskey` is auto-generated when the slice is enabled, and the
firewall/dhcp slices skip a captive-portal zone's blanket allows (see
[firewall.md](firewall.md)). openNDS hooks the kernel device behind
`opennds.setup.gatewayinterface` (resolved through UCI, e.g. `lan` -> `br-lan`),
and a local FAS also needs its port allowed for unauthenticated clients, so the
slice adds `allow tcp port <opennds.setup.fasport>` to `users_to_router`. A
port-based `opennds.setup.walledgarden_port_list` entry works with the stock
resolver; an FQDN-based `opennds.setup.walledgarden_fqdn_list` needs a dnsmasq built with
`nftset`/`ipset` (the `dnsmasq-full` package), so the slice refuses to run when
that list is set and the resolver cannot feed the set.

The package init script stages uncommitted changes to `network` (`wan6.proto`)
and, while the daemon initializes, to `dhcp` (`status.client` `address` and
`nds_*` nftset sections). The slice discards those staged changes after openNDS
reaches its control socket so the project-owned `network` and `dhcp` configs
stay authoritative and the next deploy remains idempotent; teardown force-stops
the daemon when its 60-second procd term timeout would otherwise leave it
running after the slice is disabled, removes the stale control socket, and
discards the staged changes.

## mDNS repeater (`mdns_repeater.enable`)

Installs `mdns-repeater` and renders `/etc/config/mdns_repeater`. The slice
bridges multicast DNS between 2..5 distinct enabled VLANs, so clients on one
VLAN can discover services advertised on another — for example a LAN client
finding an AirPrint/IPP printer on the `iot` VLAN. `mdns_repeater.main.interface`
names VLANs from `network.interface`; the role resolves each to its
`br-lan.<id>` bridge device and asserts the list is valid and active.

Knobs (defaults in `inventory/group_vars/all/services.yml`):

| Key | Default | Meaning |
| --- | --- | --- |
| `mdns_repeater.enable` | `false` | install and run mdns-repeater |
| `mdns_repeater.main.interface` | `[]` | 2..5 distinct enabled VLANs to repeat between |

The firewall remains default-deny: add router-input rules allowing UDP 5353 to
`224.0.0.251` from each repeated VLAN (for example `LAN-Allow-mDNS` and
`IOT-Allow-mDNS`). `external_proxy` never marks multicast or limited-broadcast
destinations, so mDNS is not sent to the proxy gateway when a repeated VLAN is
policy-routed. An ifup/ifupdate hook (`/etc/hotplug.d/iface/60-mdns-repeater`)
restarts the daemon when a repeated bridge device comes up or changes address,
so its multicast memberships follow a network restart. Disabling the slice stops
and disables the service and removes the hook through the `teardown` role.

## Traffic accounting (`traffic.enable`)

Installs `nlbwmon`, `luci-app-nlbwmon`, `vnstat2` and `luci-app-vnstat2` and
keeps their databases on persistent storage:

- `traffic.nlbwmon.enable` and `traffic.vnstat.enable` (both default `true`)
  toggle each service independently: disabling one stops and disables only that
  daemon and leaves the other running.
- `traffic.nlbwmon.database_directory` defaults to `/etc/nlbwmon`; nlbwmon
  accounts per-host bytes from conntrack.
- `traffic.vnstat.interface` is the raw `/etc/config/vnstat` interface list
  (one WAN interface, for example `[pppoe-wan]`); the database lives under
  `/etc/vnstat`.

No flow exporter (IPFIX, NetFlow or sFlow) is installed on the router. The
router keeps only its local per-host and per-interface counters; central flow
collection is not part of this project.
