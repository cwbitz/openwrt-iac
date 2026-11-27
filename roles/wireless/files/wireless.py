#!/usr/bin/python3
"""Configure OpenWrt wireless radios and AP interfaces from the slice knobs.

The knob tree mirrors LuCI: ``wireless.radios.<band>`` is the radio's Device
Configuration (General Setup + Advanced Settings) and
``wireless.interfaces.<network>.<band>`` is one Interface Configuration
(General Setup + Wireless Security + MAC-Filter + Advanced Settings + WLAN
roaming). Every band is a separate ``wifi-iface``, exactly like LuCI.
"""

import hashlib
import json
import os
import re
import subprocess
import sys

BANDS = ("2g", "5g", "6g")
MODES = ("legacy", "n", "ac", "ax")
WIDTHS = ("20", "40", "80", "160")
CELL_DENSITY = {"disabled": 0, "normal": 1, "high": 2, "very_high": 3}
ENCRYPTIONS = ("psk", "psk2", "psk-mixed", "sae", "sae-mixed", "owe", "none")
CIPHERS = ("auto", "ccmp", "tkip", "tkip+ccmp")
PMF = {"disabled": 0, "optional": 1, "required": 2}
MAC_FILTER = ("disable", "allow", "deny")
MAC_RE = re.compile(r"^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$")
IFNAME_RE = re.compile(r"^[A-Za-z0-9_.:-]{1,15}$")
BIAS_RE = re.compile(r"^([0-9]{1,3}):([0-9]+(?:\.[0-9]+)?)$")


def uci(*args, check=True):
    result = subprocess.run(["uci", *args], capture_output=True, text=True, check=False)
    if check and result.returncode != 0:
        command = " ".join(args)
        if ".key=" in command:
            command = command.split(".key=", 1)[0] + ".key=<redacted>"
        print(f"ERROR: uci {command} failed: {result.stderr.strip()}", file=sys.stderr)
        sys.exit(1)
    return result


def warn(message):
    print(f"WARNING: {message}", file=sys.stderr)


def fail(message):
    print(f"ERROR: {message}", file=sys.stderr)
    sys.exit(1)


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


def section_ids(show, section_type):
    ids = []
    for line in show.splitlines():
        if line.endswith(f"={section_type}"):
            key = line.split("=", 1)[0]
            ids.append(key.split(".", 1)[1])
    return ids


def deep_merge(base, override):
    merged = dict(base or {})
    for key, value in (override or {}).items():
        if isinstance(value, dict) and isinstance(merged.get(key), dict):
            merged[key] = deep_merge(merged[key], value)
        else:
            merged[key] = value
    return merged


def as_bool(value, where):
    if not isinstance(value, bool):
        fail(f"{where} must be a boolean, not {value!r}.")
    return value


def as_int(value, where, minimum=0, maximum=None):
    if isinstance(value, bool) or not isinstance(value, int):
        fail(f"{where} must be an integer, not {value!r}.")
    if value < minimum or (maximum is not None and value > maximum):
        bound = f"{minimum}..{maximum}" if maximum is not None else f">= {minimum}"
        fail(f"{where} must be {bound}, not {value}.")
    return value


def as_enum(value, where, allowed):
    value = str(value).strip().lower()
    if value not in allowed:
        fail(f"{where} must be one of {', '.join(allowed)}, not '{value}'.")
    return value


def as_string(value, where):
    if not isinstance(value, str) or not value.strip():
        fail(f"{where} must be a non-empty string.")
    return value.strip()


def probe_features():
    installed = subprocess.run(["apk", "list", "--installed"], capture_output=True, text=True, check=False).stdout
    packages = [line.split()[0] for line in installed.splitlines() if line.strip()]
    wpad = next((name for name in packages if name.startswith("wpad-")), "")
    full = bool(re.match(r"^wpad-(mbedtls|openssl|wolfssl)-\d", wpad))
    basic = bool(re.match(r"^wpad-basic-", wpad))
    return {
        "wpad": wpad,
        "full": full,
        "basic": basic,
        "sae": bool(wpad),
        "11r": bool(wpad),
        "11k": full,
        "11v": full,
        "wps": bool(wpad),
    }


def band_channel(band, value):
    value = str(value).strip().lower()
    if value == "auto":
        return value
    if not value.isdigit() or not 1 <= int(value) <= 233:
        fail(
            f"wireless.radios.{band}.channel must be 'auto' or an integer "
            f"between 1 and 233, not '{value}'."
        )
    return value


def band_chan_bias(band, value):
    if not isinstance(value, list):
        fail(f"wireless.radios.{band}.acs_chan_bias must be a list of '<channel>:<bias>' entries.")
    entries = []
    for entry in value:
        match = BIAS_RE.match(str(entry).strip()) if isinstance(entry, str) else None
        if not match:
            fail(
                f"wireless.radios.{band}.acs_chan_bias has an invalid entry {entry!r}; "
                "use '<channel>:<bias>', e.g. '36:0.8'."
            )
        channel = int(match.group(1))
        if not 1 <= channel <= 233:
            fail(
                f"wireless.radios.{band}.acs_chan_bias channel must be 1..233, "
                f"not {channel}."
            )
        entries.append(f"{channel}:{match.group(2)}")
    return entries


def band_width(band, value):
    width = str(value).strip()
    if width not in WIDTHS:
        fail(f"wireless.radios.{band}.width must be one of {', '.join(WIDTHS)}, not '{width}'.")
    if band == "2g" and width not in ("20", "40"):
        fail(f"wireless.radios.{band}.width cannot be {width} MHz on 2.4 GHz.")
    return width


def band_mode(band, value):
    mode = str(value).strip().lower()
    if mode not in MODES:
        fail(f"wireless.radios.{band}.mode must be one of {', '.join(MODES)}, not '{mode}'.")
    if band == "2g" and mode == "ac":
        fail("wireless.radios.2g.mode cannot be 'ac'; 802.11ac is 5 GHz only.")
    if band == "6g" and mode != "ax":
        fail("wireless.radios.6g.mode must be 'ax'; 6 GHz requires 802.11ax or newer.")
    return mode


def htmode(band, mode, width):
    if mode == "legacy":
        if width != "20":
            fail(f"wireless.radios.{band}: legacy mode is 20 MHz only, not {width} MHz.")
        return ""
    if mode == "n" and width not in ("20", "40"):
        fail(f"wireless.radios.{band}: 802.11n supports 20/40 MHz only, not {width} MHz.")
    prefix = {"n": "HT", "ac": "VHT", "ax": "HE"}[mode]
    return f"{prefix}{width}"


def parse_radios(raw, defaults_raw):
    declared = json.loads(raw or "{}")
    defaults = json.loads(defaults_raw or "{}")
    unknown = sorted(set(declared) - set(BANDS))
    if unknown:
        fail(f"unsupported radio band(s) {', '.join(unknown)}; use {', '.join(BANDS)}.")
    radios = {}
    for band in BANDS:
        if band not in defaults:
            fail(f"wireless.radios.{band} has no default; check wireless_defaults in group_vars.")
        record = deep_merge(defaults[band], declared.get(band) or {})
        advanced = record.get("advanced") or {}
        mode = band_mode(band, record.get("mode", "ax"))
        width = band_width(band, record.get("width", "20"))
        radios[band] = {
            "enabled": as_bool(record.get("enabled", True), f"wireless.radios.{band}.enabled"),
            "mode": mode,
            "channel": band_channel(band, record.get("channel", "auto")),
            "exclude_dfs": as_bool(
                record.get("exclude_dfs", False), f"wireless.radios.{band}.exclude_dfs"
            ),
            "acs_chan_bias": band_chan_bias(band, record.get("acs_chan_bias", [])),
            "width": width,
            "htmode": htmode(band, mode, width),
            "legacy_rates": as_bool(
                record.get("legacy_rates", False), f"wireless.radios.{band}.legacy_rates"
            ),
            "txpower": str(as_int(record.get("txpower", 20), f"wireless.radios.{band}.txpower", 0, 40)),
            "advanced": {
                "cell_density": as_enum(
                    advanced.get("cell_density", "normal"),
                    f"wireless.radios.{band}.advanced.cell_density",
                    tuple(CELL_DENSITY),
                ),
                "distance": advanced.get("distance", "auto"),
                "fragmentation_threshold": advanced.get("fragmentation_threshold", "off"),
                "rts_threshold": advanced.get("rts_threshold", "off"),
                "force_40mhz": as_bool(
                    advanced.get("force_40mhz", False),
                    f"wireless.radios.{band}.advanced.force_40mhz",
                ),
                "beacon_interval": as_int(
                    advanced.get("beacon_interval", 100),
                    f"wireless.radios.{band}.advanced.beacon_interval",
                    15,
                    65535,
                ),
                "rx_ldpc": as_bool(
                    advanced.get("rx_ldpc", True),
                    f"wireless.radios.{band}.advanced.rx_ldpc",
                ),
                "tx_ldpc": as_bool(
                    advanced.get("tx_ldpc", True),
                    f"wireless.radios.{band}.advanced.tx_ldpc",
                ),
            },
        }
        distance = str(radios[band]["advanced"]["distance"]).strip().lower()
        if distance == "auto":
            radios[band]["advanced"]["distance"] = 0
        elif not distance.isdigit() or not 0 <= int(distance) <= 114750:
            fail(f"wireless.radios.{band}.advanced.distance must be 'auto' or 0..114750.")
        else:
            radios[band]["advanced"]["distance"] = int(distance)
        for key in ("fragmentation_threshold", "rts_threshold"):
            value = str(radios[band]["advanced"][key]).strip().lower()
            if value == "off":
                radios[band]["advanced"][key] = 0
            elif not value.isdigit():
                fail(f"wireless.radios.{band}.advanced.{key} must be 'off' or a number.")
            else:
                radios[band]["advanced"][key] = int(value)
        if band != "5g" and radios[band]["exclude_dfs"]:
            fail(f"wireless.radios.{band}.exclude_dfs is 5 GHz only.")
        if band != "2g":
            radios[band]["legacy_rates"] = False
        if radios[band]["mode"] == "legacy":
            radios[band]["htmode"] = ""
    return radios


def band_encryption(band, config, where):
    encryption = as_enum(
        config.get("encryption", "sae-mixed"), f"{where}.security.encryption", ENCRYPTIONS
    )
    if band == "6g" and encryption not in ("sae", "sae-mixed"):
        fail(f"{where}.security.encryption must be sae or sae-mixed on 6 GHz.")
    cipher = str(config.get("cipher", "auto")).strip().lower()
    if cipher not in CIPHERS:
        fail(f"{where}.security.cipher must be one of {', '.join(CIPHERS)}, not '{cipher}'.")
    if encryption in ("sae", "sae-mixed", "owe") and cipher not in ("auto", "ccmp"):
        fail(f"{where}.security.cipher must be auto or ccmp with WPA3/OWE, not '{cipher}'.")
    return encryption, cipher


def band_pmf(config, encryption, where):
    pmf = str(config.get("pmf", "auto")).strip().lower()
    if pmf not in ("auto",) + tuple(PMF):
        fail(f"{where}.security.pmf must be auto, disabled, optional or required.")
    if pmf == "auto":
        pmf = "required" if encryption in ("sae", "owe") else (
            "optional" if encryption == "sae-mixed" else "disabled"
        )
    if encryption in ("sae", "sae-mixed", "owe") and pmf == "disabled":
        fail(f"{where}.security.pmf cannot be disabled with WPA3/OWE ({encryption}).")
    return pmf


def macfilter_value(policy):
    """Map LuCI's "disable" to an absent UCI option (allow/deny are the only values)."""
    return "" if policy == "disable" else policy


def band_key(keys, interface, band):
    entry = keys.get(interface)
    if not isinstance(entry, dict):
        fail(
            f"vault_wifi_key.{interface} must map each band to its key "
            f"(e.g. vault_wifi_key.{interface}.{band}); see docs/wireless.md."
        )
    return str(entry.get(band) or "").strip()


def parse_interfaces(raw, network_raw, defaults_raw, keys, enabled_vlans, radios, features):
    network = json.loads(network_raw or "{}")
    defaults = json.loads(defaults_raw or "{}")
    interfaces = {}
    for interface, bands in json.loads(raw or "{}").items():
        if interface not in network:
            fail(f"wireless.interfaces.{interface} has no network.interfaces entry.")
        if not isinstance(bands, dict):
            fail(f"wireless.interfaces.{interface} must be a mapping of bands.")
        interfaces[interface] = {}
        for band, record in bands.items():
            if band not in BANDS:
                fail(f"wireless.interfaces.{interface}: unsupported band '{band}'.")
            if not isinstance(record, dict):
                fail(f"wireless.interfaces.{interface}.{band} must be a mapping.")
            cfg = deep_merge(defaults, record)
            where = f"wireless.interfaces.{interface}.{band}"
            encryption, cipher = band_encryption(band, cfg.get("security") or {}, where)
            security = cfg.get("security") or {}
            pmf = band_pmf(security, encryption, where)
            active = (
                bool(cfg.get("enabled", True))
                and interface in enabled_vlans
                and bool((radios.get(band) or {}).get("enabled", False))
            )
            needs_key = encryption not in ("owe", "none")
            key = band_key(keys, interface, band) if active and needs_key else ""
            if active and needs_key and not 8 <= len(key) <= 63:
                fail(f"Wi-Fi key for {interface}.{band} must be 8-63 characters.")
            mac_filter = cfg.get("mac_filter") or {}
            policy = as_enum(
                mac_filter.get("policy", "disable"), f"{where}.mac_filter.policy", MAC_FILTER
            )
            maclist = mac_filter.get("list") or []
            if not isinstance(maclist, list):
                fail(f"{where}.mac_filter.list must be a list of MAC addresses.")
            for mac in maclist:
                if not MAC_RE.match(str(mac)):
                    fail(f"{where}.mac_filter.list has an invalid MAC address: {mac!r}.")
            advanced = cfg.get("advanced") or {}
            ifname = str(advanced.get("ifname", "") or "").strip()
            if ifname and not IFNAME_RE.match(ifname):
                fail(f"{where}.advanced.ifname is not a valid interface name: {ifname!r}.")
            macaddr = str(advanced.get("macaddr", "") or "").strip()
            if macaddr and macaddr != "random" and not MAC_RE.match(macaddr):
                fail(f"{where}.advanced.macaddr must be empty, 'random' or a MAC address.")
            roaming = cfg.get("roaming") or {}
            roaming_enabled = as_bool(roaming.get("enabled", True), f"{where}.roaming.enabled")
            wants_11k = as_bool(roaming.get("k", False), f"{where}.roaming.k")
            wants_11v = (
                str(roaming.get("time_advertisement", "disabled")).strip().lower() == "enabled"
                or as_bool(roaming.get("bss_transition", False), f"{where}.roaming.bss_transition")
                or as_bool(roaming.get("proxy_arp", False), f"{where}.roaming.proxy_arp")
                or as_bool(roaming.get("wnm_sleep_mode", False), f"{where}.roaming.wnm_sleep_mode")
                or as_bool(
                    roaming.get("wnm_sleep_mode_no_keys", False),
                    f"{where}.roaming.wnm_sleep_mode_no_keys",
                )
            )
            if active and encryption in ("sae", "sae-mixed") and not features["sae"]:
                fail(f"{where}.security.encryption={encryption} needs wpad with SAE; install wpad-mbedtls.")
            if active and encryption == "owe" and not features["full"]:
                fail(f"{where}.security.encryption=owe needs full wpad (wpad-mbedtls); install it first.")
            interfaces[interface][band] = {
                "enabled": as_bool(cfg.get("enabled", True), f"{where}.enabled"),
                "ssid": as_string(cfg.get("ssid", ""), f"{where}.ssid"),
                "hidden": as_bool(cfg.get("hidden", False), f"{where}.hidden"),
                "wmm": as_bool(cfg.get("wmm", True), f"{where}.wmm"),
                "encryption": encryption,
                "cipher": cipher,
                "pmf": pmf,
                "key": key,
                "krack": as_bool(security.get("krack", False), f"{where}.security.krack"),
                "wps": as_bool(security.get("wps", False), f"{where}.security.wps"),
                "mac_filter": {"policy": policy, "list": [str(mac) for mac in maclist]},
                "advanced": {
                    "multicast_to_unicast": as_bool(
                        advanced.get("multicast_to_unicast", False),
                        f"{where}.advanced.multicast_to_unicast",
                    ),
                    "isolate_clients": as_bool(
                        advanced.get("isolate_clients", False),
                        f"{where}.advanced.isolate_clients",
                    ),
                    "isolate_bridge_port": as_bool(
                        advanced.get("isolate_bridge_port", False),
                        f"{where}.advanced.isolate_bridge_port",
                    ),
                    "ifname": ifname,
                    "macaddr": macaddr,
                    "short_preamble": as_bool(
                        advanced.get("short_preamble", True),
                        f"{where}.advanced.short_preamble",
                    ),
                    "dtim_period": as_int(
                        advanced.get("dtim_period", 2), f"{where}.advanced.dtim_period", 1, 255
                    ),
                    "gtk_rekey": as_int(
                        advanced.get("gtk_rekey", 600), f"{where}.advanced.gtk_rekey"
                    ),
                    "disable_inactivity_poll": as_bool(
                        advanced.get("disable_inactivity_poll", False),
                        f"{where}.advanced.disable_inactivity_poll",
                    ),
                    "inactivity_limit": as_int(
                        advanced.get("inactivity_limit", 300),
                        f"{where}.advanced.inactivity_limit",
                    ),
                    "max_listen_interval": as_int(
                        advanced.get("max_listen_interval", 65535),
                        f"{where}.advanced.max_listen_interval",
                    ),
                    "disassoc_low_ack": as_bool(
                        advanced.get("disassoc_low_ack", True),
                        f"{where}.advanced.disassoc_low_ack",
                    ),
                },
                "roaming": {
                    "enabled": roaming_enabled,
                    "mobility_domain": str(roaming.get("mobility_domain", "") or "").strip().lower(),
                    "ft_over_ds": as_bool(
                        roaming.get("ft_over_ds", False), f"{where}.roaming.ft_over_ds"
                    ),
                    "ft_psk_generate_local": as_bool(
                        roaming.get("ft_psk_generate_local", True),
                        f"{where}.roaming.ft_psk_generate_local",
                    ),
                    "reassociation_deadline": as_int(
                        roaming.get("reassociation_deadline", 20000),
                        f"{where}.roaming.reassociation_deadline",
                        1000,
                        65535,
                    ),
                    "k": wants_11k,
                    "neighbor_report": as_bool(
                        roaming.get("neighbor_report", True), f"{where}.roaming.neighbor_report"
                    ),
                    "beacon_report": as_bool(
                        roaming.get("beacon_report", True), f"{where}.roaming.beacon_report"
                    ),
                    "time_advertisement": as_enum(
                        roaming.get("time_advertisement", "disabled"),
                        f"{where}.roaming.time_advertisement",
                        ("disabled", "enabled"),
                    ),
                    "time_zone": str(roaming.get("time_zone", "") or "").strip(),
                    "wnm_sleep_mode": as_bool(
                        roaming.get("wnm_sleep_mode", False), f"{where}.roaming.wnm_sleep_mode"
                    ),
                    "wnm_sleep_mode_no_keys": as_bool(
                        roaming.get("wnm_sleep_mode_no_keys", False),
                        f"{where}.roaming.wnm_sleep_mode_no_keys",
                    ),
                    "bss_transition": as_bool(
                        roaming.get("bss_transition", False), f"{where}.roaming.bss_transition"
                    ),
                    "proxy_arp": as_bool(
                        roaming.get("proxy_arp", False), f"{where}.roaming.proxy_arp"
                    ),
                },
            }
            entry = interfaces[interface][band]
            md = entry["roaming"]["mobility_domain"]
            if md and not re.match(r"^[0-9a-f]{4}$", md):
                fail(f"{where}.roaming.mobility_domain must be 4 hex characters, not '{md}'.")
            entry["roaming"]["vlan_id"] = int(network[interface]["id"])
            if active and not features["full"]:
                if wants_11k or wants_11v:
                    warn(
                        f"{where}.roaming requests 802.11k/v but "
                        f"{features['wpad'] or 'no wpad'} does not provide it; disabling them."
                    )
                entry["roaming"].update(
                    {
                        "k": False,
                        "neighbor_report": False,
                        "beacon_report": False,
                        "time_advertisement": "disabled",
                        "wnm_sleep_mode": False,
                        "wnm_sleep_mode_no_keys": False,
                        "bss_transition": False,
                        "proxy_arp": False,
                    }
                )
            if active and entry["roaming"]["enabled"] and not features["11r"]:
                warn(f"{where}.roaming.enabled needs 802.11r support; disabling it.")
                entry["roaming"]["enabled"] = False
            if active and entry["wps"] and not features["wps"]:
                warn(f"{where}.security.wps needs WPS support; disabling it.")
                entry["wps"] = False
    return interfaces


def set_radio(radio, band, cfg):
    if not cfg["enabled"]:
        uci("set", f"wireless.{radio}.disabled=1")
        return
    uci("set", f"wireless.{radio}.disabled=0")
    uci("set", f"wireless.{radio}.country={cfg['country']}")
    uci("set", f"wireless.{radio}.channel={cfg['channel']}")
    uci("set", f"wireless.{radio}.acs_exclude_dfs={1 if cfg['exclude_dfs'] else 0}")
    if cfg["acs_chan_bias"]:
        uci("set", f"wireless.{radio}.acs_chan_bias={' '.join(cfg['acs_chan_bias'])}")
    else:
        uci("-q", "delete", f"wireless.{radio}.acs_chan_bias", check=False)
    if cfg["htmode"]:
        uci("set", f"wireless.{radio}.htmode={cfg['htmode']}")
    else:
        uci("-q", "delete", f"wireless.{radio}.htmode", check=False)
    uci("set", f"wireless.{radio}.txpower={cfg['txpower']}")
    uci("set", f"wireless.{radio}.cell_density={CELL_DENSITY[cfg['advanced']['cell_density']]}")
    if band == "2g":
        uci("set", f"wireless.{radio}.legacy_rates={1 if cfg['legacy_rates'] else 0}")
    advanced = cfg["advanced"]
    uci("set", f"wireless.{radio}.distance={advanced['distance']}")
    uci("set", f"wireless.{radio}.frag={advanced['fragmentation_threshold']}")
    uci("set", f"wireless.{radio}.rts={advanced['rts_threshold']}")
    uci("set", f"wireless.{radio}.noscan={1 if advanced['force_40mhz'] else 0}")
    uci("set", f"wireless.{radio}.beacon_int={advanced['beacon_interval']}")
    uci("set", f"wireless.{radio}.rxldpc={1 if advanced['rx_ldpc'] else 0}")
    uci("set", f"wireless.{radio}.ldpc={1 if advanced['tx_ldpc'] else 0}")


def create_ap(section, radio, interface, band, cfg, timezone_code):
    advanced = cfg["advanced"]
    roaming = cfg["roaming"]
    uci("set", f"wireless.{section}=wifi-iface")
    uci("set", f"wireless.{section}.device={radio}")
    uci("set", f"wireless.{section}.network={interface}")
    uci("set", f"wireless.{section}.disabled=0")
    uci("set", f"wireless.{section}.mode=ap")
    uci("set", f"wireless.{section}.ssid={cfg['ssid']}")
    encryption = cfg["encryption"]
    if cfg["cipher"] != "auto":
        encryption = f"{encryption}+{cfg['cipher']}"
    uci("set", f"wireless.{section}.encryption={encryption}")
    if cfg["encryption"] in ("owe", "none"):
        uci("-q", "delete", f"wireless.{section}.key", check=False)
    else:
        uci("set", f"wireless.{section}.key={cfg['key']}")
    uci("set", f"wireless.{section}.ieee80211w={PMF[cfg['pmf']]}")
    if cfg["krack"]:
        uci("set", f"wireless.{section}.wpa_disable_eapol_key_retries=1")
    else:
        uci("-q", "delete", f"wireless.{section}.wpa_disable_eapol_key_retries", check=False)
    if cfg["wps"]:
        uci("set", f"wireless.{section}.wps_pushbutton=1")
    else:
        uci("-q", "delete", f"wireless.{section}.wps_pushbutton", check=False)
    macfilter = macfilter_value(cfg["mac_filter"]["policy"])
    if macfilter:
        uci("set", f"wireless.{section}.macfilter={macfilter}")
        for mac in cfg["mac_filter"]["list"]:
            uci("add_list", f"wireless.{section}.maclist={mac}")
    if advanced["multicast_to_unicast"]:
        uci("set", f"wireless.{section}.multicast_to_unicast_all=1")
    if advanced["isolate_clients"]:
        uci("set", f"wireless.{section}.isolate=1")
    if advanced["isolate_bridge_port"]:
        uci("set", f"wireless.{section}.bridge_isolate=1")
    if advanced["ifname"]:
        uci("set", f"wireless.{section}.ifname={advanced['ifname']}")
    if advanced["macaddr"]:
        uci("set", f"wireless.{section}.macaddr={advanced['macaddr']}")
    uci("set", f"wireless.{section}.short_preamble={1 if advanced['short_preamble'] else 0}")
    uci("set", f"wireless.{section}.dtim_period={advanced['dtim_period']}")
    uci("set", f"wireless.{section}.wpa_group_rekey={advanced['gtk_rekey']}")
    if advanced["disable_inactivity_poll"]:
        uci("set", f"wireless.{section}.skip_inactivity_poll=1")
    uci("set", f"wireless.{section}.max_inactivity={advanced['inactivity_limit']}")
    uci("set", f"wireless.{section}.max_listen_interval={advanced['max_listen_interval']}")
    uci("set", f"wireless.{section}.disassoc_low_ack={1 if advanced['disassoc_low_ack'] else 0}")
    uci("set", f"wireless.{section}.wmm={1 if cfg['wmm'] else 0}")
    uci("set", f"wireless.{section}.hidden={1 if cfg['hidden'] else 0}")

    if roaming["enabled"]:
        uci("set", f"wireless.{section}.ieee80211r=1")
        mobility_domain = roaming["mobility_domain"] or f"{roaming['vlan_id']:04x}"
        uci("set", f"wireless.{section}.mobility_domain={mobility_domain}")
        uci("set", f"wireless.{section}.ft_over_ds={1 if roaming['ft_over_ds'] else 0}")
        if cfg["encryption"] in ("psk", "psk2", "psk-mixed"):
            uci(
                "set",
                f"wireless.{section}.ft_psk_generate_local="
                f"{1 if roaming['ft_psk_generate_local'] else 0}",
            )
        uci(
            "set",
            f"wireless.{section}.reassociation_deadline={roaming['reassociation_deadline']}",
        )
    if roaming["k"]:
        uci("set", f"wireless.{section}.ieee80211k=1")
        uci(
            "set",
            f"wireless.{section}.rrm_neighbor_report="
            f"{1 if roaming['neighbor_report'] else 0}",
        )
        uci(
            "set",
            f"wireless.{section}.rrm_beacon_report="
            f"{1 if roaming['beacon_report'] else 0}",
        )
    if roaming["time_advertisement"] == "enabled":
        uci("set", f"wireless.{section}.time_advertisement=2")
        uci(
            "set",
            f"wireless.{section}.time_zone={roaming['time_zone'] or timezone_code}",
        )
    if roaming["wnm_sleep_mode"]:
        uci("set", f"wireless.{section}.wnm_sleep_mode=1")
    if roaming["wnm_sleep_mode_no_keys"]:
        uci("set", f"wireless.{section}.wnm_sleep_mode_no_keys=1")
    if roaming["bss_transition"]:
        uci("set", f"wireless.{section}.bss_transition=1")
    if roaming["proxy_arp"]:
        uci("set", f"wireless.{section}.proxy_arp=1")


def main():
    features = probe_features()
    radios = parse_radios(
        os.environ.get("WIFI_RADIOS", "{}"),
        os.environ.get("WIFI_RADIO_DEFAULTS", "{}"),
    )
    enabled_vlans = os.environ.get("ENABLED_VLANS", "").split()
    interfaces = parse_interfaces(
        os.environ.get("WIFI_INTERFACES", "{}"),
        os.environ.get("VLANS", "{}"),
        os.environ.get("WIFI_BAND_DEFAULTS", "{}"),
        json.loads(os.environ.get("WIFI_KEYS", "{}")),
        enabled_vlans,
        radios,
        features,
    )
    country = os.environ.get("WIFI_COUNTRY", "CN")
    timezone_code = os.environ.get("TIMEZONE_CODE", "UTC0")

    show = uci_show("wireless")
    detected = {}
    for radio in section_ids(show, "wifi-device"):
        band = uci_get(f"wireless.{radio}.band")
        if band in BANDS:
            detected.setdefault(band, []).append(radio)

    if not detected:
        print("No wireless radios detected; skipping wireless configuration.", file=sys.stderr)
        print(json.dumps({"has_wifi": False, "changed": False, "features": features}))
        return

    before = export_hash("wireless")
    for band in BANDS:
        sections = detected.get(band, [])
        if radios[band]["enabled"] and not sections:
            warn(f"wireless.radios.{band} is enabled but the device has no {band} radio; skipping it.")
        for radio in sections:
            cfg = dict(radios[band])
            cfg["country"] = country
            set_radio(radio, band, cfg)

    first = {
        band: (sections[0] if radios[band]["enabled"] else "")
        for band, sections in detected.items()
    }

    for section in section_ids(show, "wifi-iface"):
        uci("-q", "delete", f"wireless.{section}", check=False)

    for interface, bands in interfaces.items():
        if interface not in enabled_vlans:
            continue
        if not interface_exists(interface):
            warn(f"network interface '{interface}' is not configured on this device; skipping its SSIDs.")
            continue
        for band, cfg in bands.items():
            if not cfg["enabled"] or not first.get(band):
                continue
            create_ap(f"w{interface}_{band}", first[band], interface, band, cfg, timezone_code)

    changed = export_hash("wireless") != before
    if changed:
        uci("commit", "wireless")
    else:
        uci("revert", "wireless", check=False)
    print(json.dumps({"has_wifi": True, "changed": changed, "features": features}))


if __name__ == "__main__":
    main()
