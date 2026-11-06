# honk: kenzok8 package workaround memo (temporary)

This file records the device-specific adaptations made while the honk deployment
uses the `kenzok8/openwrt-honk` package (2026.10.24 build). It exists only until
the **official daeuniverse apk packages honk with `dns.bind` (v0.1.0-beta.3 or
newer)**. At that point: switch the package, apply the adjustments below, and
**delete this file**.

## Why the switch

- The official apk (v0.1.0-beta.1) lacks `dns.bind`; the kenzok8 build has it,
  but not `native-ui` and not every subscription format (its Clash parser has no
  `anytls`; sing-box JSON and share links do).
- The official package's init/UCI/BTF handling is the supported model and avoids
  the kenzok8-specific patches below.

## Adaptations to undo or re-check on the official package

1. **BTF**: `control.sh` was patched to accept
   `/usr/lib/debug/boot/vmlinux` and the init injects
   `HONK_VMLINUX_BTF`. The official package ships neither script; beta1 supports
   `vmlinux-btf` natively — verify the same on beta3.
2. **`/etc/honk/system.dae`**: kenzok8-only duplicate of the native API listener.
   The role's sync task skips when the file is absent. Delete it on the switch.
3. **UCI `honk.main` + `initialized`**: kenzok8-specific. The official package uses
   `config honk 'config'` + `enabled`; reinstalling resets
   `/etc/config/honk`, so follow the official init.
4. **`ui`**: currently `/usr/share/doona` because the kenzok8 build has no
   `native-ui`; on the official build set `ui: 'embedded'` (or keep the external
   directory only if the official LuCI package ships it).
5. **`luci-app-honk`**: install the official package. The kenzok8
   readiness/`api_unavailable` status logic disappears with it.
6. **Seed-once role behaviour**: the role does not overwrite an existing
   `/etc/honk/config.dae`. Keep/back up the device file before the switch, or
   delete it so the new package's default applies, then seed the per-host file.

## Configuration kept across the switch

`dns.bind`, the native API `secret`, group policies, DNS routing (including
`geosite:cbs`), the subscription `ua` choices, `nfqueue_enable` and the per-host
`inventory/host_vars/<host>/.config/honk/config.dae` are package-independent and stay as-is.
