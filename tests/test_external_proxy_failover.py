"""Coverage for the external-proxy failover watcher."""
from __future__ import annotations

import os
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "roles/external_proxy/files/external-proxy-failover.sh"

AGH_CONFIG = """\
dns:
  upstream_dns:
    - "[/lan/]127.0.0.1:54"
    - {upstream}
  fallback_dns:
    - 223.5.5.5
"""

DNSMASQ_CONFIG = """\
config dnsmasq
\toption port '54'
\tlist server '{server}'

config dnsmasq 'dnsmasq_lan'
\toption port '54'
\tlist server '{server}'
\tlist server '/kid.internal/10.0.20.1#54'
"""


def _setup(tmp_path: pathlib.Path, healthy: bool, *, state: str | None = None) -> dict:
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir(exist_ok=True)
    ping_flag = tmp_path / "ping"
    ping_flag.write_text("up\n" if healthy else "down\n", encoding="utf-8")

    ping = bin_dir / "ping"
    ping.write_text(
        f"#!/bin/sh\n[ \"$(cat '{ping_flag}')\" = up ]\n",
        encoding="utf-8",
    )
    ping.chmod(0o755)

    ip_log = tmp_path / "ip.log"
    main4 = tmp_path / "main4"
    main6 = tmp_path / "main6"
    main4.write_text("default via 10.0.10.1 dev pppoe-wan proto static\n", encoding="utf-8")
    main6.write_text("default via fe80::1 dev pppoe-wan proto ra\n", encoding="utf-8")
    ip = bin_dir / "ip"
    ip.write_text(
        "#!/bin/sh\n"
        f"printf '%s\\n' \"$*\" >> '{ip_log}'\n"
        f"if [ \"$1\" = route ] && [ \"$2\" = show ] && [ \"$3\" = table ] && [ \"$4\" = main ] && [ \"$5\" = default ]; then cat '{main4}'; exit 0; fi\n"
        f"if [ \"$1\" = -6 ] && [ \"$2\" = route ] && [ \"$3\" = show ] && [ \"$4\" = table ] && [ \"$5\" = main ] && [ \"$6\" = default ]; then cat '{main6}'; exit 0; fi\n"
        "exit 0\n",
        encoding="utf-8",
    )
    ip.chmod(0o755)

    log_file = tmp_path / "logger.log"
    logger = bin_dir / "logger"
    logger.write_text(
        "#!/bin/sh\n"
        f"printf '%s\\n' \"$*\" >> '{log_file}'\n",
        encoding="utf-8",
    )
    logger.chmod(0o755)

    curl_log = tmp_path / "curl.log"
    curl = bin_dir / "curl"
    curl.write_text(
        "#!/bin/sh\n"
        f"printf '%s\\n' \"$*\" >> '{curl_log}'\n",
        encoding="utf-8",
    )
    curl.chmod(0o755)

    pidof = bin_dir / "pidof"
    pidof.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
    pidof.chmod(0o755)

    restart_log = tmp_path / "restart.log"
    for name, label in (("agh-init", "agh-restart"), ("dnsmasq-init", "dnsmasq-restart")):
        init = tmp_path / name
        init.write_text(
            "#!/bin/sh\n"
            f"echo {label} >> '{restart_log}'\n",
            encoding="utf-8",
        )
        init.chmod(0o755)

    agh = tmp_path / "AdGuardHome.yaml"
    agh.write_text(
        AGH_CONFIG.format(upstream='"10.0.254.2:53535"'), encoding="utf-8"
    )
    dnsmasq = tmp_path / "dhcp"
    dnsmasq.write_text(
        DNSMASQ_CONFIG.format(server="10.0.254.2#53535"), encoding="utf-8"
    )
    state_file = tmp_path / "state"
    if state is not None:
        state_file.write_text(f"{state}\n", encoding="utf-8")
    password_file = tmp_path / "password"
    password_file.write_text("secret\n", encoding="utf-8")

    conf = tmp_path / "failover.conf"
    conf.write_text(
        "TABLE=100\n"
        "GW='10.0.254.2'\n"
        "GW6='fd00:254::2'\n"
        "MONITOR='10.0.254.2'\n"
        "INTERVAL=5\n"
        "FAILURES=1\n"
        "SUCCESSES=1\n"
        "DNS_ENABLED=1\n"
        "DNS_PROXY='10.0.254.2:53535'\n"
        "DNS_FALLBACK='223.5.5.5:53'\n"
        "ALERT_ENABLED=1\n"
        "ALERT_URL='https://ntfy.example.com'\n"
        "ALERT_TOPIC='monit_alerts'\n"
        "ALERT_USER='admin'\n"
        f"ALERT_PASSWORD_FILE='{password_file}'\n",
        encoding="utf-8",
    )

    env = dict(os.environ)
    env["PATH"] = f"{bin_dir}:{env['PATH']}"
    env["EXTERNAL_PROXY_FAILOVER_CONF"] = str(conf)
    env["AGH_CONFIG"] = str(agh)
    env["AGH_INIT"] = str(tmp_path / "agh-init")
    env["DNSMASQ_CONFIG"] = str(dnsmasq)
    env["DNSMASQ_INIT"] = str(tmp_path / "dnsmasq-init")
    env["EXTERNAL_PROXY_FAILOVER_STATE"] = str(state_file)
    return {
        "env": env,
        "ip_log": ip_log,
        "logger": log_file,
        "curl_log": curl_log,
        "restart_log": restart_log,
        "state": state_file,
        "agh": agh,
        "dnsmasq": dnsmasq,
    }


def _run(ctx: dict) -> subprocess.CompletedProcess:
    return subprocess.run(
        ["sh", str(SCRIPT), "--once"],
        env=ctx["env"],
        capture_output=True,
        text=True,
        timeout=30,
    )


def _upstreams(config: pathlib.Path) -> list[str]:
    lines = config.read_text(encoding="utf-8").splitlines()
    start = lines.index("  upstream_dns:")
    end = lines.index("  fallback_dns:")
    return [line.strip() for line in lines[start + 1 : end]]


def test_down_switches_route_dns_and_alerts(tmp_path):
    ctx = _setup(tmp_path, healthy=False)
    result = _run(ctx)

    assert result.returncode == 0, result.stderr
    ip_log = ctx["ip_log"].read_text(encoding="utf-8")
    assert "route replace default via 10.0.10.1 dev pppoe-wan table 100" in ip_log
    assert "-6 route replace default via fe80::1 dev pppoe-wan table 100" in ip_log
    assert ctx["state"].read_text(encoding="utf-8").strip() == "down"
    assert _upstreams(ctx["agh"]) == ["- \"[/lan/]127.0.0.1:54\"", "- \"223.5.5.5:53\""]
    dnsmasq = ctx["dnsmasq"].read_text(encoding="utf-8")
    assert dnsmasq.count("list server '223.5.5.5#53'") == 2
    assert "'/kid.internal/10.0.20.1#54'" in dnsmasq
    assert "agh-restart" in ctx["restart_log"].read_text(encoding="utf-8")
    assert "dnsmasq-restart" in ctx["restart_log"].read_text(encoding="utf-8")
    curl = ctx["curl_log"].read_text(encoding="utf-8")
    assert "proxy unreachable" in curl
    assert "https://ntfy.example.com/monit_alerts" in curl
    assert "monit_alerts" in curl
    assert "logger" not in curl


def test_up_restores_route_dns_and_sends_recovery(tmp_path):
    ctx = _setup(tmp_path, healthy=True, state="down")
    ctx["agh"].write_text(
        AGH_CONFIG.format(upstream="223.5.5.5:53"), encoding="utf-8"
    )
    ctx["dnsmasq"].write_text(
        DNSMASQ_CONFIG.format(server="223.5.5.5#53"), encoding="utf-8"
    )
    result = _run(ctx)

    assert result.returncode == 0, result.stderr
    ip_log = ctx["ip_log"].read_text(encoding="utf-8")
    assert "route replace default via 10.0.254.2 table 100" in ip_log
    assert "-6 route replace default via fd00:254::2 table 100" in ip_log
    assert ctx["state"].read_text(encoding="utf-8").strip() == "up"
    assert _upstreams(ctx["agh"]) == ["- \"[/lan/]127.0.0.1:54\"", "- 10.0.254.2:53535"]
    dnsmasq = ctx["dnsmasq"].read_text(encoding="utf-8")
    assert dnsmasq.count("list server '10.0.254.2#53535'") == 2
    curl = ctx["curl_log"].read_text(encoding="utf-8")
    assert "proxy restored" in curl
    assert "https://ntfy.example.com/monit_alerts" in curl


def test_healthy_first_run_does_not_alert_or_touch_dns(tmp_path):
    ctx = _setup(tmp_path, healthy=True)
    before_agh = ctx["agh"].read_text(encoding="utf-8")
    before_dnsmasq = ctx["dnsmasq"].read_text(encoding="utf-8")
    result = _run(ctx)

    assert result.returncode == 0, result.stderr
    assert "route replace default via 10.0.254.2 table 100" in ctx["ip_log"].read_text(encoding="utf-8")
    assert ctx["state"].read_text(encoding="utf-8").strip() == "up"
    assert ctx["agh"].read_text(encoding="utf-8") == before_agh
    assert ctx["dnsmasq"].read_text(encoding="utf-8") == before_dnsmasq
    assert not ctx["curl_log"].exists()
    assert not ctx["restart_log"].exists()


def test_down_without_wan_default_removes_table_defaults(tmp_path):
    ctx = _setup(tmp_path, healthy=False)
    (tmp_path / "main4").write_text("", encoding="utf-8")
    (tmp_path / "main6").write_text("", encoding="utf-8")
    result = _run(ctx)

    assert result.returncode == 0, result.stderr
    ip_log = ctx["ip_log"].read_text(encoding="utf-8")
    assert "route del default table 100" in ip_log
    assert "-6 route del default table 100" in ip_log


def test_repeated_down_does_not_repeat_alerts_or_dns_restarts(tmp_path):
    ctx = _setup(tmp_path, healthy=False)
    assert _run(ctx).returncode == 0
    first_agh = ctx["agh"].read_text(encoding="utf-8")
    first_curl = ctx["curl_log"].read_text(encoding="utf-8").count("proxy unreachable")
    first_restarts = ctx["restart_log"].read_text(encoding="utf-8").count("\n")

    assert _run(ctx).returncode == 0
    assert ctx["agh"].read_text(encoding="utf-8") == first_agh
    assert ctx["curl_log"].read_text(encoding="utf-8").count("proxy unreachable") == first_curl
    assert ctx["restart_log"].read_text(encoding="utf-8").count("\n") == first_restarts
