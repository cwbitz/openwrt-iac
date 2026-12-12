#!/usr/bin/env python3
"""Remove quotes around simple scalar values in a plaintext vault file.

The vault writer uses PyYAML, which quotes values that look numeric or
boolean. The operator wants the generated secrets and the PPPoE values stored
as plain scalars. Only values that are safe as YAML plain scalars are
unquoted; anything with spaces, comment markers or YAML keywords keeps its
quotes.
"""
from __future__ import annotations

import re
import sys

SAFE = re.compile(r"^[A-Za-z0-9_.@/+:-]+$")
KEY = re.compile(r"^(\s*[A-Za-z_][A-Za-z0-9_]*:\s*)(['\"])(.*?)\2(\s*)$")
ITEM = re.compile(r"^(\s*-\s*)(['\"])(.*?)\2(\s*)$")
KEYWORDS = {"true", "false", "null", "~", "yes", "no", "on", "off"}


def unquote(line: str) -> str:
    body = line.rstrip("\n")
    newline = "\n" if line.endswith("\n") else ""
    for pattern in (KEY, ITEM):
        match = pattern.match(body)
        if not match:
            continue
        value = match.group(3)
        if not SAFE.match(value):
            return line
        if value.lower() in KEYWORDS:
            return line
        return f"{match.group(1)}{value}{match.group(4)}{newline}"
    return line


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: unquote_vault.py <plaintext-vault.yml>", file=sys.stderr)
        return 2
    path = argv[1]
    with open(path, encoding="utf-8") as handle:
        lines = handle.readlines()
    with open(path, "w", encoding="utf-8") as handle:
        handle.writelines(unquote(line) for line in lines)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
