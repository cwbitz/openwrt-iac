#!/usr/bin/python3
"""Configure OpenWrt wireless radios and AP interfaces from the slice knobs."""

import hashlib
import json
import os
import subprocess
import sys


def uci(*args, check=True):
    result = subprocess.run(["uci", *args], capture_output=True, text=True, check=False)
    if check and result.returncode != 0:
        print(f"ERROR: uci {' '.join(args)} failed: {result.stderr.strip()}", file=sys.stderr)
        sys.exit(1)
    return result


def uci_get(key):
    result = uci("-q", "get", key, check=False)
    return result.stdout.strip() if result.returncode == 0 else ""


def uci_show(prefix):
    return uci("show", prefix, check=False).stdout


def network_device(iface):
    return uci_get(f"network.{iface}.device") or iface


def interface_exists(iface):
    return os.path.exists(f"/sys/class/net/{network_device(iface)}")


def export_hash(config):
    output = uci("export", config, check=False).stdout
    return hashlib.md5(output.encode()).hexdigest()


def parse_vlans(raw):
    vlans = {}
    for record in raw.split():
        name, vlan_id, ipv4, ipv6, roaming, wifi, isolate, two_g = record.split(":")
        vlans[name] = {
            "id": int(vlan_id),
            "ipv4": ipv4,
            "ipv6": ipv6,
            "roaming": roaming,
            "wifi": wifi == "1",
            "isolate": isolate == "1",
            "2g_only": two_g == "1",
        }
    return vlans


def section_ids(show, section_type):
    ids = []
    for line in show.splitlines():
        if line.endswith(f"={section_type}"):
            key = line.split("=", 1)[0]
            ids.append(key.split(".", 1)[1])
    return ids


def main():
    vlans = parse_vlans(os.environ.get("OWRT_VLANS", ""))
    enabled = os.environ.get("OWRT_ENABLED_VLANS", "").split()
    keys = json.loads(os.environ.get("OWRT_WIFI_KEYS", "{}"))
    country = os.environ.get("OWRT_WIFI_COUNTRY", "CN")
    ssid_base = os.environ.get("OWRT_WIFI_SSID_BASENAME", "MyWifi")

    txpower = {
        "2g": os.environ.get("OWRT_WIFI_TXPOWER_2G", "16"),
        "5g": os.environ.get("OWRT_WIFI_TXPOWER_5G", "19"),
        "6g": os.environ.get("OWRT_WIFI_TXPOWER_6G", "20"),
    }
    encryption = os.environ.get("OWRT_WIFI_ENCRYPTION", "sae-mixed")
    roaming_enabled = os.environ.get("OWRT_WIFI_ROAMING_ENABLED", "true") == "true"
    timezone_code = os.environ.get("OWRT_TIMEZONE_CODE", "UTC0")

    installed = subprocess.run(["apk", "list", "--installed"], capture_output=True, text=True, check=False).stdout
    has_full_wpad = any(line.startswith("wpad-mbedtls-") for line in installed.splitlines())

    show = uci_show("wireless")
    radios = []
    for radio in section_ids(show, "wifi-device"):
        band = uci_get(f"wireless.{radio}.band")
        if band in ("2g", "5g", "6g"):
            radios.append((radio, band))

    if not radios:
        print("No wireless radios detected; skipping wireless configuration.", file=sys.stderr)
        print(json.dumps({"has_wifi": False, "changed": False}))
        return

    before = export_hash("wireless")
    grouped = {"2g": [], "5g": [], "6g": []}
    for radio, band in radios:
        grouped[band].append(radio)
        uci("set", f"wireless.{radio}.disabled=0")
        uci("set", f"wireless.{radio}.country={country}")
        uci("set", f"wireless.{radio}.txpower={txpower[band]}")
        uci("set", f"wireless.{radio}.cell_density={1 if band == '2g' else 3}")

    first = {band: (names[0] if names else "") for band, names in grouped.items()}
    for section in section_ids(show, "wifi-iface"):
        uci("-q", "delete", f"wireless.{section}", check=False)

    def create_ap(section, radio, iface):
        vlan = vlans[iface]
        key = keys.get(iface, "")
        if not key:
            print(f"ERROR: empty Wi-Fi key for {iface}.", file=sys.stderr)
            sys.exit(1)
        if not 8 <= len(key) <= 63:
            print(f"ERROR: Wi-Fi key for {iface} must be 8-63 characters.", file=sys.stderr)
            sys.exit(1)

        uci("set", f"wireless.{section}=wifi-iface")
        uci("set", f"wireless.{section}.device={radio}")
        uci("set", f"wireless.{section}.network={iface}")
        uci("set", f"wireless.{section}.disabled=0")
        uci("set", f"wireless.{section}.mode=ap")
        uci("set", f"wireless.{section}.encryption={encryption}")
        uci("set", f"wireless.{section}.key={key}")
        uci("set", f"wireless.{section}.ssid={ssid_base}{vlan['id'] // 10}")

        if vlan["isolate"]:
            uci("set", f"wireless.{section}.isolate=1")
            uci("set", f"wireless.{section}.bridge_isolate=1")

        if roaming_enabled and vlan["roaming"] != "0":
            uci("set", f"wireless.{section}.ieee80211r=1")
            uci("set", f"wireless.{section}.mobility_domain={vlan['id']:04x}")
            uci("set", f"wireless.{section}.ft_over_ds=0")
            uci("set", f"wireless.{section}.ft_psk_generate_local=1")
            uci("set", f"wireless.{section}.reassociation_deadline=20000")
            if has_full_wpad:
                uci("set", f"wireless.{section}.ieee80211k=1")
                uci("set", f"wireless.{section}.rrm_neighbor_report=1")
                uci("set", f"wireless.{section}.rrm_beacon_report=1")
                uci("set", f"wireless.{section}.time_advertisement=2")
                uci("set", f"wireless.{section}.time_zone={timezone_code}")
            else:
                print("WARNING: wpad-mbedtls not installed; skipping 802.11k/v (802.11r only).", file=sys.stderr)

    for iface in enabled:
        vlan = vlans.get(iface)
        if not vlan or not vlan["wifi"]:
            continue
        if not interface_exists(iface):
            print(
                f"WARNING: network interface '{iface}' is not configured on this device; skipping its SSIDs.",
                file=sys.stderr,
            )
            continue
        if first["2g"]:
            create_ap(f"w{iface}_2g", first["2g"], iface)
        if vlan["2g_only"]:
            continue
        if first["5g"]:
            create_ap(f"w{iface}_5g", first["5g"], iface)
        if first["6g"]:
            create_ap(f"w{iface}_6g", first["6g"], iface)

    changed = export_hash("wireless") != before
    if changed:
        uci("commit", "wireless")
    else:
        uci("revert", "wireless", check=False)

    print(json.dumps({"has_wifi": True, "changed": changed}))


if __name__ == "__main__":
    main()
