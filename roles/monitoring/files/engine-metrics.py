#!/usr/bin/python3
"""Emit Prometheus metrics for the running IDS engine.

Reads Suricata's stats.log (enabled by the per-host suricata.yaml) or Snort3's
perf_monitor_base.csv, so the node exporter collector stays engine-agnostic:
both publish `<engine>_*` families with an `engine` label.
"""

import json
import os
import re
import subprocess
import time
import urllib.request

SURICATA_STATS = "/var/log/suricata/stats.log"
SNORT_PERF = "/var/log/perf_monitor_base.csv"
SURICATA_RULES = "/etc/suricata/rules.version"
SNORT_RULES = "/etc/snort/rules.version"
SNORT_UPDATE = "/etc/snort/rules.update"
SNORT_FRESH_SECONDS = 180
SURICATA_FRESH_SECONDS = 600

SURICATA_MAP = {
    "packets_total": ("decoder.pkts", "capture.kernel_packets"),
    "bytes_total": ("decoder.bytes",),
    "alerts_total": ("detect.alert", "detect.alerts"),
    "drops_total": ("capture.kernel_drops",),
    "flows_total": ("flow.total", "flow.mgr.total"),
}

SNORT_MAP = {
    "packets_total": ("daq.analyzed", "daq.received", "total_pkts"),
    "alerts_total": ("detection.total_alerts", "detection.alerts", "total_alerts"),
    "drops_total": ("daq.dropped", "total_dropped"),
    "sessions_total": (
        "stream.flows",
        "stream.flows_closed",
        "total_flows",
        "total_sessions",
    ),
}


def running(name):
    return subprocess.run(
        ["pidof", name], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
    ).returncode == 0


def emit(name, labels, value):
    rendered = ",".join('%s="%s"' % (key, val) for key, val in labels.items())
    print("%s{%s} %s" % (name, rendered, value))


def suricata_stats():
    try:
        with open(SURICATA_STATS, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
    except OSError:
        return {}
    index = text.rfind("Date:")
    block = text[index:] if index >= 0 else text
    stats = {}
    for line in block.splitlines():
        parts = [part.strip() for part in line.split("|")]
        if len(parts) != 3:
            continue
        name, _, value = parts
        if not re.fullmatch(r"[A-Za-z0-9_.]+", name):
            continue
        try:
            stats[name] = int(value)
        except ValueError:
            continue
    return stats


def snort_stats():
    """Return the newest perf_monitor CSV row.

    The header is module-prefixed (`#timestamp,daq.total_pkts,...`), and a file
    appended across restarts can hold more than one header, so the last header
    and the last complete row after it win.
    """
    try:
        with open(SNORT_PERF, encoding="utf-8", errors="replace") as handle:
            lines = [line.strip() for line in handle if line.strip()]
    except OSError:
        return {}
    header = None
    stats = {}
    for line in lines:
        if line.startswith("#"):
            header = [name.lstrip("#").strip() for name in line.split(",")]
            stats = {}
        elif header:
            values = line.split(",")
            if len(values) != len(header):
                continue
            parsed = {}
            for name, value in zip(header, values):
                try:
                    parsed[name] = int(float(value))
                except ValueError:
                    continue
            stats = parsed
    return stats


def lookup(stats, keys):
    for key in keys:
        if key in stats:
            return stats[key]
    for key in keys:
        for name, value in stats.items():
            if name.rsplit(".", 1)[-1] == key:
                return value
    return None


def file_fresh(path, seconds):
    try:
        return time.time() - os.path.getmtime(path) <= seconds
    except OSError:
        return False


def read_version(path, fields):
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
    except OSError:
        return {}
    parsed = {}
    for line in text.splitlines():
        key, _, value = line.partition("=")
        if key in fields:
            parsed[key] = value.strip()
    return parsed


def publish(engine, stats, mapping):
    emit(f"{engine}_up", {"engine": engine}, 1)
    for metric, keys in mapping.items():
        value = lookup(stats, keys)
        if value is not None:
            emit(f"{engine}_{metric}", {"engine": engine}, value)


def publish_suricata_rules():
    rules = read_version(SURICATA_RULES, ("tier", "files", "base"))
    if not rules:
        return
    labels = {"engine": "suricata", "tier": rules.get("tier", ""), "base": rules.get("base", "")}
    emit(f"{labels['engine']}_rules_info", labels, 1)
    if rules.get("files", "").isdigit():
        emit(f"{labels['engine']}_rules_files", labels, rules["files"])


def publish_snort_rules():
    rules = read_version(SNORT_RULES, ("source", "files", "rules"))
    if not rules:
        return
    labels = {"engine": "snort3", "source": rules.get("source", "")}
    emit("snort3_rules_info", labels, 1)
    for metric, key in (("snort3_rules_files", "files"), ("snort3_rules_count", "rules")):
        if rules.get(key, "").isdigit():
            emit(metric, labels, rules[key])


def publish_snort_update():
    status = read_version(SNORT_UPDATE, ("last_success", "success", "http_status"))
    if not status:
        return
    try:
        success = int(status.get("success", "0"))
        http_status = int(status.get("http_status", "0"))
        last_success = int(status.get("last_success", "0"))
    except ValueError:
        return
    labels = {"engine": "snort3"}
    emit("snort3_rules_update_success", labels, success)
    emit("snort3_rules_update_http_status", labels, http_status)
    if last_success > 0:
        emit("snort3_rules_update_last_success_timestamp_seconds", labels, last_success)
        emit("snort3_rules_age_seconds", labels, max(0, int(time.time()) - last_success))


def fluentbit_stats_from_text(text):
    """Return events/dropped from Fluent Bit's Prometheus metrics endpoint."""
    values = {}
    for line in text.splitlines():
        if not line or line.startswith("#"):
            continue
        name, _, rest = line.partition("{")
        if not rest:
            name, _, value = line.partition(" ")
            rest = value
        else:
            _, _, value = rest.partition("}")
        try:
            values[name.strip()] = int(float(value.strip().split()[0]))
        except (ValueError, IndexError):
            continue
    if not values:
        return {}
    return {
        "events": values.get("fluentbit_output_proc_records_total", 0),
        "dropped": values.get("fluentbit_output_dropped_records_total", 0)
                   + values.get("fluentbit_output_retries_failed_total", 0),
    }


def fluentbit_stats(port):
    try:
        with urllib.request.urlopen(
            f"http://127.0.0.1:{port}/api/v1/metrics/prometheus", timeout=2
        ) as response:
            return fluentbit_stats_from_text(
                response.read().decode("utf-8", "replace")
            )
    except OSError:
        return {}


def publish_forward(engine, port):
    stats = fluentbit_stats(port)
    if not stats:
        emit(f"{engine}_forward_up", {"engine": engine}, 0)
        return
    emit(f"{engine}_forward_up", {"engine": engine}, 1)
    emit(f"{engine}_forward_events_total", {"engine": engine}, stats["events"])
    emit(f"{engine}_forward_dropped_total", {"engine": engine}, stats["dropped"])


def snort_health():
    emit(
        "snort3_engine_up",
        {"engine": "snort3"},
        1 if file_fresh(SNORT_PERF, SNORT_FRESH_SECONDS) else 0,
    )


def suricata_health():
    emit(
        "suricata_engine_up",
        {"engine": "suricata"},
        1 if file_fresh(SURICATA_STATS, SURICATA_FRESH_SECONDS) else 0,
    )


ENGINES = (
    {
        "name": "suricata",
        "process": "Suricata-Main",
        "stats": suricata_stats,
        "mapping": SURICATA_MAP,
        "rules": publish_suricata_rules,
        "forward": 2021,
        "health": suricata_health,
    },
    {
        "name": "snort3",
        "process": "snort",
        "stats": snort_stats,
        "mapping": SNORT_MAP,
        "rules": publish_snort_rules,
        "forward": 2021,
        "health": snort_health,
    },
)


def main():
    for engine in ENGINES:
        if not running(engine["process"]):
            continue
        publish(engine["name"], engine["stats"](), engine["mapping"])
        if "health" in engine:
            engine["health"]()
        engine["rules"]()
        publish_snort_update()
        publish_forward(engine["name"], engine["forward"])


if __name__ == "__main__":
    main()
