#!/usr/bin/env python3
"""Per-function guards for the never-tested message helpers of
src/supermox/joind.py: _peer_ip, _entry_from, _parse_addnode,
_overlay_changed, _decide, _adopt, _set_endpoints, _json_message.

A word-boundary grep over tests/py AND tests/*.sh finds ZERO references to
these eight helpers. tests/py/test_joind.py drives the whole daemon over
real localhost sockets (JoindBase) but never calls any of them directly, so
a wrong key or frame inside one of them hides behind the round trip. They
are guarded here alone: the coroutine helpers run directly against a
JoinDaemon built exactly as the recipe says (node_state.NodeState in a
tempdir, create_cluster with a 12-word phrase, JoinDaemon(st, "127.0.0.1",
0, wg_conf=...)), never via d.start(): a fake writer plus
mock.patch.object(joind, "write_frame", recorder) records (kind, payload)
frames and d._broadcast is a stub. No network, no daemon, no PVE call.
The sealed crypto helpers (f516) and the state mutators (f519) are guarded
in their own files and are NOT re-tested here.
"""

import asyncio
import base64
import json
import os
import shutil
import tempfile
import unittest
from unittest import mock

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import joinproto
from supermox import joind
from supermox import secret
from supermox import state as node_state

# secret.validate demands 12 words.
PHRASE = "abandon " * 11 + "about"


def recorder(frames):
    """Stand-in for joind.write_frame: records (kind, payload) per frame."""
    async def rf(writer, kind, payload):
        frames.append((kind, payload))
    return rf


class FakeWriter:
    """Writer whose only job is answering get_extra_info("peername")."""

    def __init__(self, peer=None):
        self._peer = peer

    def get_extra_info(self, key):
        return self._peer if key == "peername" else None


class MessageGuardBase(unittest.IsolatedAsyncioTestCase):
    """Recipe state + daemon (never started), scratch wg0.conf."""

    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="supermox-joind-msg-")
        self.wg_conf = os.path.join(self.base, "wg0.conf")
        self.st = node_state.NodeState(self.base)
        self.st.create_cluster(PHRASE, "node-a", ["10.0.0.1:6000"],
                               "amd64", ["kvm"])
        self.d = joind.JoinDaemon(self.st, "127.0.0.1", 0,
                                  wg_conf=self.wg_conf)
        self.d._broadcast = mock.AsyncMock()

    def tearDown(self):
        shutil.rmtree(self.base, ignore_errors=True)

    def frames_via(self):
        """Patch joind.write_frame to a recorder; return the frame list."""
        frames = []
        p = mock.patch.object(joind, "write_frame", recorder(frames))
        p.start()
        self.addCleanup(p.stop)
        return frames


class PeerIpTests(MessageGuardBase):
    """_peer_ip: the source IP key, and the "unknown" fallback."""

    def test_real_peername_gives_the_ip(self):
        w = FakeWriter(("10.0.0.5", 51820))
        self.assertEqual(self.d._peer_ip(w), "10.0.0.5")

    def test_missing_peername_falls_back_to_unknown(self):
        self.assertEqual(self.d._peer_ip(FakeWriter(None)), "unknown")


class EntryFromTests(MessageGuardBase):
    """_entry_from: exact key sets for a full and a minimal request."""

    def full_msg(self):
        return {
            "name": "node-b",
            "wg_pub": base64.b64encode(bytes(32)).decode(),
            "ed_pub": base64.b64encode(bytes(32)).decode(),
            "arch": "amd64",
            "caps": ["kvm"],
            "syncthing_id": "SYNCH1",
            "wg_endpoint": "10.0.0.2:51820",
        }

    def test_full_msg_exact_key_set(self):
        msg = self.full_msg()
        entry = self.d._entry_from(msg)
        self.assertEqual(
            set(entry),
            {"name", "wg_pub", "ed_pub", "overlay_addr", "endpoints",
             "arch", "caps", "role", "syncthing_id", "wg_endpoint"})

    def test_full_msg_values(self):
        msg = self.full_msg()
        entry = self.d._entry_from(msg)
        self.assertEqual(entry["endpoints"], [])
        self.assertEqual(entry["role"], "core")
        self.assertEqual(entry["name"], msg["name"])
        self.assertEqual(entry["wg_pub"], msg["wg_pub"])
        self.assertEqual(entry["ed_pub"], msg["ed_pub"])
        self.assertEqual(entry["arch"], msg["arch"])
        self.assertEqual(entry["caps"], ["kvm"])
        self.assertEqual(entry["syncthing_id"], "SYNCH1")
        self.assertEqual(entry["wg_endpoint"], "10.0.0.2:51820")

    def test_overlay_addr_recomputed_from_this_state(self):
        msg = self.full_msg()
        entry = self.d._entry_from(msg)
        want = secret.node_address(self.st.derived,
                                   base64.b64decode(msg["wg_pub"]))
        self.assertEqual(entry["overlay_addr"], want)

    def test_minimal_msg_optional_keys_absent(self):
        msg = {
            "name": "node-c",
            "wg_pub": base64.b64encode(bytes(32)).decode(),
            "ed_pub": base64.b64encode(bytes(32)).decode(),
            "arch": "arm64",
        }
        entry = self.d._entry_from(msg)
        self.assertEqual(
            set(entry),
            {"arch", "caps", "ed_pub", "endpoints", "name", "overlay_addr",
             "role", "wg_pub"})
        self.assertNotIn("syncthing_id", entry)
        self.assertNotIn("wg_endpoint", entry)
        self.assertEqual(entry["caps"], [])
        self.assertEqual(entry["endpoints"], [])
        self.assertEqual(entry["role"], "core")


class ParseAddnodeTests(MessageGuardBase):
    """_parse_addnode: good parse, non-JSON, missing conf, bad authkey."""

    def test_good_parse(self):
        key = base64.b64encode(bytes(64))
        out = json.dumps({"corosync_conf": "[conf]",
                          "corosync_authkey": key.decode()})
        conf, authkey, reason = self.d._parse_addnode(out)
        self.assertEqual(conf, "[conf]")
        self.assertEqual(authkey, base64.b64decode(key))
        self.assertIsNone(reason)

    def test_non_json_reason(self):
        conf, authkey, reason = self.d._parse_addnode("not json")
        self.assertIsNone(conf)
        self.assertIsNone(authkey)
        self.assertTrue(reason.startswith("pvesh output is not JSON"),
                        reason)

    def test_missing_conf_reason(self):
        conf, authkey, reason = self.d._parse_addnode(
            '{"corosync_authkey":"AAAA"}')
        self.assertIsNone(conf)
        self.assertIsNone(authkey)
        self.assertEqual(reason, "pvesh returned no corosync_conf")

    def test_unusable_authkey_reason(self):
        conf, authkey, reason = self.d._parse_addnode('{"corosync_conf":"x"}')
        self.assertIsNone(conf)
        self.assertIsNone(authkey)
        self.assertEqual(reason, "pvesh returned an unusable authkey")


class OverlayChangedTests(MessageGuardBase):
    """_overlay_changed: write_wg_conf then _apply_wg_conf_logged("reload"),
    exactly those two calls, in that order, with the daemon's own wg_conf."""

    def test_the_two_calls_in_order(self):
        calls = []
        with mock.patch.object(joind, "write_wg_conf",
                               lambda *a: calls.append(("write",) + a)), \
             mock.patch.object(joind, "_apply_wg_conf_logged",
                               lambda *a: calls.append(("apply",) + a)):
            self.d._overlay_changed()
        self.assertEqual(calls, [("write", self.st, self.wg_conf),
                                 ("apply", "reload")])


class DecideTests(MessageGuardBase):
    """_decide: resolve a pending request (allow/deny) or drop a stale one."""

    def waiting_conn(self):
        conn = joind._Conn()
        conn.decision = None
        conn.event = asyncio.Event()
        self.d.waiting["rid1"] = conn
        return conn

    async def test_approve_resolves_allow(self):
        conn = self.waiting_conn()
        frames = self.frames_via()
        ok = await self.d._decide(conn, {"request_id": "rid1"}, "approve",
                                  FakeWriter())
        self.assertTrue(ok)
        self.assertEqual(conn.decision, "allow")
        self.assertTrue(conn.event.is_set())
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"decision": "allow", "request_id": "rid1",
                            "t": "resolved"})])

    async def test_deny_sets_deny(self):
        conn = self.waiting_conn()
        frames = self.frames_via()
        ok = await self.d._decide(conn, {"request_id": "rid1"}, "deny",
                                  FakeWriter())
        self.assertTrue(ok)
        self.assertEqual(conn.decision, "deny")
        self.assertEqual(json.loads(frames[0][1])["decision"], "deny")

    async def test_unknown_request_id_stale_and_take_pending(self):
        conn = joind._Conn()
        conn.decision = None
        conn.event = asyncio.Event()
        frames = self.frames_via()
        with mock.patch.object(self.st, "take_pending",
                               wraps=self.st.take_pending) as tp:
            ok = await self.d._decide(conn, {"request_id": "zzz"}, "approve",
                                      FakeWriter())
        self.assertTrue(ok)
        self.assertIsNone(conn.decision)
        self.assertFalse(conn.event.is_set())
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"request_id": "zzz", "t": "stale"})])
        tp.assert_called_once_with("zzz")


class AdoptTests(MessageGuardBase):
    """_adopt: refuse an unsigned change; accept a signed one and rewrite wg0."""

    async def test_refused_without_signature(self):
        frames = self.frames_via()
        ok = await self.d._adopt(joind._Conn(),
                                 {"signed": {"list": [], "signer": "AA=="}},
                                 FakeWriter())
        self.assertFalse(ok)
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"reason": "'signature'", "t": "refused"})])

    async def test_accept_signed_change(self):
        signed = joinproto.sign_membership(self.st.membership,
                                           self.st.identity)
        overlay = mock.Mock()
        frames = self.frames_via()
        with mock.patch.object(self.d, "_overlay_changed", overlay):
            ok = await self.d._adopt(joind._Conn(), {"signed": signed},
                                     FakeWriter())
        self.assertTrue(ok)
        overlay.assert_called_once_with()
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"t": "membership_ok",
                            "members": len(signed["list"])})])


class SetEndpointsTests(MessageGuardBase):
    """_set_endpoints: unknown member refused; known member recorded,
    persisted, answered with endpoints_ok and broadcast."""

    async def test_unknown_member_no_frame(self):
        frames = self.frames_via()
        ok = await self.d._set_endpoints(
            joind._Conn(), {"node": "ghost", "endpoints": ["10.0.0.9:6000"]},
            FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(frames, [])

    async def _record(self, obj):
        frames = self.frames_via()
        ok = await self.d._set_endpoints(joind._Conn(), obj, FakeWriter())
        return ok, frames

    async def test_known_member_endpoints_verbatim_and_fallback(self):
        ok, frames = await self._record(
            {"node": "node-a", "endpoints": ["10.1.2.3:6000"]})
        self.assertTrue(ok)
        m = self.st.find_member("node-a")
        self.assertEqual(m["endpoints"], ["10.1.2.3:6000"])
        # the wg_endpoint follows the first advertised host on WG port
        self.assertEqual(m["wg_endpoint"], "10.1.2.3:51820")
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON, {"t": "endpoints_ok"})])
        self.d._broadcast.assert_awaited_once()

    async def test_explicit_wg_endpoint_wins(self):
        ok, _ = await self._record(
            {"node": "node-a", "endpoints": ["10.1.2.3:6000"],
             "wg_endpoint": "203.0.113.7:51821"})
        self.assertTrue(ok)
        self.assertEqual(self.st.find_member("node-a")["wg_endpoint"],
                         "203.0.113.7:51821")

    async def test_saved_to_disk(self):
        await self._record({"node": "node-a",
                            "endpoints": ["10.1.2.3:6000"]})
        fresh = node_state.NodeState(self.base)
        self.assertTrue(fresh.load())
        m = fresh.find_member("node-a")
        self.assertEqual(m["endpoints"], ["10.1.2.3:6000"])
        self.assertEqual(m["wg_endpoint"], "10.1.2.3:51820")


class JsonMessageTests(MessageGuardBase):
    """_json_message: bad frames refused; every t dispatched once."""

    async def test_not_json(self):
        self.assertFalse(await self.d._json_message(
            joind._Conn(), b"nope", FakeWriter(), None))

    async def test_json_but_not_an_object(self):
        self.assertFalse(await self.d._json_message(
            joind._Conn(), b"[1,2]", FakeWriter(), None))

    async def test_unknown_message_type(self):
        self.assertFalse(await self.d._json_message(
            joind._Conn(), b'{"t":"bogus"}', FakeWriter(), None))

    async def test_dispatch_table(self):
        conn = joind._Conn()
        writer = FakeWriter()
        reader = object()
        table = {
            "challenge": ("_send_challenge", (conn, writer)),
            "answer": ("_check_answer", (conn, mock.ANY, writer)),
            "approve": ("_decide", (conn, mock.ANY, "approve", writer)),
            "deny": ("_decide", (conn, mock.ANY, "deny", writer)),
            "membership": ("_adopt", (conn, mock.ANY, writer)),
            "endpoints": ("_set_endpoints", (conn, mock.ANY, writer)),
            joinproto.CORE_REQ_T: ("_core_request",
                                   (conn, mock.ANY, writer, reader)),
            joinproto.CORE_DONE_T: ("_core_confirm",
                                    (conn, mock.ANY, writer)),
            joinproto.CORE_ABORT_T: ("_core_confirm",
                                     (conn, mock.ANY, writer)),
        }
        for t, (method, args) in table.items():
            with self.subTest(t=t):
                stub = mock.AsyncMock(return_value=True)
                with mock.patch.object(self.d, method, stub):
                    ok = await self.d._json_message(
                        conn, json.dumps({"t": t}).encode(), writer, reader)
                self.assertTrue(ok)
                stub.assert_called_once_with(*args)


if __name__ == "__main__":
    unittest.main()
