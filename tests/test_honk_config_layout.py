"""The honk configuration split and its managed deployment contract."""
from __future__ import annotations

import fnmatch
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


def routing_rules(text: str) -> list[str]:
    """The top-level routing block's rules, without comments or blank lines."""
    match = re.search(r"^routing\s*\{.*?^\}", text, re.S | re.M)
    if not match:
        return []
    body = match.group(0).splitlines()[1:-1]
    return [line.strip() for line in body if line.strip() and not line.strip().startswith("#")]


def test_example_is_split_into_function_blocks():
    assert not (HONK / "secrets.dae").exists()
    assert include_entries((HONK / "config.dae").read_text(encoding="utf-8")) == [
        "global.dae",
        "experimental.dae",
        "subscription.dae",
        "00-default-routing.dae",
        "05-self-protection.dae",
        "1*-routing.dae",
        "2*-routing.dae",
        "3*-routing.dae",
        "4*-routing.dae",
        "5*-routing.dae",
        "99-general-routing.dae",
    ]
    for name in ("global.dae", "subscription.dae", "00-default-routing.dae", "experimental.dae"):
        assert (HONK / name).is_file()
    experimental = (HONK / "experimental.dae").read_text(encoding="utf-8")
    assert "experimental {" in experimental
    assert "honk_ui_secret" in experimental


def load_checker():
    script = ROOT / "scripts/check_honk_pairing.py"
    namespace = {"__file__": str(script), "__name__": "check_honk_pairing"}
    exec(compile(script.read_text(encoding="utf-8"), str(script), "exec"), namespace)
    return namespace


def test_pre_routing_fragments_pair_every_host():
    """A pre-routing exact-host rule must carry its own DNS resolver."""
    namespace = load_checker()
    problems = []
    for root in namespace["honk_roots"]():
        problems.extend(namespace["check_root"](root))
    assert not problems, "\n".join(problems)


def test_checker_accepts_an_explicit_honk_tree():
    """The checker also runs against a bypass/VM honk tree outside the inventory."""
    namespace = load_checker()
    assert namespace["honk_roots"]([str(HONK)]) == [HONK]
    assert namespace["honk_roots"]([]) == namespace["honk_roots"]()


def test_five_star_fragments_are_checked(tmp_path):
    """5*-routing.dae is an operator fragment too, not just 3*."""
    namespace = load_checker()
    root = tmp_path / "honk"
    root.mkdir()
    (root / "config.dae").write_text(
        "include {\n"
        "    global.dae\n"
        "    experimental.dae\n"
        "    subscription.dae\n"
        "    00-default-routing.dae\n"
        "    1*-routing.dae\n"
        "    2*-routing.dae\n"
        "    3*-routing.dae\n"
        "    4*-routing.dae\n"
        "    5*-routing.dae\n"
        "    99-general-routing.dae\n"
        "}\n",
        encoding="utf-8",
    )
    (root / "00-default-routing.dae").write_text(
        "dns {\n    upstream {\n        alidns: 'https://223.5.5.5/dns-query' -> direct\n    }\n}\n",
        encoding="utf-8",
    )
    (root / "50-routing.dae").write_text(
        'routing {\n    domain(full: "x.example") -> HK (must)\n}\n', encoding="utf-8"
    )
    problems = namespace["check_root"](root)
    assert any("50-routing.dae" in problem for problem in problems)


def test_entry_owns_the_routing_prefix():
    """Doona writes its outbound-mode catch-all into the main source only.

    The entry file is the main source, so it must carry a routing block, and
    that block must be a pure `(must)` prefix plus the fallback: Doona inserts
    the catch-all after the last `(must)` rule, where it stays ahead of every
    included ordinary rule.
    """
    for root in honk_roots():
        entry = routing_rules((root / "config.dae").read_text(encoding="utf-8"))
        assert entry, f"{root}/config.dae: the main source has no routing block"
        assert all(rule.endswith("(must)") for rule in entry if "->" in rule), \
            f"{root}/config.dae: the entry routing block keeps only (must) rules"
        assert any(rule.startswith("fallback:") for rule in entry), \
            f"{root}/config.dae: the entry routing block declares no fallback"

        rules = routing_rules((root / "00-default-routing.dae").read_text(encoding="utf-8"))
        assert not any("(must)" in rule or rule.startswith("fallback:") for rule in rules), \
            f"{root}/00-default-routing.dae: (must) rules and the fallback belong to config.dae"


def test_entry_owns_the_dns_listener():
    """The restart-owned loopback listener stays in the entry file."""
    for root in honk_roots():
        entry = (root / "config.dae").read_text(encoding="utf-8")
        assert "bind:" in entry, f"{root}/config.dae: the entry file owns dns.bind"
        default = (root / "00-default-routing.dae").read_text(encoding="utf-8")
        assert "bind:" not in default, \
            f"{root}/00-default-routing.dae: dns.bind belongs in config.dae"


def test_extension_globs_cover_generated_fragments():
    assert fnmatch.fnmatch("10-priority-routing.dae", "1*-routing.dae")
    assert fnmatch.fnmatch("20-finance-routing.dae", "2*-routing.dae")
    assert fnmatch.fnmatch("30-ai-routing.dae", "3*-routing.dae")
    assert fnmatch.fnmatch("40-iptv-major-routing.dae", "4*-routing.dae")
    assert fnmatch.fnmatch("42-iptv-major-routing.dae", "4*-routing.dae")
    assert fnmatch.fnmatch("50-iptv-minor-routing.dae", "5*-routing.dae")
    assert fnmatch.fnmatch("99-general-routing.dae", "*-routing.dae")
    assert not fnmatch.fnmatch("00-default-routing.dae", "1*-routing.dae")
    assert not fnmatch.fnmatch("30-ai-routing.dae", "4*-routing.dae")


def honk_roots() -> list[pathlib.Path]:
    """The committed example tree plus any per-host tree present locally."""
    roots = [HONK]
    roots.extend(sorted((ROOT / "inventory/host_vars").glob("*/.config/honk")))
    return [root for root in roots if (root / "config.dae").is_file()]


def test_append_only_routing_fragments_are_rules_only():
    forbidden = ("fallback:", "(must)", "group {", "global {", "subscription {")
    for root in honk_roots():
        for path in root.glob("99-general-routing.dae"):
            text = path.read_text(encoding="utf-8")
            assert sum(1 for line in text.splitlines() if line.startswith("routing {")) <= 1, \
                f"{path}: more than one top-level routing block"
            lowered = text.lower()
            assert not any(token in lowered for token in forbidden), \
                f"{path}: fragments may only add routing rules"


def test_dns_upstreams_are_encrypted_or_local():
    pattern = re.compile(r"^\s*[A-Za-z0-9_-]+:\s*'(udp|tcp)://([^'/]+)")
    for root in honk_roots():
        for path in root.glob("*.dae"):
            for line in path.read_text(encoding="utf-8").splitlines():
                match = pattern.match(line)
                if not match:
                    continue
                host = match.group(2).split(":")[0].strip("[]")
                assert host == "localhost" or host.startswith("127.") or host == "::1", \
                    f"{path}: public DNS upstream is not encrypted: {line.strip()}"


def test_dns_region_resolvers_are_declared():
    upstream = re.compile(r"^\s*([a-z0-9_]+):\s*'", re.M)
    used = re.compile(r"->\s*(googledns_[a-z0-9]+)\b")
    for root in honk_roots():
        text = (root / "00-default-routing.dae").read_text(encoding="utf-8")
        block = re.search(r"^\s*upstream\s*\{(.*?)^\s*\}", text, re.S | re.M)
        assert block, f"{root}/00-default-routing.dae: no upstream block"
        declared = set(upstream.findall(block.group(1)))
        missing = set(used.findall(text)) - declared
        assert not missing, f"{root}/00-default-routing.dae: undeclared region resolver {missing}"


def test_dns_has_no_response_requery():
    for root in honk_roots():
        text = (root / "00-default-routing.dae").read_text(encoding="utf-8")
        assert "response {" not in text, \
            f"{root}/00-default-routing.dae: a response requery re-resolves country-routed answers"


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


def test_geodata_base_url_has_no_default_and_is_required():
    services = (ROOT / "inventory/group_vars/all/services.yml").read_text(encoding="utf-8")
    assert "  geodata_base_url:" not in services
    validate = (ROOT / "playbooks/validate_knobs.yml").read_text(encoding="utf-8")
    assert "Require honk.geodata_base_url when honk is enabled" in validate
    tasks = ROLE.read_text(encoding="utf-8")
    assert "honk.geodata_base_url is required" in tasks
