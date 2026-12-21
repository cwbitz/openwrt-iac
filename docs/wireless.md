# Wireless

Owned by the `wireless` role (`roles/wireless/files/wireless.py`). The operator
tree mirrors `/etc/config/wireless`: `wireless.wifi-device.<band>` carries the
raw `wifi-device` UCI options and `wireless.wifi-iface.<network>.<band>`
carries one raw `wifi-iface` section. A band is a separate `wifi-iface`, so
SSID, security, advanced settings and roaming are defined per band instead of
through a global `ssid_basename`/`roaming` switch. The band/network keys replace
the device-specific `radio0`/`wlanN` section names in the committed inventory;
`filter_plugins/uci_plan.py` converts the raw tree into the role's internal
config shape.

See [luci-hierarchy.md](luci-hierarchy.md) for the LuCI tree and the mapping of
every exposed knob.

## Device configuration (`wireless.wifi-device`)

Each band (`2g`, `5g`, `6g`) carries raw `wifi-device` options:

| Option | Values | Notes |
| --- | --- | --- |
| `disabled` | boolean | `true` sets `disabled=1` |
| `htmode` | `HT20`, `HT40`, `VHT20`..`VHT160`, `HE20`..`HE160` | `HT`=802.11n, `VHT`=802.11ac, `HE`=802.11ax; 5 GHz accepts `VHT`/`HE`, 6 GHz requires `HE` |
| `channel` | `auto` or 1..233 | pin a channel when the band is crowded |
| `acs_exclude_dfs` | boolean | 5 GHz only; ACS skips the DFS channels |
| `acs_chan_bias` | list of `"<channel>:<bias>"` | ACS weighting, e.g. `["36:0.8", "149:1.2"]` |
| `txpower` | dBm | actual power is capped by the regulatory domain |
| `legacy_rates` | boolean | 2.4 GHz only (LuCI "Allow legacy 802.11b rates") |
| `cell_density` | `0`, `1`, `2`, `3` | LuCI "Coverage cell density": disabled/normal/high/very high |
| `distance` | `auto` or 0..114750 | only useful above 1 km |
| `frag` | `"off"` or 256..2346 | fragmentation threshold |
| `rts` | `"off"` or a number | RTS/CTS threshold |
| `noscan` | boolean | "Force 40MHz mode"; non-standard |
| `beacon_int` | 15..65535 | beacon interval, normally 100 |
| `rxldpc` / `ldpc` | boolean | Rx / Tx LDPC |

`wireless.country` is the shared regulatory domain and `wireless.enabled` is
the slice gate. A band the hardware lacks logs a warning and is skipped; it
never takes the other bands down.

## Channel selection (ACS and DFS)

`channel: auto` lets hostapd run ACS. Two raw `wifi-device` options tune that
selection:

- `acs_exclude_dfs` (LuCI "Exclude DFS channels") removes the DFS channels from
  the ACS candidates. DFS channels need a 1–10 minute radar check before the AP
  starts and must be vacated when radar is detected; if every 5 GHz channel in
  the regulatory domain is a DFS channel, ACS then finds nothing. The option is
  valid on `5g` only and is rejected on the other bands, where DFS does not
  exist.
- `acs_chan_bias` (hostapd) weights candidates as `"<channel>:<bias>"`,
  multiplying the measured interference of that channel: a bias below 1 favours
  it, above 1 penalises it. The helper writes the entries as one space-separated
  UCI string.

Both settings are inert when the channel is pinned: hostapd only runs ACS for
`channel: auto`.

## Interface configuration (`wireless.wifi-iface`)

The key is the **network interface** (`lan`, `kid`, `guest`, `iot`), not a VLAN
index; the sub-key is the band. A band that is not listed publishes no SSID on
that radio. Unspecified options inherit the defaults in
`inventory/group_vars/all/wireless.yml`.

```yaml
wireless:
  wifi-iface:
    lan:
      2g:
        disabled: false
        ssid: MyWifi1
        hidden: false
        wmm: true
        encryption: psk2              # psk | psk2 | psk-mixed | sae | sae-mixed | owe | none
        ieee80211w: 0                 # 0=disabled | 1=optional | 2=required
        wpa_disable_eapol_key_retries: false
        wps_pushbutton: false
        macfilter: ""                 # ""/disable | allow | deny
        maclist: []
        multicast_to_unicast_all: false
        isolate: false
        bridge_isolate: false
        ifname: ""
        macaddr: ""
        short_preamble: true
        dtim_period: 2
        wpa_group_rekey: 600
        skip_inactivity_poll: false
        max_inactivity: 300
        max_listen_interval: 65535
        disassoc_low_ack: true
        ieee80211r: true
        mobility_domain: ""           # empty = derived from the network VLAN id
        ft_over_ds: false
        ft_psk_generate_local: true
        reassociation_deadline: 20000
        ieee80211k: true
        rrm_neighbor_report: true
        rrm_beacon_report: true
        time_advertisement: 2         # 2 = enabled, 0 = disabled
        time_zone: ""
        wnm_sleep_mode: false
        wnm_sleep_mode_no_keys: false
        bss_transition: true
        proxy_arp: false
```

`encryption` takes the raw UCI Wi-Fi mode and an optional `+<cipher>` suffix
(for example `sae-mixed+ccmp`). `ieee80211w` is the raw 0/1/2 value;
`0` is rejected for WPA3 (`sae`/`sae-mixed`) and OWE. `macfilter` is the raw
empty/`allow`/`deny` value. `time_zone` falls back to the system
`system.system.timezone`, and an empty `mobility_domain` is derived from the
network VLAN id (`lan` id 10 → `000a`).

The Wi-Fi key is not an operator YAML value: it lives in the vault at
`vault_wifi_key.<network>.<band>` (8–63 characters). While `wireless.enabled` is
true, the `secrets` role generates a band's key when that band's
`wireless.wifi-device.<band>.disabled` is false on an active interface
(`wireless.wifi-iface.<network>.<band>.disabled: false`) and its vault entry is
still empty; it never rotates an existing key. A disabled band gets no key.

## Older 2.4 GHz clients

Older 2.4 GHz-only clients (printers, plugs, cameras) that refuse `sae-mixed`
need a WPA2 band on the interface that carries them. Set only that band, so the
rest of the network keeps WPA3:

```yaml
    lan:
      2g:
        ssid: MyWifi1
        encryption: psk2
```

A client that still fails to associate with a known-good WPA mode usually needs
802.11r off for its band: set `ieee80211r: false` under that band. A client that
cannot use 802.11k/v/BTM simply ignores those options.

## Open and OWE guest networks

`encryption: owe` (Opportunistic Wireless Encryption, "Enhanced Open") gives a
guest SSID link-layer encryption without a Wi-Fi password, so the client reaches
the captive portal directly. It needs a full `wpad-mbedtls` and `ieee80211w: 2`
(PMF required). `encryption: none` is the plain open alternative for clients
that do not support OWE. Both skip the Wi-Fi key, and neither is allowed on
6 GHz. Keep `ieee80211r: false` for an open/OWE portal SSID.

## Feature probing

`wireless.py` probes the installed `wpad` variant on every run and reports
`features` (`wpad`, `full`, `basic`, `sae`, `11r`, `11k`, `11v`, `wps`). The
script:

- fails when the requested WPA mode needs SAE and the installed wpad lacks it;
- warns and disables 802.11r/k/v, WNM, time advertisement, BTM and ProxyARP when
  the full `wpad-mbedtls` (or `wpad-openssl`) isn't installed;
- warns and disables WPS when the wpad lacks it.

`usteer` is stricter: its role asserts a full wpad because client steering needs
802.11k/v and BSS Transition. See [services.md](services.md#usteer-usteeerenabled).

## Fast roaming and steering (802.11r/k/v)

Roaming is configured per band with the raw `wifi-iface` options.
`ieee80211r` turns on 802.11r (Fast Transition) with the derived mobility
domain; `ieee80211k` turns on 802.11k RRM with neighbor/beacon reports; and
`time_advertisement`/`bss_transition`/`proxy_arp`/`wnm_*` are the 802.11v
features. `bss_transition` is the prerequisite for `usteer`'s BTM steering and
is enabled by default on the main SSID in the AP host vars.

Keys are per host. An AP that should roam with the main router MUST carry the
same `vault_wifi_key.<network>.<band>` entries (copy them into the AP's vault) —
see [device-roles.md](device-roles.md).

The slice deploys `wifi-autotune.sh` to `/etc/scripts` (symlinked into
`/usr/bin`) only when the device has radios; run it to retune txpower.
