#!/usr/bin/env python3
"""Check that every generated stream host is paired with a DNS resolver.

The IPTV fragment is included before ``routing.dae`` and carries both the
measured ``domain(full: ...)`` rules and one ``qname(full: ...)`` rule per host.
A host without that pairing resolves through another region and hands a
GeoDNS/CDN-driven name the wrong edge, so the pairing is enforced here.
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
HONK_TEMPLATE = ROOT / "inventory/host_vars/example/.config/honk"


def honk_roots() -> list[pathlib.Path]:
    roots = [HONK_TEMPLATE]
    roots.extend(sorted((ROOT / "inventory/host_vars").glob("*/.config/honk")))
    return [root for root in roots if (root / "config.dae").is_file()]


def include_entries(text: str) -> list[str]:
    match = re.search(r"(?ms)^include\s*\{(.*?)^\}", text)
    if not match:
        return []
    return [
        line.strip()
        for line in (line.split("#")[0] for line in match.group(1).splitlines())
        if line.strip()
    ]


def routing_hosts(text: str) -> dict[str, str]:
    match = re.search(r"(?ms)^routing\s*\{(.*?)^\}", text)
    hosts: dict[str, str] = {}
    pending: list[str] = []
    for line in (match.group(1).splitlines() if match else []):
        value = line.strip()
        if value.startswith(("domain(", "dip(")):
            pending = []
            continue
        host = re.match(r'full:\s*"([^"]+)"', value)
        if host:
            pending.append(host.group(1))
            continue
        target = re.match(r"\)\s*->\s*(\S+)\s*$", value)
        if target:
            hosts.update({item: target.group(1) for item in pending})
            pending = []
    return hosts


def dns_hosts(text: str) -> dict[str, str]:
    hosts: dict[str, str] = {}
    pending: list[str] = []
    inside = False
    for line in text.splitlines():
        value = line.strip()
        if value.startswith("qname("):
            rest = value[len("qname("):]
            single = re.match(r"(.*)\)\s*->\s*(\S+)\s*$", rest)
            if single:
                for host in re.findall(r'full:\s*"([^"]+)"', single.group(1)):
                    hosts[host] = single.group(2)
                pending = []
                inside = False
                continue
            pending = re.findall(r'full:\s*"([^"]+)"', rest)
            inside = True
            continue
        if not inside:
            continue
        host = re.match(r'full:\s*"([^"]+)"', value)
        if host:
            pending.append(host.group(1))
            continue
        target = re.match(r"\)\s*->\s*(\S+)\s*$", value)
        if target:
            hosts.update({item: target.group(1) for item in pending})
            pending = []
            inside = False
    return hosts


def declared_resolvers(text: str) -> set[str]:
    block = re.search(r"(?ms)^\s*upstream\s*\{(.*?)^\s*\}", text)
    if not block:
        return set()
    return set(re.findall(r"^\s*([A-Za-z0-9_.:+-]+):\s*'", block.group(1), re.M))


def expected_resolver(group: str) -> str:
    return "alidns" if group == "direct" else f"googledns_{group.lower()}"


def check_root(root: pathlib.Path) -> list[str]:
    problems: list[str] = []
    entry = (root / "config.dae").read_text(encoding="utf-8")
    entries = include_entries(entry)
    for slot in ("*-regional.dae", "routing.dae", "*-routing.dae"):
        if slot not in entries:
            problems.append(f"{root}/config.dae: no {slot} include")
    if "*-regional.dae" in entries and "routing.dae" in entries:
        if entries.index("*-regional.dae") > entries.index("routing.dae"):
            problems.append(f"{root}/config.dae: *-regional.dae must load before routing.dae")
    declared = declared_resolvers((root / "routing.dae").read_text(encoding="utf-8"))
    for path in sorted(root.glob("*-regional.dae")):
        text = path.read_text(encoding="utf-8")
        if re.search(r"(?m)^\s*fallback\s*:", text):
            problems.append(f"{path}: a fragment must not declare a fallback")
        if "(must)" in text:
            problems.append(f"{path}: a fragment must not carry a (must) rule")
        if re.search(r"(?m)^\s*response\s*\{", text):
            problems.append(f"{path}: a fragment must not carry a DNS response rule")
        routed = routing_hosts(text)
        resolved = dns_hosts(text)
        missing = sorted(set(routed) - set(resolved))
        extra = sorted(set(resolved) - set(routed))
        if missing:
            problems.append(f"{path}: no DNS pairing for {len(missing)} host(s), e.g. {missing[:3]}")
        if extra:
            problems.append(f"{path}: DNS rule for unrouted host(s) {extra[:3]}")
        for host, group in routed.items():
            want = expected_resolver(group)
            if host in resolved and resolved[host] != want:
                problems.append(
                    f"{path}: {host} routes to {group} but resolves through {resolved[host]}"
                )
            if want not in declared:
                problems.append(f"{path}: resolver {want} is not declared in {root}/routing.dae")
    return problems


def main() -> int:
    problems: list[str] = []
    for root in honk_roots():
        problems.extend(check_root(root))
    if problems:
        for problem in problems:
            print(f"check_honk_pairing: {problem}", file=sys.stderr)
        return 1
    print("check_honk_pairing: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
