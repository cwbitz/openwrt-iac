"""Regression coverage for the fixes found during the live-device test run."""
from __future__ import annotations

import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def role_index(playbook: str, role: str) -> int:
    lines = read(playbook).splitlines()
    for index, line in enumerate(lines):
        if line.strip() == f"- role: {role}":
            return index
    raise AssertionError(f"{playbook} does not declare role {role}")


def test_usteer_template_is_uci() -> None:
    first = read("roles/usteer/templates/usteer.j2").splitlines()[0]
    assert first == "config usteer"


def test_python_playbooks_probe_credentials() -> None:
    for playbook in ("playbooks/python_bootstrap.yml", "playbooks/python_remove.yml"):
        assert "import_playbook: connectivity_probe.yml" in read(playbook)


def test_adguardhome_runs_before_dhcp() -> None:
    playbook = "playbooks/openwrt.yml"
    assert role_index(playbook, "adguardhome") < role_index(playbook, "dhcp")


def test_network_preflight_stages_the_probe_in_check_mode() -> None:
    blocks = read("roles/network/tasks/preflight.yml").split("- name:")
    install = next(block for block in blocks if "install the topology probe" in block)
    assert "check_mode: false" in install


def test_dhcp_requires_an_upstream_when_agh_and_honk_are_off() -> None:
    assert "dhcp.dnsmasq.upstreams" in read("roles/dhcp/tasks/main.yml")
    assert "dhcp_dnsmasq_upstreams" in read("roles/dhcp/templates/dhcp.j2")


def test_project_owned_configs_discard_uci_deltas() -> None:
    for task_file, package in (
        ("roles/network/tasks/apply.yml", "network"),
        ("roles/dhcp/tasks/main.yml", "dhcp"),
        ("roles/firewall/tasks/main.yml", "firewall"),
    ):
        assert f"uci, revert, {package}" in read(task_file)


def test_network_guard_creates_the_helper_directory() -> None:
    playbook = read("playbooks/network_guarded.yml")
    assert playbook.index("path: /usr/lib/openwrt-iac") < playbook.index("network-guard.sh")
