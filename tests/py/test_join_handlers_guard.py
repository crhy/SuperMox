#!/usr/bin/env python3
"""Per-function guards for the never-tested JoinDaemon message handlers of
src/supermox/joind.py: _bytes_message, _join_req, _invite_req, _approve,
_wait_core_confirmation, _core_confirm, _refuse_core, _core_check,
_measure_rtt, _send_membership.

A word-boundary grep over tests/ finds ZERO references to these nine names
(each 0; _core_confirm only ever reaches the suite through _json_message's
dispatch table, never its contract). tests/py/test_joind.py drives the whole
daemon over real localhost sockets but never calls these handlers directly, so
a wrong key or frame shape inside one of them hides behind the round trip.

The JoinDaemon is built exactly as tests/py/test_joind.py does (a real
node_state.NodeState in a tempdir with a 12-word phrase), never via d.start():
a fake conn namespace plus a patched joind.write_frame recorder captures every
(kind, payload); the monotonic clock, core_confirm_timeout, rtt_samples and
rtt_max_ms are injected; state mutators are spied. localhost only, no real
network, no corosync binary, no wg0 write. The sealed primitives (f516), the
state mutators (f519), joinproto._canonical/_b64s, the sync HttpApi (f565) and
the join CLI helpers are NOT re-tested here.
"""

import asyncio
import base64
import json
import os
import shutil
import statistics
import tempfile
import unittest
from unittest import mock

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import identity as identity_mod
from supermox import invite as invite_mod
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
    """Writer that only answers get_extra_info("peername")."""

    def __init__(self, peer=None):
        self._peer = peer

    def get_extra_info(self, key):
        return self._peer if key == "peername" else None


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode()


class HandlerBase(unittest.IsolatedAsyncioTestCase):
    """Recipe state + daemon (never started): scratch wg0.conf, stubbed
    broadcast and overlay so no filesystem or network is touched."""

    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="supermox-join-handler-")
        self.wg_conf = os.path.join(self.base, "wg0.conf")
        self.st = node_state.NodeState(self.base)
        self.st.create_cluster(PHRASE, "node-a", ["10.0.0.1:6000"],
                               "amd64", ["kvm"])
        self.d = joind.JoinDaemon(self.st, "127.0.0.1", 0,
                                  wg_conf=self.wg_conf)
        self.d._broadcast = mock.AsyncMock()
        self.d._overlay_changed = mock.Mock()

    def tearDown(self):
        shutil.rmtree(self.base, ignore_errors=True)

    def frames_via(self):
        """Patch joind.write_frame to a recorder; return the frame list."""
        frames = []
        p = mock.patch.object(joind, "write_frame", recorder(frames))
        p.start()
        self.addCleanup(p.stop)
        return frames

    def joiner(self):
        """A fresh joining node's identity (wg_pub/ed_pub/ed_priv/wg_priv)."""
        return identity_mod.new_identity()

    def conn(self, peer_ip="127.0.0.1"):
        c = joind._Conn()
        c.peer_ip = peer_ip
        return c


# --- _bytes_message dispatch -------------------------------------------

class BytesMessageDispatchTests(HandlerBase):
    async def test_answer_ed_pub_set_routes_to_invite_req(self):
        c = self.conn()
        c.answer_ed_pub = _b64(bytes(32))
        invite = mock.AsyncMock(return_value=True)
        join = mock.AsyncMock(return_value=False)
        with mock.patch.object(self.d, "_invite_req", invite), \
             mock.patch.object(self.d, "_join_req", join):
            ok = await self.d._bytes_message(c, b"blob", FakeWriter())
        self.assertTrue(ok)
        invite.assert_awaited_once_with(c, b"blob", mock.ANY)
        join.assert_not_called()

    async def test_no_answer_routes_to_join_req(self):
        c = self.conn()
        invite = mock.AsyncMock(return_value=True)
        join = mock.AsyncMock(return_value=False)
        with mock.patch.object(self.d, "_invite_req", invite), \
             mock.patch.object(self.d, "_join_req", join):
            ok = await self.d._bytes_message(c, b"blob", FakeWriter())
        self.assertFalse(ok)
        join.assert_awaited_once_with(c, b"blob", mock.ANY)
        invite.assert_not_called()

    async def test_returns_the_handler_bool(self):
        c = self.conn()
        with mock.patch.object(self.d, "_join_req",
                               mock.AsyncMock(return_value=True)):
            self.assertTrue(await self.d._bytes_message(c, b"b", FakeWriter()))


# --- _join_req: phrase path --------------------------------------------

class JoinReqTests(HandlerBase):
    async def test_open_join_req_valueerror_refuses(self):
        c = self.conn()
        frames = self.frames_via()
        with mock.patch.object(self.st, "save_nonces",
                               wraps=self.st.save_nonces) as sn:
            ok = await self.d._join_req(c, b"not-a-valid-blob", FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(len(frames), 1)
        kind, payload = frames[0]
        self.assertEqual(kind, joind.KIND_JSON)
        obj = json.loads(payload)
        self.assertEqual(obj["t"], "refused")
        self.assertIn("reason", obj)
        sn.assert_called_once()
        # a failed attempt was counted against the source IP
        self.assertIn("127.0.0.1", self.d.fail_times)

    async def test_success_adds_member_ack_and_broadcasts(self):
        c = self.conn()
        ident = self.joiner()
        blob = joinproto.make_join_req(self.st.derived, ident, "node-b",
                                       "amd64", ["kvm"])
        frames = self.frames_via()
        ok = await self.d._join_req(c, blob, FakeWriter())
        self.assertTrue(ok)
        # exactly one frame: the KIND_BYTES JOIN_ACK
        self.assertEqual([k for k, _ in frames], [joind.KIND_BYTES])
        self.st.load()
        self.assertEqual(sorted(m["name"] for m in self.st.membership),
                         ["node-a", "node-b"])
        self.d._overlay_changed.assert_called_once()
        self.d._broadcast.assert_awaited_once()

    async def test_existing_member_skips_add_but_still_acks(self):
        c = self.conn()
        ident = self.joiner()
        blob = joinproto.make_join_req(self.st.derived, ident, "node-a",
                                       "amd64", [])
        frames = self.frames_via()
        ok = await self.d._join_req(c, blob, FakeWriter())
        self.assertTrue(ok)
        self.assertEqual([k for k, _ in frames], [joind.KIND_BYTES])
        # node-a already present: no overlay rewrite, membership unchanged
        self.st.load()
        self.assertEqual([m["name"] for m in self.st.membership], ["node-a"])
        self.d._overlay_changed.assert_not_called()
        self.d._broadcast.assert_awaited_once()

    async def test_entry_from_optional_keys_pinned_through_join_req(self):
        c = self.conn()
        ident = self.joiner()
        blob = joinproto.make_join_req(
            self.st.derived, ident, "node-b", "amd64", [],
            wg_endpoint="10.9.9.9:%d" % joind.WG_LISTEN_PORT)
        self.frames_via()
        await self.d._join_req(c, blob, FakeWriter())
        entry = self.st.find_member("node-b")
        self.assertEqual(entry["role"], "core")
        self.assertEqual(entry["endpoints"], [])
        self.assertEqual(entry["overlay_addr"],
                         secret.node_address(self.st.derived, ident["wg_pub"]))
        self.assertEqual(entry["wg_endpoint"],
                         "10.9.9.9:%d" % joind.WG_LISTEN_PORT)
        self.assertNotIn("syncthing_id", entry)

    async def test_entry_from_no_optional_keys_when_absent(self):
        c = self.conn()
        ident = self.joiner()
        blob = joinproto.make_join_req(self.st.derived, ident, "node-b",
                                       "arm64", [])
        self.frames_via()
        await self.d._join_req(c, blob, FakeWriter())
        entry = self.st.find_member("node-b")
        self.assertNotIn("wg_endpoint", entry)
        self.assertNotIn("syncthing_id", entry)
        self.assertEqual(entry["caps"], [])


# --- _invite_req: invite path ------------------------------------------

class InviteReqTests(HandlerBase):
    def _invite_and_blob(self, token=None):
        inv = invite_mod.create(self.st.derived, ["10.0.0.1:6000"],
                                identity_mod.fingerprint(
                                    self.st.identity["ed_pub"]),
                                ttl=900)
        if token is not None:
            inv = dict(inv, token=token)
        joiner = self.joiner()
        blob = joinproto.make_invite_req(self.st.identity["wg_pub"], inv,
                                         joiner, "node-b", "amd64", ["kvm"])
        return inv, joiner, blob

    async def test_ed_pub_mismatch_silent(self):
        _inv, joiner, blob = self._invite_and_blob()
        c = self.conn()
        c.answer_ed_pub = _b64(bytes(31))  # different from joiner ed_pub
        frames = self.frames_via()
        ok = await self.d._invite_req(c, blob, FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(frames, [])
        self.assertNotIn("127.0.0.1", self.d.fail_times)

    async def test_verify_valueerror_refuses(self):
        _inv, joiner, blob = self._invite_and_blob(token=b"\x00" * 16)
        msg = joinproto.open_invite_req(self.st.identity, blob)
        c = self.conn()
        c.answer_ed_pub = msg["ed_pub"]
        frames = self.frames_via()
        with mock.patch.object(self.st, "save_nonces"):
            ok = await self.d._invite_req(c, blob, FakeWriter())
        self.assertFalse(ok)
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"t": "refused", "reason": "bad token"})])
        self.assertIn("127.0.0.1", self.d.fail_times)

    async def test_approve_denies(self):
        _inv, joiner, blob = self._invite_and_blob()
        msg = joinproto.open_invite_req(self.st.identity, blob)
        c = self.conn()
        c.answer_ed_pub = msg["ed_pub"]
        frames = self.frames_via()
        with mock.patch.object(self.d, "_approve",
                               mock.AsyncMock(return_value=False)):
            ok = await self.d._invite_req(c, blob, FakeWriter())
        self.assertFalse(ok)
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON, {"t": "deny"})])

    async def test_success_keys_then_ack_and_used(self):
        inv, joiner, blob = self._invite_and_blob()
        msg = joinproto.open_invite_req(self.st.identity, blob)
        c = self.conn()
        c.answer_ed_pub = msg["ed_pub"]
        self.d.auto_approve = True
        frames = self.frames_via()
        ok = await self.d._invite_req(c, blob, FakeWriter())
        self.assertTrue(ok)
        self.assertEqual([k for k, _ in frames],
                         [joind.KIND_BYTES, joind.KIND_BYTES])
        # the invite is now marked used and the member added
        self.assertIn(_b64(inv["invite_id"]), self.st.used_invite_ids())
        self.st.load()
        self.assertEqual(sorted(m["name"] for m in self.st.membership),
                         ["node-a", "node-b"])
        self.d._broadcast.assert_awaited_once()


# --- _approve: human decision ------------------------------------------

class ApproveTests(HandlerBase):
    def _msg(self):
        joiner = self.joiner()
        return {"name": "node-b", "arch": "amd64", "caps": ["kvm"],
                "wg_pub": _b64(joiner["wg_pub"]),
                "ed_pub": _b64(joiner["ed_pub"])}

    async def test_auto_approve_immediate(self):
        self.d.auto_approve = True
        c = self.conn()
        frames = self.frames_via()
        ok = await self.d._approve(c, b"\x01" * 16, self._msg(), FakeWriter())
        self.assertTrue(ok)
        self.assertEqual(frames, [])
        self.assertEqual(self.st.pending, {})

    async def test_pending_record_and_conn_fields(self):
        c = self.conn()
        msg = self._msg()
        frames = self.frames_via()
        task = asyncio.ensure_future(
            self.d._approve(c, b"\x02" * 16, msg, FakeWriter()))
        while c.event is None:
            await asyncio.sleep(0.01)
        c.decision = "allow"
        c.event.set()
        ok = await task
        self.assertTrue(ok)
        rid = c.pending_id
        self.assertEqual(c.name, "node-b")
        self.assertEqual(c.arch, "amd64")
        self.assertEqual(c.caps, ["kvm"])
        self.assertEqual(c.fingerprint,
                         _b64(identity_mod.fingerprint(
                             base64.b64decode(msg["ed_pub"]))))
        self.assertIn(rid, self.st.pending)
        rec = self.st.pending[rid]
        self.assertEqual(set(rec), {"name", "arch", "caps", "invite_id",
                                    "wg_pub", "ed_pub", "fingerprint", "time"})
        self.assertEqual(rec["invite_id"], _b64(b"\x02" * 16))
        # first frame: the pending notice
        first = json.loads(frames[0][1])
        self.assertEqual(frames[0][0], joind.KIND_JSON)
        self.assertEqual(first, {"t": "pending", "request_id": rid,
                                 "name": "node-b", "arch": "amd64"})

    async def test_waiting_map_holds_conn(self):
        c = self.conn()
        self.frames_via()
        task = asyncio.ensure_future(
            self.d._approve(c, b"\x03" * 16, self._msg(), FakeWriter()))
        while c.event is None:
            await asyncio.sleep(0.01)
        self.assertIs(self.d.waiting[c.pending_id], c)
        c.decision = "allow"
        c.event.set()
        await task

    async def test_timeout_expires(self):
        c = self.conn()
        frames = self.frames_via()
        with mock.patch.object(self.st, "take_pending",
                               wraps=self.st.take_pending) as tp, \
             mock.patch.object(joind, "APPROVAL_TIMEOUT", 0.0):
            ok = await self.d._approve(c, b"\x04" * 16, self._msg(),
                                       FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(len(frames), 1)
        rid = json.loads(frames[0][1])["request_id"]
        tp.assert_called_once_with(rid)
        self.assertNotIn(rid, self.d.waiting)

    async def test_decision_deny_returns_false(self):
        c = self.conn()
        self.frames_via()
        task = asyncio.ensure_future(
            self.d._approve(c, b"\x05" * 16, self._msg(), FakeWriter()))
        while c.event is None:
            await asyncio.sleep(0.01)
        c.decision = "deny"
        c.event.set()
        self.assertFalse(await task)


# --- _wait_core_confirmation -------------------------------------------

class WaitCoreConfirmationTests(HandlerBase):
    async def test_returns_report_when_set(self):
        self.d.clock = lambda: 0.0
        self.d.core_confirm_timeout = 100.0
        task = asyncio.ensure_future(self.d._wait_core_confirmation("node-x"))
        while "node-x" not in self.d.core_pending:
            await asyncio.sleep(0.01)
        self.d.core_pending["node-x"]["result"] = joinproto.CORE_DONE_T
        got = await asyncio.wait_for(task, 2.0)
        self.assertEqual(got, joinproto.CORE_DONE_T)
        self.assertEqual(self.d.core_pending, {})

    async def test_injected_timeout_returns_none(self):
        ticks = iter([0.0, 1000.0])
        self.d.clock = lambda: next(ticks)
        self.d.core_confirm_timeout = 1.0
        got = await asyncio.wait_for(
            self.d._wait_core_confirmation("node-x"), 2.0)
        self.assertIsNone(got)
        self.assertEqual(self.d.core_pending, {})

    async def test_core_pending_always_popped(self):
        self.d.core_confirm_timeout = 0.0
        self.d.clock = lambda: 0.0
        await self.d._wait_core_confirmation("node-y")
        self.assertNotIn("node-y", self.d.core_pending)


# --- _core_confirm + _refuse_core --------------------------------------

class CoreConfirmTests(HandlerBase):
    async def test_open_valueerror_refuses_and_saves_nonces(self):
        frames = self.frames_via()
        with mock.patch.object(self.st, "save_nonces",
                               wraps=self.st.save_nonces) as sn:
            ok = await self.d._core_confirm(
                self.conn(), {"t": joinproto.CORE_DONE_T}, FakeWriter())
        self.assertFalse(ok)
        sn.assert_called_once()
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"t": "core_refused",
                            "reason": "not a core_done or core_abort"})])

    async def test_no_pending_rec_refuses(self):
        frame = joinproto.make_core_confirm(joinproto.CORE_DONE_T, "node-a",
                                            self.st.identity)
        frames = self.frames_via()
        ok = await self.d._core_confirm(self.conn(), frame, FakeWriter())
        self.assertFalse(ok)
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"t": "core_refused",
                            "reason": "no core join from node-a is waiting "
                                      "for confirmation"})])

    async def test_success_sets_result_and_acks(self):
        frame = joinproto.make_core_confirm(joinproto.CORE_DONE_T, "node-a",
                                            self.st.identity)
        rec = {"result": None}
        self.d.core_pending["node-a"] = rec
        frames = self.frames_via()
        ok = await self.d._core_confirm(self.conn(), frame, FakeWriter())
        self.assertTrue(ok)
        self.assertEqual(rec["result"], joinproto.CORE_DONE_T)
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"t": "core_confirm_ok",
                            "report": joinproto.CORE_DONE_T})])

    async def test_refuse_core_exact_frame(self):
        frames = self.frames_via()
        await self.d._refuse_core(FakeWriter(), "boom")
        self.assertEqual([(k, json.loads(p)) for k, p in frames],
                         [(joind.KIND_JSON,
                           {"t": "core_refused", "reason": "boom"})])


# --- _core_check gates --------------------------------------------------

class CoreCheckTests(HandlerBase):
    def _entry(self, **kw):
        e = {"name": "node-b"}
        e.update(kw)
        return e

    async def test_not_a_member(self):
        self.st.membership = []
        ok, reason = await self.d._core_check(self.conn(), self._entry(),
                                              object(), FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(reason, "this node is not a member of a cluster")

    async def test_wrong_overlay_addr(self):
        c = self.conn(peer_ip="127.0.0.1")
        ok, reason = await self.d._core_check(
            c, self._entry(overlay_addr="10.0.0.9"), object(), FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(
            reason, "request arrived from 127.0.0.1, not from 10.0.0.9 "
                    "recorded for node-b")

    async def test_no_recorded_overlay_says_nothing(self):
        c = self.conn(peer_ip="127.0.0.1")
        ok, reason = await self.d._core_check(c, self._entry(), object(),
                                              FakeWriter())
        self.assertFalse(ok)
        self.assertIn("not from nothing recorded for node-b", reason)

    async def test_no_corosync_cluster(self):
        c = self.conn(peer_ip="127.0.0.1")
        self.d.run = lambda argv: (1, "  boom out  ")
        ok, reason = await self.d._core_check(
            c, self._entry(overlay_addr="127.0.0.1"), object(), FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(
            reason, "this node has no corosync cluster yet "
                    "(supermox-join cluster-init has not run): boom out")

    async def test_no_corosync_empty_output(self):
        c = self.conn(peer_ip="127.0.0.1")
        self.d.run = lambda argv: (1, "")
        ok, reason = await self.d._core_check(
            c, self._entry(overlay_addr="127.0.0.1"), object(), FakeWriter())
        self.assertFalse(ok)
        self.assertTrue(reason.endswith("no output"))

    async def test_rtt_measurement_failed(self):
        c = self.conn(peer_ip="127.0.0.1")
        self.d.run = lambda argv: (0, "Quorum OK")
        with mock.patch.object(self.d, "_measure_rtt",
                               mock.AsyncMock(return_value=None)):
            ok, reason = await self.d._core_check(
                c, self._entry(overlay_addr="127.0.0.1"), object(),
                FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(reason, "rtt measurement failed")

    async def test_rtt_too_high(self):
        c = self.conn(peer_ip="127.0.0.1")
        self.d.run = lambda argv: (0, "Quorum OK")
        self.d.rtt_max_ms = 5.0
        with mock.patch.object(self.d, "_measure_rtt",
                               mock.AsyncMock(return_value=5.0)):
            ok, reason = await self.d._core_check(
                c, self._entry(overlay_addr="127.0.0.1"), object(),
                FakeWriter())
        self.assertFalse(ok)
        self.assertEqual(reason, "rtt 5.00 ms")

    async def test_all_gates_pass(self):
        c = self.conn(peer_ip="127.0.0.1")
        self.d.run = lambda argv: (0, "Quorum OK")
        with mock.patch.object(self.d, "_measure_rtt",
                               mock.AsyncMock(return_value=1.0)):
            ok, reason = await self.d._core_check(
                c, self._entry(overlay_addr="127.0.0.1"), object(),
                FakeWriter())
        self.assertTrue(ok)
        self.assertEqual(reason, "")


# --- _measure_rtt -------------------------------------------------------

class MeasureRttTests(HandlerBase):
    async def test_median_of_injected_deltas(self):
        self.d.rtt_samples = 5
        frames = []
        t = [0.0]

        def clock():
            v = t[0]
            t[0] += 0.001
            return v

        self.d.clock = clock
        sent = []
        idx = iter(range(5))

        async def rf(writer, kind, payload):
            sent.append((kind, json.loads(payload)))

        async def reader_frame(reader):
            return (joind.KIND_JSON,
                    joind.canonical_json({"t": "echo", "n": next(idx)}))

        with mock.patch.object(joind, "write_frame", rf), \
             mock.patch.object(joind, "read_frame", reader_frame):
            ms = await self.d._measure_rtt(object(), FakeWriter())
        self.assertEqual(ms, statistics.median([1.0] * 5))
        self.assertEqual([(k, o["n"]) for k, o in sent],
                         [(joind.KIND_JSON, i) for i in range(5)])

    async def test_returns_none_on_bad_echo(self):
        async def reader_frame(reader):
            return (joind.KIND_JSON, joind.canonical_json({"t": "nope"}))

        with mock.patch.object(joind, "write_frame", recorder([])), \
             mock.patch.object(joind, "read_frame", reader_frame):
            ms = await self.d._measure_rtt(object(), FakeWriter())
        self.assertIsNone(ms)

    async def test_returns_none_on_wrong_index(self):
        async def reader_frame(reader):
            return (joind.KIND_JSON,
                    joind.canonical_json({"t": "echo", "n": 999}))

        with mock.patch.object(joind, "write_frame", recorder([])), \
             mock.patch.object(joind, "read_frame", reader_frame):
            ms = await self.d._measure_rtt(object(), FakeWriter())
        self.assertIsNone(ms)


# --- _send_membership --------------------------------------------------

class SendMembershipTests(HandlerBase):
    async def test_oserror_swallowed_returns_none(self):
        with mock.patch.object(joind.asyncio, "open_connection",
                               side_effect=OSError("no route")):
            with self.assertLogs(joind.log, "WARNING") as logs:
                got = await self.d._send_membership("127.0.0.1:1", {"x": 1})
        self.assertIsNone(got)
        self.assertTrue(any("broadcast to 127.0.0.1:1 failed" in m
                            for m in logs.output))

    async def test_membership_frame_shape_then_close(self):
        frames = []
        closed = []

        class FakeRW:
            def close(self):
                closed.append(True)

        writer = FakeRW()

        async def open_connection(host, port):
            return object(), writer

        async def reader_frame(reader):
            return (joind.KIND_JSON, joind.canonical_json(
                {"t": "membership_ok"}))

        async def rf(w, kind, payload):
            frames.append((kind, json.loads(payload)))

        with mock.patch.object(joind.asyncio, "open_connection",
                               open_connection), \
             mock.patch.object(joind, "write_frame", rf), \
             mock.patch.object(joind, "read_frame", reader_frame):
            await self.d._send_membership("127.0.0.1:1234", {"sig": "abc"})
        self.assertEqual([(k, o) for k, o in frames],
                         [(joind.KIND_JSON,
                           {"t": "membership", "signed": {"sig": "abc"}})])
        self.assertEqual(closed, [True])


if __name__ == "__main__":
    unittest.main()
