# Wireless

Owned by the `wireless` role (`roles/wireless/files/wireless.py`). Radios get the
regulatory domain (`wifi_country`), per-band txpower
(`wifi_txpower_2g`/`5g`/`6g`) and cell density; each enabled VLAN becomes a
multi-SSID AP (`<wifi_ssid_basename><index>`) with WPA3-transition (`sae-mixed`)
and client isolation. A VLAN's `2g_only` publishes its SSID on 2.4 GHz only.
A device without radios is a no-op.

## Fast roaming (802.11r/k/v)

Two switches must agree: `wifi_roaming_enabled` (global master, default `true`)
and each VLAN's `network_vlans[].roaming` flag (default `true`). Roaming is
applied only when BOTH are true. `wireless.py` probes for the full `wpad-mbedtls`
before enabling 802.11k/v and degrades to 802.11r-only with an explicit warning
otherwise; variant choice is the operator's ImageBuilder/ASU decision (see
[services.md](services.md)).

## Wi-Fi keys

A VLAN gets an SSID only when `wifi: true`; `isolate: true` enables Wi-Fi and
bridge client isolation. Its `vault_wifi_key.<vlan>` is auto-generated once
(16-byte hex) when that VLAN is enabled, `wifi` is true and `wireless_enabled`,
and never rotated; set it in the vault before the first run to choose your own
value. Keys are per-host, so an AP that should roam with the main router MUST
carry the same `vault_wifi_key` entries (copy them into the AP's vault) — see
[device-roles.md](device-roles.md).

The slice deploys `wifi-autotune.sh` to `/etc/scripts` (symlinked into
`/usr/bin`) only when the device has radios; run it to retune txpower.
