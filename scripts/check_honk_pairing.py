#!/usr/bin/env python3
"""Check the honk routing layout and resolver declarations.

``00-default-routing.dae`` holds the DNS base and the safety rules.
``1*-routing.dae`` is the priority source-rule slot (for example
``10-priority-routing.dae``).
``2*-routing.dae`` is the operator's finance-rule slot (for example
``20-finance-routing.dae``).
``3*-routing.dae`` is the operator's exact-host/AI slot (for example
``30-ai-routing.dae``); it may carry a DNS block and honk merges it, but a
missing ``qname`` is only a warning. ``4*-routing.dae`` holds the generated
IPTV fragments and ``5*-routing.dae`` the minor IPTV fragments.
``99-general-routing.dae`` holds the operator catch-alls and loads last.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
HONK_TEMPLATE = ROOT / "inventory/host_vars/example/.config/honk"
DEFAULT_FILE = "00-default-routing.dae"
PRIORITY_GLOB = "1*-routing.dae"
FINANCE_GLOB = "2*-routing.dae"
CUSTOM_GLOB = "3*-routing.dae"
IPTV_MAJOR_GLOB = "4*-routing.dae"
EXTRA_GLOB = "5*-routing.dae"
CUSTOM_FILE = "99-general-routing.dae"


def honk_roots(explicit: list[str] | None = None) -> list[pathlib.Path]:
    """Explicit honk trees, or the committed example plus per-host trees."""
    if explicit:
        roots = [pathlib.Path(item) for item in explicit]
    else:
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


BUILTIN_RESOLVERS = {"local", "reject", "direct"}


def check_root(root: pathlib.Path) -> list[str]:
    problems: list[str] = []
    entry = (root / "config.dae").read_text(encoding="utf-8")
    entries = include_entries(entry)
    required = (
        DEFAULT_FILE,
        PRIORITY_GLOB,
        FINANCE_GLOB,
        CUSTOM_GLOB,
        IPTV_MAJOR_GLOB,
        CUSTOM_FILE,
    )
    for slot in required:
        if slot not in entries:
            problems.append(f"{root}/config.dae: no {slot} include")
    if all(slot in entries for slot in required):
        ordered = [entries.index(slot) for slot in required]
        if ordered != sorted(ordered):
            problems.append(
                f"{root}/config.dae: {DEFAULT_FILE} must load before {PRIORITY_GLOB}, "
                f"{PRIORITY_GLOB} before {FINANCE_GLOB}, {FINANCE_GLOB} before "
                f"{CUSTOM_GLOB}, {CUSTOM_GLOB} before {IPTV_MAJOR_GLOB}, and "
                f"{IPTV_MAJOR_GLOB} before {CUSTOM_FILE}"
            )
    if EXTRA_GLOB in entries and not (
        IPTV_MAJOR_GLOB in entries
        and entries.index(IPTV_MAJOR_GLOB) < entries.index(EXTRA_GLOB) < entries.index(CUSTOM_FILE)
    ):
        problems.append(
            f"{root}/config.dae: {EXTRA_GLOB} must load after {IPTV_MAJOR_GLOB} "
            f"and before {CUSTOM_FILE}"
        )
    declared = declared_resolvers((root / DEFAULT_FILE).read_text(encoding="utf-8"))
    for path in sorted(root.glob("*.dae")):
        if path.name == "config.dae":
            continue
        if re.search(r"(?m)^\s*bind\s*:", path.read_text(encoding="utf-8")):
            problems.append(f"{path}: dns.bind belongs in {root}/config.dae")
    fragments = []
    for pattern in (PRIORITY_GLOB, FINANCE_GLOB, CUSTOM_GLOB, IPTV_MAJOR_GLOB, EXTRA_GLOB):
        for path in sorted(root.glob(pattern)):
            fragments.append((path, "custom", path.read_text(encoding="utf-8")))
    broad = root / CUSTOM_FILE
    if broad.is_file():
        fragments.append((broad, "custom", broad.read_text(encoding="utf-8")))
    all_resolved = dns_hosts((root / DEFAULT_FILE).read_text(encoding="utf-8"))
    for path, label, text in fragments:
        all_resolved.update(dns_hosts(text))
    for path, label, text in fragments:
        if re.search(r"(?m)^\s*fallback\s*:", text):
            problems.append(f"{path}: a fragment must not declare a fallback")
        if "(must)" in text:
            problems.append(f"{path}: a fragment must not carry a (must) rule")
        for token in ("group {", "global {", "subscription {", "include {"):
            if token in text:
                problems.append(f"{path}: {label} fragment must not contain {token!r}")
        resolved = dns_hosts(text)
        for resolver in set(resolved.values()):
            if resolver not in declared and resolver not in BUILTIN_RESOLVERS:
                problems.append(
                    f"{path}: resolver {resolver} is not declared in {root}/{DEFAULT_FILE}"
                )
        routed = routing_hosts(text)
        missing = sorted(set(routed) - set(all_resolved))
        if missing:
            print(f"check_honk_pairing: warning: {path}: no DNS pairing for "
                  f"{len(missing)} host(s), e.g. {missing[:3]}", file=sys.stderr)
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "roots",
        nargs="*",
        help="honk configuration directories; default: the openwrt inventory",
    )
    args = parser.parse_args(argv)
    roots = honk_roots(args.roots)
    if not roots:
        print("check_honk_pairing: no honk configuration tree found", file=sys.stderr)
        return 1
    problems: list[str] = []
    for root in roots:
        problems.extend(check_root(root))
    if problems:
        for problem in problems:
            print(f"check_honk_pairing: {problem}", file=sys.stderr)
        return 1
    print("check_honk_pairing: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
