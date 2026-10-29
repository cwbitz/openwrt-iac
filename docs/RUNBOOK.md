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

- [ ] `make host-init HOST=<device> HOST_IP=<addr>`: inventory entry, comment-free
      `host_vars`, encrypted vault; the `CHANGE_ME_HOST_IP` placeholder is refused
      until replaced.
- [ ] `make dry-run` (check mode) touches nothing and keeps the session alive.
- [ ] `make deploy` converges every enabled slice; a second run reports `changed=0`
      outside the documented non-idempotent steps.
- [ ] Disabling one slice (`packages_enabled`, `wireless_enabled`, …) converges
      that slice off without touching the rest, and re-enabling restores it.

### Network, DHCP/DNS and wireless

- [ ] VLANs, bridge and WAN match the declared topology; the WAN protocol
      (PPPoE/DHCP/static/none) comes up and IPv6 follows `network_ipv6_enabled`.
- [ ] The LAN management address behaves as documented: a change away from
      `ansible_host` fails the run with one actionable message, then
      `ansible_host` is updated and the next run converges; `make hostkey-init`
      trusts the new address.
- [ ] dnsmasq answers DHCP and DNS on the LAN, odhcpd announces RAs, and AdGuard
      Home answers on its port when enabled.
- [ ] Each SSID/encryption/roaming setting matches the declaration; a client
      associates and gets an address.
- [ ] Firewall zones and forwarding are as declared, and only the intended
      services are reachable from the WAN side.

### System, services and security

- [ ] Hostname, timezone, NTP and the package mirror are applied idempotently
      (`apk`/`opkg` path).
- [ ] Monitoring listens only on the declared interface and port; a probe from
      outside that interface fails.
- [ ] With `honk_enabled`: the apk feed and `honk`/`luci-app-honk` install, the
      service starts, a second run reports `changed=0`, and enabling `daede`
      alongside it fails the run with the conflict message.
- [ ] With `honk_ui_listen_interface: <iface>`: Doona answers on that
      interface's IPv4 with the vault token and refuses an unauthenticated API
      call; clearing it returns to loopback.
- [ ] With `vault_honk_subscription_url`: a candidate config that cannot load
      (dead subscription URL, empty HK fallback group) fails the mock validation
      and leaves the running service untouched; a config that loads but breaks
      traffic is rolled back with the previous file restored and honk disabled.
- [ ] With SSH hardening enabled: password login is refused, keyed login works,
      and a broken key setup keeps the previous config.
- [ ] The vault is `0600` and encrypted; `make vault-view`/`vault-edit` work and a
      no-op edit stays sorted; `-vvv` shows no secret value.
- [ ] `make lint` and `make test` are green; `git ls-files` shows only `example/`
      under `inventory/host_vars`.

### Recovery and contracts

- [ ] After a deliberately wrong firewall/VLAN slice, the console recovers the
      device and a re-run from a fixed config converges.
- [ ] `AGENTS.md`, `docs/` and this runbook match observed behaviour; a
      contradiction is recorded as a defect.
