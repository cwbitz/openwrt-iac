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
- [ ] `make dry-run` (check mode) previews templates and modules without touching
      the device; with the Python runtime absent, provision it first with the
      internal `make python-install`.
- [ ] `make deploy` installs the Python runtime on first use and converges every
      enabled slice; a second run reports `changed=0` outside the documented
      non-idempotent steps.
- [ ] `/etc/openwrt-iac/python-packages` lists only the packages the bootstrap
      added; the internal `make python-remove` removes exactly those, leaves
      `/etc/config/*.orig` intact, and the next `make deploy` reinstalls the
      runtime.
- [ ] Disabling a service slice (`adguardhome_enabled`, `honk.enabled`,
      `opennds.enabled`, `snort3.enabled`, `suricata.enabled`,
      `monitoring_enabled`) stops and disables its service(s) without touching
      the rest; re-enabling starts them again.
- [ ] Disabling a core slice (`network.enabled`, `system_enabled`,
      `packages_enabled`, `wireless.enabled`, `dhcp.enabled`,
      `firewall.enabled`) stops managing it: the last applied state keeps
      running (the documented way to keep a network while migrating), and
      re-enabling converges it again.

### Network, DHCP/DNS and wireless

- [ ] VLANs, bridge and WAN match the declared topology; the WAN protocol
      (PPPoE/DHCP/static/none) comes up and IPv6 follows `network.ipv6.enabled`.
- [ ] The LAN management address behaves as documented: a change away from
      `ansible_host` fails the run with one actionable message, then
      `ansible_host` is updated and the next run converges; `make hostkeys`
      trusts the new address.
- [ ] dnsmasq answers DHCP and DNS on the LAN, odhcpd announces RAs, and AdGuard
      Home answers on its port when enabled.
- [ ] Each per-band SSID/security/roaming setting matches the declaration; a
      client associates and gets an address. A legacy 2.4 GHz client (printer,
      plug) associates on its WPA2 band and stays reachable.
- [ ] With `usteer.enabled`, the service is running, `bss_transition=1` is on
      the SSID, and a dual-band client that starts on 2.4 GHz is steered to
      5 GHz (or ignores BTM and stays connected). A missing full `wpad-mbedtls`
      fails the run with an actionable message.
- [ ] Firewall zones and forwarding are as declared, and only the intended
      services are reachable from the WAN side.

### System, services and security

- [ ] Hostname, timezone, NTP and the package mirror are applied idempotently
      (`apk` path).
- [ ] Monitoring listens only on the declared interface and port; a probe from
      outside that interface fails.
- [ ] With `honk.enabled`: the apk feed and `honk`/`luci-app-honk` install and a
      second run reports `changed=0`.
- [ ] A per-host `inventory/host_vars/<host>/.config/honk/*.dae` set is deployed
      to `/etc/honk/` (converge), a second run reports `changed=0`, and an edit
      made in Doona/LuCI is overwritten by the next deploy.
- [ ] `global.dae` lists every active `br-lan.<id>` device on `lan_interface`,
      a client on each active VLAN reaches a proxied site through the proxy exit
      (not the WAN address), and `honk.config.enabled` is `1` so honk runs after
      a reboot.
- [ ] A `20-iptv-routing.dae` (or `wifi-call-routing.dae`) fragment copied into
      `inventory/host_vars/<host>/.config/honk/` is deployed and loaded after
      `00-default-routing.dae` and before `99-custom-routing.dae`; a routing-only
      change reloads honk (SIGHUP) without a restart, while a `global.dae`/`experimental.dae` change restarts it.
- [ ] A domain routed to a proxy group resolves through that group's DoH
      upstream (`dns.routing.request` mirrors `routing`); a direct/CN domain
      resolves through AliDNS.
- [ ] With `nfqueue_enable: true`: stopping honk (`/etc/init.d/honk stop`)
      removes `inet honk_nfqueue` within ~10 seconds (the `honk-nfqueue-guard`
      procd service) and LAN UDP resumes; a SIGKILLed but wedged honk is
      cleaned up within ~30 seconds; starting honk recreates the table.
- [ ] With `honk.enabled`: stopping honk leaves LAN DNS resolving
      (`fallback_dns` answers, then `honk-dns-failover` replaces the endpoint it
      confirmed from `netstat -p` with AliDNS within ~10 seconds) instead of
      blackholing the LAN; starting honk moves the resolver back to the endpoint
      honk actually listens on and resolution to its proxy groups.
- [ ] With `honk.enabled` and `adguardhome_enabled: false`: AGH is stopped,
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
- [ ] With `snort3.enabled`: `/etc/snort/snort.lua` matches the per-host
      `.config/snort3/snort.lua` (a device edit is overwritten on the next
      deploy), `/etc/snort/rules/snort3.rules` is non-empty and carries the
      expected `sid:` entries, `snort -T -c /etc/snort/snort.lua` is clean, the
      `snort` service is enabled and captures on the declared interface, and a
      second run with `snort3.update_rules: false` reports `changed=0`.
- [ ] With `snort3.enabled`: `/var/log/alert_json.txt` receives one JSON record
      per alert (`logread` carries the same event through `alert_syslog`),
      `snort-mgr report` summarises them, and the logrotate policy rotates
      `alert_json.txt` at `snort3.log_rotate_max_size` without stopping the
      service while `perf_monitor_base.csv` rolls at `perf_monitor.max_file_size`.
- [ ] With `snort3.forward.enabled`: `fluent-bit` runs, the collector
      receives alert records,
      `/etc/fluent-bit/fluent-bit-snort3.db` advances, and
      `snort3_forward_up{engine="snort3"}` is 1 with
      `snort3_forward_dropped_total` flat.
- [ ] With `snort3.metrics: true`: `/var/log/perf_monitor_base.csv` refreshes,
      the node exporter exposes `snort3_*` with `engine="snort3"` and
      `snort3_engine_up 1`, and `snort3_rules_info`/`snort3_rules_files`/
      `snort3_rules_count` match `/etc/snort/rules.version`.
- [ ] The external IDS views show the active engine: OSD `Snort3 IDS (OpenSearch)` and the Grafana `Snort3` dashboard plus the
      `Anomaly detector results` panel; the OSD monitor delivers to `snort_alerts`.
- [ ] The forwarder uses the package `fluent-bit` service with the active
      engine configuration (tail database `/etc/fluent-bit/fluent-bit-snort3.db`,
      metrics on `127.0.0.1:2021`); switching engines rewrites that configuration
      instead of running two instances.
- [ ] After switching a host from `suricata.enabled` to `snort3.enabled`:
      `pidof suricata` is empty, `/etc/init.d/suricata` is disabled,
      `/etc/fluent-bit/fluent-bit.yaml` points at `alert_json.txt`,
      `/etc/crontabs/root` has no `suricata-autoupdate` line; `pidof snort` is
      non-empty, and the Snort3 rule/config/log checks above pass.
- [ ] Switching back stops `snort`, re-enables Suricata, and the next deploy
      restores the selected ET tier in `/etc/suricata/rules`.
- [ ] With `suricata.enabled`: the per-host `.config/suricata/suricata.yaml` is
      converged, `/etc/suricata/rules` holds the selected tier after a reboot,
      `suricata -T` is clean, the service captures on the declared interface,
      `eve.json` carries `alert` and `dns`/`tls`/`http` records, and a second
      run with `suricata.update_rules: false` reports `changed=0`.
- [ ] With `suricata.metrics: true`: `/var/log/suricata/stats.log` is refreshed
      and the node exporter exposes `<engine>_*` series with `engine="suricata"`,
      including `suricata_rules_info` for the installed rule set.
- [ ] With `suricata.forward.enabled`: the `fluent-bit` service runs, the
      collector receives records, `/etc/fluent-bit/fluent-bit-snort3.db` advances,
      and `suricata_forward_up` is 1 with `suricata_forward_dropped_total` flat.
- [ ] With `suricata.pcap.enabled`: `pcap.dir` exists, the pcap ring fills and
      rotates at `pcap.max_files`, and the slice warns when `pcap-log` is still
      disabled in the seeded configuration.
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
      `adguardhome_enabled` is true, dnsmasq moves to `dhcp.dnsmasq.port` and
      AdGuard Home must own 53. Deploying `dhcp` without `adguardhome` leaves
      53 empty and breaks DNS for every VLAN; the slice now fails the run with
      that guidance instead of reporting success.
- [ ] After a deliberate reflash, the router's LAN is untagged while a
      tag-only switch port expects tagged: set the switch port back to untagged
      for the first `REBUILD=1 make deploy HOST=<host> TAGS=network` and flip it
      to tagged inside the run's `wait_for_connection` window.
