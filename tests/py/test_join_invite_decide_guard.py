#!/usr/bin/env python3
"""Guards for the never-directly-tested invite and approve/deny commands of
bin/supermox-join (cmd_invite, cmd_decide).

A word-boundary grep of tests/py at this tip finds ZERO references to the
functions cmd_invite and cmd_decide, and the subcommands `invite`, `approve`
and `deny` are never driven through cli.main by the existing tests (the only
occurrences are supermox.invite unit tests and test_manager_cluster building
command *strings*). So the CLI behaviour of these two commands was unpinned.

This test drives cli.main(argv) for invite/approve/deny offline, reusing the
same SourceFileLoader that loads the suffix-less script and the documented
SUPERMOX_ETC base-directory override (pointed at a temp dir; env restored in
cleanup). No sockets, no root, no corosync, no systemd, no daemon: cmd_decide
reaches the join daemon only through joind.send_command, which is patched to
record its payload, and through cli._run, patched to hand back a canned reply.

f591: the sibling commands create/conf/join/core/pending/members are already
driven by test_join_cli.py and are NOT re-guarded here.
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))
from supermox import invite as invite_mod  # noqa: E402
from supermox import state as node_state  # noqa: E402

# The measured BIP39 test mnemonic: a VALID 12-word phrase ("correct horse
# battery staple" raises ValueError - not 12 words / not in the word list /
# bad checksum), so create_cluster accepts it offline.
PHRASE = "abandon " * 11 + "about"


def _load_cli():
    """Load the suffix-less bin/supermox-join as a module, like test_join_cli.

    The `if __name__ == "__main__"` guard keeps main() from running at load
    time, so importing the script is safe.
    """
    name = "supermox_join_cli_guard"
    path = str(ROOT / "bin" / "supermox-join")
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


cli = _load_cli()


class InviteDecideGuardTest(unittest.TestCase):
    """`supermox-join invite` (cmd_invite) and `approve`/`deny` (cmd_decide)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.etc = os.path.join(self.tmp.name, "etc", "supermox")
        saved = dict(os.environ)
        self.addCleanup(self._restore_env, saved)
        os.environ["SUPERMOX_ETC"] = self.etc
        # cmd_decide reaches the daemon through joind.send_command (a real
        # coroutine that would open a socket) and cli._run (asyncio.run of
        # that coroutine). Both are replaced per-test and restored in cleanup
        # so no socket is ever opened and no asyncio loop is ever run.
        self._real_send_command = cli.joind.send_command
        self._real_run = cli._run
        self.addCleanup(self._restore_daemon_calls)

    def _restore_env(self, saved):
        if "SUPERMOX_ETC" in saved:
            os.environ["SUPERMOX_ETC"] = saved["SUPERMOX_ETC"]
        else:
            os.environ.pop("SUPERMOX_ETC", None)

    def _restore_daemon_calls(self):
        cli.joind.send_command = self._real_send_command
        cli._run = self._real_run

    def _run_cli(self, *argv):
        buf = io.StringIO()
        err = io.StringIO()
        with contextlib.redirect_stdout(buf), contextlib.redirect_stderr(err):
            rc = cli.main(list(argv))
        return rc, buf.getvalue(), err.getvalue()

    def _make_cluster(self):
        """A real one-node cluster on disk (BIP39 test mnemonic), offline."""
        st = node_state.NodeState()
        st.create_cluster(PHRASE, "node-a", [], "amd64", ["kvm"])
        return st

    # --- cmd_invite ---------------------------------------------------

    def test_invite_without_a_cluster_reports_and_fails(self):
        rc, out, err = self._run_cli("invite")
        self.assertEqual(rc, 1)
        self.assertEqual(out, "")
        self.assertEqual(
            err, "no cluster here: run supermox-join create first\n")

    def test_invite_prints_uri_then_qr_and_persists_the_invite(self):
        self._make_cluster()
        before = int(time.time())
        rc, out, err = self._run_cli("invite")
        self.assertEqual(rc, 0, err)
        lines = out.splitlines()
        # Line 1 is the join URI.
        self.assertTrue(lines[0].startswith("supermox://join?v=1&c="), lines[0])
        parsed = invite_mod.parse_uri(lines[0])
        # The URI carries the documented fields (no endpoints: none given).
        self.assertEqual(parsed["endpoints"], [])
        self.assertNotEqual(parsed["cluster_id"], b"")
        self.assertNotEqual(parsed["invite_id"], b"")
        self.assertNotEqual(parsed["token"], b"")
        self.assertNotEqual(parsed["signer_fingerprint"], b"")
        # No derived 32-byte key material appears anywhere in the URI.
        st = node_state.NodeState()
        st.load()
        for key in (st.derived["join_key"], st.derived["invite_key"],
                    st.derived["wg_psk"]):
            self.assertNotIn(invite_mod._b32(key), lines[0])
            self.assertNotIn(key.hex(), lines[0])
        # After line 1 comes the QR ASCII block (not just the URI).
        qr = "\n".join(lines[1:])
        self.assertTrue(any(c in qr for c in "\u2580\u2584\u2588"),
                        "no QR ASCII block after the URI line")
        # The invite is saved: a FRESH NodeState().load() shows exactly one
        # entry in open_invites, keyed by the base64 invite-id.
        fresh = node_state.NodeState()
        self.assertTrue(fresh.load())
        self.assertEqual(list(fresh.open_invites.keys()),
                         [node_state._b64(parsed["invite_id"])])

    def test_invite_ttl_sets_the_expiry_within_the_measured_window(self):
        self._make_cluster()
        before = int(time.time())
        rc, out, _ = self._run_cli("invite", "--ttl", "120")
        self.assertEqual(rc, 0)
        expiry = invite_mod.parse_uri(out.splitlines()[0])["expiry"]
        self.assertGreaterEqual(expiry, before + 110)
        self.assertLessEqual(expiry, int(time.time()) + 130)

    # --- cmd_decide ---------------------------------------------------

    def test_approve_unknown_id_reports_and_fails(self):
        self._make_cluster()
        rc, out, err = self._run_cli("approve", "deadbeef==")
        self.assertEqual(rc, 1)
        self.assertEqual(out, "")
        self.assertEqual(err, "deadbeef== is not a pending request\n")

    def test_deny_unknown_id_reports_and_fails(self):
        self._make_cluster()
        rc, out, err = self._run_cli("deny", "deadbeef==")
        self.assertEqual(rc, 1)
        self.assertEqual(out, "")
        self.assertEqual(err, "deadbeef== is not a pending request\n")

    def _add_pending(self):
        st = node_state.NodeState()
        st.load()
        return st.add_pending({"name": "node-b", "arch": "amd64",
                               "caps": ["kvm"], "invite_id": "i",
                               "time": int(time.time())})

    def _capture_daemon(self, reply):
        """Patch send_command to record (endpoint, payload) and _run to reply.

        Returns the list the sends are recorded into.
        """
        sends = []

        def fake_send(endpoint, obj):
            sends.append((endpoint, obj))
            return "SENTINEL"

        cli.joind.send_command = fake_send
        cli._run = lambda coro: reply
        return sends

    def test_approve_sends_the_decide_payload_and_reports_success(self):
        self._make_cluster()
        rid = self._add_pending()
        sends = self._capture_daemon({"t": "resolved"})
        rc, out, err = self._run_cli("approve", rid, "--endpoint", "10.9.9.9")
        self.assertEqual(rc, 0, err)
        self.assertEqual(out, "approve %s\n" % rid)
        self.assertEqual(sends,
                         [("10.9.9.9", {"t": "approve", "request_id": rid})])

    def test_deny_sends_the_decide_payload_and_reports_success(self):
        self._make_cluster()
        rid = self._add_pending()
        sends = self._capture_daemon({"t": "resolved"})
        rc, out, err = self._run_cli("deny", rid, "--endpoint", "10.9.9.9")
        self.assertEqual(rc, 0, err)
        self.assertEqual(out, "deny %s\n" % rid)
        self.assertEqual(sends,
                         [("10.9.9.9", {"t": "deny", "request_id": rid})])

    def test_decide_reports_when_the_daemon_did_not_resolve(self):
        self._make_cluster()
        rid = self._add_pending()
        self._capture_daemon({"t": "error", "why": "gone"})
        rc, out, err = self._run_cli("approve", rid, "--endpoint", "10.9.9.9")
        self.assertEqual(rc, 1)
        self.assertEqual(out, "")
        self.assertEqual(
            err, "daemon did not resolve %s: error\n" % rid)

    def test_decide_endpoint_defaults_to_localhost(self):
        self._make_cluster()
        rid = self._add_pending()
        sends = self._capture_daemon({"t": "resolved"})
        rc, out, _ = self._run_cli("approve", rid)
        self.assertEqual(rc, 0)
        self.assertEqual(sends,
                         [("127.0.0.1", {"t": "approve", "request_id": rid})])


if __name__ == "__main__":
    unittest.main()
