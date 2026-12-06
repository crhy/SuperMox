#!/usr/bin/env python3
"""Offline guards for the never-tested HTTP transport and preview data of
src/supermox_manager/api.py: Client._read_response and DemoClient.rrd_rows.

A word-boundary grep over tests/ finds ZERO references to either name. The
live client is exercised in test_manager_api.py only over a Mock transport,
and never through the half that reads one HTTP response off a connection:
_read_response (status ladder -> APIError text, the 401 logout, the 16 MiB
payload cap, the invalid-response branches) and DemoClient.rrd_rows (the
seven timeframe steps, the 120-row window aligned to now, and the three
guest/storage/node key sets) hide behind the sockets otherwise.

No sockets, no servers, no network: _read_response is fed a fake connection
whose getresponse() returns an object with .status and .read(n) (the code
reads with response.read(16 * 1024 * 1024 + 1)); rrd_rows is called directly
on a plain DemoClient. The pins below were re-probed at this tip before
writing them; they pin what the code measures, they do not reshape it.

The primitives fingerprint/endpoint/segment/volume/_form/human_bytes are
already guarded in test_manager_api_primitives_guard.py (f504) and are NOT
re-guarded here; Client.request/_connect open real sockets and are NOT
touched. api.py itself is not edited.
"""
import math
import os
import sys
import time

import pytest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager import api
from supermox_manager.api import APIError, Client, DemoClient


class FakeResponse:
    """Stand-in for http.client.HTTPResponse: .status and .read(n) only."""

    def __init__(self, status, body):
        self.status = status
        self.body = body if isinstance(body, bytes) else body.encode("utf-8")
        self.reads = []

    def read(self, n):
        self.reads.append(n)
        return self.body[:n]


class FakeConnection:
    """Stand-in for http.client.HTTPConnection: getresponse() only."""

    def __init__(self, status, body):
        self.response = FakeResponse(status, body)

    def getresponse(self):
        return self.response


def client():
    """A real Client (endpoint demands HTTPS, fingerprint 64 hex digits) with
    logout() replaced by a recorder on the instance."""
    c = Client("https://h:8006/", "ab" * 32)
    c.logouts = []
    c.logout = lambda: c.logouts.append(1)
    return c


def read_response(status, body):
    """_read_response over one fake connection; method/target are unused."""
    return client()._read_response(FakeConnection(status, body), "GET", "/t")


def api_error(status, body):
    with pytest.raises(APIError) as caught:
        read_response(status, body)
    return caught.value


# --- Client._read_response: the 200 data path -----------------------------

def test_200_returns_the_data_value_verbatim():
    assert read_response(200, '{"data":[1,2]}') == [1, 2]


def test_payload_is_read_with_the_16mib_plus_one_cap():
    conn = FakeConnection(200, '{"data":1}')
    client()._read_response(conn, "GET", "/t")
    assert conn.response.reads == [16 * 1024 * 1024 + 1]


def test_200_body_larger_than_16_mib_is_too_much_data():
    exc = api_error(200, "x" * (16 * 1024 * 1024 + 2))
    assert str(exc) == "The node returned too much data."
    assert exc.status is None


# --- the 401 branch (the only one that logs out) --------------------------

def test_401_raises_the_sign_in_again_error():
    exc = api_error(401, "")
    assert str(exc) == (
        "Sign in again: the session expired or the credentials were rejected.")
    assert exc.status is None


def test_401_calls_logout_exactly_once():
    c = client()
    with pytest.raises(APIError):
        c._read_response(FakeConnection(401, ""), "GET", "/t")
    assert c.logouts == [1]


def test_401_with_a_huge_body_trips_the_cap_before_logging_out():
    c = client()
    with pytest.raises(APIError):
        c._read_response(
            FakeConnection(401, "x" * (16 * 1024 * 1024 + 2)), "GET", "/t")
    assert c.logouts == []  # the 16 MiB cap trips before the status ladder


# --- the 403 branch -------------------------------------------------------

def test_403_is_permission_denied_without_logout():
    c = client()
    with pytest.raises(APIError) as caught:
        c._read_response(FakeConnection(403, ""), "GET", "/t")
    assert str(caught.value) == (
        "Your account does not have permission for this operation.")
    assert caught.value.status is None
    assert c.logouts == []


# --- the other non-2xx statuses: never server text, always the code -------

def test_500_lists_error_field_names_in_dict_order():
    exc = api_error(500, '{"errors":{"cpu":"bad","mem":"x"}}')
    assert str(exc) == "Operation failed (HTTP 500). Check fields: cpu, mem"
    assert exc.status == 500


def test_500_with_non_dict_errors_names_no_fields():
    exc = api_error(500, '{"errors":"not a dict"}')
    assert str(exc) == "Operation failed (HTTP 500)."
    assert " Check fields:" not in str(exc)
    assert exc.status == 500


def test_503_with_a_non_json_body_reports_only_the_status():
    exc = api_error(503, "<html>proxy error</html>")
    assert str(exc) == "Operation failed (HTTP 503)."
    assert exc.status == 503


@pytest.mark.parametrize("status,body", [
    (500, '{"errors":{"cpu":"bad"}}'),
    (503, "not json"),
])
def test_non_2xx_never_calls_logout(status, body):
    c = client()
    with pytest.raises(APIError):
        c._read_response(FakeConnection(status, body), "GET", "/t")
    assert c.logouts == []


# --- 2xx bodies that are not an API envelope ------------------------------

@pytest.mark.parametrize("body", [
    "<html>boom",      # not JSON at all
    '{"nodata":1}',    # JSON but no "data" key
    "[1,2]",           # JSON but not a dict
    "",                # empty body
])
def test_200_invalid_api_response(body):
    exc = api_error(200, body)
    assert str(exc) == "The node returned an invalid API response."
    assert exc.status is None


@pytest.mark.parametrize("body", [
    "<html>boom", '{"nodata":1}', "[1,2]", "",
])
def test_invalid_response_never_calls_logout(body):
    c = client()
    with pytest.raises(APIError):
        c._read_response(FakeConnection(200, body), "GET", "/t")
    assert c.logouts == []


# --- DemoClient.rrd_rows: the seven timeframe steps and the 120-row window

STEPS = [
    ("hour", 60),
    ("day", 900),
    ("week", 3600),
    ("month", 21600),
    ("year", 86400),
    ("decade", 604800),
    ("bogus", 60),  # unknown timeframe falls back to the hour step
]


def aligned(step):
    return int(time.time() / step) * step


@pytest.mark.parametrize("timeframe,step", STEPS)
def test_rrd_window_is_120_step_aligned_rows_ending_at_now(timeframe, step):
    before = aligned(step)
    rows = DemoClient().rrd_rows("/nodes/pve/rrddata", timeframe)
    after = aligned(step)
    assert len(rows) == 120
    times = [row["time"] for row in rows]
    assert all(t % step == 0 for t in times)
    assert all(later - earlier == step
               for earlier, later in zip(times, times[1:]))
    assert times[-1] in (before, after)  # last row aligned to now


def test_rrd_default_timeframe_is_the_hour_step():
    rows = DemoClient().rrd_rows("/nodes/pve/rrddata")
    assert rows[1]["time"] - rows[0]["time"] == 60


# --- the three key sets: guest, storage, node -----------------------------

GUEST_KEYS = {"time", "cpu", "maxcpu", "mem", "maxmem", "disk", "maxdisk",
              "netin", "netout", "diskread", "diskwrite"}


@pytest.mark.parametrize("path", [
    "/nodes/pve/qemu/1/rrddata",
    "/nodes/pve/lxc/101/rrddata",
])
def test_guest_rows_carry_the_vm_metric_keys(path):
    rows = DemoClient().rrd_rows(path)
    assert set(rows[0]) == GUEST_KEYS
    first = rows[0]
    assert first["cpu"] == pytest.approx(0.1)
    assert first["maxcpu"] == 0.24
    assert first["mem"] == 3221225472      # 3 GiB
    assert first["maxmem"] == 4294967296   # 4 GiB


def test_guest_cpu_is_the_sine_waveform_and_stays_in_0_0_2():
    rows = DemoClient().rrd_rows("/nodes/pve/qemu/1/rrddata")
    for index, row in enumerate(rows):
        assert row["cpu"] == pytest.approx(
            0.2 * (0.5 + 0.5 * math.sin(index / 6.0)))
    cpus = [row["cpu"] for row in rows]
    assert min(cpus) > 0
    assert max(cpus) <= 0.2


def test_storage_rows_are_time_total_used():
    rows = DemoClient().rrd_rows("/nodes/pve/storage/local/rrddata")
    assert set(rows[0]) == {"time", "total", "used"}
    assert rows[0]["total"] == 549755813888  # 512 GiB


def test_node_rows_without_a_guest_carry_the_host_metric_keys():
    rows = DemoClient().rrd_rows("/nodes/pve/rrddata")
    assert set(rows[0]) == {"time", "cpu", "iowait", "memtotal", "memused",
                            "netin", "netout", "roottotal", "rootused"}
    assert rows[0]["iowait"] == pytest.approx(0.005)
    assert rows[0]["memtotal"] == 68719476736  # 64 GiB
