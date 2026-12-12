"""Coverage for the target-side Python helpers and the UCI module."""
from __future__ import annotations

import importlib.util
import json
import pathlib
from typing import Any

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class FakeModule:
    def __init__(self, stdout: str, rc: int = 0):
        self.stdout = stdout
        self.rc = rc

    def run_command(self, argv: list[str]):
        return self.rc, self.stdout, ""


def test_preflight_sorts_ports_numerically():
    preflight = load("preflight", "roles/network/files/preflight.py")

    assert preflight.sorted_ports(["lan10", "lan2", "lan1", "wan"]) == [
        "wan",
        "lan1",
        "lan2",
        "lan10",
    ]


def test_preflight_ap_keeps_the_wan_uplink_by_default():
    preflight = load("preflight", "roles/network/files/preflight.py")

    assert preflight.ap_topology("eth1", ["lan1", "lan2", "lan3", "lan4", "lan5"]) == {
        "lan_ports": ["eth1", "lan1", "lan2", "lan3", "lan4", "lan5"],
        "trunk_port": "eth1",
        "trunk_native": "",
        "access_ports": {},
        "blackhole_ports": ["lan1", "lan2", "lan3", "lan4", "lan5"],
    }


def test_preflight_ap_maps_access_ports_per_vlan():
    preflight = load("preflight", "roles/network/files/preflight.py")

    assert preflight.ap_topology(
        "eth1",
        ["lan1", "lan2", "lan3", "lan4", "lan5"],
        access_ports=[
            {"vlan": "lan", "port": "lan1"},
            {"vlan": "lan", "port": "lan5"},
            {"vlan": "kid", "port": "lan2"},
            {"vlan": "guest", "port": "lan3"},
            {"vlan": "iot", "port": "lan4"},
        ],
    ) == {
        "lan_ports": ["eth1", "lan1", "lan2", "lan3", "lan4", "lan5"],
        "trunk_port": "eth1",
        "trunk_native": "",
        "access_ports": {
            "lan": ["lan1", "lan5"],
            "kid": ["lan2"],
            "guest": ["lan3"],
            "iot": ["lan4"],
        },
        "blackhole_ports": [],
    }


def test_preflight_declared_router_ports():
    preflight = load("preflight", "roles/network/files/preflight.py")

    assert preflight.declared_topology(
        [
            {"port": "eth1", "role": "wan"},
            {"port": "eth0", "role": "trunk"},
            {"port": "lan2", "role": "access", "vlan": "kid"},
        ],
        "router",
        ["eth1", "eth0", "lan1", "lan2"],
        "eth1",
        ["eth0", "eth1", "lan1", "lan2"],
    ) == {
        "wan_device": "eth1",
        "lan_ports": ["eth0", "lan2", "lan1"],
        "trunk_port": "eth0",
        "trunk_native": "",
        "access_ports": {"kid": ["lan2"]},
        "blackhole_ports": ["lan1"],
    }


def test_preflight_declared_ap_ports_park_the_undeclared():
    preflight = load("preflight", "roles/network/files/preflight.py")

    assert preflight.declared_topology(
        [
            {"port": "eth1", "role": "trunk"},
            {"port": "lan1", "role": "access", "vlan": "lan"},
        ],
        "ap",
        ["eth1", "lan1", "lan2"],
        "eth1",
        ["eth1", "lan1", "lan2"],
    ) == {
        "wan_device": "",
        "lan_ports": ["eth1", "lan1", "lan2"],
        "trunk_port": "eth1",
        "trunk_native": "",
        "access_ports": {"lan": ["lan1"]},
        "blackhole_ports": ["lan2"],
    }


def test_preflight_declared_ports_reject_a_wan_on_an_ap():
    preflight = load("preflight", "roles/network/files/preflight.py")

    try:
        preflight.declared_topology(
            [{"port": "eth1", "role": "wan"}, {"port": "eth0", "role": "trunk"}],
            "ap",
            ["eth1", "eth0"],
            "eth1",
            ["eth1", "eth0"],
        )
    except ValueError as error:
        assert "no WAN port" in str(error)
    else:
        raise AssertionError("a wan role on an AP must fail")


def test_preflight_declared_ports_reject_a_duplicate_or_vlanless_access():
    preflight = load("preflight", "roles/network/files/preflight.py")

    for entries, expected in (
        (
            [
                {"port": "eth1", "role": "trunk"},
                {"port": "lan1", "role": "access", "vlan": "lan"},
                {"port": "lan1", "role": "parked"},
            ],
            "more than once",
        ),
        (
            [{"port": "eth1", "role": "trunk"}, {"port": "lan1", "role": "access"}],
            "needs a vlan",
        ),
    ):
        try:
            preflight.declared_topology(
                entries, "ap", ["eth1", "lan1"], "eth1", ["eth1", "lan1"]
            )
        except ValueError as error:
            assert expected in str(error)
        else:
            raise AssertionError(f"{expected!r} must fail")


def test_preflight_ap_rejects_a_reused_access_port():
    preflight = load("preflight", "roles/network/files/preflight.py")

    try:
        preflight.ap_topology(
            "eth1",
            ["lan1", "lan2"],
            access_ports=[
                {"vlan": "lan", "port": "lan2"},
                {"vlan": "kid", "port": "lan2"},
            ],
        )
    except ValueError as error:
        assert "already assigned" in str(error)
    else:
        raise AssertionError("a duplicated AP access port must fail")


def test_preflight_declared_trunk_native_vlan():
    preflight = load("preflight", "roles/network/files/preflight.py")

    topology = preflight.declared_topology(
        [
            {"port": "eth1", "role": "wan"},
            {"port": "eth0", "role": "trunk", "native": "lan"},
        ],
        "router",
        ["eth1", "eth0"],
        "eth1",
        ["eth1", "eth0"],
    )
    assert topology["trunk_port"] == "eth0"
    assert topology["trunk_native"] == "lan"


def test_preflight_declared_ports_reject_a_bad_native_vlan():
    preflight = load("preflight", "roles/network/files/preflight.py")

    for entries, expected in (
        (
            [
                {"port": "eth1", "role": "wan"},
                {"port": "eth0", "role": "trunk", "native": "Lan"},
            ],
            "is not a VLAN name",
        ),
        (
            [
                {"port": "eth1", "role": "wan"},
                {"port": "eth0", "role": "trunk"},
                {"port": "lan1", "role": "access", "vlan": "lan", "native": "lan"},
            ],
            "only valid on role: trunk",
        ),
    ):
        try:
            preflight.declared_topology(
                entries,
                "router",
                ["eth1", "eth0", "lan1"],
                "eth1",
                ["eth1", "eth0", "lan1"],
            )
        except ValueError as error:
            assert expected in str(error)
        else:
            raise AssertionError(f"{expected!r} must fail")


def test_preflight_declared_ports_reject_unknown_keys():
    preflight = load("preflight", "roles/network/files/preflight.py")

    try:
        preflight.declared_topology(
            [
                {"port": "eth1", "role": "wan"},
                {"port": "eth0", "role": "trunk", "native": "lan", "ssid": "test"},
            ],
            "router",
            ["eth1", "eth0"],
            "eth1",
            ["eth1", "eth0"],
        )
    except ValueError as error:
        assert "unknown keys: ssid" in str(error)
    else:
        raise AssertionError("an unknown ports key must fail")


RADIO_DEFAULTS = {
    "2g": {
        "enabled": True,
        "mode": "AX",
        "channel": "auto",
        "acs_chan_bias": [],
        "width": 20,
        "legacy_rates": False,
        "txpower": 16,
        "advanced": {
            "cell_density": "normal",
            "distance": "auto",
            "fragmentation_threshold": "off",
            "rts_threshold": "off",
            "force_40mhz": False,
            "beacon_interval": 100,
            "rx_ldpc": True,
            "tx_ldpc": True,
        },
    },
    "5g": {
        "enabled": True,
        "mode": "AX",
        "channel": "auto",
        "exclude_dfs": False,
        "acs_chan_bias": [],
        "width": 80,
        "txpower": 19,
        "advanced": {
            "cell_density": "very_high",
            "distance": "auto",
            "fragmentation_threshold": "off",
            "rts_threshold": "off",
            "force_40mhz": False,
            "beacon_interval": 100,
            "rx_ldpc": True,
            "tx_ldpc": True,
        },
    },
    "6g": {
        "enabled": False,
        "mode": "AX",
        "channel": "auto",
        "acs_chan_bias": [],
        "width": 160,
        "txpower": 20,
        "advanced": {
            "cell_density": "very_high",
            "distance": "auto",
            "fragmentation_threshold": "off",
            "rts_threshold": "off",
            "force_40mhz": False,
            "beacon_interval": 100,
            "rx_ldpc": True,
            "tx_ldpc": True,
        },
    },
}

BAND_DEFAULTS = {
    "enabled": True,
    "ssid": "",
    "security": {
        "encryption": "sae-mixed",
        "cipher": "auto",
        "pmf": "auto",
        "krack": False,
        "wps": False,
    },
    "mac_filter": {"policy": "disable", "list": []},
    "advanced": {
        "multicast_to_unicast": False,
        "isolate_clients": False,
        "isolate_bridge_port": False,
        "ifname": "",
        "macaddr": "",
        "short_preamble": True,
        "dtim_period": 2,
        "gtk_rekey": 600,
        "disable_inactivity_poll": False,
        "inactivity_limit": 300,
        "max_listen_interval": 65535,
        "disassoc_low_ack": True,
    },
    "roaming": {
        "enabled": True,
        "mobility_domain": "",
        "ft_over_ds": False,
        "ft_psk_generate_local": True,
        "reassociation_deadline": 20000,
        "k": False,
        "neighbor_report": True,
        "beacon_report": True,
        "time_advertisement": "disabled",
        "time_zone": "",
        "wnm_sleep_mode": False,
        "wnm_sleep_mode_no_keys": False,
        "bss_transition": False,
        "proxy_arp": False,
    },
}

FULL_WPAD = {
    "wpad": "wpad-mbedtls-1",
    "full": True,
    "basic": False,
    "sae": True,
    "11r": True,
    "11k": True,
    "11v": True,
    "wps": True,
}


def wireless_radios():
    return {
        "2g": {"enabled": True, "mode": "ax", "channel": "auto", "width": "20",
               "htmode": "HE20", "legacy_rates": False, "txpower": "16",
               "advanced": {"cell_density": "normal", "distance": 0,
                            "fragmentation_threshold": 0, "rts_threshold": 0,
                            "force_40mhz": False, "beacon_interval": 100,
                            "rx_ldpc": True, "tx_ldpc": True}},
        "5g": {"enabled": True, "mode": "ax", "channel": "auto", "width": "80",
               "htmode": "HE80", "legacy_rates": False, "txpower": "19",
               "advanced": {"cell_density": "very_high", "distance": 0,
                            "fragmentation_threshold": 0, "rts_threshold": 0,
                            "force_40mhz": False, "beacon_interval": 100,
                            "rx_ldpc": True, "tx_ldpc": True}},
        "6g": {"enabled": False, "mode": "ax", "channel": "auto", "width": "160",
               "htmode": "HE160", "legacy_rates": False, "txpower": "20",
               "advanced": {"cell_density": "very_high", "distance": 0,
                            "fragmentation_threshold": 0, "rts_threshold": 0,
                            "force_40mhz": False, "beacon_interval": 100,
                            "rx_ldpc": True, "tx_ldpc": True}},
    }


def test_wireless_parses_the_declared_radios():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    radios = wireless.parse_radios(
        '{"2g": {"enabled": true, "txpower": 10, "channel": 11}, "6g": {"enabled": true}}',
        json.dumps(RADIO_DEFAULTS),
    )

    assert radios["2g"]["enabled"] is True
    assert radios["2g"]["txpower"] == "10"
    assert radios["2g"]["channel"] == "11"
    assert radios["2g"]["htmode"] == "HE20"
    assert radios["5g"]["htmode"] == "HE80"
    assert radios["6g"]["enabled"] is True
    assert radios["6g"]["htmode"] == "HE160"
    assert radios["2g"]["advanced"]["cell_density"] == "normal"


def test_wireless_rejects_an_invalid_radio_channel():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.parse_radios('{"2g": {"channel": "2412"}}', json.dumps(RADIO_DEFAULTS))
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("a channel outside 1-233 must be rejected")


def test_wireless_rejects_80211ac_on_2ghz():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.parse_radios('{"2g": {"mode": "AC"}}', json.dumps(RADIO_DEFAULTS))
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("802.11ac must be rejected on 2.4 GHz")


def test_wireless_rejects_160mhz_on_2ghz():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.parse_radios('{"2g": {"width": 160}}', json.dumps(RADIO_DEFAULTS))
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("160 MHz must be rejected on 2.4 GHz")


def test_wireless_parses_acs_channel_selection():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    radios = wireless.parse_radios(
        '{"5g": {"exclude_dfs": true, "acs_chan_bias": ["36:0.8", "149:1.25"]}}',
        json.dumps(RADIO_DEFAULTS),
    )

    assert radios["5g"]["exclude_dfs"] is True
    assert radios["5g"]["acs_chan_bias"] == ["36:0.8", "149:1.25"]
    assert radios["2g"]["exclude_dfs"] is False
    assert radios["2g"]["acs_chan_bias"] == []


def test_wireless_rejects_dfs_exclusion_outside_5ghz():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.parse_radios('{"2g": {"exclude_dfs": true}}', json.dumps(RADIO_DEFAULTS))
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("DFS exclusion must be rejected outside 5 GHz")


def test_wireless_rejects_an_invalid_acs_chan_bias():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    for bias in ('["36-0.8"]', '["999:0.8"]', '["36:"]', '"36:0.8"'):
        try:
            wireless.parse_radios(
                f'{{"5g": {{"acs_chan_bias": {bias}}}}}', json.dumps(RADIO_DEFAULTS)
            )
        except SystemExit as error:
            assert error.code == 1
        else:
            raise AssertionError(f"acs_chan_bias={bias} must be rejected")


def test_wireless_parses_the_interface_hierarchy():
    wireless = load("wireless", "roles/wireless/files/wireless.py")
    raw = json.dumps({
        "lan": {
            "2g": {
                "ssid": "MyWifi1",
                "security": {"encryption": "psk2"},
                "roaming": {"enabled": False, "k": True, "bss_transition": True},
            },
            "5g": {"ssid": "MyWifi1", "security": {"encryption": "sae-mixed"}},
        }
    })

    interfaces = wireless.parse_interfaces(
        raw,
        json.dumps({"lan": {"id": 10}}),
        json.dumps(BAND_DEFAULTS),
        {"lan": {"2g": "12345678", "5g": "abcdefgh"}},
        ["lan"],
        wireless_radios(),
        FULL_WPAD,
    )

    assert interfaces["lan"]["2g"]["ssid"] == "MyWifi1"
    assert interfaces["lan"]["2g"]["encryption"] == "psk2"
    assert interfaces["lan"]["2g"]["pmf"] == "disabled"
    assert interfaces["lan"]["2g"]["roaming"]["enabled"] is False
    assert interfaces["lan"]["2g"]["roaming"]["bss_transition"] is True
    assert interfaces["lan"]["2g"]["roaming"]["vlan_id"] == 10
    assert interfaces["lan"]["5g"]["pmf"] == "optional"


def test_wireless_rejects_an_interface_without_a_network_entry():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.parse_interfaces(
            '{"lan": {"2g": {"ssid": "MyWifi1"}}}',
            "{}",
            json.dumps(BAND_DEFAULTS),
            {"lan": {"2g": "12345678"}},
            ["lan"],
            wireless_radios(),
            FULL_WPAD,
        )
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("a wireless.interfaces entry without a network must be rejected")


def test_wireless_maps_disabled_mac_filter_to_an_absent_option():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    assert wireless.macfilter_value("disable") == ""
    assert wireless.macfilter_value("allow") == "allow"
    assert wireless.macfilter_value("deny") == "deny"


def test_wireless_reads_the_per_band_key():
    wireless = load("wireless", "roles/wireless/files/wireless.py")
    keys = {"lan": {"2g": "oldprinter", "5g": "modernkey"}}

    assert wireless.band_key(keys, "lan", "2g") == "oldprinter"
    assert wireless.band_key(keys, "lan", "5g") == "modernkey"
    assert wireless.band_key(keys, "lan", "6g") == ""


def test_wireless_rejects_a_flat_per_interface_key():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.band_key({"lan": "flatkey1"}, "lan", "2g")
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("a flat per-interface key must be rejected")


def test_wireless_band_encryption_prefers_the_band_config():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    assert wireless.band_encryption("2g", {"encryption": "psk2"}, "x") == ("psk2", "auto")
    assert wireless.band_encryption("5g", {"encryption": "sae-mixed"}, "x") == ("sae-mixed", "auto")
    assert wireless.band_encryption("5g", {"encryption": "psk2", "cipher": "ccmp"}, "x") == (
        "psk2",
        "ccmp",
    )
    assert wireless.band_encryption("2g", {"encryption": "owe"}, "x") == ("owe", "auto")
    assert wireless.band_encryption("2g", {"encryption": "none"}, "x") == ("none", "auto")


def test_wireless_rejects_an_unknown_band_encryption():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.band_encryption("2g", {"encryption": "wep"}, "x")
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("an unsupported encryption must be rejected")


def test_wireless_rejects_wpa2_on_6ghz():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    try:
        wireless.band_encryption("6g", {"encryption": "psk2"}, "x")
    except SystemExit as error:
        assert error.code == 1
    else:
        raise AssertionError("6 GHz must stay on WPA3")


def test_wireless_disables_80211v_without_a_full_wpad():
    wireless = load("wireless", "roles/wireless/files/wireless.py")
    basic = dict(FULL_WPAD, full=False, wpad="wpad-basic-mbedtls-1", **{"11k": False, "11v": False})

    interfaces = wireless.parse_interfaces(
        json.dumps({"lan": {"2g": {"ssid": "MyWifi1", "roaming": {"bss_transition": True}}}}),
        json.dumps({"lan": {"id": 10}}),
        json.dumps(BAND_DEFAULTS),
        {"lan": {"2g": "12345678"}},
        ["lan"],
        wireless_radios(),
        basic,
    )

    assert interfaces["lan"]["2g"]["roaming"]["bss_transition"] is False


def test_wireless_selects_sections_by_type():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    show = "\n".join(
        [
            "wireless.radio0=wifi-device",
            "wireless.radio0.band='2g'",
            "wireless.default_radio0=wifi-iface",
            "wireless.radio1=wifi-device",
        ]
    )

    assert wireless.section_ids(show, "wifi-device") == ["radio0", "radio1"]
    assert wireless.section_ids(show, "wifi-iface") == ["default_radio0"]


def test_wireless_requires_a_configured_network_device(monkeypatch):
    wireless = load("wireless", "roles/wireless/files/wireless.py")
    monkeypatch.setattr(wireless, "uci_get", lambda key: "")

    assert wireless.network_device("lan") == "lan"
    assert wireless.interface_exists("lo")
    assert not wireless.interface_exists("definitely-not-a-network-device")


def test_uci_list_read_handles_spaces_in_values():
    uci = load("openwrt_uci", "library/openwrt_uci.py")
    module = FakeModule("opennds.setup.users_to_router='allow tcp port 2080' '443'\n")

    assert uci.get_list(module, "/sbin/uci", "opennds.setup.users_to_router") == [
        "allow tcp port 2080",
        "443",
    ]


def test_uci_scalar_read_strips_the_trailing_newline():
    uci = load("openwrt_uci", "library/openwrt_uci.py")
    module = FakeModule("1\n")

    assert uci.get_value(module, "/sbin/uci", "system.@system[0].log_remote") == "1"


def test_uci_missing_key_returns_none():
    uci = load("openwrt_uci", "library/openwrt_uci.py")

    assert uci.get_value(FakeModule("", rc=1), "/sbin/uci", "missing.key") is None
    assert uci.get_list(FakeModule("", rc=1), "/sbin/uci", "missing.key") is None
