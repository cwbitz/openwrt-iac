"""Coverage for the target-side Python helpers and the UCI module."""
from __future__ import annotations

import importlib.util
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


def test_wireless_parses_vlan_records():
    wireless = load("wireless", "roles/wireless/files/wireless.py")

    assert wireless.parse_vlans(
        "lan:10:192.168.10.1:1:1:1:0:0 kid:20:192.168.20.1:0:0:0:1:1"
    ) == {
        "lan": {"id": 10, "ipv4": "192.168.10.1", "ipv6": "1", "roaming": "1", "wifi": True, "isolate": False, "2g_only": False},
        "kid": {"id": 20, "ipv4": "192.168.20.1", "ipv6": "0", "roaming": "0", "wifi": False, "isolate": True, "2g_only": True},
    }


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
