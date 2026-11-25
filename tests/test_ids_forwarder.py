"""Coverage for the EVE forwarder installed by the suricata slice."""
from __future__ import annotations

import importlib.util
import json
import pathlib
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / relative)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Collector:
    def __init__(self):
        self.requests = []
        collector = self

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                length = int(self.headers.get("Content-Length", 0))
                collector.requests.append(
                    (self.path, self.headers.get("Content-Type"), self.rfile.read(length).decode())
                )
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"ok")

            def log_message(self, *args):
                pass

        self.server = HTTPServer(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def stop(self):
        self.server.shutdown()


def config(tmp_path, url, fmt="ndjson"):
    source = tmp_path / "eve.json"
    source.write_text("")
    return {
        "source": str(source),
        "state": str(tmp_path / "state.json"),
        "stats": str(tmp_path / "stats.json"),
        "url": url,
        "format": fmt,
        "token": "token",
        "batch": 10,
        "max_pending_bytes": 1048576,
        "timeout": 5,
        "labels": {"job": "suricata"},
    }


def record(index):
    return json.dumps({
        "timestamp": "2026-11-20T10:00:%02d.250000Z" % (index % 60),
        "event_type": "alert",
        "src_ip": "203.0.113.%d" % (index % 250 + 1),
        "alert": {"signature": "sig-%d" % index},
    }, separators=(",", ":"))


def test_parse_ns_is_rfc3339_microseconds():
    forwarder = load("ids_forwarder_ns", "roles/suricata/files/ids-forwarder.py")

    assert forwarder.parse_ns(record(0)) % 1_000_000_000 == 250000000


def test_resolve_start_restarts_on_a_new_or_truncated_file(tmp_path):
    forwarder = load("ids_forwarder_state", "roles/suricata/files/ids-forwarder.py")
    source = tmp_path / "eve.json"
    source.write_text("x" * 100)

    assert forwarder.resolve_start(str(source), None, 1) == 0
    assert forwarder.resolve_start(str(source), {"inode": 1, "offset": 40}, 1) == 40
    assert forwarder.resolve_start(str(source), {"inode": 2, "offset": 40}, 1) == 0
    assert forwarder.resolve_start(str(source), {"inode": 1, "offset": 400}, 1) == 0


def test_ndjson_flush_posts_lines_and_counts(tmp_path):
    forwarder = load("ids_forwarder_ndjson", "roles/suricata/files/ids-forwarder.py")
    collector = Collector()
    try:
        instance = forwarder.Forwarder(config(tmp_path, "http://127.0.0.1:%d/ingest" % collector.port))
        instance.pending = [(record(i), i) for i in range(5)]
        instance.pending_bytes = 5
        assert instance.flush() is True
        path, content_type, body = collector.requests[0]
        assert path == "/ingest"
        assert content_type == "application/x-ndjson"
        assert len(body.splitlines()) == 5
        assert instance.forwarded == 5
        instance.publish_stats()
        assert json.loads(pathlib.Path(instance.stats_path).read_text())["up"] == 1
    finally:
        collector.stop()


def test_loki_flush_builds_a_push_payload(tmp_path):
    forwarder = load("ids_forwarder_loki", "roles/suricata/files/ids-forwarder.py")
    collector = Collector()
    try:
        instance = forwarder.Forwarder(
            config(tmp_path, "http://127.0.0.1:%d/loki/api/v1/push" % collector.port, "loki")
        )
        instance.pending = [(record(0), forwarder.parse_ns(record(0)))]
        assert instance.flush() is True
        payload = json.loads(collector.requests[0][2])
        stream = payload["streams"][0]
        assert stream["stream"] == {"job": "suricata"}
        assert len(stream["values"][0][0]) == 19
        assert stream["values"][0][1].startswith('{"timestamp"')
    finally:
        collector.stop()


def test_an_unreachable_collector_keeps_the_buffer(tmp_path):
    forwarder = load("ids_forwarder_fail", "roles/suricata/files/ids-forwarder.py")
    instance = forwarder.Forwarder(config(tmp_path, "http://127.0.0.1:9/ingest"))
    instance.pending = [(record(0), 0)]
    assert instance.flush() is False
    assert instance.pending
    assert instance.forwarded == 0
    instance.publish_stats()
    assert json.loads(pathlib.Path(instance.stats_path).read_text()).get("up", 1) == 0
