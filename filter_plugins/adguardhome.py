"""Merge dnsmasq-backed local DNS zones into AdGuard Home configuration.

The operator owns ``.config/adguardhome/AdGuardHome.yaml``; this filter only
adds/replaces the domain-specific upstream entries for zones that dnsmasq
serves locally.  The local zone list is derived from the same parsed DHCP
mapping used by the ``dhcp`` role, so ``dhcp.dnsmasq.address`` remains the
single source for split-horizon address zones.
"""

from __future__ import annotations

import copy
import re
from collections.abc import Mapping
from typing import Any

DOMAIN_UPSTREAM = re.compile(r"^\[/(?P<domains>[^\]]+)/\](?P<server>\S.*)$")


def _mapping(value: object, where: str) -> Mapping:
    if value is None:
        return {}
    if not isinstance(value, Mapping):
        raise ValueError(f"{where} must be a mapping")
    return value


def _normalize_domain(value: object) -> str:
    if value is None:
        return ""
    text = str(value).strip().strip(".").lower()
    if not text:
        return ""
    if "/" in text or "[" in text or "]" in text or any(char.isspace() for char in text):
        raise ValueError(f"invalid local DNS domain {value!r}")
    return text


def _local_domains(dhcp_cfg: object) -> list[str]:
    cfg = _mapping(dhcp_cfg, "dhcp_cfg")
    dnsmasq = _mapping(cfg.get("dnsmasq"), "dhcp.dnsmasq")
    domains: list[str] = []

    def add(value: object) -> None:
        domain = _normalize_domain(value)
        if domain:
            domains.append(domain)

    addresses = dnsmasq.get("addresses") or []
    if not isinstance(addresses, list):
        raise ValueError("dhcp_cfg.dnsmasq.addresses must be a list")
    for entry in addresses:
        if isinstance(entry, Mapping):
            add(entry.get("domain"))
            continue
        if isinstance(entry, str):
            parts = entry.strip().split("/")
            if len(parts) >= 3 and parts[0] == "":
                add(parts[1])
                continue
        raise ValueError(f"dhcp_cfg.dnsmasq.addresses entry is invalid: {entry!r}")

    add(dnsmasq.get("domain"))
    domain_search = dnsmasq.get("domain_search") or []
    if not isinstance(domain_search, list):
        raise ValueError("dhcp_cfg.dnsmasq.domain_search must be a list")
    for value in domain_search:
        add(value)
    hosts = dnsmasq.get("hosts") or []
    if not isinstance(hosts, list):
        raise ValueError("dhcp_cfg.dnsmasq.hosts must be a list")
    for host in hosts:
        host_cfg = _mapping(host, "dhcp_cfg.dnsmasq.hosts entry")
        add(host_cfg.get("domain"))
    return sorted(set(domains))


def _parse_domain_upstream(entry: object) -> tuple[list[str], str] | None:
    if not isinstance(entry, str):
        return None
    match = DOMAIN_UPSTREAM.match(entry.strip())
    if not match:
        return None
    domains = [
        value.strip().strip(".").lower()
        for value in match.group("domains").split("/")
        if value.strip()
    ]
    if not domains:
        return None
    return domains, match.group("server").strip()


def _merge_upstreams(
    upstreams: list, derived_domains: set[str], endpoint: str
) -> list:
    remaining: list = []
    for entry in upstreams:
        parsed = _parse_domain_upstream(entry)
        if parsed is None:
            remaining.append(entry)
            continue
        domains, server = parsed
        unmanaged = [domain for domain in domains if domain not in derived_domains]
        if len(unmanaged) == len(domains):
            remaining.append(entry)
        elif unmanaged:
            remaining.append(f"[/{'/'.join(unmanaged)}/]{server}")

    generated = [f"[/{domain}/]{endpoint}" for domain in sorted(derived_domains)]
    insert_at = len(remaining)
    for index, entry in enumerate(remaining):
        if _parse_domain_upstream(entry) is None:
            insert_at = index
            break
    merged = remaining[:insert_at] + generated + remaining[insert_at:]

    seen: set[str] = set()
    result: list = []
    for entry in merged:
        key = entry if isinstance(entry, str) else repr(entry)
        if key in seen:
            continue
        seen.add(key)
        result.append(entry)
    return result


def merge_local_upstreams(
    config: object, dhcp_cfg: object, endpoint: object
) -> dict[str, Any]:
    if not isinstance(config, Mapping):
        raise ValueError("AdGuard Home configuration must be a mapping")
    endpoint_text = str(endpoint).strip()
    if not endpoint_text:
        raise ValueError("AdGuard Home local upstream endpoint must not be empty")

    derived_domains = set(_local_domains(dhcp_cfg))
    result = copy.deepcopy(dict(config))
    dns = result.get("dns")
    if dns is None:
        dns = {}
        result["dns"] = dns
    elif not isinstance(dns, Mapping):
        raise ValueError("AdGuard Home dns must be a mapping")
    else:
        dns = dict(dns)
        result["dns"] = dns

    upstreams = dns.get("upstream_dns")
    if upstreams is None:
        upstreams = []
    if not isinstance(upstreams, list):
        raise ValueError("AdGuard Home dns.upstream_dns must be a list")
    dns["upstream_dns"] = _merge_upstreams(
        list(upstreams), derived_domains, endpoint_text
    )
    return result


class FilterModule:
    def filters(self):
        return {"adguardhome_config": merge_local_upstreams}
