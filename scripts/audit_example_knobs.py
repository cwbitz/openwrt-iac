#!/usr/bin/env python3
"""Audit inventory/host_vars/example/main.yml against the project's knobs.

`make host-init` copies the example (comment-free) to
``inventory/host_vars/<host>/main.yml``, so the example is the template for every
new device and must carry every operator knob with its project default. This
audit (run by ``make lint`` / CI) keeps that true:

* **Presence** — every variable declared in ``roles/*/defaults/main.yml`` must be
  represented in the example.
* **Value** — its example value must equal the role default, so scaffolding a
  device is behaviour-neutral.
* **Derived knobs** — a knob whose ABSENCE is meaningful (its value is derived
  from another variable at run time, e.g. ``x | default(<derived>)``) must be
  documented but COMMENTED OUT, otherwise the derivation is defeated.
* Not per-device knobs (skipped): role-internal constants (fixed ports) and the
  control-node tooling — see the explicit sets below.

Standard library only (like the other scripts/), so a plain `python3` can run it.
Values are compared with a small scalar parser; a key whose value is a block or
nested structure is presence-checked only.

Usage: audit_example_knobs.py [repo root]      # exit 1 with a report on failure
"""
from __future__ import annotations

import glob
import os
import re
import sys

# --------------------------------------------------------------------------------
# Exclusions (explicit and documented — keep them in sync with the project).
# --------------------------------------------------------------------------------
# Role-internal constants that live in defaults/: the fixed internal ports. They
# are not per-device knobs (node_exporter's listen port, syslog port).
INTERNAL = {"monitoring_listen_port", "monitoring_syslog_port"}
# Control-node tooling, never an operator knob (the ansible-vault password path).
TOOLING = {"helper_vault_password_file", "helper_ansible_vault_bin"}
# Knobs whose ABSENCE is meaningful: the example documents them COMMENTED OUT so
# the run-time derivation still applies.
DERIVED = {"firewall_iot_ha_dest_ip"}
# Vault-bound inputs (the example references the vault variable while the role
# default adds a `| default('', true)` guard) — none in defaults/ today.
VAULT_BOUND: set[str] = set()

# The operator template and the declaration sites it must mirror.
EXAMPLE = "inventory/host_vars/example/main.yml"
SCAN_GLOBS = ["roles/*/defaults/main.yml"]

KEY_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$")
CKEY_RE = re.compile(r"^#\s*([A-Za-z_][A-Za-z0-9_]*):\s*(.*)$")


def strip_inline_comment(raw: str) -> str:
    """Drop a trailing ` # comment` that is outside quotes."""
    quote = ""
    for index, char in enumerate(raw):
        if quote:
            if char == quote:
                quote = ""
        elif char in "\"'":
            quote = char
        elif char == "#" and (index == 0 or raw[index - 1].isspace()):
            return raw[:index]
    return raw


def split_top_level(text: str) -> list[str]:
    """Split a flow collection body on commas that are outside quotes."""
    items, current, quote, depth = [], "", "", 0
    for char in text:
        if quote:
            current += char
            if char == quote:
                quote = ""
            continue
        if char in "\"'":
            quote = char
            current += char
        elif char in "[{":
            depth += 1
            current += char
        elif char in "]}":
            depth -= 1
            current += char
        elif char == "," and depth == 0:
            items.append(current)
            current = ""
        else:
            current += char
    if current.strip():
        items.append(current)
    return items


def parse_scalar(raw: str):
    """Parse the YAML subset used by the knob values; None = block/nested."""
    text = strip_inline_comment(raw).strip()
    if text == "":
        return None
    if text in ("true", "True"):
        return True
    if text in ("false", "False"):
        return False
    if text.startswith("[") and text.endswith("]"):
        body = text[1:-1].strip()
        return [parse_scalar(item) for item in split_top_level(body)] if body else []
    if len(text) >= 2 and text[0] == text[-1] and text[0] in "\"'":
        return text[1:-1]
    try:
        return int(text)
    except ValueError:
        pass
    try:
        return float(text)
    except ValueError:
        return text


def scan(path: str) -> tuple[dict, dict]:
    """Return ({key: value}, {key: value}) for ACTIVE and COMMENTED lines."""
    active: dict = {}
    commented: dict = {}
    try:
        handle = open(path, encoding="utf-8")
    except OSError:
        return active, commented
    with handle:
        for line in handle:
            if (m := KEY_RE.match(line)):
                active[m.group(1)] = parse_scalar(m.group(2))
            elif (m := CKEY_RE.match(line)):
                commented[m.group(1)] = parse_scalar(m.group(2))
    return active, commented


def declared_knobs(root: str) -> dict[str, tuple[object, str]]:
    """Effective default per knob (role defaults; no group_vars overrides here)."""
    knobs: dict[str, tuple[object, str]] = {}
    paths: list[str] = []
    for pattern in SCAN_GLOBS:
        paths += sorted(glob.glob(os.path.join(root, pattern)))
    for path in paths:
        for key, value in scan(path)[0].items():
            knobs[key] = (value, os.path.relpath(path, root))
    return knobs


def main(argv: list[str]) -> int:
    root = argv[1] if len(argv) > 1 else os.getcwd()
    example = os.path.join(root, EXAMPLE)
    if not os.path.isfile(example):
        print(f"ERROR: {example} does not exist", file=sys.stderr)
        return 1
    active, commented = scan(example)

    problems: list[str] = []
    knobs = declared_knobs(root)
    for key, (default, source) in sorted(knobs.items()):
        if key in INTERNAL or key in TOOLING:
            continue
        if key in DERIVED:
            if key not in commented:
                problems.append(
                    f"{key}: documented (commented) entry missing — setting it, even "
                    f"empty, defeats its run-time derivation ({source})"
                )
            elif key in active:
                problems.append(f"{key}: must not be an ACTIVE line (derived on absence)")
            continue
        if key not in active:
            problems.append(f"{key}: missing from the example (default {default!r} in {source})")
            continue
        if key in VAULT_BOUND:
            continue
        if default is not None and active[key] != default:
            problems.append(
                f"{key}: example value {active[key]!r} != effective default {default!r} "
                f"({source})"
            )

    if problems:
        print(f"audit_example_knobs: {len(problems)} problem(s) in {example}:")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print(f"audit_example_knobs: OK ({len(knobs)} declared knobs checked)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
