#!/bin/sh
# OpenWrt wireless configuration: regulatory domain, txpower/cell-density per
# band, and one multi-SSID AP per user-facing VLAN (LAN/KIDS/GUESTS/IOT), with
# isolation on GUESTS/IOT and optional 802.11r/k/v roaming. Roaming is gated by
# the global OWRT_WIFI_ROAMING_ENABLED and each VLAN's roaming flag (the 5th
# field of OWRT_VLANS). Rebuilds the managed wifi-iface sections and only
# commits + reloads when they differ.
set -eu

fail() { echo "ERROR: $*" >&2; exit 1; }

# Capability probe: 802.11k/v (rrm_*, time advertisement) require the full
# `wpad-mbedtls`; the default `wpad-basic-mbedtls` only supports 802.11r. When
# the full wpad is absent we keep 802.11r and skip k/v with a warning.
has_full_wpad=0
if apk list --installed 2>/dev/null | grep -q '^wpad-mbedtls-'; then
    has_full_wpad=1
fi

vlan_id_of() {
    for rec in $OWRT_VLANS; do
        n="${rec%%:*}"
        rest="${rec#*:}"
        id="${rest%%:*}"
        if [ "$n" = "$1" ]; then
            echo "$id"
            return 0
        fi
    done
    return 0
}

vlan_index_of() {
    echo $(( $1 / 10 ))
}

# Per-VLAN roaming flag (5th field of OWRT_VLANS: name:id:ipv4:ipv6:roaming).
# Missing field defaults to enabled.
vlan_roaming_of() {
    for rec in $OWRT_VLANS; do
        n="${rec%%:*}"
        if [ "$n" = "$1" ]; then
            echo "$rec" | cut -d: -f5
            return 0
        fi
    done
    echo 1
}

key_of() {
    case "$1" in
        lan) echo "$OWRT_WIFI_LAN_KEY" ;;
        kids) echo "$OWRT_WIFI_KIDS_KEY" ;;
        guests) echo "$OWRT_WIFI_GUESTS_KEY" ;;
        iot) echo "$OWRT_WIFI_IOT_KEY" ;;
    esac
}

# --- Detect radios ------------------------------------------------------------
all_radios=""
for radio in $(uci show wireless 2>/dev/null | grep '=wifi-device$' | cut -d. -f2 | cut -d= -f1); do
    band="$(uci -q get "wireless.${radio}.band" 2>/dev/null || true)"
    case "$band" in
        2g|5g|6g) all_radios="$all_radios ${radio}:${band}" ;;
    esac
done
all_radios="$(echo $all_radios)"

if [ -z "$all_radios" ]; then
    echo "No wireless radios detected; skipping wireless configuration."
    echo "HAS_WIFI=0"
    echo "__OK__"
    exit 0
fi

before="$(uci export wireless 2>/dev/null | md5sum)"

# --- Regulatory domain + per-band radio settings ------------------------------
radios_2g=""; radios_5g=""; radios_6g=""
for entry in $all_radios; do
    radio="${entry%%:*}"
    band="${entry##*:}"
    case "$band" in
        2g) radios_2g="$radios_2g $radio"; txpower="$OWRT_WIFI_TXPOWER_2G"; density=1 ;;
        5g) radios_5g="$radios_5g $radio"; txpower="$OWRT_WIFI_TXPOWER_5G"; density=3 ;;
        6g) radios_6g="$radios_6g $radio"; txpower="$OWRT_WIFI_TXPOWER_6G"; density=3 ;;
    esac
    uci set "wireless.${radio}.disabled=0"
    uci set "wireless.${radio}.country=${OWRT_WIFI_COUNTRY}"
    uci set "wireless.${radio}.txpower=${txpower}"
    uci set "wireless.${radio}.cell_density=${density}"
done

first_2g="$(echo $radios_2g | awk '{print $1}')"
first_5g="$(echo $radios_5g | awk '{print $1}')"
first_6g="$(echo $radios_6g | awk '{print $1}')"

# --- Remove previous AP interfaces, then rebuild ------------------------------
for section in $(uci show wireless 2>/dev/null | grep '=wifi-iface$' | cut -d. -f2 | cut -d= -f1); do
    uci -q delete "wireless.${section}"
done

create_ap() {
    section="$1"; radio="$2"; iface="$3"
    vlan_id="$(vlan_id_of "$iface")"
    index="$(vlan_index_of "$vlan_id")"
    mobility="$(printf '%04x' "$vlan_id")"
    key="$(key_of "$iface")"
    roaming="$(vlan_roaming_of "$iface")"

    [ -n "$key" ] || fail "empty Wi-Fi key for ${iface}."
    [ "${#key}" -ge 8 ] && [ "${#key}" -le 63 ] || fail "Wi-Fi key for ${iface} must be 8-63 characters."

    uci set "wireless.${section}=wifi-iface"
    uci set "wireless.${section}.device=${radio}"
    uci set "wireless.${section}.network=${iface}"
    uci set "wireless.${section}.disabled=0"
    uci set "wireless.${section}.mode=ap"
    uci set "wireless.${section}.encryption=${OWRT_WIFI_ENCRYPTION}"
    uci set "wireless.${section}.key=${key}"
    uci set "wireless.${section}.ssid=${OWRT_WIFI_SSID_BASENAME}${index}"

    # Client isolation is a per-VLAN property, independent of roaming.
    case "$iface" in
        guests|iot)
            uci set "wireless.${section}.isolate=1"
            if [ "$iface" = "guests" ]; then
                uci set "wireless.${section}.bridge_isolate=1"
            fi
            ;;
    esac

    # 802.11r/k/v fast roaming: enabled only when the global switch AND this
    # VLAN's roaming flag are both true.
    if [ "${OWRT_WIFI_ROAMING_ENABLED:-true}" = "true" ] && [ "$roaming" != "0" ]; then
        uci set "wireless.${section}.ieee80211r=1"
        uci set "wireless.${section}.mobility_domain=${mobility}"
        uci set "wireless.${section}.ft_over_ds=0"
        uci set "wireless.${section}.ft_psk_generate_local=1"
        uci set "wireless.${section}.reassociation_deadline=20000"
        if [ "$has_full_wpad" = "1" ]; then
            uci set "wireless.${section}.ieee80211k=1"
            uci set "wireless.${section}.rrm_neighbor_report=1"
            uci set "wireless.${section}.rrm_beacon_report=1"
            uci set "wireless.${section}.time_advertisement=2"
            uci set "wireless.${section}.time_zone=${OWRT_TIMEZONE_CODE}"
        else
            echo "WARNING: wpad-mbedtls not installed; skipping 802.11k/v (802.11r only)." >&2
        fi
    fi
}

for iface in $OWRT_ENABLED_VLANS; do
    case "$iface" in
        lan|kids|guests|iot) ;;
        *) continue ;;
    esac
    if [ -n "$first_2g" ]; then
        create_ap "w${iface}_2g" "$first_2g" "$iface"
    fi
    if [ "$iface" = "iot" ] && [ "$OWRT_WIFI_IOT_2G_ONLY" = "true" ]; then
        continue
    fi
    if [ -n "$first_5g" ]; then
        create_ap "w${iface}_5g" "$first_5g" "$iface"
    fi
    if [ -n "$first_6g" ]; then
        create_ap "w${iface}_6g" "$first_6g" "$iface"
    fi
done

# --- Commit + reload only when the configuration changed ----------------------
echo "HAS_WIFI=1"
after="$(uci export wireless 2>/dev/null | md5sum)"
if [ "$before" != "$after" ]; then
    uci commit wireless
    wifi reload
    echo "__CHANGED__"
else
    uci revert wireless 2>/dev/null || true
    echo "__OK__"
fi
