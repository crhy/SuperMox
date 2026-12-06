#!/usr/bin/env python3
"""Offline run-injection guard for the config/quorum helpers of
supermox.corosync_cluster (f512).

Four module-level functions had ZERO word-boundary refs in tests/py before this
file: ensure_authkey, write_host_conf, daemon_running and wait_for_quorum. The
live corosync half of the module is excerpted by tests/test-init-corosync.sh and
tests/py/test_corosync_cluster.py drives them through init_cluster, but never
directly, so their own contracts (exact argv, the 0400 key, the atomic rename,
the reject unlink, the quorum timeout tuple) were unpinned.

Every helper takes an injected ``run(argv) -> (rc, stdout)`` callable, so no
corosync binary and no live VM are needed: pass a fake run and record the argv
it was handed. The absolute paths are module constants, repointed at a temporary
directory with patch.object so nothing is ever written to /etc/corosync. The
pure text layer (render_conf/quorate/count_nodes/...) is already guarded
elsewhere and stays out of this file.
"""
import os
import stat
import sys
import tempfile
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox import corosync_cluster as cc


class RecordingRun:
    """A fake runner: records every argv and answers from a per-command script."""

    def __init__(self, *, keygen_creates=True, corosync_t=(0, "syntax ok\n"),
                 quorum=(0, "Quorate:          Yes\n"), pgrep=(0, "4242\n")):
        self.calls = []
        self.keygen_creates = keygen_creates
        self.corosync_t = corosync_t
        self.quorum = quorum
        self.pgrep = pgrep

    def __call__(self, argv):
        self.calls.append(list(argv))
        name = argv[0]
        if name == "corosync-keygen":
            # corosync-keygen -l writes the shared key; a "produced nothing"
            # run simply leaves it absent.
            if self.keygen_creates:
                with open(cc.AUTHKEY, "wb") as fh:
                    fh.write(b"\x00" * 128)
            return 0, ""
        if name == "corosync":
            return self.corosync_t
        if name == "corosync-quorumtool":
            return self.quorum
        if name == "pgrep":
            return self.pgrep
        return 0, ""


class Paths:
    """A temporary directory repointing one module constant at a path inside it."""

    def __init__(self, test, name):
        self.dir = tempfile.TemporaryDirectory()
        test.addCleanup(self.dir.cleanup)
        self.path = os.path.join(self.dir.name, "corosync.conf")
        if name == "COROSYNC_CONF":
            self.path = os.path.join(self.dir.name, "corosync.conf")
        else:  # AUTHKEY
            self.path = os.path.join(self.dir.name, "authkey")
        patcher = mock.patch.object(cc, name, self.path)
        patcher.start()
        test.addCleanup(patcher.stop)


class EnsureAuthkeyTests(unittest.TestCase):
    """ensure_authkey(run): the shared key corosync refuses to start without."""

    def setUp(self):
        self.paths = Paths(self, "AUTHKEY")

    def test_existing_key_returns_without_calling_run(self):
        with open(cc.AUTHKEY, "wb") as fh:
            fh.write(b"already-there")
        run = RecordingRun()
        cc.ensure_authkey(run)
        self.assertEqual(run.calls, [], "an existing key must not re-keygen")

    def test_missing_key_is_keygen_ed_at_the_measured_argv_then_chmodded(self):
        self.assertFalse(os.path.exists(cc.AUTHKEY))
        run = RecordingRun(keygen_creates=True)
        cc.ensure_authkey(run)
        self.assertEqual(run.calls, [["corosync-keygen", "-l"]])
        self.assertTrue(os.path.exists(cc.AUTHKEY))
        mode = stat.S_IMODE(os.stat(cc.AUTHKEY).st_mode)
        self.assertEqual(mode, 0o400)

    def test_keygen_that_produces_nothing_is_an_error(self):
        run = RecordingRun(keygen_creates=False)
        with self.assertRaises(cc.CorosyncError) as ctx:
            cc.ensure_authkey(run)
        self.assertIn("corosync-keygen produced no", str(ctx.exception))
        self.assertEqual(run.calls, [["corosync-keygen", "-l"]])
        self.assertFalse(os.path.exists(cc.AUTHKEY))


class WriteHostConfTests(unittest.TestCase):
    """write_host_conf(text, run): atomically install a config corosync accepts."""

    def setUp(self):
        self.paths = Paths(self, "COROSYNC_CONF")
        self.new = cc.COROSYNC_CONF + ".new"

    def test_valid_config_is_validated_then_installed(self):
        text = "totem {\n    config_version: 3\n}\n"
        run = RecordingRun(corosync_t=(0, "syntax ok\n"))
        cc.write_host_conf(text, run)
        self.assertEqual(run.calls, [["corosync", "-t", "-c", self.new]])
        self.assertTrue(os.path.exists(cc.COROSYNC_CONF))
        self.assertFalse(os.path.exists(self.new), "the .new is renamed away")
        with open(cc.COROSYNC_CONF) as fh:
            self.assertEqual(fh.read(), text)
        mode = stat.S_IMODE(os.stat(cc.COROSYNC_CONF).st_mode)
        self.assertEqual(mode, 0o640)

    def test_rejected_config_unlinks_the_new_and_raises(self):
        text = "totem {\n    config_version: 3\n}\n"
        run = RecordingRun(corosync_t=(8, "syntax error\n"))
        with self.assertRaises(cc.CorosyncError) as ctx:
            cc.write_host_conf(text, run)
        self.assertEqual(str(ctx.exception),
                         "corosync rejects the config: syntax error")
        self.assertEqual(run.calls, [["corosync", "-t", "-c", self.new]])
        self.assertFalse(os.path.exists(self.new),
                         "the rejected .new must be unlinked, not left behind")
        self.assertFalse(os.path.exists(cc.COROSYNC_CONF),
                         "a rejected config is never installed")


class DaemonRunningTests(unittest.TestCase):
    """daemon_running(run): pgrep -x corosync truth table, for a useful error."""

    def _argv_for(self, run):
        cc.daemon_running(run)
        self.assertEqual(run.calls, [["pgrep", "-x", "corosync"]])

    def test_running_when_rc_zero_and_pid_printed(self):
        run = RecordingRun(pgrep=(0, "4242\n"))
        self._argv_for(run)
        self.assertTrue(cc.daemon_running(run))

    def test_not_running_when_rc_zero_but_empty(self):
        self.assertFalse(cc.daemon_running(lambda argv: (0, "")))
        self.assertFalse(cc.daemon_running(lambda argv: (0, "   \n")))

    def test_not_running_when_rc_nonzero(self):
        self.assertFalse(cc.daemon_running(lambda argv: (1, "4242\n")))


class WaitForQuorumTests(unittest.TestCase):
    """wait_for_quorum(run, timeout): poll for quorate, never restart."""

    def test_quorate_on_the_first_poll_is_quorate(self):
        run = RecordingRun(quorum=(0, "Quorate:          Yes\n"))
        ok, note = cc.wait_for_quorum(run)
        self.assertTrue(ok)
        self.assertEqual(note, "quorate")
        self.assertEqual(run.calls, [["corosync-quorumtool", "-s"]])

    def test_no_quorum_within_the_deadline_reports_the_timeout(self):
        run = RecordingRun(quorum=(0, "Quorate:          No\n"))
        ok, note = cc.wait_for_quorum(run, timeout=0)
        self.assertFalse(ok)
        self.assertEqual((ok, note),
                         (False, "corosync did not reach quorum within 0 s"))


if __name__ == "__main__":
    unittest.main()
