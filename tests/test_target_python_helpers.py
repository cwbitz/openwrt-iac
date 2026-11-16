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
