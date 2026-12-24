"""Regression coverage for the traffic slice live-device defects."""
from __future__ import annotations

import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def test_traffic_dry_run_skips_a_missing_vnstat_config() -> None:
    tasks = read("roles/traffic/tasks/main.yml")
    assert "Check the vnstat configuration file" in tasks
    assert "check_mode: false" in tasks
    assert "traffic_vnstat_conf.stat.exists" in tasks


def test_disabled_traffic_slice_stops_and_disables_services() -> None:
    teardown = read("roles/teardown/tasks/main.yml")
    assert "disabled traffic slice off" in teardown
    assert "teardown_services: [nlbwmon, vnstat]" in teardown
