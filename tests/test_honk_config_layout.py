"""The honk configuration split and its managed deployment contract."""
from __future__ import annotations

import fnmatch
import glob
import os
import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[1]
HONK = ROOT / "inventory/host_vars/example/.config/honk"
ROLE = ROOT / "roles/honk/tasks/main.yml"
VARS = ROOT / "roles/honk/vars/main.yml"


def include_entries(text: str) -> list[str]:
    match = re.search(r"include\s*\{(.*?)\}", text, re.S)
    if not match:
        return []
    return [line.strip() for line in match.group(1).splitlines() if line.strip()]


def test_example_is_split_into_function_blocks():
    assert not (HONK / "secrets.dae").exists()
    assert set(include_entries((HONK / "config.dae").read_text(encoding="utf-8"))) == {
        "global.dae",
        "subscription.dae",
        "routing.dae",
        "experimental.dae",
        "*-routing.dae",
    }
    for name in ("global.dae", "subscription.dae", "routing.dae", "experimental.dae"):
        assert (HONK / name).is_file()
    experimental = (HONK / "experimental.dae").read_text(encoding="utf-8")
    assert "experimental {" in experimental
    assert "honk_ui_secret" in experimental


def test_extension_glob_covers_generated_fragments():
    pattern = "*-routing.dae"
    assert fnmatch.fnmatch("20-iptv-routing.dae", pattern)
    assert fnmatch.fnmatch("wifi-call-routing.dae", pattern)
    assert not fnmatch.fnmatch("routing.dae", pattern)


def honk_roots() -> list[pathlib.Path]:
    """The committed example tree plus any per-host tree present locally."""
    roots = [HONK]
    roots.extend(sorted((ROOT / "inventory/host_vars").glob("*/.config/honk")))
    return [root for root in roots if (root / "config.dae").is_file()]


def reachable_dae(root: pathlib.Path) -> set[pathlib.Path]:
    """Every .dae the entry file reaches through its include patterns."""
    seen: set[pathlib.Path] = set()

    def visit(path: pathlib.Path) -> None:
        if not path.is_file():
            return
        real = path.resolve()
        if real in seen:
            return
        seen.add(real)
        for entry in include_entries(path.read_text(encoding="utf-8")):
            pattern = entry if os.path.isabs(entry) else str(path.parent / entry)
            for match in glob.glob(pattern):
                visit(pathlib.Path(match))

    visit(root / "config.dae")
    return seen


def test_every_dae_is_reachable_from_the_entry_file():
    for root in honk_roots():
        reached = reachable_dae(root)
        dead = sorted(str(path.relative_to(root)) for path in root.rglob("*.dae")
                      if path.resolve() not in reached)
        assert dead == [], f"{root}: .dae files no include reaches: {dead}"


def test_routing_fragments_are_rules_only():
    forbidden = ("fallback:", "(must)", "dns {", "group {", "global {", "subscription {")
    for root in honk_roots():
        for path in root.glob("*-routing.dae"):
            text = path.read_text(encoding="utf-8")
            assert text.count("routing {") <= 1, f"{path}: more than one routing block"
            lowered = text.lower()
            assert not any(token in lowered for token in forbidden), \
                f"{path}: fragments may only add routing rules"


def test_role_deploys_the_managed_tree():
    tasks = ROLE.read_text(encoding="utf-8")
    assert "seed_config_mode: converge" in tasks
    assert "seed_config_format: copy" in tasks
    assert "seed_config_format: text" in tasks
    assert "seed_config_notify: Reload honk" in tasks
    assert "seed_config_notify: Restart honk" in tasks
    assert "seed_config_exclude:" in tasks
    assert "secrets.dae" not in tasks
    assert "honk_config_reload_sources" in VARS.read_text(encoding="utf-8")
