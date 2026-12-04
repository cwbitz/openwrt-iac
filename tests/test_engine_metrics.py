"""Coverage for the shared IDS metrics helper."""
from __future__ import annotations

import importlib.util
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    path = ROOT / "roles/monitoring/files/engine-metrics.py"
    spec = importlib.util.spec_from_file_location("ids_metrics", path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_snort_stats_reads_the_last_perf_row(tmp_path):
    perf = tmp_path / "perf_monitor_base.csv"
    perf.write_text(
        "#timestamp,daq.total_pkts,detect.total_alerts,daq.total_dropped,stream.total_flows\n"
        "100,10,1,0,2\n"
        "160,20,3,1,5\n",
        encoding="utf-8",
    )
    metrics = load()
    metrics.SNORT_PERF = str(perf)

    stats = metrics.snort_stats()

    assert stats["daq.total_pkts"] == 20
    assert stats["detect.total_alerts"] == 3
    assert stats["daq.total_dropped"] == 1
    assert stats["stream.total_flows"] == 5


def test_lookup_matches_module_prefixed_pegs():
    metrics = load()

    assert metrics.lookup({"daq.total_pkts": 7}, ("daq.total_pkts", "total_pkts")) == 7
    assert metrics.lookup({"detect.alerts": 2}, ("total_alerts", "alerts")) == 2
    assert metrics.lookup({}, ("total_alerts",)) is None


def test_publish_snort_rules_emits_version_metrics(tmp_path, capsys):
    version = tmp_path / "snort3-rules.version"
    version.write_text(
        "source=https://example.com/rules.tar.gz\nfiles=3\nrules=42\n",
        encoding="utf-8",
    )
    metrics = load()
    metrics.SNORT_RULES = str(version)

    metrics.publish_snort_rules()

    out = capsys.readouterr().out
    labels = 'engine="snort3",source="https://example.com/rules.tar.gz"'
    assert f"snort3_rules_info{{{labels}}} 1" in out
    assert f"snort3_rules_files{{{labels}}} 3" in out
    assert f"snort3_rules_count{{{labels}}} 42" in out


def test_parse_fluentbit_metrics():
    metrics = load()
    text = """# HELP fluentbit_output_proc_records_total Records processed.
fluentbit_output_proc_records_total{name="http.0"} 12 1796310000
fluentbit_output_dropped_records_total{name="http.0"} 2 1796310000
fluentbit_output_retries_failed_total{name="http.0"} 1 1796310000
"""

    stats = metrics.fluentbit_stats_from_text(text)

    assert stats == {"events": 12, "dropped": 3}


def test_publish_forward_emits_engine_counters(monkeypatch, capsys):
    metrics = load()
    monkeypatch.setattr(metrics, "fluentbit_stats", lambda port: {"events": 12, "dropped": 2})

    metrics.publish_forward("snort3", 2022)

    out = capsys.readouterr().out
    assert 'snort3_forward_events_total{engine="snort3"} 12' in out
    assert 'snort3_forward_dropped_total{engine="snort3"} 2' in out
    assert 'snort3_forward_up{engine="snort3"} 1' in out


def test_publish_forward_marks_down(monkeypatch, capsys):
    metrics = load()
    monkeypatch.setattr(metrics, "fluentbit_stats", lambda port: {})

    metrics.publish_forward("snort3", 2022)

    out = capsys.readouterr().out
    assert 'snort3_forward_up{engine="snort3"} 0' in out


def test_publish_snort_update_emits_health_metrics(tmp_path, capsys):
    status = tmp_path / "rules.update"
    status.write_text(
        "last_attempt=1796400000\nlast_success=1796390000\nsuccess=0\n"
        "http_status=401\nrules=48032\n",
        encoding="utf-8",
    )
    metrics = load()
    metrics.SNORT_UPDATE = str(status)

    metrics.publish_snort_update()

    out = capsys.readouterr().out
    assert 'snort3_rules_update_success{engine="snort3"} 0' in out
    assert 'snort3_rules_update_http_status{engine="snort3"} 401' in out
    assert 'snort3_rules_update_last_success_timestamp_seconds{engine="snort3"} 1796390000' in out
    assert 'snort3_rules_age_seconds{engine="snort3"}' in out
