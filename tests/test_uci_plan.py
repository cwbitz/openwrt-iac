"""Coverage for the raw-UCI-to-role-config adapter (``filter_plugins/uci_plan.py``)."""
from __future__ import annotations

import importlib.util
import pathlib

import pytest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def _load():
    spec = importlib.util.spec_from_file_location(
        "uci_plan", ROOT / "filter_plugins" / "uci_plan.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


MODULE = _load()
FILTERS = MODULE.FilterModule().filters()


def system_defaults():
    return {
        "enable": True,
        "system": {"hostname": "OpenWrt", "zonename": "UTC", "timezone": "UTC0"},
        "ntp": {"server": ["time.example.com"]},
        "luci": {"mediaurlbase": "/luci-static/bootstrap"},
        "dropbear": {"manage": True, "PasswordAuth": "off", "RootPasswordAuth": "off"},
    }


def test_system_uses_raw_uci_names_and_rejects_unknown_options():
    cfg = FILTERS["uci_system"](
        {
            "system": {"hostname": "router", "zonename": "Asia/Shanghai", "timezone": "CST-8"},
            "ntp": {"server": ["ntp.example.com"]},
            "dropbear": {"PasswordAuth": "on", "RootPasswordAuth": "off"},
        },
        system_defaults(),
    )
    assert cfg["hostname"] == "router"
    assert cfg["timezone"] == "Asia/Shanghai"
    assert cfg["timezone_code"] == "CST-8"
    assert cfg["ntp_servers"] == ["ntp.example.com"]
    assert cfg["password_auth"] is True
    with pytest.raises(ValueError, match="unknown keys: hostname"):
        FILTERS["uci_system"]({"hostname": "router"}, system_defaults())


def test_network_derives_the_vlan_from_the_raw_device_and_ip6assign():
    cfg = FILTERS["uci_network"](
        {
            "interface": {
                "lan": {"device": "br-lan.10", "proto": "static", "ipaddr": "192.0.2.1", "ip6assign": "64", "enable": True},
                "guest": {"device": "br-lan.30", "proto": "static", "ipaddr": "192.0.2.30", "ip6assign": "0", "enable": False},
                "wan": {"proto": "dhcp"},
            }
        },
        {"interface": {}, "devices": {}, "globals": {}, "ipv6": {}, "checks": {}},
    )
    assert cfg["interfaces"]["lan"]["id"] == 10
    assert cfg["interfaces"]["lan"]["ipv6"] is True
    assert cfg["interfaces"]["guest"]["id"] == 30
    assert cfg["interfaces"]["guest"]["ipv6"] is False
    assert cfg["interfaces"]["wan"]["proto"] == "dhcp"
    with pytest.raises(ValueError, match="device must be br-lan"):
        FILTERS["uci_network"](
            {"interface": {"lan": {"device": "eth0"}}},
            {"interface": {}, "devices": {}, "globals": {}, "ipv6": {}, "checks": {}},
        )


def test_dhcp_converts_raw_dnsmasq_and_host_lease_sections():
    cfg = FILTERS["uci_dhcp"](
        {
            "dnsmasq": {
                "port": 54,
                "domain": "internal",
                "server": ["192.0.2.1"],
                "address": ["/example.com/192.0.2.10"],
                "domain_search": ["lan.internal", "dev.internal"],
            },
            "host": [{"name": "printer", "ip": "192.0.2.50", "domain": "iot.internal"}],
            "lease": [{"name": "nas", "ip": "192.0.2.20", "mac": "02:00:00:00:00:20", "interface": "lan"}],
        },
        {"dnsmasq": {}, "host": [], "lease": []},
    )
    assert cfg["dnsmasq"]["upstreams"] == ["192.0.2.1"]
    assert cfg["dnsmasq"]["addresses"] == [{"domain": "example.com", "address": "192.0.2.10"}]
    assert cfg["dnsmasq"]["domain_search"] == ["lan.internal", "dev.internal"]
    assert cfg["dnsmasq"]["hosts"][0]["hostname"] == "printer"
    assert cfg["dnsmasq"]["leases"][0]["vlan"] == "lan"


def test_wireless_maps_raw_htmode_encryption_pmf_and_roaming():
    defaults = {
        "wifi-device": {
            "2g": {"disabled": False, "htmode": "HE20", "channel": "auto", "cell_density": 1},
        },
        "wifi-iface": {},
    }
    iface_defaults = {
        "disabled": False,
        "ssid": "default",
        "encryption": "sae-mixed",
        "ieee80211w": 1,
    }
    cfg = FILTERS["uci_wireless"](
        {
            "wifi-device": {
                "2g": {"htmode": "HE40", "txpower": 16},
                "5g": {"disabled": True, "htmode": "VHT80", "acs_exclude_dfs": True},
            },
            "wifi-iface": {
                "lan": {
                    "2g": {
                        "ssid": "Home",
                        "encryption": "psk2+ccmp",
                        "ieee80211w": 0,
                        "macfilter": "allow",
                        "maclist": ["02:00:00:00:00:01"],
                        "isolate": True,
                        "ieee80211r": True,
                        "time_advertisement": 2,
                    }
                }
            },
        },
        defaults,
        iface_defaults,
    )
    assert cfg["radios"]["2g"]["mode"] == "ax"
    assert cfg["radios"]["2g"]["width"] == "40"
    assert cfg["radios"]["5g"]["enable"] is False
    assert cfg["radios"]["5g"]["exclude_dfs"] is True
    lan = cfg["interfaces"]["lan"]["2g"]
    assert lan["ssid"] == "Home"
    assert lan["security"]["encryption"] == "psk2"
    assert lan["security"]["cipher"] == "ccmp"
    assert lan["security"]["pmf"] == "disabled"
    assert lan["mac_filter"] == {"policy": "allow", "list": ["02:00:00:00:00:01"]}
    assert lan["advanced"]["isolate_clients"] is True
    assert lan["roaming"]["enable"] is True
    assert lan["roaming"]["time_advertisement"] == "enabled"


def test_firewall_and_traffic_use_raw_option_names():
    firewall = FILTERS["uci_firewall"](
        {
            "rule": [
                {
                    "sid": "lan_ssh",
                    "name": "LAN-Allow-SSH",
                    "src": "lan",
                    "dest": "",
                    "proto": ["tcp"],
                    "dest_port": "22",
                    "target": "ACCEPT",
                    "enabled": "0",
                }
            ],
            "redirect": [
                {
                    "sid": "web",
                    "name": "Web",
                    "src": "wan",
                    "src_dport": "443",
                    "dest": "lan",
                    "dest_ip": "192.0.2.10",
                    "dest_port": "443",
                    "proto": ["tcp"],
                }
            ],
        },
        {"rule": [], "redirect": []},
    )
    assert firewall["custom_rules"][0]["dport"] == "22"
    assert firewall["custom_rules"][0]["enable"] == "0"
    assert firewall["custom_redirects"][0]["dest_port"] == "443"
    traffic = FILTERS["uci_traffic"](
        {"enable": True, "vnstat": {"enable": True, "interface": ["pppoe-wan"]}},
        {"enable": False, "nlbwmon": {"enable": True, "database_directory": "/etc/nlbwmon"}, "vnstat": {"enable": True, "interface": ["pppoe-wan"]}},
    )
    assert traffic["vnstat"]["interfaces"] == ["pppoe-wan"]
    with pytest.raises(ValueError, match="must be a list"):
        FILTERS["uci_traffic"](
            {"vnstat": {"interface": "pppoe-wan"}},
            {"vnstat": {"interface": ["pppoe-wan"]}},
        )


def test_dhcp_allow_rules_must_not_narrow_destination():
    defaults = {"rule": [], "redirect": []}
    rule = {
        "sid": "lan_allow_dhcp",
        "name": "LAN-Allow-DHCP",
        "src": "lan",
        "dest": "",
        "proto": ["udp"],
        "dest_port": "67",
        "target": "ACCEPT",
        "family": "ipv4",
    }
    firewall = FILTERS["uci_firewall"]({"rule": [rule]}, defaults)
    assert firewall["custom_rules"][0]["dest"] == ""
    assert firewall["custom_rules"][0]["dest_ip"] == ""
    with pytest.raises(ValueError, match="dest empty"):
        FILTERS["uci_firewall"]({"rule": [rule | {"dest": "wan"}]}, defaults)
    with pytest.raises(ValueError, match="must not set dest_ip"):
        FILTERS["uci_firewall"]({"rule": [rule | {"dest_ip": "192.0.2.1"}]}, defaults)


def test_opennds_uses_raw_fas_secure_enabled_name():
    defaults = {
        "enable": False,
        "setup": {
            "gatewayinterface": "guest",
            "fas_secure_enabled": 2,
            "fasport": 2080,
            "faspath": "/fas-aes.php",
            "fasremotefqdn": "",
            "walledgarden_fqdn_list": [],
            "walledgarden_port_list": [],
            "sessiontimeout": 1440,
            "uploadrate": "",
            "downloadrate": "",
            "uploadquota": "",
            "downloadquota": "",
            "fup_upload_throttle_rate": "",
            "fup_download_throttle_rate": "",
        },
    }
    cfg = FILTERS["uci_opennds"]({"enable": True, "setup": {"fas_secure_enabled": 3}}, defaults)
    assert cfg["fas_secure_enable"] == 3
    with pytest.raises(ValueError, match="unknown keys: fas_secure_enable"):
        FILTERS["uci_opennds"]({"enable": True, "setup": {"fas_secure_enable": 3}}, defaults)
