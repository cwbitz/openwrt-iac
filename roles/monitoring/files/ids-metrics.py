#!/usr/bin/python3
"""Emit Prometheus metrics for the running IDS engine.

Reads Suricata's stats.log (enabled by the per-host suricata.yaml) or snort3's
snort.stats CSV, so the node exporter collector stays engine-agnostic: both
publish the same ids_* family with an `engine` label.
"""

import json
import re
import subprocess

SURICATA_STATS = "/var/log/suricata/stats.log"
SNORT_STATS = "/var/log/snort/snort.stats"
SURICATA_RULES = "/etc/openwrt-iac/suricata-rules.version"
SURICATA_FORWARD = "/var/run/ids-forwarder.json"

SURICATA_MAP = {
    "ids_packets_total": ("decoder.pkts", "capture.kernel_packets"),
    "ids_bytes_total": ("decoder.bytes",),
    "ids_alerts_total": ("detect.alert", "detect.alerts"),
    "ids_drops_total": ("capture.kernel_drops",),
    "ids_flows_total": ("flow.total", "flow.mgr.total"),
}

SNORT_MAP = {
    "ids_packets_total": ("total_pkts",),
    "ids_alerts_total": ("total_alerts",),
    "ids_drops_total": ("total_dropped",),
    "ids_sessions_total": ("total_sessions",),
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
    try:
        with open(SNORT_STATS, encoding="utf-8", errors="replace") as handle:
            lines = [line.strip() for line in handle if line.strip()]
    except OSError:
        return {}
    header = None
    for line in lines:
        if line.startswith("#") or line.lower().startswith("time"):
            header = [name.lstrip("#").strip() for name in line.split(",")]
        elif header:
            values = line.split(",")
            if len(values) == len(header):
                stats = {}
                for name, value in zip(header, values):
                    try:
                        stats[name.strip()] = int(float(value))
                    except ValueError:
                        continue
                return stats
    return {}


def suricata_rules():
    """Return {tier, files, base} from the installed rule set marker."""
    try:
        with open(SURICATA_RULES, encoding="utf-8", errors="replace") as handle:
            text = handle.read()
    except OSError:
        return {}
    parsed = {}
    for line in text.splitlines():
        key, _, value = line.partition("=")
        if key in ("tier", "files", "base"):
            parsed[key] = value.strip()
    return parsed


def publish_rules():
    rules = suricata_rules()
    if not rules:
        return
    labels = {"engine": "suricata", "tier": rules.get("tier", ""), "base": rules.get("base", "")}
    emit("ids_rules_info", labels, 1)
    if rules.get("files", "").isdigit():
        emit("ids_rules_files", labels, rules["files"])


def suricata_forward():
    """Return the EVE forwarder counters written by ids-forwarder.py."""
    try:
        with open(SURICATA_FORWARD, encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return {}


def publish_forward():
    stats = suricata_forward()
    if not stats:
        return
    for metric, key in (
        ("ids_forward_events_total", "forwarded"),
        ("ids_forward_dropped_total", "dropped"),
    ):
        try:
            emit(metric, {"engine": "suricata"}, int(stats.get(key, 0)))
        except (TypeError, ValueError):
            continue
    try:
        emit("ids_forward_up", {"engine": "suricata"}, int(stats.get("up", 0)))
    except (TypeError, ValueError):
        pass


def publish(engine, stats, mapping):
    emit("ids_up", {"engine": engine}, 1)
    for metric, keys in mapping.items():
        for key in keys:
            if key in stats:
                emit(metric, {"engine": engine}, stats[key])
                break


def main():
    if running("Suricata-Main"):
        publish("suricata", suricata_stats(), SURICATA_MAP)
        publish_rules()
        publish_forward()
    if running("snort"):
        publish("snort3", snort_stats(), SNORT_MAP)


if __name__ == "__main__":
    main()
