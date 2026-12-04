# Services

Opt-in services are `<service>_enabled` toggles (default off) whose slice
installs the package and injects/commits its config.

A disabled service slice is converged off: the `teardown` role stops and
disables its service(s) without deleting their data or configuration, so a
listener cannot stay behind after the operator turns the slice off. Re-enabling
the slice starts it again.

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
(e.g. `wireless.py` checks for a full `wpad-mbedtls` and disables 802.11k/v with
an explicit warning when it is absent). A requested WPA mode that genuinely
cannot work (SAE without a SAE-capable wpad) still fails loudly.

## usteer (`usteer.enabled`)

Installs `usteer` from the system feed and renders `/etc/config/usteer`. usteer
is the client-steering daemon: it uses hostapd's 802.11k/v/BTM to move a client
to a better AP or band (for a single AP, from 2.4 GHz to 5 GHz) instead of
kicking it blindly.

Requirements:

- a full `wpad-mbedtls` (or `wpad-openssl`) and `roaming.bss_transition: true`
  on the SSID. The role asserts the wireless role's detected `features.full`;
  `validate_knobs.yml` also requires `wireless.enabled`;
- the steering network (`usteer.network`) must be a configured network, and
  every `usteer.ssid_list` entry must be one of the wireless SSIDs.

Knobs (defaults are in `inventory/group_vars/all/services.yml`):

| Key | Default | Meaning |
| --- | --- | --- |
| `enabled` | `false` | install/run usteer (teardown stops it when false) |
| `network` | `lan` | interface used for inter-AP state exchange |
| `syslog` / `debug_level` | `true` / `2` | logging |
| `local_mode` / `ipv6` | `false` | no inter-AP exchange / IPv6 exchange |
| `aggressiveness` | `1` | 0 = no BTM, 1 = passive BTM, 2..4 = increasingly aggressive |
| `band_steering_interval` | `30000` | ms between band-steering decisions; 0 disables |
| `band_steering_min_snr` | `-60` | minimum signal to steer to a higher band |
| `band_steering_signal_threshold` | `5` | minimum signal delta before steering |
| `min_connect_snr` / `min_snr` | `0` | 0 disables the corresponding kick policy |
| `roam_trigger_snr` | `0` | 0 disables forced roaming |
| `ssid_list` | `[]` | empty = every SSID; restrict steering with a list |

`bss_transition` is a hostapd/interface option (`wireless.interfaces`), not a
usteer option; usteer's `aggressiveness` decides whether it sends BTM requests.
A client that ignores BTM simply keeps its current band.

## AdGuard Home (`adguardhome_enabled`)

Installs AdGuard Home and **converges** `/etc/adguardhome/adguardhome.yaml` from
`inventory/host_vars/<host>/.config/adguardhome/AdGuardHome.yaml` on every run
(template: `inventory/host_vars/example/.config/adguardhome/AdGuardHome.yaml`).
The project owns the file, so upstreams, the private PTR resolver, filters,
rewrites and the admin account are edited in the per-host source, not in the UI. The
seeded YAML's `schema_version` MUST be >= the schema the installed AGH ships, or
it crash-loops on startup. Enable it together with `dhcp.enabled` (the dhcp
slice moves dnsmasq off `:53`).


## honk (`honk.enabled`)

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
    2*-routing.dae
    99-custom-routing.dae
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
  fragment (`ipversion(6) -> block`, the router's own daemons). The broad
  domain/geoip catch-alls live in `99-custom-routing.dae`.
- `2*-routing.dae` — the operator's exact-host slot. It loads after the safety
  rules and before the broad rules, so a measured host wins even when it is also
  in `geosite:cn`. DNS is optional: a `dns` block in this file is merged by
  honk; a `domain(full:)` without a `qname` is only a warning.
- `99-custom-routing.dae` — the broad catch-alls. It loads last, so an exact-host
  rule in a `2*` fragment overrides it. DNS is allowed here too; if omitted, the
  name follows the regular DNS fallback.

The role fails with an actionable message when a required file is missing;
`2*-routing.dae` and `99-custom-routing.dae` extension files are optional.

### LAN interfaces

`global.lan_interface` lists the devices whose hooks intercept LAN-forwarded
traffic. The `network` slice builds a VLAN-filtering bridge, so every subnet
lives on its own `br-lan.<id>` device and a hook on `br-lan` alone sees no
tagged frame: that VLAN then connects directly, and every proxied site on it
times out while the router's own traffic still works. List every active VLAN
device (`network.interfaces` plus the always-on `lan`), comma separated. The slice
asserts the list covers the active VLANs before it deploys the configuration,
so a missing device fails the run instead of silently degrading the proxy.

The slice sets `honk.config.enabled` from `honk.start_at_boot` (default `true`):
the rc.d link alone does not start honk at boot, because the init script gates
`boot()` on that UCI option.

### Routing extensions

honk merges the entry file's own sections first, then the includes in
declaration order. Every routing-rule fragment ends in `-routing.dae`:

- `2*-routing.dae` is the operator's exact-host slot. It may contain any
  routing rules, and it may carry a `dns` block or not. The operator chooses:
  if the DNS pairing is written, honk merges it and the name resolves through
  that region; if it is omitted, the name uses the normal DNS fallback. The
  checker only warns about a missing pairing.
- `99-custom-routing.dae` is the broad catch-all slot. It loads after every `2*`
  fragment, so those exact rules override it. It may also carry DNS; the
  checker only verifies that any resolver named there is declared in
  `00-default-routing.dae`.

Both are copied into `inventory/host_vars/<host>/.config/honk/` and deployed
like any other file. A new operator fragment starts with `2` (for example
`22-iptv-routing.dae`); a new broad fragment starts with `99` (for example
`99-custom-routing.dae`).

The IPTV fragments (`2*-iptv-major-routing.dae` and
`40-iptv-minor-routing.dae`) are generated by the Dispatcharr project, which
owns the channel metadata: run
`HOST=<host> DEFAULTS=<this host's 00-default-routing.dae> RESOLVE=1 scripts/apps/iptv.sh routing`
there and copy only the produced `*.dae` files into
`inventory/host_vars/<host>/.config/honk/` before deploying. The generator's
input lists — `iptv-routing-exclude.txt`, `iptv-shared-hosts.txt`,
`iptv-direct-hosts.txt`, `iptv-group-hosts.txt` and `iptv-guide-hosts.txt` —
stay in that project's `.config/dispatcharr/honk/`, where they remain the
reference for the next generation: the role deploys `*.dae` only, so nothing
here reads or ships them. Each stream host maps to its channel's country group;
a country without a declared group keeps the `config.dae` HK fallback. A host
shared by several countries takes the `IPTV` group (`SHARED_GROUP`), because
one host cannot be split per channel;
`iptv-group-hosts.txt` pins such a host to an explicit group instead (one
`<host|*.suffix> <GROUP>` line, the group must exist here as `googledns_<name>`).
`CN` has no proxy group: Chinese channels are left to the existing `geosite:cn` /
`suffix:cn` / `dip(geoip:cn)` direct rules. Exact hosts listed in the exclude
file are omitted and delegated to their existing set (CBS, Google ad hosts,
category-dev). `RESOLVE=1` follows one representative URL per non-fallback host;
`RESOLVE_ALL=1` follows every unique URL. Both add the redirect target plus the
master/variant/segment hosts to the same group, make network requests, and keep
the catalog mapping when a probe fails.
A host that serves channels of several countries (Pluto's `jmp2.uk`, MTV, ...)
cannot be split per channel, so the Dispatcharr generator sends it to the
`IPTV` group: a `policy: select` group over the same node filter as
`ALL-MANUAL`, with its own selection. `00-default-routing.dae` declares
`googledns_iptv -> IPTV`, so the DoH query leaves through the node selected
there — switching that selection moves the DNS egress with the traffic. Channels
whose hosts serve one country keep their country group.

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

The generator splits its output into `2*` chunks of at most 200 kB
(`--max-bytes`). rpcd's `file read` refuses any file of 256 KiB or more
(`RPC_FILE_MAX_SIZE`), and LuCI reads every `.dae` in the entry file's include
tree through it, so one oversized fragment makes the honk *Configuration* tab
report `Unable to read /etc/honk/config.dae: Not supported`. The first chunk
keeps the `--out` name and every later chunk increments the two-digit prefix
(`22-iptv-routing.dae`, `23-iptv-routing.dae`, `24-iptv-routing.dae`, ...),
which keeps the load order inside the `2*-routing.dae` glob. Each chunk is a
standalone file with its own `dns` and `routing` blocks; honk merges them like
any other include. A shrinking catalog removes the stale chunks this generator
wrote and leaves hand-written fragments alone.

The `2*` slot is what makes an exact host rule stick: a host the catalog assigns
to `TW` still wins even when its name is also listed in `geosite: cn` (the
fragment runs before `99-custom-routing.dae`).

`2*-routing.dae` has a short contract:

- No `fallback`. It is a field, so a fragment's `fallback` silently replaces the
  one in `config.dae`.
- No `(must)` rule. A `(must)` outside the entry file cannot restore precedence,
  and it makes Doona refuse an outbound-mode change because its catch-all would
  sit above it.
- No `group`, `global`, `subscription` or `include` section.
- Every `.dae` file must be reachable from `config.dae`. A copy under
  `config.d/` is not included by the current entry file and never takes effect.

`99-custom-routing.dae` keeps the same no-fallback/no-must/no-functional-section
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
`subscription.dae` holds the nodes verified to reach an HTTP service on port 22
(PortQuiz, `http://portquiz.net:22/`) plus the self-built `ColoCrossing-*`
nodes, and `99-custom-routing.dae` routes port 22 to it last:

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
`99-custom-routing.dae` pairs every broad group that carries domain-routed
traffic with its upstream (`googledns_hk/us/uk/de/tw/sg/br/in/kr/my/ph/th/tr/ua`)
and mirrors the routing list in `dns.routing.request`. When adding a rule for
such a site, add both:

```dae
qname(geosite:n26) -> googledns_de
domain(geosite:n26) -> DE
```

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
`22-iptv-routing.dae` and `99-custom-routing.dae` as `kind: include`, with only
`experimental.dae` read-only (`listener_secret_source`).

`experimental.native_api.ui` must be `embedded`/`embedded-lite` or an existing
directory. A stale path such as `/usr/share/doona` makes honk exit with
`failed to inspect native UI directory: No such file or directory`, which
crash-loops the service and takes the LAN proxy down with it.

The broad routing catch-alls and their `qname` pairs live in
`99-custom-routing.dae`, which loads after every operator fragment. The
upstreams, local-zone qnames and the DNS fallback stay in
`00-default-routing.dae`. The `fallback` is still a field in the entry file, not
a positional rule. Do not split the DNS fallback into a separate
`99-fallback-dns.dae`; a DNS block in `99-custom-routing.dae` is for the broad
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
`/etc/honk` (`config.dae`, `00-default-routing.dae`, `22-iptv-routing.dae`, ...). Saving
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

For an IPv4-only node pool, keep LAN IPv6 off (`network.interfaces.*.ipv6: false`)
and set AdGuard Home's `aaaa_disabled: true` so the first resolver never returns
an AAAA answer. If LAN IPv6 is handed out while the pool stays IPv4-only, add
`ipversion(6) -> block` to `00-default-routing.dae` as a fail-closed guard; it is an
ordinary rule, so it runs below the entry file's `(must)` prefix.
`dns.ipversion_prefer: 4` only prefers A when an A answer is already known and
is not a hard guarantee. IPv6-only destinations need at least one IPv6-capable
node per group; dual-stack destinations do not.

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

### LAN resolver failover

`honk-dns-failover` is a procd watcher installed with `honk.enabled`. It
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
  `adguardhome_enabled` is false. A section with a different general upstream is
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
forwards `corp`, `home`, `home.arpa`, `internal`, `intranet`, `lan` and
`private` to dnsmasq in AdGuard Home, and routes the special-use suffixes
(`local`, `localdomain`, `localhost`, `invalid`, `test`) there as well without
claiming them in AdGuard Home. A query for a special-use name that reaches honk
therefore stays with dnsmasq instead of going to a public resolver; AdGuard Home
answers only the private zones it explicitly forwards.

An internal service zone the operator owns (a public domain used split-horizon,
for example) belongs to dnsmasq as well: declare it in `dhcp.dnsmasq.addresses`,
which renders `address=/<domain>/<address>` into every dnsmasq instance, and add
`[/<domain>/]127.0.0.1:54` to AdGuard Home's upstreams plus one `suffix:` to the
honk `local` routing rule. Write the zone once, in the authoritative server; a
`$dnsrewrite` user rule is for a single ad-hoc pin, not a zone — it carries one
record type, duplicates addresses dnsmasq already owns, and is easy to get
subtly wrong (`||*.example.com^` does not match `example.com`).

Upgrades arrive through the feed (`apk upgrade honk`); the LuCI page is
`Services → honk`.

### NFQUEUE cleanup

`global.nfqueue_enable` (honk's own default is `true`) holds ambiguous
forwarded LAN UDP in NFQUEUE — honk owns the `inet honk_nfqueue` table (queue
320). The table is reclaimed when honk starts, but a stopped or crashed honk
leaves it behind and queued LAN UDP is dropped while no listener exists. While
`honk.enabled`, the role also installs `honk-nfqueue-guard`: a procd service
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

## Snort3 IDS (`snort3.enabled`)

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
`so_rules/src` is required. `snort3.enabled` and
`suricata.enabled` are mutually exclusive: the knob validation gate rejects a
host that enables both.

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

`/var/log` is tmpfs, so `snort3.forward.enabled` runs the shared `fluent_bit`
role, which deploys Fluent Bit as the `fluent-bit` procd service. It tails
`alert_json.txt` with the JSON parser and sends `json_lines` to `url` (Vector or
another NDJSON endpoint) or uses Fluent Bit's `loki` output. The tail database
lives in `/etc/fluent-bit/fluent-bit-snort3.db`; `max_pending_mb` maps to
Fluent Bit's `Mem_Buf_Limit`, and retry is unbounded. Fluent Bit's metrics
endpoint on `127.0.0.1:2021` feeds `snort3_forward_*`; the HTTP output sends
`vault_snort3_forward_token` as a bearer header when set. The Loki output uses
ingest time, while the OpenSearch path keeps the record's `seconds`/`alert_time`.
`alert_syslog` plus `monitoring.syslog_target` remains the fallback path; see
[IDS observability stack](#ids-observability-stack) for the shared collector and
dashboard layout.

## Suricata IDS (`suricata.enabled`)

Requires the `suricata` package built into the firmware from the
[gromfeeds](https://github.com/Grommish/gromfeeds) **source** feed (Suricata 8
with AF_PACKET). gromfeeds is a build-time feed, not an apk repository:
`apk add suricata` against the official feeds or a custom binary feed does not
install it, and the slice never tries. Build the image with the package
selected — see [firmware.md](firmware.md), which recommends
[cwbitz/openwrt-source-builder-iac](https://github.com/cwbitz/openwrt-source-builder-iac)
for the build. The slice then converges
`inventory/host_vars/<host>/.config/suricata/suricata.yaml` into
`/etc/suricata/suricata.yaml` (the project owns the file, so a device-side edit
is overwritten on the next run), writes the `/etc/config/suricata` UCI section,
refreshes the selected Emerging Threats Open tier into `/etc/suricata/rules`,
validates with `suricata -T`, and enables the `suricata` service.

`suricata.interface` is a UCI interface name (`lan`, `guest`, ...) resolved to
its kernel device through `uci get network.<name>.device`, or a kernel device
such as `br-lan`. The slice runs passively (`af-packet`) on that device; IPS /
NFQUEUE is not wired.

`suricata.rules_tier` is a project/package convention, not a Suricata setting:
upstream Suricata only knows the files listed in `rule-files`, and the gromfeeds
LuCI package introduces the `0`-`3` names. This slice defines its own category
lists: `0` built-in event rules only, `1` minimal (exploit, malware, mobile
malware, web server, coinminer), `2` standard (adds DoS, DNS, scan, worm,
user-agent, attack-response and adware/PUP rules), `3` every `.rules` file in the
ET Open archive. Tier 1 is the default. `suricata.update_rules` refreshes the set
from `suricata.rule_base_url` on every run; the base path must match the
installed Suricata major.minor (`.../open/suricata-8.0` for this package).
Tier 3 needs overlay space for the full archive, so keep tier 1 or 2 on a device
with a small overlay. The archive's `classification.config` is not installed:
the package's version-matched file stays in place.

Rules live in `/etc/suricata/rules` so they survive a reboot. The package's
`suricata-rules` helper is not used: it downloads into the tmpfs
`/var/lib/suricata/rules`, which the seeded configuration does not load, and its
tier lists name several files that the current feed does not serve. The slice
sets `rules_autoupdate 0` and removes a stale `suricata-autoupdate` cron line, so
Ansible is the single owner of the rule set. Each refresh records the installed
file names in `/etc/suricata/rules.managed`; a shrinking tier removes
every managed file (including the archive's non-`emerging-` files such as `botcc`
and `dshield`) and any legacy `emerging-*.rules`, while files Ansible never
installed survive.

The slice's interface to a future rule-management package is fixed by these
paths: the persistent rule directory `/etc/suricata/rules`, the version file
`/etc/suricata/rules.version` (`tier`, `files`, `base`, read by
`suricata_rules_info`), and the managed list `/etc/suricata/rules.managed`.
A package that takes over rule management must keep the directory configurable
and persistent, replace the set atomically without touching files it does not
own, and leave no auto-update cron of its own when Ansible drives the refresh;
`suricata.rules_tier`, `suricata.update_rules` and `suricata.rule_base_url` stay
the operator surface.

The seeded configuration keeps the package's `classification.config` and owns
`threshold.config` (from the host's `.config/suricata/threshold.config`, which
rate-limits the built-in stream events). EVE JSON goes to
`/var/log/suricata/eve.json` rather than syslog, so `logread` carries the engine
log only and per-alert JSON does not rotate the syslog ring buffer out within
minutes. The seeded `types` block emits `alert` plus field-minimal `dns`, `tls`
and `http` records; unidirectional `flow` records stay commented out because
their volume grows with every connection rather than every alert. `anomaly` and
the EVE `stats` type stay off, and the separate `stats` output is enabled and
rewritten in place every five minutes, so `stats.log` holds one ~10 KB snapshot.

`suricata.metrics: true` publishes the engine counters through the node
exporter: the `monitoring` slice installs `engine-metrics.py` (which reads
`/var/log/suricata/stats.log`) plus the `engine.lua` collector shim, and exposes
`suricata_packets_total`, `suricata_bytes_total`, `suricata_alerts_total`,
`suricata_drops_total` and `suricata_flows_total` with `engine="suricata"`, plus `suricata_engine_up` (1 while
`stats.log` is younger than 600 s). Metrics and the stats output are
coupled: with the output disabled the counters read zero, and with `metrics`
off the helper is not installed.

The AF_PACKET source skips kernel checksum validation, which a proxied TUN
egress would otherwise report as a decode error on every QUIC flow, and
`threshold.config` suppresses the truncated-packet events that offloaded bridge
traffic produces on every GSO burst. Expect the `dns`/`tls`/`http` records to
raise the log volume well above the alert-only baseline; on a device with a
small RAM-backed `/var/log`, leave `flow` off. `suricata.enabled` and
`snort3.enabled` are mutually exclusive; the knob validation gate rejects a host
that enables both.

### Shipping EVE off the device (`suricata.forward`)

`/var/log` is tmpfs, so records only survive a reboot if they leave the device.
`suricata.forward.enabled` runs the shared `fluent_bit` role, which deploys
Fluent Bit as the `fluent-bit` procd service. It tails `eve.json` with the
JSON parser and sends `json_lines` to `url` (Vector or another NDJSON endpoint)
or uses Fluent Bit's `loki` output. The tail database lives in
`/etc/fluent-bit/fluent-bit-snort3.db`; `max_pending_mb` maps to Fluent Bit's
`Mem_Buf_Limit`, and retry is unbounded. The metrics endpoint on
`127.0.0.1:2021` feeds `suricata_forward_events_total`,
`suricata_forward_dropped_total` and `suricata_forward_up`, so a stalled shipper
is visible as a flat events line and `suricata_forward_up 0`.
`vault_suricata_forward_token` is sent as a bearer header for the HTTP output;
the Loki output uses ingest time. Snort3 uses the same role as a separate
`fluent-bit` instance; the two engines do not share state.

`monitoring.syslog_target` is the complementary path: it forwards `logd`
(dnsmasq, honk, firewall) to the same collector, which is what puts DNS and
system events on the IDS timeline. Suricata's own `filetype: syslog` EVE output
would do the same job in one hop but is unreliable on the 8.0 package.

### IDS observability stack

Both engines emit JSON-lines records, so one pipeline serves both: the forwarder
POSTs to a collector (Vector, Loki, OpenObserve, VictoriaLogs, or an
OpenSearch-compatible ingest gateway), and Prometheus scrapes the node exporter
`<engine>_*` series. A Vector -> OpenSearch -> OpenSearch Dashboards deployment can
reuse the Suricata dashboard only after field normalization (`src_addr` ->
`src_ip`, `seconds` -> `@timestamp`, `sid` -> `signature_id`, and the
engine-specific `action` values); without it, keep one index pattern per engine
and copy the saved objects. Grafana is the metrics view in both cases;
OpenSearch Dashboards is for the alert documents.

### Rule set version and PCAP (`suricata.pcap`)

`suricata.update_rules: true` writes `/etc/suricata/rules.version`
(`tier`, `files`, `base`) after a refresh; the collector exposes it as
`suricata_rules_info`/`suricata_rules_files`, so "which ET Open snapshot is on the device"
is answerable without SSH.

`suricata.pcap` is a forensic ring on persistent storage: the slice creates
`pcap.dir` and warns when `.config/suricata/suricata.yaml` still has `pcap-log`
disabled. Keep `pcap.limit_mb`/`pcap.max_files` in step with the `limit` and
`max-files` in that block. EVE carries `community_id`, so an alert can be
pivoted to the packet that produced it (`communityId=<id>` in an Arkime-style
index, or the pcap ring by time window).

## openNDS (`opennds.enabled`)

A guest captive portal on `opennds.interface` (must be an enabled VLAN): the
`packages` slice installs `opennds` with `apk add --scripts=no` (plus
`lighttpd` with `lighttpd-mod-cgi`, `-access`, `-accesslog`, `php8-cgi` +
`php8-cli` for a local FAS), and the `opennds` slice rebuilds the UCI options,
deploys the local FAS assets and restarts only when the rendered config changed.
The package's post-install script otherwise enables and starts openNDS with the
default `br-lan` config before the guest interface exists, which blocks HTTP for
clients outside its DHCP leases (LuCI included); skipping the script keeps it
stopped until the slice has set `gatewayinterface` and the firewall hook. The
slice requires `network.enabled`, `firewall.enabled` and `dhcp.enabled`, and
asserts the guest kernel device exists before it starts the service. `opennds.fas_mode` is
`local` (a PHP FAS on the router, `fas_secure 2`) or `remote` (an external HTTPS
FAS, `fas_secure 3`; also set `opennds.fas_host`, `opennds.fas_port: 443`).
`vault_opennds_faskey` is auto-generated when the slice is enabled, and the
firewall/dhcp slices skip a captive-portal zone's blanket allows (see
[firewall.md](firewall.md)). openNDS hooks the kernel device behind
`opennds.interface` (resolved through UCI, e.g. `lan` -> `br-lan`), and a local
FAS also needs its port allowed for unauthenticated clients, so the slice adds
`allow tcp port <opennds.fas_port>` to `users_to_router`. A port-based
`opennds.walled_garden_ports` entry works with the stock resolver; an
FQDN-based `opennds.walled_garden_fqdn` needs a dnsmasq built with
`nftset`/`ipset` (the `dnsmasq-full` package), so the slice refuses to run when
that list is set and the resolver cannot feed the set.
