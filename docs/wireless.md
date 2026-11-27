# Wireless

Owned by the `wireless` role (`roles/wireless/files/wireless.py`). The knob tree
mirrors LuCI exactly: `wireless.radios.<band>` is the radio's **Device
Configuration** and `wireless.interfaces.<network>.<band>` is one **Interface
Configuration**. A band is a separate `wifi-iface`, so SSID, security, advanced
settings and roaming are defined per band instead of through a global
`ssid_basename`/`roaming` switch.

See [luci-hierarchy.md](luci-hierarchy.md) for the full LuCI tree and the
mapping of every exposed knob.

## Device configuration (`wireless.radios`)

Each band (`2g`, `5g`, `6g`) carries:

| Key | Values | Notes |
| --- | --- | --- |
| `enabled` | boolean | `false` sets `disabled=1` |
| `mode` | `legacy`, `N`, `AC`, `AX` | maps to `HTnn`/`VHTnn`/`HEnn`; `AC` is 5 GHz only, `6g` is `AX` only |
| `channel` | `auto` or 1..233 | pin a channel when the band is crowded |
| `exclude_dfs` | boolean | 5 GHz only; ACS skips the DFS channels |
| `acs_chan_bias` | list of `"<channel>:<bias>"` | ACS weighting, e.g. `["36:0.8", "149:1.2"]` |
| `width` | 20, 40, 80, 160 | 2.4 GHz accepts 20/40 only |
| `legacy_rates` | boolean | 2.4 GHz only (LuCI "Allow legacy 802.11b rates") |
| `txpower` | dBm | actual power is capped by the regulatory domain |
| `advanced.cell_density` | `disabled`, `normal`, `high`, `very_high` | LuCI "Coverage cell density" |
| `advanced.distance` | `auto` or 0..114750 | only useful above 1 km |
| `advanced.fragmentation_threshold` | `"off"` or 256..2346 | `frag` |
| `advanced.rts_threshold` | `"off"` or a number | `rts` |
| `advanced.force_40mhz` | boolean | `noscan`; non-standard |
| `advanced.beacon_interval` | 15..65535 | `beacon_int`, normally 100 |
| `advanced.rx_ldpc` / `tx_ldpc` | boolean | `rxldpc` / `ldpc` |

`wireless.country` is the shared regulatory domain. A band the hardware lacks
logs a warning and is skipped; it never takes the other bands down.

## Channel selection (ACS and DFS)

`channel: auto` lets hostapd run ACS. Two radio knobs tune that selection:

- `exclude_dfs` (LuCI "Exclude DFS channels", UCI `acs_exclude_dfs`) removes the
  DFS channels from the ACS candidates. DFS channels need a 1–10 minute radar
  check before the AP starts and must be vacated when radar is detected; if every
  5 GHz channel in the regulatory domain is a DFS channel, ACS then finds
  nothing. The knob is valid on `5g` only and is rejected on the other bands,
  where DFS does not exist.
- `acs_chan_bias` (hostapd `acs_chan_bias`) weights candidates as
  `"<channel>:<bias>"`, multiplying the measured interference of that channel:
  a bias below 1 favours it, above 1 penalises it. The helper writes the entries
  as one space-separated UCI string.

Both settings are inert when the channel is pinned: hostapd only runs ACS for
`channel: auto`.

## Interface configuration (`wireless.interfaces`)

The key is the **network interface** (`lan`, `kid`, `guest`, `iot`), not a VLAN
index; the sub-key is the band. A band that is not listed publishes no SSID on
that radio.

```yaml
wireless:
  interfaces:
    lan:
      2g:
        enabled: true
        ssid: MyWifi1
        hidden: false
        wmm: true
        security:
          encryption: psk2      # psk | psk2 | psk-mixed | sae | sae-mixed | owe | none
          cipher: auto          # auto | ccmp | tkip | tkip+ccmp
          pmf: auto             # auto | disabled | optional | required
          krack: false
          wps: false
        mac_filter:
          policy: disable       # disable | allow | deny
          list: []
        advanced:
          multicast_to_unicast: false
          isolate_clients: false
          isolate_bridge_port: false
          ifname: ""
          macaddr: ""
          short_preamble: true
          dtim_period: 2
          gtk_rekey: 600
          disable_inactivity_poll: false
          inactivity_limit: 300
          max_listen_interval: 65535
          disassoc_low_ack: true
        roaming:
          enabled: true         # 802.11r
          mobility_domain: ""   # empty = derived from the network VLAN id
          ft_over_ds: false
          ft_psk_generate_local: true
          reassociation_deadline: 20000
          k: true               # 802.11k
          neighbor_report: true
          beacon_report: true
          time_advertisement: enabled   # 802.11v
          time_zone: ""
          wnm_sleep_mode: false
          wnm_sleep_mode_no_keys: false
          bss_transition: true  # 802.11v BTM (usteer)
          proxy_arp: false
```

`pmf: auto` resolves to `required` for `sae`, `optional` for `sae-mixed`, and
`disabled` for the PSK modes. `time_zone` falls back to the system
`timezone_code`, and an empty `mobility_domain` is derived from the network
VLAN id (`lan` id 10 → `000a`).

The Wi-Fi key is not an operator YAML value: it lives in the vault at
`vault_wifi_key.<network>.<band>` (8–63 characters). While `wireless.enabled` is
true, the `secrets` role generates a band's key when that band is enabled on an
active interface (`wireless.interfaces.<network>.<band>.enabled`) and its vault
entry is still empty; it never rotates an existing key. A band that is disabled
gets no key.

## Older 2.4 GHz clients

Older 2.4 GHz-only clients (printers, plugs, cameras) that refuse `sae-mixed`
need a WPA2 band on the interface that carries them. Set only that band, so the
rest of the network keeps WPA3:

```yaml
    lan:
      2g:
        ssid: MyWifi1
        security:
          encryption: psk2
```

A client that still fails to associate with a known-good WPA mode usually needs
802.11r off for its band: set `roaming.enabled: false` under that band. A client
that cannot use 802.11k/v/BTM simply ignores those options.

## Open and OWE guest networks

`encryption: owe` (Opportunistic Wireless Encryption, "Enhanced Open") gives a
guest SSID link-layer encryption without a Wi-Fi password, so the client reaches
the captive portal directly. It needs a full `wpad-mbedtls` and PMF required;
the role sets `ieee80211w=2`. `encryption: none` is the plain open alternative
for clients that do not support OWE. Both skip the Wi-Fi key, and neither is
allowed on 6 GHz. Keep `roaming.enabled: false` for an open/OWE portal SSID.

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

Roaming is configured per band, not with a global switch. `roaming.enabled`
turns on 802.11r (Fast Transition) with the derived mobility domain;
`roaming.k` turns on 802.11k RRM with neighbor/beacon reports; and
`roaming.time_advertisement`/`bss_transition`/`proxy_arp`/`wnm_*` are the
802.11v features. `bss_transition` is the prerequisite for `usteer`'s BTM
steering and is enabled by default on the main SSID in the AP host vars.

Keys are per host. An AP that should roam with the main router MUST carry the
same `vault_wifi_key.<network>.<band>` entries (copy them into the AP's vault) —
see [device-roles.md](device-roles.md).

The slice deploys `wifi-autotune.sh` to `/etc/scripts` (symlinked into
`/usr/bin`) only when the device has radios; run it to retune txpower.
