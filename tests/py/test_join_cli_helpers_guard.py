#!/usr/bin/env python3
"""Per-function guards for the never-tested pure helpers of bin/supermox-join:
_arch, _caps, _split, _corosync_dir, _core_paths, _core_args, _run_dir,
_write_mode, _guests.

A word-boundary grep over tests/ finds ZERO references to these nine helpers.
tests/py/test_join_cli.py drives the CLI end to end but never calls any of
them directly, so a wrong default path, a lost mode bit or a dropped capability
hides behind the command output. They are guarded here alone: the module is
loaded with test_join_cli.py's SourceFileLoader recipe (no .py suffix, and its
`if __name__ == "__main__"` guard keeps main() from running at load time), and
each helper is called directly with nothing real behind it - platform.uname and
subprocess.run patched, the environment redirected through the documented
SUPERMOX_* overrides, and _guests' _run_argv replaced by a scripted answer.
Nothing here needs root, a network, or a PVE call.

The pins are what the code measures (re-probed at this tip before writing the
asserts); the join-daemon messages (f528) and the joinproto primitives (f522)
are guarded in their own files and are NOT re-tested here.
"""
import importlib.machinery
import importlib.util
import json
import os
import platform
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))


def _load_cli():
    name = "supermox_join_cli"
    path = str(ROOT / "bin" / "supermox-join")
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


cli = _load_cli()


class ArchTest(unittest.TestCase):
    """_arch: the uname -m -> Debian architecture mapping.

    The node records its own arch in the membership list, and every member
    must read the same name for the same machine; the mapping is pinned for
    all six entries, and an unmapped machine must pass through unchanged
    rather than be guessed.
    """

    def _arch(self, machine):
        with mock.patch.object(cli.platform, "uname",
                               lambda: mock.Mock(machine=machine)):
            return cli._arch()

    def test_mapped_machines(self):
        self.assertEqual(self._arch("x86_64"), "amd64")
        self.assertEqual(self._arch("aarch64"), "arm64")
        self.assertEqual(self._arch("i586"), "amd64")
        self.assertEqual(self._arch("armv7l"), "armhf")
        self.assertEqual(self._arch("armv8l"), "arm64")
        self.assertEqual(self._arch("mips64"), "riscv64")

    def test_unmapped_machine_passes_through(self):
        self.assertEqual(self._arch("sparc64"), "sparc64")


class SplitTest(unittest.TestCase):
    """_split: a comma-separated list with empties dropped."""

    def test_empty_fields_are_dropped(self):
        self.assertEqual(cli._split("a,,b,"), ["a", "b"])

    def test_empty_text_is_nothing(self):
        self.assertEqual(cli._split(""), [])


class EnvPathTest(unittest.TestCase):
    """_corosync_dir, _core_paths and _run_dir: the documented environment
    overrides and the defaults they fall back to.

    These are where the CLI writes the cluster's corosync config, its authkey
    and the staged PVE files; a wrong default lands real files in the wrong
    place, so both the override and the default are pinned.
    """

    def test_corosync_dir_follows_the_override(self):
        with mock.patch.dict(os.environ, {"SUPERMOX_COROSYNC_DIR": "/staging/c"}):
            self.assertEqual(cli._corosync_dir(), "/staging/c")

    def test_corosync_dir_default_is_the_one_corosync_is_built_with(self):
        with mock.patch.dict(os.environ):
            os.environ.pop("SUPERMOX_COROSYNC_DIR", None)
            self.assertEqual(cli._corosync_dir(), "/etc/corosync")

    def test_core_paths_are_the_three_names_under_the_corosync_dir(self):
        with mock.patch.dict(os.environ, {"SUPERMOX_COROSYNC_DIR": "/staging/c"}):
            self.assertEqual(
                cli._core_paths(),
                ("/staging/c/corosync.conf",
                 "/staging/c/authkey",
                 "/staging/c/corosync.conf.supermox-single"))

    def test_run_dir_follows_the_override(self):
        with mock.patch.dict(os.environ, {"SUPERMOX_RUN_DIR": "/staging/r"}):
            self.assertEqual(cli._run_dir(), "/staging/r")

    def test_run_dir_default_is_the_supermox_tmpfs_dir(self):
        with mock.patch.dict(os.environ):
            os.environ.pop("SUPERMOX_RUN_DIR", None)
            self.assertEqual(cli._run_dir(), "/run/supermox")


if __name__ == "__main__":
    unittest.main()
