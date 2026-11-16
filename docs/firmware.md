# Firmware bootstrap (image vs Ansible)

The image must only:

1. bring up a management IP/interface on first boot (a static address on `lan`),
2. ship the packages the operator chose (dnsmasq/wpad variants are an
   ImageBuilder/ASU decision — the role probes capabilities), and
3. ship LuCI (add `luci` to `openwrt_extra_packages` if it is missing).

The management credential is user-provided: set the root password once via
LuCI/console and put the same value in `vault_root_password` for Ansible's SSH
login, or rely on the root SSH public key at `root_ssh_pubkey_file` in
`host_vars/<host>/main.yml`. Neither is baked, and the `system` slice installs
only the public key — it never writes the root password. The first Ansible run
installs the Python runtime (`roles/bootstrap`) unless the image already bakes
it; bake it only to avoid that first download. Everything else — PPPoE, VLANs,
hostname/timezone, IPv6, firewall, wireless, DHCP/DNS, AdGuard Home, honk,
openNDS and extra packages — is owned by the slice roles and exposed as
variables. Out-of-tree packages are the exception: Suricata must come from the
gromfeeds feed baked into the image, and its slice configures the installed
package without adding the feed or installing it.
Baked values are static and survive `sysupgrade` with "keep configuration";
ASU/`owut` upgrades preserve `/etc/config` and the overlay. Do NOT add per-device
service configuration back into the image.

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

## Suricata is an image package

`suricata` is not in the official OpenWrt package feeds. The
[gromfeeds](https://github.com/Grommish/gromfeeds) feed is an OpenWrt **source**
feed: it is added to `feeds.conf` before the image is built, not to
`/etc/apk/repositories.d` on a running device. gromfeeds publishes no apk
repository, so `apk add suricata` against the official feeds or an arbitrary
custom binary feed does not install it (a binary feed would also have to match
the release, target and ABI of the running image).

Build the firmware with the feed and the package selected, then flash it:

```
# feeds.conf (or feeds.conf.default)
src-git gromfeeds https://github.com/Grommish/gromfeeds.git

./scripts/feeds update gromfeeds
./scripts/feeds install -a -p gromfeeds
make menuconfig   # Network -> suricata; optionally LuCI -> Applications -> luci-app-suricata
```

The [cwbitz/openwrt-source-builder-iac](https://github.com/cwbitz/openwrt-source-builder-iac)
project is the recommended way to drive that build.

The `suricata` slice never installs the package: it asserts `/usr/bin/suricata`
and configures the image-provided binary, rules and UCI section. A `sysupgrade`
or ASU rebuild keeps Suricata only when the same feed and package selection are
part of the new image; the per-host Ansible configuration survives with "keep
configuration", but the binary does not. Suricata is not suitable for
`SMALL_FLASH` or `LOW_MEMORY_FOOTPRINT` targets.
