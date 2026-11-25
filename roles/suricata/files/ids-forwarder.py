#!/usr/bin/python3
"""Forward Suricata EVE JSON off the device.

The router writes EVE to the RAM-backed /var/log, so the records have to leave
the device to survive a reboot. This helper tails the file, batches records and
POSTs them to a collector, persisting (inode, offset) so a restart resumes where
it stopped. It sends either raw NDJSON (Vector / Loki-native ingest endpoints,
OpenObserve, VictoriaLogs) or the Loki push payload.

Failure policy: a failed POST is retried with backoff and the offset does not
advance, so nothing is skipped while the collector is briefly unavailable. When
the unacknowledged buffer exceeds `max_pending_bytes`, the oldest records are
dropped and counted, because on this device an unbounded buffer is an OOM.

Contract consumed by ids-metrics.py:
  /var/run/eve-forward.json  {"up": 0|1, "forwarded": N, "dropped": N}
"""

import argparse
import json
import os
import signal
import sys
import time
import urllib.error
import urllib.request

STATE_VERSION = 1


def read_config(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def load_state(path):
    try:
        with open(path, encoding="utf-8") as handle:
            state = json.load(handle)
        if state.get("version") != STATE_VERSION:
            return None
        return state
    except (OSError, ValueError):
        return None


def write_json(path, payload, mode=0o600):
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as handle:
        json.dump(payload, handle)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def resolve_start(path, state, current_inode):
    """Resume only when the file is the same one and has not been truncated."""
    if not state:
        return 0
    if state.get("inode") != current_inode:
        return 0
    offset = int(state.get("offset", 0))
    try:
        if offset > os.path.getsize(path):
            return 0
    except OSError:
        return 0
    return offset


def loki_payload(records, labels):
    values = []
    for line, timestamp_ns in records:
        values.append([str(timestamp_ns), line])
    return {"streams": [{"stream": labels, "values": values}]}


def parse_ns(line):
    """EVE timestamps are RFC3339 with microsecond precision."""
    try:
        stamp = json.loads(line).get("timestamp", "")
        head, _, tail = stamp.partition(".")
        base = time.mktime(time.strptime(head, "%Y-%m-%dT%H:%M:%S")) - time.timezone
        fraction = tail.rstrip("Z") or "0"
        return int(base * 1_000_000_000) + int(fraction.ljust(9, "0")[:9])
    except (ValueError, TypeError, KeyError):
        return int(time.time() * 1_000_000_000)


class Forwarder:
    def __init__(self, config):
        self.config = config
        self.source = config["source"]
        self.state_path = config["state"]
        self.url = config["url"]
        self.fmt = config.get("format", "ndjson")
        self.token = config.get("token", "")
        self.batch = int(config.get("batch", 200))
        self.max_pending = int(config.get("max_pending_bytes", 8 * 1024 * 1024))
        self.timeout = int(config.get("timeout", 10))
        self.labels = config.get("labels", {"job": "suricata"})
        self.stats_path = config.get("stats", "/var/run/eve-forward.json")
        self.forwarded = 0
        self.dropped = 0
        self.up = 0
        self.pending = []
        self.pending_bytes = 0
        self.stop = False

    def halt(self, signum, frame):
        self.stop = True

    def post(self, body, content_type):
        headers = {"Content-Type": content_type}
        if self.token:
            headers["Authorization"] = "Bearer " + self.token
        request = urllib.request.Request(self.url, data=body, headers=headers, method="POST")
        with urllib.request.urlopen(request, timeout=self.timeout) as response:
            response.read(1)

    def flush(self):
        if not self.pending:
            return True
        if self.fmt == "loki":
            body = json.dumps(loki_payload(self.pending, self.labels)).encode()
            content_type = "application/json"
        else:
            body = b"".join(line.encode() + b"\n" for line, _ in self.pending)
            content_type = "application/x-ndjson"
        try:
            self.post(body, content_type)
        except (urllib.error.URLError, OSError, ValueError):
            self.up = 0
            return False
        self.forwarded += len(self.pending)
        self.pending = []
        self.pending_bytes = 0
        self.up = 1
        return True

    def commit(self, inode, offset):
        write_json(self.state_path, {
            "version": STATE_VERSION,
            "inode": inode,
            "offset": offset,
        })

    def drop_oldest(self):
        while self.pending and self.pending_bytes > self.max_pending:
            line, _ = self.pending.pop(0)
            self.pending_bytes -= len(line)
            self.dropped += 1

    def publish_stats(self):
        write_json(self.stats_path, {
            "up": self.up,
            "forwarded": self.forwarded,
            "dropped": self.dropped,
        }, mode=0o644)

    def run(self):
        signal.signal(signal.SIGTERM, self.halt)
        signal.signal(signal.SIGINT, self.halt)

        while not os.path.exists(self.source):
            if self.stop:
                return
            time.sleep(2)

        inode = os.stat(self.source).st_ino
        offset = resolve_start(self.source, load_state(self.state_path), inode)
        handle = open(self.source, "rb")
        handle.seek(offset)
        last_send = time.time()
        backoff = 1

        while not self.stop:
            line = handle.readline()
            if not line:
                if time.time() - last_send >= 1:
                    if self.flush():
                        backoff = 1
                        self.commit(inode, offset)
                    else:
                        time.sleep(backoff)
                        backoff = min(backoff * 2, 30)
                    last_send = time.time()
                    self.publish_stats()
                time.sleep(0.05)
                # A rotation or truncation restarts from the beginning of the new file.
                try:
                    stat = os.stat(self.source)
                except OSError:
                    continue
                if stat.st_ino != inode or stat.st_size < handle.tell():
                    handle.close()
                    inode = stat.st_ino
                    handle = open(self.source, "rb")
                    offset = 0
                continue

            text = line.decode("utf-8", "replace").rstrip("\n")
            if not text:
                continue
            self.pending.append((text, parse_ns(text)))
            self.pending_bytes += len(text)
            offset += len(line)
            self.drop_oldest()

            if len(self.pending) >= self.batch:
                # Block until the batch is accepted: advancing the offset over
                # unsent records would silently lose them.
                ok = self.flush()
                while not ok and not self.stop:
                    time.sleep(backoff)
                    backoff = min(backoff * 2, 30)
                    ok = self.flush()
                if ok:
                    self.commit(inode, offset)
                backoff = 1
                last_send = time.time()
                self.publish_stats()

        if self.flush():
            self.commit(inode, offset)
        self.publish_stats()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    args = parser.parse_args()
    config = read_config(args.config)
    if not config.get("url"):
        print("eve-forward: no url configured", file=sys.stderr)
        return 2
    Forwarder(config).run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
