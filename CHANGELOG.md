# Changelog

## [0.7.1](https://github.com/cwbitz/openwrt-iac/compare/v0.7.0...v0.7.1) (2026-12-26)


### Bug Fixes

* **vault:** accept the admin key as an independent PAM bootstrap fallback ([#35](https://github.com/cwbitz/openwrt-iac/issues/35)) ([1f2f7f1](https://github.com/cwbitz/openwrt-iac/commit/1f2f7f15f7868fd5c392d644c8dda947fe1990bf))

## [0.7.0](https://github.com/cwbitz/openwrt-iac/compare/v0.6.1...v0.7.0) (2026-12-25)


### Features

* add vault policy tooling, AdGuard Home config, and qemu agent gating ([#31](https://github.com/cwbitz/openwrt-iac/issues/31)) ([e89b50b](https://github.com/cwbitz/openwrt-iac/commit/e89b50becbea0752c9c179c316ca58a9d196feda))

## [0.6.1](https://github.com/cwbitz/openwrt-iac/compare/v0.6.0...v0.6.1) (2026-12-24)


### Bug Fixes

* **config:** preserve raw UCI field names for firewall and opennds ([#28](https://github.com/cwbitz/openwrt-iac/issues/28)) ([76f8575](https://github.com/cwbitz/openwrt-iac/commit/76f857572660d89011ec2aa962624fc86a6d32eb))
* **external_proxy:** handle a disabled slice in router mode ([#27](https://github.com/cwbitz/openwrt-iac/issues/27)) ([e3d2c11](https://github.com/cwbitz/openwrt-iac/commit/e3d2c11ec04e08ac2bc10b4eed169f7d17e1f1ec))
* **traffic:** stop disabled services and support dry-run without vnstat.conf ([#26](https://github.com/cwbitz/openwrt-iac/issues/26)) ([4dd8ed1](https://github.com/cwbitz/openwrt-iac/commit/4dd8ed1608f8277cfa9141bba9d928560a86e54d))

## [0.6.0](https://github.com/cwbitz/openwrt-iac/compare/v0.5.0...v0.6.0) (2026-12-23)


### ⚠ BREAKING CHANGES

* **users:** make root SSH identity optional and password fallback conditional
* **config:** 

### Features

* **users:** make root SSH identity optional and password fallback conditional ([e267697](https://github.com/cwbitz/openwrt-iac/commit/e2676977b7b2139a2d03c37c142e42f668152b04))


### Code Refactoring

* **config:** refactor(config)!:  ([7597f1f](https://github.com/cwbitz/openwrt-iac/commit/7597f1fb120e975658930e36de3cb6d7c69c97f1))

## [0.5.0](https://github.com/cwbitz/openwrt-iac/compare/v0.4.1...v0.5.0) (2026-12-23)


### Features

* **external_proxy:** add failover watcher and deployment fixes ([#19](https://github.com/cwbitz/openwrt-iac/issues/19)) ([4e510bd](https://github.com/cwbitz/openwrt-iac/commit/4e510bde949909c5c59e638cbf18892e3eea8bea))
* **external_proxy:** add failover watcher with DNS fallback and ntfy alerts ([#20](https://github.com/cwbitz/openwrt-iac/issues/20)) ([9087044](https://github.com/cwbitz/openwrt-iac/commit/9087044c50ee2c58111acd7307104c98133709dc))

## [0.4.1](https://github.com/cwbitz/openwrt-iac/compare/v0.4.0...v0.4.1) (2026-12-22)


### Bug Fixes

* **firewall:** verify a fresh management connection after restart ([#16](https://github.com/cwbitz/openwrt-iac/issues/16)) ([a340caf](https://github.com/cwbitz/openwrt-iac/commit/a340cafae7a4fdc40d57aa264a18fb7ac2a23f12))
* **mdns_repeater:** restart the repeater on interface events ([#14](https://github.com/cwbitz/openwrt-iac/issues/14)) ([e8d18ca](https://github.com/cwbitz/openwrt-iac/commit/e8d18caadbb82de95591ae2605f054de56e385cb))
* **network_guarded:** apply the guarded slice only to the target host ([#17](https://github.com/cwbitz/openwrt-iac/issues/17)) ([888581f](https://github.com/cwbitz/openwrt-iac/commit/888581fdc9945e8819a45379ca134bb85aa9c414))

## [0.4.0](https://github.com/cwbitz/openwrt-iac/compare/v0.3.1...v0.4.0) (2026-12-22)


### ⚠ BREAKING CHANGES

* **honk:** require an explicit geodata base URL ([#6](https://github.com/cwbitz/openwrt-iac/issues/6))
* **vault:** rename user password keys to vault_user_* ([#3](https://github.com/cwbitz/openwrt-iac/issues/3))

### Features

* **make:** let view print every inventory vault ([#5](https://github.com/cwbitz/openwrt-iac/issues/5)) ([f7cefad](https://github.com/cwbitz/openwrt-iac/commit/f7cefad275e65809b2ba7c6d37ce1cec30305ad1))


### Bug Fixes

* **adguardhome:** disable optimistic caching for local-zone safety ([#9](https://github.com/cwbitz/openwrt-iac/issues/9)) ([86901d7](https://github.com/cwbitz/openwrt-iac/commit/86901d7c35e0d20b0e07e9539448049c96f20f20))
* **config:** overwrite device edits when converging single-file configs ([#7](https://github.com/cwbitz/openwrt-iac/issues/7)) ([9914345](https://github.com/cwbitz/openwrt-iac/commit/9914345fa1b5cfa91cfae990d7060a25fb31b148))
* **dry-run:** skip package installs in check mode without an apk index ([#10](https://github.com/cwbitz/openwrt-iac/issues/10)) ([3a0f7d7](https://github.com/cwbitz/openwrt-iac/commit/3a0f7d739599a9a99ea6e61bf112fbad1eff295a))
* **fluent-bit:** send application/json to the alert collector ([#8](https://github.com/cwbitz/openwrt-iac/issues/8)) ([4474a9c](https://github.com/cwbitz/openwrt-iac/commit/4474a9c1639348825d157b36f61c858489f7538b))
* **honk:** require an explicit geodata base URL ([#6](https://github.com/cwbitz/openwrt-iac/issues/6)) ([19312ca](https://github.com/cwbitz/openwrt-iac/commit/19312ca0bc59f694bef0b07eee7a52d893891216))
* **opennds:** keep staged UCI changes and service lifecycle converged ([#11](https://github.com/cwbitz/openwrt-iac/issues/11)) ([2752beb](https://github.com/cwbitz/openwrt-iac/commit/2752beb1f7ade520af42b2f73259b961956fbe99))
* **system:** avoid pkill on stock OpenWrt and validate the root key early ([#12](https://github.com/cwbitz/openwrt-iac/issues/12)) ([da8a8da](https://github.com/cwbitz/openwrt-iac/commit/da8a8da6d313efefff77f80d31bb3923b97d5b68))
* **validation:** make the example scaffold valid and clarify diagnostics ([#13](https://github.com/cwbitz/openwrt-iac/issues/13)) ([3b076cf](https://github.com/cwbitz/openwrt-iac/commit/3b076cfbb2dd70abed44284ede9c008791466be5))


### Code Refactoring

* **vault:** rename user password keys to vault_user_* ([#3](https://github.com/cwbitz/openwrt-iac/issues/3)) ([2fcfff6](https://github.com/cwbitz/openwrt-iac/commit/2fcfff6fc32653144820b9481dbe11b723792896))

## [0.3.1](https://github.com/cwbitz/openwrt-iac/compare/v0.3.0...v0.3.1) (2026-12-21)


### Bug Fixes

* **privacy:** use reserved placeholder addresses in examples ([#1](https://github.com/cwbitz/openwrt-iac/issues/1)) ([2473d72](https://github.com/cwbitz/openwrt-iac/commit/2473d7269f1ea5885b8b1e536b080b00b31662b1))

## [0.3.0](https://github.com/cwbitz/openwrt-iac/compare/v0.2.0...v0.3.0) (2026-12-21)


### ⚠ BREAKING CHANGES

* mirror raw UCI config and harden OpenWrt deployment ([#7](https://github.com/cwbitz/openwrt-iac/issues/7))

### Features

* mirror raw UCI config and harden OpenWrt deployment ([#7](https://github.com/cwbitz/openwrt-iac/issues/7)) ([aa866db](https://github.com/cwbitz/openwrt-iac/commit/aa866dba10c6667ca589a3db0e12f7dc81e18d2b))

## [0.2.0](https://github.com/cwbitz/openwrt-iac/compare/v0.1.0...v0.2.0) (2026-12-12)


### ⚠ BREAKING CHANGES

* a *-regional.dae fragment is no longer included; move its exact-host rules and their qname pairing into a 2*-routing.dae fragment. routing.dae no longer exists, so a HONK_CONFIG override or link must point at 00-default-routing.dae.
* **data:** the data_partition tag and the data_partition_* knobs are gone; a deploy no longer creates or mounts a partition at /data.
* **daede:** remove the daede slice
* **inventory:** move non-secret key paths and the PPPoE username to host_vars
* **inventory:** operator knobs are configured only per host in `inventory/host_vars/<host>/main.yml`. The shared group-level operator vars file and the `example-main`/`example-ap` templates are gone, and `make host-init` no longer accepts `ROLE`.
* **make:** make install own prerequisites and demote keychain to fallback
* **make:** the ans-* / deploy-all Make targets were removed; use install, syntax, lint, deploy, vault-init, vault-edit and vault-view.
* **vlans:** network_vlans keys, opennds_interface and the vault_wifi_kid_key / vault_wifi_guest_key secrets use the singular names again; update host_vars and per-host vaults accordingly.
* **ssh-agent:** load explicitly configured private keys
* **vlans:** rename kid/guest VLANs to kids/guests
* **secrets:** secrets are no longer shared via inventory/group_vars/openwrt/vault.yml; each host must use (or generate) its own host_vars/<host>/vault.yml. An AP that should roam must carry the main router's Wi-Fi keys in its own vault.

### Features

* add AdGuard Home, daede and openNDS slices + mise/Keychain tooling ([47b69c1](https://github.com/cwbitz/openwrt-iac/commit/47b69c1bfbe137277160ff5f28e2002de8a8e4e9))
* **adguardhome:** persist query logs and statistics under the data partition ([43764f4](https://github.com/cwbitz/openwrt-iac/commit/43764f463784e298d5ee853df13f29f482e5d28e))
* **bootstrap:** provision the target Python runtime ([05a49ab](https://github.com/cwbitz/openwrt-iac/commit/05a49ab5f74703e8b9e8cc426d0d7b9e6f09c9ee))
* converge the OpenWrt IaC on the live-tested device set ([#4](https://github.com/cwbitz/openwrt-iac/issues/4)) ([53b4406](https://github.com/cwbitz/openwrt-iac/commit/53b4406ac881f460d93af30afa580da1e22b01fb))
* device-role toggles, global IPv6 switch, and test-harness fixes ([1834af9](https://github.com/cwbitz/openwrt-iac/commit/1834af9ab844737b77a680435b395e27cec39289))
* **helpers:** add the shared configuration seeder ([dd5703a](https://github.com/cwbitz/openwrt-iac/commit/dd5703a79f018804772e6192a52dcb4b7a63b5c4))
* **honk:** add the honk slice with the Doona UI and managed node config ([effc174](https://github.com/cwbitz/openwrt-iac/commit/effc17478ef64e729cfcd50a1d405ad072dd0970))
* **honk:** fail over DNS when honk is unavailable ([50ac37a](https://github.com/cwbitz/openwrt-iac/commit/50ac37a6f60317088e5966d6c3fe03012f807ebc))
* **honk:** reload honk when the WAN interface comes up ([cef2232](https://github.com/cwbitz/openwrt-iac/commit/cef223292e5e910c7ae59352fb3b16ea4d0ed925))
* **honk:** report a kernel without UDP receive tracing ([546d275](https://github.com/cwbitz/openwrt-iac/commit/546d275f8a28b6461bebe2095214b54c10771b5e))
* **host-init:** register and preflight the host inventory entry ([14a0d21](https://github.com/cwbitz/openwrt-iac/commit/14a0d21534b97a8cfaebabf5ffd2d3e227f696af))
* **host-init:** scaffold a blank-line-free host configuration ([895c15a](https://github.com/cwbitz/openwrt-iac/commit/895c15a8c3aa84fa502b2a62b624d9e132f393fa))
* **host-init:** scaffold comment-free host files and register the host ([fa34709](https://github.com/cwbitz/openwrt-iac/commit/fa3470999169bde6b6713b81ec05e75df8ac7a2f))
* **host-init:** scaffold the host .config directory ([1c906e1](https://github.com/cwbitz/openwrt-iac/commit/1c906e1837499d3ee23cd9f953cc45dbce1ed37d))
* initial openwrt-iac Ansible project ([1f19914](https://github.com/cwbitz/openwrt-iac/commit/1f1991471454bc334bd760ae52d0b9670a97710a))
* **lint:** audit the example against every declared knob ([e0d0a56](https://github.com/cwbitz/openwrt-iac/commit/e0d0a56d1e72f1ed4e37a545a4e33156fa4c9417))
* **lint:** cross-check the example knobs against the operator schema ([35a7690](https://github.com/cwbitz/openwrt-iac/commit/35a76904bcd547f312b2af699c2dce282e9f9602))
* **lint:** reject real identifiers in tracked files ([1385a64](https://github.com/cwbitz/openwrt-iac/commit/1385a64316b233cf28a561e2b2660f0d4a99577a))
* **lint:** validate operator knobs against a committed schema ([897227b](https://github.com/cwbitz/openwrt-iac/commit/897227b5d7c2fbfc70801cdce0a1691652d1b665))
* **make:** add dry-run/print and auto-detect the per-host vault ([d8c43f3](https://github.com/cwbitz/openwrt-iac/commit/d8c43f35c62a14edc26febe0779fed4ccc3c161a))
* **make:** adopt the shared ssh-agent runner and add host-key refresh ([8d24d2a](https://github.com/cwbitz/openwrt-iac/commit/8d24d2a40ca05ddedd65c98f1168a4185bd22365))
* **make:** expose hostkey-init and rename HOST_KEY to REFRESH ([8dbd676](https://github.com/cwbitz/openwrt-iac/commit/8dbd676fd30a6e8f50797237d2e96cd1db07c266))
* **make:** label each vault-view output with its file path ([16fb0bb](https://github.com/cwbitz/openwrt-iac/commit/16fb0bbaf1022a88c0c85cea11a82522fab4207e))
* **monitoring:** expose host metrics to the central Prometheus ([d2e8389](https://github.com/cwbitz/openwrt-iac/commit/d2e8389e6691e0b9c04491c11449cd930eee7159))
* **network:** follow a LAN management address change within a run ([53ce0d5](https://github.com/cwbitz/openwrt-iac/commit/53ce0d5e21c64d7cb2699bb81cfb3b6bfe296404))
* **openwrt_uci:** add an idempotent UCI module ([9b59f3d](https://github.com/cwbitz/openwrt-iac/commit/9b59f3d55465cd1068fefff6964543eb86c502db))
* **preflight:** assert a supported ansible-core engine ([da8d979](https://github.com/cwbitz/openwrt-iac/commit/da8d979868bfe954feb847de3526c23f84b47515))
* **probe:** prefer the root SSH-agent key and clarify probe loop variables ([2f6f8e7](https://github.com/cwbitz/openwrt-iac/commit/2f6f8e70a77f081c29e101b1f1c5c2b50a743ec0))
* **services:** hand the AdGuard Home and honk configuration to the operator ([a52ad37](https://github.com/cwbitz/openwrt-iac/commit/a52ad374cf0904e451476fa633367472998d8f5d))
* **ssh:** verify host keys and refresh them from the inventory ([cacfd0b](https://github.com/cwbitz/openwrt-iac/commit/cacfd0bd19b35acfb3c009774690639cd274615b))
* **storage:** add the storage_resize and storage_data slices ([d386855](https://github.com/cwbitz/openwrt-iac/commit/d3868555c445ecd63752ae1db432adba92cbb1e8))
* **system:** publish the router hostname via /etc/hosts ([41807d5](https://github.com/cwbitz/openwrt-iac/commit/41807d5a5532479f387d61a674a7f4903f46a20e))
* **vault:** re-sort vault keys alphabetically on edit ([9f73d37](https://github.com/cwbitz/openwrt-iac/commit/9f73d377f35499b58adef11b81f9466e38eb4c57))
* **vault:** report the key count after a vault edit ([648e67e](https://github.com/cwbitz/openwrt-iac/commit/648e67e0ce8099e987662a876cbf8a46b18c77fc))
* **wireless:** add global + per-VLAN Wi-Fi roaming switch ([c581b22](https://github.com/cwbitz/openwrt-iac/commit/c581b222e30e7db39d085d3f825d3299eb8b879d))


### Bug Fixes

* **adguardhome:** add config schema_version and make injection idempotent ([182f335](https://github.com/cwbitz/openwrt-iac/commit/182f335a3f26409f73a981710c1be3d092045488))
* **adguardhome:** add fallback resolvers for a stopped honk ([e7d0f06](https://github.com/cwbitz/openwrt-iac/commit/e7d0f06c92f4c963b11f86de5971125c25ae17a2))
* **ansible:** load collections and the Ansible home project-locally ([ad7bf85](https://github.com/cwbitz/openwrt-iac/commit/ad7bf854f7e01610a7c48edff77a343db0de3775))
* **dhcp:** correct dnsmasq resolver wiring for AdGuard Home ([e620a17](https://github.com/cwbitz/openwrt-iac/commit/e620a173c32583de5d9fe9209b92fa9cbf8a042f))
* **honk:** keep provider banner nodes out of the group filters ([f1dfa5d](https://github.com/cwbitz/openwrt-iac/commit/f1dfa5d51b9154f5b9342f1f93875c6e36c30ce9))
* **hostkeys:** refresh known_hosts atomically and reject changed keys ([51bb5b2](https://github.com/cwbitz/openwrt-iac/commit/51bb5b2476ab4fe5d0617576e98a9fe6fafaa54d))
* **lint:** exclude encrypted Ansible Vault files from yamllint ([3c6c311](https://github.com/cwbitz/openwrt-iac/commit/3c6c31173d25f9efb3f7fb04192398148f3e9168))
* **make:** strip blank lines from the scaffolded vault ([6d43bb4](https://github.com/cwbitz/openwrt-iac/commit/6d43bb494ef026f09d0651b94958c31024b653d4))
* **network:** verify the host key before following a management IP change ([706ab60](https://github.com/cwbitz/openwrt-iac/commit/706ab608c7d5f6726ac5187f055b8e93371ff962))
* **openwrt:** gate per-VLAN secrets and the IoT HA rule on enabled VLANs ([efb1ff4](https://github.com/cwbitz/openwrt-iac/commit/efb1ff428bd49b0b90df32e11422c1211345dbeb))
* **openwrt:** resolve the per-host vault from inventory_dir ([4aae56f](https://github.com/cwbitz/openwrt-iac/commit/4aae56f5aa9ac6e8b6682cc0eb4013833d6afe98))
* **preflight:** keep control-node plays unprivileged ([0cd3c30](https://github.com/cwbitz/openwrt-iac/commit/0cd3c30e1ed52d8d3876414bbf6cae04ff8e695e))
* **scripts:** repair managed uci section rebuild in dhcp/network/firewall ([d423ca5](https://github.com/cwbitz/openwrt-iac/commit/d423ca5cc06d4bb957a7622a4717ec0e852374fe))
* **secrets:** regenerate secrets that are null or empty ([1df7c55](https://github.com/cwbitz/openwrt-iac/commit/1df7c554786215db73922d1dc0c93bb06547094d))
* **system:** refuse to disable password auth without a key ([2dbcdd3](https://github.com/cwbitz/openwrt-iac/commit/2dbcdd376f68455e22f1e65e7ca499ddd6470fbd))
* **vault:** refuse a vault edit that would drop newly written secrets ([bf0a584](https://github.com/cwbitz/openwrt-iac/commit/bf0a5845c6ac54168f47b6050ea6cea7df5a257a))


### Code Refactoring

* **daede:** remove the daede slice ([52a498c](https://github.com/cwbitz/openwrt-iac/commit/52a498ca2ea2072265bd33c8cc55592504b0c7a4))
* **data:** remove the data partition slice ([3147354](https://github.com/cwbitz/openwrt-iac/commit/3147354ca5d278478b5c9a521539bedb22e86527))
* **inventory:** consolidate the per-device template ([049748d](https://github.com/cwbitz/openwrt-iac/commit/049748dde94ba5f478d81f21618cbf0aea044e6c))
* **inventory:** move non-secret key paths and the PPPoE username to host_vars ([79e01ce](https://github.com/cwbitz/openwrt-iac/commit/79e01cef125c73b7421b3cc4589fccb8d2b28972))
* **make:** flatten target names to semantic verbs ([97baf91](https://github.com/cwbitz/openwrt-iac/commit/97baf91602ec9657741f29ade7d36fb9546872af))
* **make:** make install own prerequisites and demote keychain to fallback ([5bda1b2](https://github.com/cwbitz/openwrt-iac/commit/5bda1b28804c983c5ea206f9fbbc1895356efe38))
* **secrets:** always use per-host vaults; gate opennds faskey ([d014ef5](https://github.com/cwbitz/openwrt-iac/commit/d014ef5e8fc1b3b65b98ddf843e6d3357d53d8ea))
* **ssh-agent:** load explicitly configured private keys ([f5f9179](https://github.com/cwbitz/openwrt-iac/commit/f5f9179befd3065584fac8c256ea2b2a64183282))
* **vlans:** rename kid/guest VLANs to kids/guests ([ec6d12d](https://github.com/cwbitz/openwrt-iac/commit/ec6d12d01b250c4045e58c187988c9ca441e247f))
* **vlans:** rename kids/guests VLANs back to kid/guest ([590a7f9](https://github.com/cwbitz/openwrt-iac/commit/590a7f97c100cab4caa133e8ab43a3ac3fdcd0e9))
