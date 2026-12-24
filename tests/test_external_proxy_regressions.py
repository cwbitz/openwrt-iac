"""Regression coverage for the disabled external_proxy router-mode path."""
from __future__ import annotations

import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def test_disabled_external_proxy_does_not_require_an_xproxy_vlan() -> None:
    tasks = read("roles/external_proxy/tasks/main.yml")
    derive = tasks.split("- name: Derive the proxy policy source interfaces", 1)[1].split("- name:", 1)[0]
    assert "when: external_proxy_cfg.enable | bool" in derive
    render = tasks.split("- name: Render the proxy policy script", 1)[1].split("- name:", 1)[0]
    assert "when: external_proxy_cfg.enable | bool" in render


def test_disabled_external_proxy_skips_a_missing_init_script() -> None:
    tasks = read("roles/external_proxy/tasks/main.yml")
    assert "Check the proxy policy init script" in tasks
    stop = tasks.split("- name: Stop and disable the proxy policy route", 1)[1].split("- name:", 1)[0]
    assert "external_proxy_init_state.stat.exists" in stop
