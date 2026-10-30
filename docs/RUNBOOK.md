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
- [ ] With `honk_enabled`: the apk feed and `honk`/`luci-app-honk` install and a
      second run reports `changed=0`.
- [ ] A per-host `inventory/host_vars/<host>/config.dae` is seeded on a device
      without one (or one that still carries the package default); a re-run
      after a Doona edit leaves the device file untouched.
- [ ] A domain routed to a proxy group resolves through that group's DoH
      upstream (`dns.routing.request` mirrors `routing`); a direct/CN domain
      resolves through AliDNS.
- [ ] With `nfqueue_enable: true`: stopping honk (`/etc/init.d/honk stop`)
      removes `inet honk_nfqueue` within ~10 seconds (the `honk-nfqueue-guard`
      procd service) and LAN UDP resumes; a SIGKILLed but wedged honk is
      cleaned up within ~30 seconds; starting honk recreates the table.
- [ ] The operator-owned `config.dae` starts honk, the Doona UI answers on its
      `native_api.listen` address with the configured token (and refuses an
      unauthenticated API call), and LAN clients resolve a local zone listed in
      its DNS routing block.
- [ ] Restoring the local backup of `config.dae` plus `/etc/config/honk` brings
      an upgraded/reset device back to the same service state.
- [ ] With `storage_resize_enabled`: an ARM overlay device is skipped; on an x86
      ext4 image the role only works where the kernel supports online ext4
      resize (it does not on the 25.12 kernel, see below).
- [ ] With `storage_data_enabled`: free space after the rootfs becomes a new
      partition mounted at `/data`, is present in `/etc/config/fstab`, survives
      a reboot, and a second run reports `changed=0`; a disk without free space
      is skipped with a clear message.
- [ ] With `adguardhome_work_dir` under `/data`: AGH's UCI `work_dir` points at
      `/data/adguardhome`, query log/statistics live there, survive a reboot, and
      the role skips while `/data` is not mounted.
- [ ] With SSH hardening enabled: password login is refused, keyed login works,
      and a broken key setup keeps the previous config.
- [ ] The vault is `0600` and encrypted; `make vault-view`/`vault-edit` work and a
      no-op edit stays sorted; `-vvv` shows no secret value.
- [ ] `make lint` and `make test` are green; `git ls-files` shows only `example/`
      under `inventory/host_vars`.

### Storage resize

The role currently targets the x86 ext4 root; ARM overlay devices are skipped.
Online ext4 growth is not supported by the OpenWrt 25.12 kernel on these x86
images: after `parted resizepart`, `resize2fs` fails with
`reserve_backup_gdb: reserved block N not at offset N-1` (reproduced on a
disposable VM with the default 104 MiB image, a 1 GiB image, and a stock
`mke2fs` filesystem). Offline `e2fsck -f` + `resize2fs` on an unmounted root
works. `storage_resize_enabled` is therefore opt-in and disabled by default; use
a larger fixed `rootfs_partsize` that fits the build host, or an offline resize
path (initramfs/rescue) if the rootfs must fill the disk. A future overlay or
data-partition target can extend the same role.

### Recovery and contracts

- [ ] After a deliberately wrong firewall/VLAN slice, the console recovers the
      device and a re-run from a fixed config converges.
- [ ] `AGENTS.md`, `docs/` and this runbook match observed behaviour; a
      contradiction is recorded as a defect.
