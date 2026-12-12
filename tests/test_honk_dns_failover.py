"""Coverage for the honk -> LAN resolver upstream failover watcher."""
from __future__ import annotations

import os
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "roles/honk/files/dns-failover.sh"

AGH_CONFIG = """\
dns:
  upstream_dns:
{upstreams}
  upstream_dns_file: ""
  bootstrap_dns:
    - 223.5.5.5
  fallback_dns: []
  upstream_mode: load_balance
http:
  address: 0.0.0.0:8080
"""

DNSMASQ_CONFIG = """\
config dnsmasq
\toption port '53'
\toption noresolv '1'
{dnsmasq_servers}

config dhcp 'lan'
\toption interface 'lan'
{lan_servers}
"""

LISTENER_HEADER = """\
Active Internet connections (only servers)
Proto Recv-Q Send-Q Local Address           Foreign Address         State       PID/Program name
"""

LISTENER_ROW = """\
{proto}        0      0 {address}          0.0.0.0:*                           1234/honk-core
"""


def _bins(
    tmp_path: pathlib.Path, honk_running: bool, healthy: bool, agh_running: bool = False
) -> pathlib.Path:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir(exist_ok=True)
    flag = "1" if honk_running else "0"
    agh_flag = "1" if agh_running else "0"
    pidof = bin_dir / "pidof"
    pidof.write_text(
        "#!/bin/sh\n"
        f'[ "$1" = honk-core ] && [ "{flag}" = 1 ] && exit 0\n'
        f'[ "$1" = AdGuardHome ] && [ "{agh_flag}" = 1 ] && exit 0\n'
        "exit 1\n",
        encoding="utf-8",
    )
    pidof.chmod(0o755)
    logger = bin_dir / "logger"
    logger.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    logger.chmod(0o755)
    netstat = bin_dir / "netstat"
    netstat.write_text('#!/bin/sh\n[ -n "$FAKE_NETSTAT" ] && cat "$FAKE_NETSTAT"\nexit 0\n', encoding="utf-8")
    netstat.chmod(0o755)
    python = bin_dir / "python3"
    python.write_text(f"#!/bin/sh\nexit {0 if healthy else 1}\n", encoding="utf-8")
    python.chmod(0o755)
    return bin_dir


def _run(
    tmp_path: pathlib.Path,
    honk_running: bool,
    config: pathlib.Path,
    *,
    listeners: str | list[str] | None = None,
    proto: str = "udp",
    state: str | None = None,
    healthy: bool = True,
    dnsmasq: pathlib.Path | None = None,
    agh_running: bool = False,
) -> subprocess.CompletedProcess:
    bin_dir = _bins(tmp_path, honk_running, healthy, agh_running)
    env = dict(os.environ)
    env["PATH"] = f"{bin_dir}:{env['PATH']}"
    env["AGH_CONFIG"] = str(config)
    env["AGH_INIT"] = "/bin/true"
    env["HONK_FAILOVER_STATE"] = str(tmp_path / "endpoints")
    env["DNSMASQ_CONFIG"] = str(dnsmasq if dnsmasq is not None else tmp_path / "dhcp")
    env["DNSMASQ_INIT"] = "/bin/true"
    addresses = [listeners] if isinstance(listeners, str) else list(listeners or [])
    port = addresses[0].rsplit(":", 1)[1] if addresses else "53535"
    honk_config = tmp_path / "config.dae"
    honk_config.write_text(
        "dns {\n    bind: '127.0.0.1:%s'\n}\n" % port, encoding="utf-8"
    )
    env["HONK_CONFIG"] = str(honk_config)
    env.pop("FAKE_NETSTAT", None)
    if addresses:
        listeners_file = tmp_path / "netstat.txt"
        listeners_file.write_text(
            LISTENER_HEADER
            + "".join(
                LISTENER_ROW.format(address=address, proto=proto)
                for address in addresses
            ),
            encoding="utf-8",
        )
        env["FAKE_NETSTAT"] = str(listeners_file)
    if state is not None:
        (tmp_path / "endpoints").write_text(f"{state}\n", encoding="utf-8")
    return subprocess.run(
        ["sh", str(SCRIPT), "--once"],
        env=env,
        capture_output=True,
        text=True,
        timeout=30,
    )


def _config(path: pathlib.Path, *upstreams: str) -> pathlib.Path:
    body = "\n".join(f"    - {upstream}" for upstream in upstreams)
    path.write_text(AGH_CONFIG.format(upstreams=body), encoding="utf-8")
    path.chmod(0o600)
    return path


def _dnsmasq(
    path: pathlib.Path, servers: tuple[str, ...], lan: tuple[str, ...] = ()
) -> pathlib.Path:
    dnsmasq_servers = "\n".join(f"\tlist server '{server}'" for server in servers)
    lan_servers = "\n".join(f"\tlist server '{server}'" for server in lan)
    path.write_text(
        DNSMASQ_CONFIG.format(dnsmasq_servers=dnsmasq_servers, lan_servers=lan_servers),
        encoding="utf-8",
    )
    return path


def _agh_upstreams(path: pathlib.Path) -> list[str]:
    lines = path.read_text(encoding="utf-8").splitlines()
    start = lines.index("  upstream_dns:")
    end = lines.index('  upstream_dns_file: ""')
    return [line.strip() for line in lines[start + 1 : end]]


def _dnsmasq_section(path: pathlib.Path, section: str) -> list[str]:
    lines = path.read_text(encoding="utf-8").splitlines()
    values: list[str] = []
    inside = False
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("config "):
            inside = stripped.startswith(f"config {section}")
            continue
        if inside and stripped.startswith("list server "):
            values.append(stripped.split(maxsplit=2)[2].strip("'"))
    return values


def _dnsmasq_option(path: pathlib.Path, section: str, option: str) -> str | None:
    lines = path.read_text(encoding="utf-8").splitlines()
    inside = False
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("config "):
            inside = stripped.startswith(f"config {section}")
            continue
        if inside and stripped.startswith(f"option {option} "):
            return stripped.split(maxsplit=2)[2].strip("'\"")
    return None


def test_down_replaces_the_confirmed_endpoint_not_the_last_entry(tmp_path):
    config = _config(tmp_path / "agh.yaml", "'[/lan/]127.0.0.1:54'", "127.0.0.1:53535", "1.1.1.1")

    result = _run(tmp_path, honk_running=False, config=config, state="127.0.0.1:53535")

    assert result.returncode == 0
    assert _agh_upstreams(config) == [
        "- '[/lan/]127.0.0.1:54'",
        "- 223.5.5.5:53",
        "- 1.1.1.1",
    ]


def test_down_without_a_confirmed_endpoint_does_nothing(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")
    before = config.read_bytes()

    _run(tmp_path, honk_running=False, config=config)

    assert config.read_bytes() == before


def test_down_matches_the_endpoint_exactly(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53534")
    before = config.read_bytes()

    _run(tmp_path, honk_running=False, config=config, state="127.0.0.1:53535")

    assert config.read_bytes() == before


def test_down_reads_the_endpoint_without_busybox_tr(tmp_path):
    """BusyBox tr deletes ':' for '[:space:]', so the state read must not use it."""
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")
    bin_dir = _bins(tmp_path, honk_running=False, healthy=True)
    tr = bin_dir / "tr"
    tr.write_text("#!/bin/sh\nsed 's/[[:space:]:]//g'\n", encoding="utf-8")
    tr.chmod(0o755)

    result = _run(tmp_path, honk_running=False, config=config, state="127.0.0.1:53535")

    assert result.returncode == 0
    assert _agh_upstreams(config) == ["- 223.5.5.5:53"]


def test_down_works_without_stat(tmp_path):
    """The base OpenWrt userland has no stat; the replace must not depend on it."""
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")
    bin_dir = _bins(tmp_path, honk_running=False, healthy=True)
    stat = bin_dir / "stat"
    stat.write_text("#!/bin/sh\nexit 127\n", encoding="utf-8")
    stat.chmod(0o755)

    result = _run(tmp_path, honk_running=False, config=config, state="127.0.0.1:53535")

    assert result.returncode == 0
    assert _agh_upstreams(config) == ["- 223.5.5.5:53"]


def test_down_is_idempotent(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")
    _run(tmp_path, honk_running=False, config=config, state="127.0.0.1:53535")
    first = config.read_bytes()

    _run(tmp_path, honk_running=False, config=config, state="127.0.0.1:53535")

    assert config.read_bytes() == first


def test_up_switches_back_after_a_healthy_probe(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")

    _run(tmp_path, honk_running=True, config=config, listeners="127.0.0.1:5399")

    assert _agh_upstreams(config) == ["- 127.0.0.1:5399"]
    assert (tmp_path / "endpoints").read_text(encoding="utf-8").strip() == "127.0.0.1:5399"


def test_up_keeps_alidns_when_the_probe_fails(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    before = config.read_bytes()

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners="127.0.0.1:5399",
        healthy=False,
    )

    assert config.read_bytes() == before


def test_up_switches_away_from_a_failing_honk(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners="127.0.0.1:53535",
        state="127.0.0.1:53535",
        healthy=False,
    )

    assert _agh_upstreams(config) == ["- 223.5.5.5:53"]


def test_up_switches_away_from_a_failing_honk_without_state(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners="127.0.0.1:53535",
        healthy=False,
    )

    assert _agh_upstreams(config) == ["- 223.5.5.5:53"]
    assert (tmp_path / "endpoints").read_text(encoding="utf-8").strip() == "127.0.0.1:53535"


def test_up_discovers_the_socket_owned_by_honk(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5")

    _run(tmp_path, honk_running=True, config=config, listeners="127.0.0.1:5399")

    assert _agh_upstreams(config) == ["- 127.0.0.1:5399"]


def test_up_normalizes_a_wildcard_listener(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5")

    _run(tmp_path, honk_running=True, config=config, listeners="0.0.0.0:5399")

    assert _agh_upstreams(config) == ["- 127.0.0.1:5399"]


def test_up_ignores_a_non_udp_honk_socket(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5")
    before = config.read_bytes()

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners="10.0.10.1:9527",
        proto="tcp",
    )

    assert config.read_bytes() == before
    assert not (tmp_path / "endpoints").exists()


def test_up_leaves_an_operator_chosen_upstream_alone(tmp_path):
    config = _config(tmp_path / "agh.yaml", "1.1.1.1")
    before = config.read_bytes()

    _run(tmp_path, honk_running=True, config=config, listeners="127.0.0.1:5399")

    assert config.read_bytes() == before


def test_up_updates_a_stale_endpoint(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535", "1.1.1.1")

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners="127.0.0.1:5399",
        state="127.0.0.1:53535",
    )

    assert _agh_upstreams(config) == ["- 127.0.0.1:5399", "- 1.1.1.1"]


def test_up_without_a_honk_socket_does_nothing(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5")
    before = config.read_bytes()

    _run(tmp_path, honk_running=True, config=config)

    assert config.read_bytes() == before
    assert not (tmp_path / "endpoints").exists()


def test_dnsmasq_down_switches_only_the_matching_entry(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = _dnsmasq(
        tmp_path / "dhcp",
        ("127.0.0.1#53535", "1.1.1.1"),
        lan=("127.0.0.1#53535",),
    )

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )

    assert _dnsmasq_section(dhcp, "dnsmasq") == ["223.5.5.5#53", "1.1.1.1"]
    assert _dnsmasq_section(dhcp, "dhcp") == ["127.0.0.1#53535"]


def test_dnsmasq_up_switches_back(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = _dnsmasq(
        tmp_path / "dhcp",
        ("223.5.5.5", "223.5.5.5#53", "1.1.1.1"),
    )

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners="127.0.0.1:5399",
        dnsmasq=dhcp,
    )

    assert _dnsmasq_section(dhcp, "dnsmasq") == [
        "127.0.0.1#5399",
        "127.0.0.1#5399",
        "1.1.1.1",
    ]


def test_dnsmasq_adds_an_upstream_when_none_exists(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = _dnsmasq(tmp_path / "dhcp", ())

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )

    assert _dnsmasq_section(dhcp, "dnsmasq") == ["223.5.5.5#53"]


def test_dnsmasq_leaves_a_section_with_an_unknown_upstream_alone(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = _dnsmasq(tmp_path / "dhcp", ("1.1.1.1",))
    before = dhcp.read_bytes()

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )

    assert dhcp.read_bytes() == before


def test_dnsmasq_is_idempotent(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = _dnsmasq(tmp_path / "dhcp", ("127.0.0.1#53535",))
    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )
    first = dhcp.read_bytes()

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )

    assert dhcp.read_bytes() == first


def test_dnsmasq_stays_local_only_while_agh_runs(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")
    dhcp = _dnsmasq(
        tmp_path / "dhcp",
        ("127.0.0.1#53535", "223.5.5.5#53", "1.1.1.1"),
        lan=("127.0.0.1#53535",),
    )

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
        agh_running=True,
    )

    assert _dnsmasq_section(dhcp, "dnsmasq") == ["1.1.1.1"]
    assert _dnsmasq_section(dhcp, "dhcp") == ["127.0.0.1#53535"]
    assert _dnsmasq_option(dhcp, "dnsmasq", "noresolv") == "1"
    assert _agh_upstreams(config) == ["- 223.5.5.5:53"]


def test_dnsmasq_adds_noresolv_when_missing(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = tmp_path / "dhcp"
    dhcp.write_text("config dnsmasq\n\toption port '53'\n", encoding="utf-8")

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )

    assert _dnsmasq_section(dhcp, "dnsmasq") == ["223.5.5.5#53"]
    assert _dnsmasq_option(dhcp, "dnsmasq", "noresolv") == "1"


def test_dnsmasq_uses_the_configured_honk_port(tmp_path):
    config = _config(tmp_path / "agh.yaml", "223.5.5.5:53")
    dhcp = _dnsmasq(tmp_path / "dhcp", ("223.5.5.5#53",))

    _run(
        tmp_path,
        honk_running=True,
        config=config,
        listeners=["127.0.0.1:53535", "127.0.0.1:5399"],
        dnsmasq=dhcp,
    )

    assert _dnsmasq_section(dhcp, "dnsmasq") == ["127.0.0.1#53535"]
    assert (tmp_path / "endpoints").read_text(encoding="utf-8").strip() == "127.0.0.1:53535"


def test_mode_is_preserved(tmp_path):
    config = _config(tmp_path / "agh.yaml", "127.0.0.1:53535")
    dhcp = _dnsmasq(tmp_path / "dhcp", ("127.0.0.1#53535",))

    _run(
        tmp_path,
        honk_running=False,
        config=config,
        state="127.0.0.1:53535",
        dnsmasq=dhcp,
    )

    assert config.stat().st_mode & 0o777 == 0o600
