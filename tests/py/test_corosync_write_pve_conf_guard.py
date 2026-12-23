#!/usr/bin/env python3
"""Offline retry-loop guard for supermox.corosync_cluster.write_pve_conf (f588).

A word-boundary grep over tests/py finds no qualified
corosync_cluster.write_pve_conf( call inside an assert: the only occurrences
are mock.patch.object(corosync_cluster, "write_pve_conf", spy) in
test_corosync_cluster.py, which only checks that init_cluster calls it, and
PVE_COROSYNC_CONF is patched there for OTHER code. So the retry loop itself -
success on the first try, exhaustion after ``attempts`` failures, the exact
pmxcfs message - was unpinned. This file pins it offline.

The contract re-read from the source: PVE_COROSYNC_CONF is a module global;
each range(attempts) iteration tries open(path, "w"), writes text, flushes and
returns on success; on OSError it records str(exc), calls time.sleep(1) and
retries - including after the LAST failure, so a fully failing run sleeps
exactly ``attempts`` times - and then raises CorosyncError naming the path and
the last error. Nothing is ever written to /etc/pve: the constant is repointed
at a tempfile.mkdtemp() path per test and the real time.sleep is patched away.
No sudo, no chown, no corosync, no pmxcfs, no systemd, no sockets.
"""
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox import corosync_cluster

TEXT = "haismode: 1\nglobal { worker { expected_votes: 2 } }\nnodelist { }\n"


class FakeRun:
    """write_pve_conf takes a run callable but its body never runs a command."""

    def __init__(self):
        self.calls = []

    def __call__(self, argv):
        self.calls.append(list(argv))
        return (0, "")


class WritePveConfGuard(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix="write-pve-conf-")
        self.conf = os.path.join(self.dir, "corosync.conf")
        self.run = FakeRun()
        self.conf_patch = mock.patch.object(
            corosync_cluster, "PVE_COROSYNC_CONF", self.conf)
        self.conf_patch.start()
        self.sleep_patch = mock.patch.object(corosync_cluster.time, "sleep")
        self.sleeps = self.sleep_patch.start()

    def tearDown(self):
        # patch.object(...).stop() restores the real /etc/pve constant.
        self.conf_patch.stop()
        self.sleep_patch.stop()
        shutil.rmtree(self.dir, ignore_errors=True)

    def test_success_first_try_never_sleeps(self):
        rv = corosync_cluster.write_pve_conf(TEXT, self.run, attempts=6)
        self.assertIsNone(rv)
        with open(self.conf) as handle:
            self.assertEqual(handle.read(), TEXT)
        self.sleeps.assert_not_called()
        self.assertEqual(self.run.calls, [])

    def test_exhaustion_raises_after_every_attempt(self):
        missing = os.path.join(self.dir, "gone", "corosync.conf")
        corosync_cluster.PVE_COROSYNC_CONF = missing
        with self.assertRaises(corosync_cluster.CorosyncError) as caught:
            corosync_cluster.write_pve_conf(TEXT, self.run, attempts=3)
        # Measured: the loop does not skip the final failure's sleep, so a run
        # that fails all 3 attempts sleeps exactly 3 times.
        self.assertEqual(self.sleeps.call_count, 3)
        self.assertEqual(self.sleeps.call_args, mock.call(1))
        msg = str(caught.exception)
        self.assertIn(missing, msg)
        self.assertIn("read-only until the cluster is quorate", msg)
        try:
            open(missing, "w")
        except OSError as exc:
            last = str(exc)
        self.assertIn(last, msg)
        self.assertEqual(self.run.calls, [])
        self.assertFalse(os.path.exists(missing))


if __name__ == "__main__":
    unittest.main()
