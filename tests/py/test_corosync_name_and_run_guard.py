#!/usr/bin/env python3
"""Offline guard for the never-directly-tested entry-point helpers
supermox.corosync_cluster.name_ok and default_run (f589).

A word-boundary grep over tests/py for a qualified call finds ZERO direct
asserts for either: `corosync_cluster.name_ok(` never appears and the only
`name_ok` token in the tree is `def name_ok(self, name)` at
tests/py/test_join_cli.py:107 (a fake method on a stub, not the module
function); `corosync_cluster.default_run(` never appears at all. So the two
small entry-point helpers were unpinned: name_ok's length-plus-regex cluster
name rule and default_run's subprocess contract. This file pins them offline.

Contracts re-read from src/supermox/corosync_cluster.py:
  COROSYNC_NAME_RE = re.compile(r"^[a-zA-Z0-9]([a-zA-Z0-9\\-]*[a-zA-Z0-9])?\\Z")
  name_ok(name) = bool(name) and len(name) <= 30
                  and bool(COROSYNC_NAME_RE.match(name))
  default_run(argv) runs subprocess.run(argv, stdout=subprocess.PIPE,
      stderr=subprocess.STDOUT, text=True) and returns (returncode, stdout).
No real subprocess is ever run: subprocess.run is patched with a recorder
returning a fake proc. No sudo/root, no corosync, no systemd, no sockets.
"""
import os
import subprocess
import sys
import unittest
from types import SimpleNamespace
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox import corosync_cluster


class Recorder:
    """Records the argv and kwargs default_run passes to subprocess.run."""

    def __init__(self, proc):
        self.proc = proc
        self.argv = None
        self.kwargs = None
        self.calls = 0

    def __call__(self, argv, **kwargs):
        self.calls += 1
        self.argv = list(argv)
        self.kwargs = kwargs
        return self.proc


class NameOkGuard(unittest.TestCase):
    # A realistic 30-char cluster name: 'n' first, 'a' last, one '-' mid, so it
    # satisfies COROSYNC_NAME_RE and the length cap exactly at its boundary.
    VALID_30 = "node-" + "a" * 25
    # VALID_30 plus one more char: still regex-valid (first 'n', last 'a'), so
    # only the `len(name) <= 30` clause can reject it.
    INVALID_31 = "node-" + "a" * 26

    def test_self_check_name_lengths(self):
        # The boundary names really are 30 and 31 chars, else the length
        # boundary below tests the wrong thing.
        self.assertEqual(len(self.VALID_30), 30)
        self.assertEqual(len(self.INVALID_31), 31)

    def test_true_for_valid_names(self):
        self.assertTrue(corosync_cluster.name_ok("node-1"))
        self.assertTrue(corosync_cluster.name_ok(self.VALID_30))

    def test_false_for_invalid_names(self):
        self.assertFalse(corosync_cluster.name_ok(""))
        self.assertFalse(corosync_cluster.name_ok("-abc"))   # leading dash
        self.assertFalse(corosync_cluster.name_ok("abc-"))   # trailing dash
        self.assertFalse(corosync_cluster.name_ok("a b"))    # space
        self.assertFalse(corosync_cluster.name_ok("a.b"))    # dot
        self.assertFalse(corosync_cluster.name_ok(self.INVALID_31))  # 31 chars


class DefaultRunGuard(unittest.TestCase):
    def test_forwards_argv_and_merges_stderr_into_stdout(self):
        proc = SimpleNamespace(returncode=7, stdout="hi\n")
        recorder = Recorder(proc)
        with mock.patch.object(corosync_cluster.subprocess, "run", recorder):
            rv = corosync_cluster.default_run(["echo", "hi"])
        self.assertEqual(recorder.calls, 1)
        self.assertEqual(recorder.argv, ["echo", "hi"])
        self.assertEqual(recorder.kwargs.get("stdout"), subprocess.PIPE)
        self.assertEqual(recorder.kwargs.get("stderr"), subprocess.STDOUT)
        self.assertIs(recorder.kwargs.get("text"), True)
        # The return value is exactly (returncode, stdout) from the fake proc.
        self.assertEqual(rv, (7, "hi\n"))


if __name__ == "__main__":
    unittest.main()
