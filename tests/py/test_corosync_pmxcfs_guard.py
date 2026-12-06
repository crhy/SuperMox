#!/usr/bin/env python3
"""Offline guard for the never-tested pmxcfs mount gate
supermox.corosync_cluster.ensure_pmxcfs_mounted (f524).

ensure_pmxcfs_mounted had ZERO word-boundary refs in tests/py before this file:
the only other pmxcfs mention, tests/manager-live/test_cluster.py, drives a REAL
cluster and is no offline gate, so the contract (return at once when already
mounted, the ONE "/etc/init.d/pve-cluster restart" argv, and the
CorosyncError when that restart leaves PVE_DIR unmounted) was unpinned. The
already-pinned ensure_authkey / write_host_conf / daemon_running /
wait_for_quorum live in test_corosync_run_guard.py and stay out of this file.

Everything is offline: os.path.ismount is monkeypatched so no real mount is
read, and run is a recording fake so no service is ever restarted. PVE_DIR is a
module constant, so the patched ismount is simply observed to be asked about it.
"""
import os
import sys
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox import corosync_cluster as cc


class RecordingRun:
    """A fake runner: records every argv and never runs anything."""

    def __init__(self):
        self.calls = []

    def __call__(self, argv):
        self.calls.append(list(argv))


class FakeIsmount:
    """Pretend os.path.ismount: answers the scripted booleans in order,
    repeating the last one, and records which paths it was asked about."""

    def __init__(self, *results):
        self.calls = []
        self.results = list(results)

    def __call__(self, path):
        self.calls.append(path)
        idx = len(self.calls) - 1
        if idx < len(self.results):
            return self.results[idx]
        return self.results[-1]


class EnsurePmxcfsMountedTests(unittest.TestCase):
    """ensure_pmxcfs_mounted(run): pmxcfs must be up before either copy means anything."""

    def test_already_mounted_returns_without_touching_run(self):
        ismount = FakeIsmount(True)
        run = RecordingRun()
        with mock.patch("os.path.ismount", ismount):
            self.assertIsNone(cc.ensure_pmxcfs_mounted(run))
        self.assertEqual(ismount.calls, [cc.PVE_DIR],
                         "the mount check is PVE_DIR, nothing else")
        self.assertEqual(run.calls, [],
                         "an already-mounted pmxcfs must not restart anything")

    def test_restart_that_brings_the_mount_back_returns_without_error(self):
        ismount = FakeIsmount(False, True)
        run = RecordingRun()
        with mock.patch("os.path.ismount", ismount):
            self.assertIsNone(cc.ensure_pmxcfs_mounted(run))
        self.assertEqual(run.calls, [["/etc/init.d/pve-cluster", "restart"]],
                         "exactly one restart, at the measured argv")
        self.assertEqual(ismount.calls, [cc.PVE_DIR, cc.PVE_DIR],
                         "the mount is checked before and after the restart")

    def test_restart_that_leaves_it_unmounted_raises(self):
        ismount = FakeIsmount(False, False)
        run = RecordingRun()
        with mock.patch("os.path.ismount", ismount):
            with self.assertRaises(cc.CorosyncError) as ctx:
                cc.ensure_pmxcfs_mounted(run)
        self.assertEqual(str(ctx.exception),
                         "pmxcfs is not mounted at %s" % cc.PVE_DIR)
        self.assertEqual(run.calls, [["/etc/init.d/pve-cluster", "restart"]],
                         "the restart is tried exactly once before giving up")
        self.assertEqual(ismount.calls, [cc.PVE_DIR, cc.PVE_DIR])


if __name__ == "__main__":
    unittest.main()
