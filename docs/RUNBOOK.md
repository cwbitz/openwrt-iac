# Runbook

Operational procedures for the OpenWrt device(s). Setup and variables live in
[`../README.md`](../README.md); the mandatory rules and conventions in
[`../AGENTS.md`](../AGENTS.md); design notes under [`docs/`](.).

## Manual verification on a disposable device

The cases `tests/` cannot cover: they need a real device, real radios and
destructive steps. Run them on a spare device reachable over SSH **and** the
console, with `/etc/config` copied off first, read-only checks first, destructive
ones last, and evidence under `/tmp/opencode/test-run-<stamp>/artifacts/<case>/`,
redacted. The expected result is the contract — a deviation is a defect to record,
not a reason to skip.

### Bootstrap and convergence

- [ ] `make prep HOST=<device> IP=<addr>`: inventory entry, comment-free
      `host_vars`, encrypted vault; the `CHANGE_ME_HOST_IP` placeholder is refused
      until replaced.
- [ ] `make dry-run` (check mode) previews templates, UCI and service modules
      without touching the device (package installs are skipped because the
      installed `apk` module cannot simulate without a refreshed index); with
      the Python runtime absent, provision it first with the internal
      `make python-install`.
- [ ] `make deploy` installs the Python runtime on first use and converges every
      enabled slice; a second run reports `changed=0` outside the documented
      non-idempotent steps.
- [ ] `/etc/openwrt-iac/python-packages` lists only the packages the bootstrap
      added; the internal `make python-remove` removes exactly those, leaves
      `/etc/config/*.orig` intact, and the next `make deploy` reinstalls the
      runtime.
- [ ] Disabling a service slice (`adguardhome_enable`, `honk.enable`,
      `mdns_repeater.enable`, `opennds.enable`, `monitoring_enable`,
      `snort3.enable`, `usteer.enable`, `traffic.enable`,
      `external_proxy.enable`) stops and disables its service(s) without
      touching the rest; re-enabling starts them again.
- [ ] Disabling a core slice (`network.enable`, `system_enable`,
      `packages_enable`, `wireless.enable`, `dhcp.enable`,
      `firewall.enable`) stops managing it: the last applied state keeps
      running (the documented way to keep a network while migrating), and
      re-enabling converges it again.

### Network, DHCP/DNS and wireless

- [ ] VLANs, bridge and WAN match the declared topology; the WAN protocol
      (PPPoE/DHCP/static/none) comes up and IPv6 follows `network.ipv6.enable`.
- [ ] The LAN management address behaves as documented: a change away from
      `ansible_host` fails the run with one actionable message, then
      `ansible_host` is updated and the next run converges; `make hostkeys`
      trusts the new address.
- [ ] dnsmasq answers DHCP and DNS on the LAN, odhcpd announces RAs, and AdGuard
      Home answers on its port when enabled.
- [ ] With `dhcp.dnsmasq.domain_search` non-empty, every `config dhcp` section
      carries `list dhcp_option_force '119,...'`; a LAN client after a DHCP
      renew resolves a `dev.internal` host by its bare name as well as its FQDN.
- [ ] Each `dhcp.dnsmasq.address` zone answers its A record and returns NODATA
      for AAAA (`dig @<lan-ip> AAAA <zone>` shows `NOERROR` with no answer), so
      IPv4-only resolvers (musl/Alpine containers) still use the A record.
- [ ] With `external_proxy.enable` and `failover.enable`: make the proxy
      host unreachable and wait `interval * failures` seconds; table `100`'s
      IPv4/IPv6 default route changes to the WAN gateway from the main table,
      clients on proxied VLANs still reach the internet through WAN, the proxy
      DNS upstream in AdGuard Home/dnsmasq changes to `failover.dns.fallback`
      and the affected resolver restarts. `logread` shows
      `external-proxy-failover`; with alerting enabled a down notification
      reaches ntfy. Restoring the proxy returns the route and DNS upstream after
      `interval * successes` seconds without a deploy, and logs/sends recovery.
- [ ] Each per-band SSID/security/roaming setting matches the declaration; a
      client associates and gets an address. A legacy 2.4 GHz client (printer,
      plug) associates on its WPA2 band and stays reachable.
- [ ] With `usteer.enable`, the service is running, `bss_transition=1` is on
      the SSID, and a dual-band client that starts on 2.4 GHz is steered to
      5 GHz (or ignores BTM and stays connected). A missing full `wpad-mbedtls`
      fails the run with an actionable message.
- [ ] With `mdns_repeater.enable`: `/etc/init.d/mdns-repeater` is running on
      the declared `br-lan.<id>` interfaces, and a LAN client discovers an
      AirPrint/IPP printer on the `iot` VLAN while the printer's DNS record
      resolves and TCP 631/9100/515 reach its host.
- [ ] Firewall zones and forwarding are as declared, and only the intended
      services are reachable from the WAN side.

### System, services and security

- [ ] Hostname, timezone, NTP and the package mirror are applied idempotently
      (`apk` path).
- [ ] Monitoring listens only on the declared interface and port; a probe from
      outside that interface fails.
- [ ] With `honk.enable`: the apk feed and `honk`/`luci-app-honk` install and a
      second run reports `changed=0`.
- [ ] A per-host `inventory/host_vars/<host>/.config/honk/*.dae` set is deployed
      to `/etc/honk/` (converge), a second run reports `changed=0`, and an edit
      made in Doona/LuCI is overwritten by the next deploy.
- [ ] `global.dae` lists every active `br-lan.<id>` device on `lan_interface`,
      a client on each active VLAN reaches a proxied site through the proxy exit
      (not the WAN address), and `honk.config.enabled` is `1` so honk runs after
      a reboot.
- [ ] A `40-iptv-major-routing.dae` (or `wifi-call-routing.dae`) fragment copied into
      `inventory/host_vars/<host>/.config/honk/` is deployed and loaded after
      `00-default-routing.dae` and before `99-general-routing.dae`; a routing-only
      change reloads honk (SIGHUP) without a restart, while a `global.dae`/`experimental.dae` change restarts it.
- [ ] A domain routed to a proxy group resolves through that group's DoH
      upstream (`dns.routing.request` mirrors `routing`); a direct/CN domain
      resolves through AliDNS.
- [ ] With `honk.nfqueue_enable: true` and `nfqueue_enable: true` in
      `global.dae`: stopping honk (`/etc/init.d/honk stop`)
      removes `inet honk_nfqueue` within ~10 seconds (the `honk-nfqueue-guard`
      procd service) and LAN UDP resumes; a SIGKILLed but wedged honk is
      cleaned up within ~30 seconds; starting honk recreates the table.
- [ ] With `honk.enable`: stopping honk leaves LAN DNS resolving
      (`fallback_dns` answers, then `honk-dns-failover` replaces the endpoint it
      confirmed from `netstat -p` with AliDNS within ~10 seconds) instead of
      blackholing the LAN; starting honk moves the resolver back to the endpoint
      honk actually listens on and resolution to its proxy groups.
- [ ] With `honk.enable` and `adguardhome_enable: false`: AGH is stopped,
      dnsmasq moves to 53, and the same switch happens in the `config dnsmasq`
      section's general `list server` entry; a running honk that answers
      `SERVFAIL` to the watcher's probe moves to AliDNS after three probes and
      back after two good ones.
- [ ] The managed `config.dae` and its split files start honk, the Doona UI
      answers on its `native_api.listen` address with the configured token (and
      refuses an unauthenticated API call), and LAN clients resolve a local zone
      listed in `00-default-routing.dae`'s DNS routing block.
- [ ] Restoring the local backup of the per-host `.config/honk/` inventory files
      plus `/etc/config/honk` brings an upgraded/reset device back to the same
      service state.
- [ ] With `snort3.enable`: `/etc/snort/snort.lua` matches the per-host
      `.config/snort3/snort.lua` (a device edit is overwritten on the next
      deploy), `/etc/snort/rules/snort3.rules` is non-empty and carries the
      expected `sid:` entries, `snort -T -c /etc/snort/snort.lua` is clean, the
      `snort` service is enabled and captures on the declared interface, and a
      second run with `snort3.update_rules: false` reports `changed=0`.
- [ ] With `snort3.enable`: `/var/log/alert_json.txt` receives one JSON record
      per alert (`logread` carries the same event through `alert_syslog`),
      `snort-mgr report` summarises them, and the logrotate policy rotates
      `alert_json.txt` at `snort3.log_rotate_max_size` without stopping the
      service while `perf_monitor_base.csv` rolls at `perf_monitor.max_file_size`.
- [ ] With `snort3.forward.enable`: `fluent-bit` runs, the collector
      receives alert records,
      `/etc/fluent-bit/fluent-bit-snort3.db` advances, and
      `snort3_forward_up{engine="snort3"}` is 1 with
      `snort3_forward_dropped_total` flat.
- [ ] With `snort3.metrics: true`: `/var/log/perf_monitor_base.csv` refreshes,
      the node exporter exposes `snort3_*` with `engine="snort3"` and
      `snort3_engine_up 1`, and `snort3_rules_info`/`snort3_rules_files`/
      `snort3_rules_count` match `/etc/snort/rules.version`.
- [ ] The external IDS views show Snort3 alerts: OSD `Snort3 IDS (OpenSearch)`
      and the Grafana `Snort3` dashboard plus the `Anomaly detector results`
      panel; the OSD monitor delivers to `snort_alerts`.
- [ ] The forwarder uses the package `fluent-bit` service with the Snort3
      configuration (tail database `/etc/fluent-bit/fluent-bit-snort3.db`,
      metrics on `127.0.0.1:2021`), sending `application/json` bodies the
      collector accepts.
- [ ] With SSH hardening enabled: password login is refused, keyed login works,
      and a broken key setup keeps the previous config.
- [ ] The vault is `0600` and encrypted; `make view`/`edit` work and a
      no-op edit stays sorted; `-vvv` shows no secret value.
- [ ] the internal `make lint` and `make test` are green; `git ls-files` shows
      only `example/` under `inventory/host_vars`.

### Recovery and contracts

- [ ] After a deliberately wrong firewall/VLAN slice, the console recovers the
      device and a re-run from a fixed config converges.
- [ ] `AGENTS.md`, `docs/` and this runbook match observed behaviour; a
      contradiction is recorded as a defect.

### Slice-order and firmware pitfalls (device-side)

- [ ] The `firewall` slice loads on this firmware: run `fw4 check` right after
      the first deploy. fw4 accepts only symbolic reject codes
      (`tcp-reset`, `port-unreachable`, `admin-prohibited`, `host-unreachable`,
      `no-route`); a numeric `tcp_reject_code`/`any_reject_code` makes the
      restart refuse to load the ruleset ("The rendered ruleset contains
      errors"), which leaves the previous ruleset running and no firewall after
      a reboot.
- [ ] The `dhcp` slice leaves a working resolver on port 53: when
      `adguardhome_enable` is true, dnsmasq moves to `dhcp.dnsmasq.port` and
      AdGuard Home must own 53. Deploying `dhcp` without `adguardhome` leaves
      53 empty and breaks DNS for every VLAN; the slice now fails the run with
      that guidance instead of reporting success.
