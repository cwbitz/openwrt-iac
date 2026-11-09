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
