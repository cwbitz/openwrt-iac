# Firmware bootstrap (image vs Ansible)

The image must only:

1. bring up a management IP/interface on first boot (a static address on `lan`),
2. ship the packages the operator chose (dnsmasq/wpad variants are an
   ImageBuilder/ASU decision — the role probes capabilities), and
3. ship LuCI (add `luci` to `openwrt_extra_packages` if it is missing).

The management credential is user-provided: set the root password once via
LuCI/console and put the same value in `vault_user_root_pam_password` for
Ansible's SSH login, or rely on the root SSH key configured under
`users.root.ssh` in `host_vars/<host>/main.yml`. `users.root` is optional;
`users.root.ssh.public_key` installs a public key, while
`users.root.ssh.private_key` points at an already-installed key. Neither key
nor password is baked into the image. The `system` slice installs the public
key and sets the root password from `vault_user_root_pam_password` only when
the device has no password (empty, locked or `*` hash in `/etc/shadow`) and no
root key path is configured; it leaves an existing password untouched.
The first Ansible run
installs the Python runtime (`roles/bootstrap`) unless the image already bakes
it; bake it only to avoid that first download. Everything else — PPPoE, VLANs,
hostname/timezone, IPv6, firewall, wireless, DHCP/DNS, AdGuard Home, honk,
openNDS and extra packages — is owned by the slice roles and exposed as
variables. Baked values are static and survive `sysupgrade` with "keep
configuration"; ASU/`owut` upgrades preserve `/etc/config` and the overlay. Do
not add per-device service configuration back into the image.

## uhttpd ships with its modules

`uhttpd` loads its modules in-process, so the core and every `uhttpd-mod-*` must
come from the same build. The monitoring slice installs
`prometheus-node-exporter-lua`, whose `uhttpd-mod-lua` dependency otherwise
arrives from a feed that may be newer than the image's `uhttpd`; the plugin then
fails to register and the exporter crash-loops. The same skew breaks
`uhttpd-mod-ubus`, which serves LuCI's ubus endpoint. `roles/monitoring`
upgrades the uhttpd core and every installed `uhttpd-mod-*` to the feed build
before it probes the Lua handler, and fails with the installed versions when they
still differ; an image built from the current feed snapshot avoids that upgrade.
