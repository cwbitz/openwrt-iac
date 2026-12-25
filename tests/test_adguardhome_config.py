"""Coverage for the AdGuard Home local-upstream merge filter."""
from __future__ import annotations

import importlib.util
import pathlib

import pytest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def _load():
    spec = importlib.util.spec_from_file_location(
        "adguardhome", ROOT / "filter_plugins" / "adguardhome.py"
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


MODULE = _load()
FILTERS = MODULE.FilterModule().filters()


def test_filter_is_registered():
    assert "adguardhome_config" in FILTERS


def test_dnsmasq_local_zones_are_merged_once_and_keep_manual_entries():
    config = {
        "schema_version": 34,
        "dns": {
            "upstream_dns": [
                "[/codez.dpdns.org/]127.0.0.1:54",
                "[/lan/]127.0.0.1:54",
                "[/internal/]127.0.0.1:54",
                "10.0.254.2:53535",
            ],
            "local_ptr_upstreams": ["127.0.0.1:54"],
        },
    }
    dhcp_cfg = {
        "dnsmasq": {
            "domain": "internal",
            "addresses": [{"domain": "codez.dpdns.org", "address": "10.0.40.31"}],
            "domain_search": ["lan.internal", "dev.internal"],
            "hosts": [{"domain": "prod.internal", "hostname": "app"}],
        }
    }

    result = FILTERS["adguardhome_config"](
        config, dhcp_cfg, "127.0.0.1:54"
    )

    assert result["dns"]["upstream_dns"] == [
        "[/lan/]127.0.0.1:54",
        "[/codez.dpdns.org/]127.0.0.1:54",
        "[/dev.internal/]127.0.0.1:54",
        "[/internal/]127.0.0.1:54",
        "[/lan.internal/]127.0.0.1:54",
        "[/prod.internal/]127.0.0.1:54",
        "10.0.254.2:53535",
    ]
    assert result["dns"]["local_ptr_upstreams"] == ["127.0.0.1:54"]
    assert config["dns"]["upstream_dns"][0] == "[/codez.dpdns.org/]127.0.0.1:54"


def test_managed_route_replaces_a_stale_server_and_splits_mixed_selectors():
    config = {
        "dns": {
            "upstream_dns": [
                "[/codez.dpdns.org/]9.9.9.9",
                "[/codez.dpdns.org/example.org/]9.9.9.9",
                "10.0.254.2:53535",
            ]
        }
    }
    dhcp_cfg = {
        "dnsmasq": {
            "domain": "",
            "addresses": ["/codez.dpdns.org/10.0.40.31"],
        }
    }

    result = FILTERS["adguardhome_config"](config, dhcp_cfg, "127.0.0.1:54")

    assert result["dns"]["upstream_dns"] == [
        "[/example.org/]9.9.9.9",
        "[/codez.dpdns.org/]127.0.0.1:54",
        "10.0.254.2:53535",
    ]


def test_no_dnsmasq_zones_keeps_the_operator_config_list():
    config = {"dns": {"upstream_dns": ["127.0.0.1:53535"]}}
    result = FILTERS["adguardhome_config"](config, {"dnsmasq": {}}, "127.0.0.1:54")
    assert result["dns"]["upstream_dns"] == ["127.0.0.1:53535"]


def test_missing_upstream_list_is_created_and_local_domains_are_normalized():
    result = FILTERS["adguardhome_config"](
        {"schema_version": 34},
        {
            "dnsmasq": {
                "domain": "Internal",
                "addresses": [
                    {"domain": " Codez.DPDNS.org. "},
                    {"domain": "codez.dpdns.org"},
                ],
            }
        },
        "127.0.0.1:54",
    )
    assert result["dns"]["upstream_dns"] == [
        "[/codez.dpdns.org/]127.0.0.1:54",
        "[/internal/]127.0.0.1:54",
    ]


def test_invalid_configuration_shapes_fail_before_deployment():
    with pytest.raises(ValueError, match="configuration must be a mapping"):
        FILTERS["adguardhome_config"]([], {}, "127.0.0.1:54")
    with pytest.raises(ValueError, match="upstream_dns must be a list"):
        FILTERS["adguardhome_config"]({"dns": {"upstream_dns": "x"}}, {}, "127.0.0.1:54")
    with pytest.raises(ValueError, match="addresses entry is invalid"):
        FILTERS["adguardhome_config"](
            {"dns": {}}, {"dnsmasq": {"addresses": ["not-a-rule"]}}, "127.0.0.1:54"
        )
    with pytest.raises(ValueError, match="invalid local DNS domain"):
        FILTERS["adguardhome_config"](
            {"dns": {}}, {"dnsmasq": {"addresses": ["/bad domain/10.0.0.1"]}}, "127.0.0.1:54"
        )
