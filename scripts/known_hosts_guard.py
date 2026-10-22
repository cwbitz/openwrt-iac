#!/usr/bin/env python3
"""Record a moved management address only when it presents the same host key.

The old address must already be trusted in known_hosts. The new address is
scanned and every key type present on the old address must match. On success the
new entry is written atomically; on any mismatch nothing is changed.
"""
from __future__ import annotations

import argparse
import os
import pathlib
import subprocess
import sys
import tempfile


def target(host: str, port: int) -> str:
    return host if port == 22 else f"[{host}]:{port}"


def parse_keys(text: str) -> dict[str, str]:
    keys: dict[str, str] = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 3:
            continue
        keys[parts[1]] = parts[2]
    return keys


def trusted_keys(path: pathlib.Path, host: str, port: int) -> dict[str, str]:
    result = subprocess.run(
        ["ssh-keygen", "-F", target(host, port), "-f", str(path)],
        capture_output=True,
        text=True,
        check=False,
    )
    return parse_keys(result.stdout)


def scanned_keys(host: str, port: int) -> dict[str, str]:
    result = subprocess.run(
        ["ssh-keyscan", "-T", "5", "-p", str(port), host],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "ssh-keyscan failed")
    keys = parse_keys(result.stdout)
    if not keys:
        raise RuntimeError("ssh-keyscan returned no host key")
    return keys


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--known-hosts", required=True)
    parser.add_argument("--old-host", required=True)
    parser.add_argument("--old-port", type=int, required=True)
    parser.add_argument("--new-host", required=True)
    parser.add_argument("--new-port", type=int, required=True)
    args = parser.parse_args()

    path = pathlib.Path(os.path.expanduser(args.known_hosts))
    old = trusted_keys(path, args.old_host, args.old_port)
    if not old:
        print(
            f"known_hosts_guard: no trusted key for {target(args.old_host, args.old_port)}; "
            "run 'make hostkey-init' on the old address before changing it",
            file=sys.stderr,
        )
        return 1
    try:
        new = scanned_keys(args.new_host, args.new_port)
    except RuntimeError as exc:
        print(f"known_hosts_guard: {exc}", file=sys.stderr)
        return 1

    for key_type, key in old.items():
        if key_type not in new:
            print(
                f"known_hosts_guard: new address lacks the old {key_type} host key",
                file=sys.stderr,
            )
            return 1
        if new[key_type] != key:
            print(
                f"known_hosts_guard: {key_type} host key changed at "
                f"{target(args.new_host, args.new_port)}; refusing to switch",
                file=sys.stderr,
            )
            return 1

    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", delete=False, dir=str(path.parent)) as handle:
        temp = pathlib.Path(handle.name)
        if path.is_file():
            handle.write(path.read_text(encoding="utf-8"))
    try:
        subprocess.run(
            ["ssh-keygen", "-R", target(args.new_host, args.new_port), "-f", str(temp)],
            capture_output=True,
            text=True,
            check=False,
        )
        scan = subprocess.run(
            ["ssh-keyscan", "-T", "5", "-p", str(args.new_port), args.new_host],
            capture_output=True,
            text=True,
            check=True,
        )
        with temp.open("a", encoding="utf-8") as handle:
            handle.write(scan.stdout)
        temp.chmod(0o600)
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)
    print(
        f"known_hosts_guard: recorded {target(args.new_host, args.new_port)}; "
        "its key matches the old management address"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
