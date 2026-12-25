"""Convert raw UCI-shaped operator knobs into the role-facing config shapes.

The operator inventory mirrors OpenWrt `/etc/config/*` package/section/option
names and hierarchy. Roles keep their stable internal semantic configs; this
filter is the single adapter between the two layers. Unknown keys are rejected
so a misspelled UCI option fails before a device is touched.
"""

from __future__ import annotations

from collections.abc import Mapping


def _fail(where: str, message: str) -> None:
    raise ValueError(f"{where}: {message}")


def _check_keys(value: object, allowed: set[str], where: str) -> Mapping:
    if not isinstance(value, Mapping):
        _fail(where, "must be a mapping")
    unknown = set(value) - allowed
    if unknown:
        _fail(where, f"unknown keys: {', '.join(sorted(map(str, unknown)))}")
    return value


def _truthy(value: object) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    return str(value).strip().lower() in {"1", "true", "yes", "on", "enabled"}


def _onoff(value: object) -> bool:
    return _truthy(value)


def _map_default(where: str, value: object) -> Mapping:
    if not isinstance(value, Mapping):
        _fail(where, "must be a mapping")
    return value


def _uci_system(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "system")
    _check_keys(cfg, {"enable", "system", "ntp", "luci", "dropbear"}, "system")
    system = _check_keys(cfg.get("system", {}), {"hostname", "zonename", "timezone"}, "system.system")
    ntp = _check_keys(cfg.get("ntp", {}), {"server"}, "system.ntp")
    luci = _check_keys(cfg.get("luci", {}), {"mediaurlbase"}, "system.luci")
    dropbear = _check_keys(cfg.get("dropbear", {}), {"manage", "PasswordAuth", "RootPasswordAuth"}, "system.dropbear")
    servers = ntp.get("server", [])
    if isinstance(servers, str):
        servers = [servers]
    if not isinstance(servers, list):
        _fail("system.ntp.server", "must be a list")
    return {
        "enable": cfg.get("enable", True),
        "hostname": system.get("hostname", ""),
        "timezone": system.get("zonename", ""),
        "timezone_code": system.get("timezone", ""),
        "ntp_servers": servers,
        "luci_mediaurlbase": luci.get("mediaurlbase", ""),
        "manage_dropbear": dropbear.get("manage", True),
        "password_auth": _onoff(dropbear.get("PasswordAuth", "off")),
    }


def _merge_dicts(defaults: object, raw: object, where: str) -> dict:
    base = dict(defaults or {})
    if raw is None:
        return base
    if not isinstance(raw, Mapping):
        _fail(where, "must be a mapping")
    merged = dict(base)
    for key, value in raw.items():
        if isinstance(merged.get(key), Mapping) and isinstance(value, Mapping):
            merged[key] = _merge_dicts(merged[key], value, f"{where}.{key}")
        else:
            merged[key] = value
    return merged


def _vlan_id_from_device(device: str, where: str) -> int:
    try:
        return int(str(device).rsplit(".", 1)[1])
    except (IndexError, ValueError):
        _fail(where, "device must be br-lan.<vlan-id> so the VLAN id can be derived")
        raise


def _uci_network(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "network")
    _check_keys(cfg, {"enable", "mode", "interface", "devices", "globals", "ipv6", "checks"}, "network")
    raw_ifaces = _check_keys(
        cfg.get("interface", {}),
        set((cfg.get("interface") or {}).keys()),
        "network.interface",
    )
    if not isinstance(raw_ifaces, Mapping):
        _fail("network.interface", "must be a mapping")
    ifaces: dict[str, dict] = {}
    wan_cfg: dict = {}
    netmask = "255.255.255.0"
    for name, item in raw_ifaces.items():
        where = f"network.interface.{name}"
        item = _check_keys(
            item,
            {
                "device", "proto", "ipaddr", "netmask", "gateway", "dns",
                "ip6assign", "enable", "dhcp", "dhcpv4", "vlan",
            },
            where,
        )
        if name == "wan":
            wan_cfg = {
                "proto": item.get("proto", "none"),
                "ipv4": item.get("ipaddr", ""),
                "netmask": item.get("netmask", netmask),
                "gateway": item.get("gateway", ""),
                "dns": item.get("dns", []),
            }
            netmask = item.get("netmask", netmask)
            continue
        device = item.get("device", "")
        vlan = item.get("vlan")
        if vlan is None:
            vlan = _vlan_id_from_device(str(device), where)
        ip6assign = str(item.get("ip6assign", "0")).strip().lower()
        ifaces[name] = {
            "id": int(vlan),
            "ipv4": item.get("ipaddr", ""),
            "netmask": item.get("netmask", netmask),
            "enable": item.get("enable", True),
            "ipv6": ip6assign not in {"", "0", "none", "off", "false"},
            "dhcp": item.get("dhcp", True),
            "dhcpv4": item.get("dhcpv4", "server"),
        }
        netmask = item.get("netmask", netmask)
    if wan_cfg:
        ifaces["wan"] = wan_cfg
    devices = cfg.get("devices", {})
    if not isinstance(devices, Mapping):
        _fail("network.devices", "must be a mapping")
    globals_cfg = cfg.get("globals", {})
    if not isinstance(globals_cfg, Mapping):
        _fail("network.globals", "must be a mapping")
    ipv6 = cfg.get("ipv6", {})
    if not isinstance(ipv6, Mapping):
        _fail("network.ipv6", "must be a mapping")
    checks = cfg.get("checks", {})
    if not isinstance(checks, Mapping):
        _fail("network.checks", "must be a mapping")
    return {
        "enable": cfg.get("enable", True),
        "mode": cfg.get("mode", "router"),
        "netmask": netmask,
        "interfaces": ifaces,
        "devices": dict(devices),
        "globals": dict(globals_cfg),
        "ipv6": dict(ipv6),
        "checks": dict(checks),
    }


def _parse_address_option(entries: object) -> list[dict]:
    if entries is None:
        return []
    if not isinstance(entries, list):
        raise ValueError("dhcp.dnsmasq.address: must be a list")
    out = []
    for entry in entries:
        if isinstance(entry, Mapping):
            out.append({"domain": str(entry.get("domain", "")), "address": str(entry.get("address", ""))})
            continue
        text = str(entry)
        if not (text.startswith("/") and text.count("/") >= 2):
            raise ValueError(f"dhcp.dnsmasq.address: expected /domain/ip, got {text!r}")
        _, domain, address = text.split("/", 2)
        out.append({"domain": domain, "address": address})
    return out


def _uci_dhcp(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "dhcp")
    _check_keys(cfg, {"enable", "dnsmasq", "host", "lease"}, "dhcp")
    dnsmasq = _check_keys(
        cfg.get("dnsmasq", {}),
        {"port", "domain", "server", "address", "domain_search"},
        "dhcp.dnsmasq",
    )
    hosts = []
    for index, entry in enumerate(cfg.get("host", []) or []):
        where = f"dhcp.host[{index}]"
        entry = _check_keys(entry, {"name", "ip", "domain", "dns"}, where)
        hosts.append({
            "hostname": entry.get("name", ""),
            "ip": entry.get("ip", ""),
            "domain": entry.get("domain", ""),
        })
    leases = []
    for index, entry in enumerate(cfg.get("lease", []) or []):
        where = f"dhcp.lease[{index}]"
        entry = _check_keys(entry, {"name", "ip", "mac", "interface", "dns", "leasetime"}, where)
        leases.append({
            "hostname": entry.get("name", ""),
            "ip": entry.get("ip", ""),
            "mac": entry.get("mac", ""),
            "vlan": entry.get("interface", ""),
        })
    return {
        "enable": cfg.get("enable", True),
        "dnsmasq": {
            "port": dnsmasq.get("port", "54"),
            "domain": dnsmasq.get("domain", ""),
            "upstreams": list(dnsmasq.get("server", []) or []),
            "addresses": _parse_address_option(dnsmasq.get("address", [])),
            "domain_search": list(dnsmasq.get("domain_search", []) or []),
            "hosts": hosts,
            "leases": leases,
        },
    }


def _uci_firewall(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "firewall")
    _check_keys(cfg, {"enable", "rule", "redirect"}, "firewall")
    rules = []
    for index, entry in enumerate(cfg.get("rule", []) or []):
        where = f"firewall.rule[{index}]"
        entry = _check_keys(
            entry,
            {
                "sid", "name", "src", "dest", "proto", "dest_port", "target",
                "family", "enabled", "icmp_type", "limit", "src_ip", "dest_ip",
            },
            where,
        )
        rule = {
            "sid": entry.get("sid", ""),
            "name": entry.get("name", ""),
            "src": entry.get("src", ""),
            "dest": entry.get("dest", ""),
            "proto": entry.get("proto", []),
            "dport": entry.get("dest_port", ""),
            "target": entry.get("target", "ACCEPT"),
            "family": entry.get("family", ""),
            "icmp_type": entry.get("icmp_type", []),
            "limit": entry.get("limit", ""),
            "src_ip": entry.get("src_ip", ""),
            "dest_ip": entry.get("dest_ip", ""),
        }
        if "enabled" in entry:
            rule["enable"] = entry["enabled"]
        if str(rule["name"]).endswith("-Allow-DHCP"):
            if rule["dest"]:
                _fail(where, f"{rule['name']}: must be a router-input rule with dest empty")
            if rule["dest_ip"]:
                _fail(where, f"{rule['name']}: must not set dest_ip so broadcast DHCP requests reach the server")
        rules.append(rule)
    redirects = []
    for index, entry in enumerate(cfg.get("redirect", []) or []):
        where = f"firewall.redirect[{index}]"
        entry = _check_keys(
            entry,
            {"sid", "name", "src", "src_dport", "dest", "dest_ip", "dest_port", "proto", "target", "family"},
            where,
        )
        redirects.append({
            "sid": entry.get("sid", ""),
            "name": entry.get("name", ""),
            "src": entry.get("src", ""),
            "src_dport": entry.get("src_dport", ""),
            "dest": entry.get("dest", ""),
            "dest_ip": entry.get("dest_ip", ""),
            "dest_port": entry.get("dest_port", ""),
            "proto": entry.get("proto", []),
            "family": entry.get("family", "ipv4"),
        })
    return {"enable": cfg.get("enable", True), "custom_rules": rules, "custom_redirects": redirects}


_WIRELESS_DEVICE_KEYS = {
    "disabled", "htmode", "channel", "acs_chan_bias", "acs_exclude_dfs",
    "legacy_rates", "txpower", "cell_density", "distance", "frag", "rts",
    "noscan", "beacon_int", "rxldpc", "ldpc",
}
_WIRELESS_IFACE_KEYS = {
    "disabled", "ssid", "hidden", "wmm", "encryption", "ieee80211w",
    "wpa_disable_eapol_key_retries", "wps_pushbutton", "macfilter", "maclist",
    "multicast_to_unicast_all", "isolate", "bridge_isolate", "ifname", "macaddr",
    "short_preamble", "dtim_period", "wpa_group_rekey", "skip_inactivity_poll",
    "max_inactivity", "max_listen_interval", "disassoc_low_ack",
    "ieee80211r", "mobility_domain", "ft_over_ds", "ft_psk_generate_local",
    "reassociation_deadline", "ieee80211k", "rrm_neighbor_report",
    "rrm_beacon_report", "time_advertisement", "time_zone", "wnm_sleep_mode",
    "wnm_sleep_mode_no_keys", "bss_transition", "proxy_arp",
}
_CELL = {0: "disabled", "0": "disabled", 1: "normal", "1": "normal", 2: "high", "2": "high", 3: "very_high", "3": "very_high",
         "disabled": "disabled", "normal": "normal", "high": "high", "very_high": "very_high"}
_PMF = {"disabled": "disabled", "optional": "optional", "required": "required"}


def _parse_htmode(value: object) -> tuple[str, str]:
    text = str(value or "").strip().upper()
    if not text:
        return "legacy", "20"
    for prefix, mode in (("HE", "ax"), ("VHT", "ac"), ("HT", "n")):
        if text.startswith(prefix) and text[len(prefix):].isdigit():
            return mode, text[len(prefix):]
    if text in {"NONE", "OFF"}:
        return "legacy", "20"
    raise ValueError(f"wireless.wifi-device.htmode: unsupported raw htmode {value!r}")


def _wireless_device_to_internal(band: str, raw: Mapping) -> dict:
    where = f"wireless.wifi-device.{band}"
    _check_keys(raw, _WIRELESS_DEVICE_KEYS, where)
    mode, width = _parse_htmode(raw.get("htmode", ""))
    cell = raw.get("cell_density", 1)
    if cell not in _CELL:
        _fail(f"{where}.cell_density", "must be 0..3 or the disabled/normal/high/very_high name")
    return {
        "enable": not _truthy(raw.get("disabled", False)),
        "mode": mode,
        "channel": raw.get("channel", "auto"),
        "exclude_dfs": _truthy(raw.get("acs_exclude_dfs", False)),
        "acs_chan_bias": list(raw.get("acs_chan_bias", []) or []),
        "width": width,
        "legacy_rates": _truthy(raw.get("legacy_rates", False)),
        "txpower": raw.get("txpower", 20),
        "advanced": {
            "cell_density": _CELL[cell],
            "distance": raw.get("distance", "auto"),
            "fragmentation_threshold": raw.get("frag", "off"),
            "rts_threshold": raw.get("rts", "off"),
            "force_40mhz": _truthy(raw.get("noscan", False)),
            "beacon_interval": raw.get("beacon_int", 100),
            "rx_ldpc": _truthy(raw.get("rxldpc", True)),
            "tx_ldpc": _truthy(raw.get("ldpc", True)),
        },
    }


def _wireless_iface_to_internal(where: str, raw: Mapping, defaults: Mapping) -> dict:
    record = _merge_dicts(defaults, raw, where)
    _check_keys(record, _WIRELESS_IFACE_KEYS, where)
    encryption_text = str(record.get("encryption", "sae-mixed")).strip().lower()
    if "+" in encryption_text:
        encryption, cipher = encryption_text.split("+", 1)
    else:
        encryption, cipher = encryption_text, "auto"
    ieee80211w = str(record.get("ieee80211w", "auto")).strip().lower()
    pmf = {"0": "disabled", "1": "optional", "2": "required"}.get(ieee80211w, ieee80211w)
    macfilter = str(record.get("macfilter", "") or "").strip().lower()
    policy = "disable" if macfilter in {"", "disable"} else macfilter
    return {
        "enable": not _truthy(record.get("disabled", False)),
        "ssid": record.get("ssid", ""),
        "hidden": _truthy(record.get("hidden", False)),
        "wmm": _truthy(record.get("wmm", True)),
        "security": {
            "encryption": encryption or "none",
            "cipher": cipher,
            "pmf": pmf or "auto",
            "krack": _truthy(record.get("wpa_disable_eapol_key_retries", False)),
            "wps": _truthy(record.get("wps_pushbutton", False)),
        },
        "mac_filter": {
            "policy": policy,
            "list": list(record.get("maclist", []) or []),
        },
        "advanced": {
            "multicast_to_unicast": _truthy(record.get("multicast_to_unicast_all", False)),
            "isolate_clients": _truthy(record.get("isolate", False)),
            "isolate_bridge_port": _truthy(record.get("bridge_isolate", False)),
            "ifname": record.get("ifname", ""),
            "macaddr": record.get("macaddr", ""),
            "short_preamble": _truthy(record.get("short_preamble", True)),
            "dtim_period": record.get("dtim_period", 2),
            "gtk_rekey": record.get("wpa_group_rekey", 600),
            "disable_inactivity_poll": _truthy(record.get("skip_inactivity_poll", False)),
            "inactivity_limit": record.get("max_inactivity", 300),
            "max_listen_interval": record.get("max_listen_interval", 65535),
            "disassoc_low_ack": _truthy(record.get("disassoc_low_ack", True)),
        },
        "roaming": {
            "enable": _truthy(record.get("ieee80211r", False)),
            "mobility_domain": record.get("mobility_domain", ""),
            "ft_over_ds": _truthy(record.get("ft_over_ds", False)),
            "ft_psk_generate_local": _truthy(record.get("ft_psk_generate_local", True)),
            "reassociation_deadline": record.get("reassociation_deadline", 20000),
            "k": _truthy(record.get("ieee80211k", False)),
            "neighbor_report": _truthy(record.get("rrm_neighbor_report", True)),
            "beacon_report": _truthy(record.get("rrm_beacon_report", True)),
            "time_advertisement": "enabled" if str(record.get("time_advertisement", "0")).strip().lower() in {"2", "enabled", "true"} else "disabled",
            "time_zone": record.get("time_zone", ""),
            "wnm_sleep_mode": _truthy(record.get("wnm_sleep_mode", False)),
            "wnm_sleep_mode_no_keys": _truthy(record.get("wnm_sleep_mode_no_keys", False)),
            "bss_transition": _truthy(record.get("bss_transition", False)),
            "proxy_arp": _truthy(record.get("proxy_arp", False)),
        },
    }


def _uci_wireless(raw: object, defaults: object, iface_defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "wireless")
    _check_keys(cfg, {"enable", "country", "wifi-device", "wifi-iface"}, "wireless")
    devices = cfg.get("wifi-device", {})
    if not isinstance(devices, Mapping):
        _fail("wireless.wifi-device", "must be a mapping")
    radio_defaults = (defaults or {}).get("wifi-device", {}) if isinstance(defaults, Mapping) else {}
    radios = {}
    for band, record in devices.items():
        merged = _merge_dicts(radio_defaults.get(band, {}), record, f"wireless.wifi-device.{band}")
        radios[band] = _wireless_device_to_internal(band, merged)
    interfaces = {}
    raw_ifaces = cfg.get("wifi-iface", {})
    if not isinstance(raw_ifaces, Mapping):
        _fail("wireless.wifi-iface", "must be a mapping")
    for interface, bands in raw_ifaces.items():
        if not isinstance(bands, Mapping):
            _fail(f"wireless.wifi-iface.{interface}", "must be a mapping of bands")
        interfaces[interface] = {}
        for band, record in bands.items():
            interfaces[interface][band] = _wireless_iface_to_internal(
                f"wireless.wifi-iface.{interface}.{band}", record, iface_defaults
            )
    return {
        "enable": cfg.get("enable", True),
        "country": cfg.get("country", "CN"),
        "radios": radios,
        "interfaces": interfaces,
    }


def _uci_wireless_radio_defaults(defaults: object) -> dict:
    devices = (defaults or {}).get("wifi-device", {}) if isinstance(defaults, Mapping) else {}
    return {band: _wireless_device_to_internal(band, record) for band, record in devices.items()}


def _uci_wireless_iface_defaults(iface_defaults: object, defaults: object) -> dict:
    raw_defaults = defaults if isinstance(defaults, Mapping) else {}
    return _wireless_iface_to_internal("wireless.wifi-iface-defaults", raw_defaults, {})


def _uci_mdns_repeater(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "mdns_repeater")
    _check_keys(cfg, {"enable", "main"}, "mdns_repeater")
    main = _check_keys(cfg.get("main", {}), {"interface"}, "mdns_repeater.main")
    return {"enable": cfg.get("enable", False), "interfaces": list(main.get("interface", []) or [])}


def _uci_monitoring(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "monitoring")
    _check_keys(cfg, {"enable", "system", "prometheus-node-exporter-lua", "collectors"}, "monitoring")
    system = _check_keys(cfg.get("system", {}), {"log_ip", "log_proto"}, "monitoring.system")
    prom = _check_keys(cfg.get("prometheus-node-exporter-lua", {}), {"main"}, "monitoring.prometheus-node-exporter-lua")
    main = _check_keys(prom.get("main", {}), {"listen_interface"}, "monitoring.prometheus-node-exporter-lua.main")
    return {
        "enable": cfg.get("enable", True),
        "interface": main.get("listen_interface", "lan"),
        "collectors": list(cfg.get("collectors", []) or []),
        "syslog_target": system.get("log_ip", ""),
        "syslog_proto": system.get("log_proto", "udp"),
    }


def _uci_opennds(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "opennds")
    _check_keys(cfg, {"enable", "setup"}, "opennds")
    section = _check_keys(
        cfg.get("setup", {}),
        {
            "gatewayinterface", "gatewayname", "gatewayfqdn", "gatewayport",
            "fasport", "faspath", "fasremotefqdn", "fas_secure_enabled",
            "walledgarden_fqdn_list", "walledgarden_port_list", "sessiontimeout",
            "uploadrate", "downloadrate", "uploadquota", "downloadquota",
            "fup_upload_throttle_rate", "fup_download_throttle_rate",
        },
        "opennds.setup",
    )
    remote = str(section.get("fasremotefqdn", "") or "")
    return {
        "enable": cfg.get("enable", False),
        "interface": section.get("gatewayinterface", "guest"),
        "gateway_name": section.get("gatewayname", ""),
        "gateway_fqdn": section.get("gatewayfqdn", ""),
        "gateway_port": section.get("gatewayport", 2050),
        "fas_mode": "remote" if remote else "local",
        "fas_secure_enable": int(section.get("fas_secure_enabled", 2)),
        "fas_host": remote,
        "fas_port": section.get("fasport", 2080),
        "fas_path": section.get("faspath", "/fas-aes.php"),
        "walled_garden_fqdn": list(section.get("walledgarden_fqdn_list", []) or []),
        "walled_garden_ports": list(section.get("walledgarden_port_list", []) or []),
        "session_timeout": section.get("sessiontimeout", 1440),
        "uploadrate": section.get("uploadrate", ""),
        "downloadrate": section.get("downloadrate", ""),
        "uploadquota": section.get("uploadquota", ""),
        "downloadquota": section.get("downloadquota", ""),
        "fup_upload_throttle_rate": section.get("fup_upload_throttle_rate", ""),
        "fup_download_throttle_rate": section.get("fup_download_throttle_rate", ""),
    }


def _uci_usteer(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "usteer")
    _check_keys(cfg, {"enable", "usteer"}, "usteer")
    section = _check_keys(
        cfg.get("usteer", {}),
        {
            "network", "syslog", "local_mode", "ipv6", "debug_level", "aggressiveness",
            "band_steering_interval", "band_steering_min_snr",
            "band_steering_signal_threshold", "min_connect_snr", "min_snr",
            "roam_trigger_snr", "ssid_list",
        },
        "usteer.usteer",
    )
    return {"enable": cfg.get("enable", False), **dict(section)}



def _uci_traffic(raw: object, defaults: object) -> dict:
    cfg = _merge_dicts(defaults, raw, "traffic")
    _check_keys(cfg, {"enable", "nlbwmon", "vnstat"}, "traffic")
    nlbwmon = _check_keys(
        cfg.get("nlbwmon", {}),
        {"enable", "database_directory"},
        "traffic.nlbwmon",
    )
    vnstat = _check_keys(cfg.get("vnstat", {}), {"enable", "interface"}, "traffic.vnstat")
    interfaces = vnstat.get("interface", [])
    if not isinstance(interfaces, list):
        _fail("traffic.vnstat.interface", "must be a list")
    return {
        "enable": cfg.get("enable", False),
        "nlbwmon": {
            "enable": nlbwmon.get("enable", True),
            "database_directory": nlbwmon.get("database_directory", "/etc/nlbwmon"),
        },
        "vnstat": {
            "enable": vnstat.get("enable", True),
            "interfaces": list(interfaces),
        },
    }

def _uci_system_filter(raw, defaults): return _uci_system(raw, defaults)
def _uci_network_filter(raw, defaults): return _uci_network(raw, defaults)
def _uci_dhcp_filter(raw, defaults): return _uci_dhcp(raw, defaults)
def _uci_firewall_filter(raw, defaults): return _uci_firewall(raw, defaults)
def _uci_wireless_filter(raw, defaults, iface_defaults): return _uci_wireless(raw, defaults, iface_defaults)
def _uci_mdns_repeater_filter(raw, defaults): return _uci_mdns_repeater(raw, defaults)
def _uci_monitoring_filter(raw, defaults): return _uci_monitoring(raw, defaults)
def _uci_opennds_filter(raw, defaults): return _uci_opennds(raw, defaults)
def _uci_usteer_filter(raw, defaults): return _uci_usteer(raw, defaults)
def _uci_traffic_filter(raw, defaults): return _uci_traffic(raw, defaults)


class FilterModule:
    def filters(self) -> dict[str, object]:
        return {
            "uci_system": _uci_system_filter,
            "uci_network": _uci_network_filter,
            "uci_dhcp": _uci_dhcp_filter,
            "uci_firewall": _uci_firewall_filter,
            "uci_wireless": _uci_wireless_filter,
            "uci_wireless_radio_defaults": _uci_wireless_radio_defaults,
            "uci_wireless_iface_defaults": _uci_wireless_iface_defaults,
            "uci_mdns_repeater": _uci_mdns_repeater_filter,
            "uci_monitoring": _uci_monitoring_filter,
            "uci_opennds": _uci_opennds_filter,
            "uci_usteer": _uci_usteer_filter,
            "uci_traffic": _uci_traffic_filter,
        }
