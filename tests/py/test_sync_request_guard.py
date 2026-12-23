#!/usr/bin/env python3
"""Offline guards for the real Syncthing REST client of bin/supermox-sync.

HttpApi.__init__ and HttpApi._request have zero word-boundary refs anywhere
in tests/ (measured): test_sync.py drives reconcile() through a FakeApi and
test_sync_config_guard.py guards the pure helpers of src/supermox/sync.py,
so nothing pins what the REAL client sends, how it authenticates, or how it
turns a non-2xx answer into an ApiError -- all of which the operator's
handle on the sync layer depends on. Pin the measured contract here against
a stdlib http.server on 127.0.0.1 (ephemeral port, daemon thread, no
syncthing binary, no external network). The script has no .py suffix, so it
is loaded through SourceFileLoader (a plain spec_from_file_location returns
a None loader for it); its __main__ guard keeps main() from running.

Measured at this tip (probes re-run by task f565 step 1):
  - GET 200 '{"myID": "n1"}'  -> the parsed dict; 200 empty body -> None;
    200 plain-text body -> the raw string (bad JSON falls back to text).
  - every request carries X-API-Key: the instance key.
  - 403 body '  bad folder  404 body 'missing' raise ApiError with the
    exact '%s %s: HTTP %d %s' strings pinned below.
  - put sends json.dumps(obj) with Content-Type: application/json (non-ASCII
    travels escaped, json.dumps default), post with no obj sends '{}', and
    both return True.
  - HttpApi refuses ftp://x and http:// before any request.

If a probe here shows different behaviour, that is a change to the contract:
pin what the code does and record it, do not edit the client to please this
test.
"""

import importlib.machinery
import importlib.util
import os
import sys
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))


def _load_sync_cli():
    name = "smsync"
    path = str(ROOT / "bin" / "supermox-sync")
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


smsync = _load_sync_cli()

# (status, body) each path answers with; "" is a truly empty 200 body.
RESPONSES = {
    "/rest/ok": (200, '{"myID": "n1"}'),
    "/rest/empty": (200, ""),
    "/rest/text": (200, "hello"),
    "/rest/err": (403, "  bad folder  "),
    "/rest/missing": (404, "missing"),
    "/rest/p": (200, ""),
    "/rest/q": (200, ""),
    "/rest/uni": (200, ""),
}


def _make_handler(record):
    """Records one dict per request: method, path and the headers/body the
    client actually put on the wire."""

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self._handle("GET")

        def do_PUT(self):
            self._handle("PUT")

        def do_POST(self):
            self._handle("POST")

        def _handle(self, method):
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length) if length else None
            record.append({
                "method": method,
                "path": self.path,
                "api_key": self.headers.get("X-API-Key"),
                "content_type": self.headers.get("Content-Type"),
                "body": raw.decode("utf-8", "replace") if raw is not None
                        else None,
            })
            status, payload = RESPONSES.get(self.path, (404, "missing"))
            self.send_response(status)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            if payload:
                self.wfile.write(payload.encode("utf-8"))

        def log_message(self, fmt, *args):
            pass

    return Handler


class RequestGuardBase(unittest.TestCase):
    """Starts the recording server on 127.0.0.1 with an ephemeral port."""

    def setUp(self):
        self.calls = []
        self.server = HTTPServer(("127.0.0.1", 0),
                                 _make_handler(self.calls))
        self.addCleanup(self.server.server_close)
        self.thread = threading.Thread(target=self.server.serve_forever,
                                       daemon=True)
        self.thread.start()
        self.addCleanup(self.thread.join)
        self.addCleanup(self.server.shutdown)
        self.api = smsync.HttpApi(
            "http://127.0.0.1:%d" % self.server.server_address[1], "KEY123")


class ResponseContractTest(RequestGuardBase):
    """What one round trip turns a 200 body into."""

    def test_json_body_becomes_parsed_object(self):
        self.assertEqual(self.api.get("/rest/ok"), {"myID": "n1"})

    def test_empty_body_becomes_none(self):
        self.assertIsNone(self.api.get("/rest/empty"))

    def test_bad_json_body_stays_raw_string(self):
        self.assertEqual(self.api.get("/rest/text"), "hello")


class AuthHeaderTest(RequestGuardBase):
    """Every request carries X-API-Key: without it every call answers 401,
    whatever its method or whether it writes a body."""

    def test_every_request_carries_the_key(self):
        self.api.get("/rest/ok")
        self.api.put("/rest/p", {"a": 1})
        self.api.post("/rest/q")
        self.assertEqual(len(self.calls), 3)
        for call in self.calls:
            self.assertEqual(call["api_key"], "KEY123")


class WriteBodyTest(RequestGuardBase):
    """put posts the caller's JSON, post with no obj means '{}', both say so
    with Content-Type: application/json, and both answer True."""

    def test_put_sends_json_dump_and_returns_true(self):
        self.assertTrue(self.api.put("/rest/p", {"a": 1}))
        call = self.calls[-1]
        self.assertEqual(call["method"], "PUT")
        self.assertEqual(call["path"], "/rest/p")
        self.assertEqual(call["content_type"], "application/json")
        self.assertEqual(call["body"], '{"a": 1}')

    def test_post_with_no_obj_sends_empty_object(self):
        self.assertTrue(self.api.post("/rest/q"))
        call = self.calls[-1]
        self.assertEqual(call["method"], "POST")
        self.assertEqual(call["path"], "/rest/q")
        self.assertEqual(call["content_type"], "application/json")
        self.assertEqual(call["body"], "{}")

    def test_non_ascii_travels_escaped_by_json_default(self):
        # json.dumps defaults (ensure_ascii), so the wire body stays ASCII:
        # here backslash-u-0-0-f-c for the latin small u with diaeresis.
        self.assertTrue(self.api.put("/rest/uni", {"x": "u-n-\u00fc"}))
        call = self.calls[-1]
        self.assertEqual(call["body"], '{"x": "u-n-\\u00fc"}')
        self.assertTrue(call["body"].isascii())


class ErrorContractTest(RequestGuardBase):
    """A non-2xx becomes ApiError('%s %s: HTTP %d %s' % (method, path,
    status, body.strip())): the stripped body is where Syncthing says what
    the rejected write objected to."""

    def test_403_raises_exact_error_string(self):
        with self.assertRaises(smsync.ApiError) as caught:
            self.api.get("/rest/err")
        self.assertEqual(str(caught.exception),
                         "GET /rest/err: HTTP 403 bad folder")

    def test_404_raises_exact_error_string(self):
        with self.assertRaises(smsync.ApiError) as caught:
            self.api.get("/rest/missing")
        self.assertEqual(str(caught.exception),
                         "GET /rest/missing: HTTP 404 missing")


class InitRefusalTest(RequestGuardBase):
    """HttpApi refuses an address that is not http://host:port before it
    would send any request: the only usable base is the instance's own."""

    def test_ftp_scheme_refused_without_request(self):
        with self.assertRaises(smsync.ApiError) as caught:
            smsync.HttpApi("ftp://x", "K")
        self.assertEqual(str(caught.exception),
                         "instance address must be http://host:port, "
                         "got 'ftp://x'")
        self.assertEqual(self.calls, [])

    def test_empty_netloc_refused_without_request(self):
        with self.assertRaises(smsync.ApiError) as caught:
            smsync.HttpApi("http://", "K")
        self.assertEqual(str(caught.exception),
                         "instance address must be http://host:port, "
                         "got 'http://'")
        self.assertEqual(self.calls, [])


if __name__ == "__main__":
    unittest.main()
