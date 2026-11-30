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
import argparse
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


class CoreArgsTest(unittest.TestCase):
    """_core_args: the namespace cmd_join hands to cmd_core.

    cmd_join runs the core step itself by calling cmd_core with this namespace;
    write_only must be False there, or the step join is supposed to finish
    would stop before finish_join.
    """

    def test_write_only_is_false(self):
        args = cli._core_args()
        self.assertIsInstance(args, argparse.Namespace)
        self.assertIs(args.write_only, False)


class WriteModeTest(unittest.TestCase):
    """_write_mode: one file, written atomically, with its mode already set.

    The authkey holds corosync's shared secret, so its mode must be on the
    bytes before the file appears under its final name - a half-second world-
    readable authkey is what this avoids.
    """

    def test_bytes_exact_mode_and_no_tmp_left(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "authkey")
            cli._write_mode(path, b"\x00\xffkey", 0o400)
            with open(path, "rb") as fh:
                self.assertEqual(fh.read(), b"\x00\xffkey")
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o400)
            self.assertFalse(os.path.exists(path + ".tmp"),
                             "the atomic rename left its .tmp behind")
            self.assertEqual(os.listdir(d), ["authkey"])


class CapsTest(unittest.TestCase):
    """_caps: the capability tiers, from supermox-node-caps --json.

    A node advertises exactly the tiers the caps helper says it has; anything
    false, or spelled anything but "yes", must not become a capability, and no
    failure of the helper (wrong rc, no json, binary not installed) may make
    this node claim a tier it cannot prove.
    """

    class _Rc:
        def __init__(self, rc, stdout):
            self.returncode = rc
            self.stdout = stdout

    def _caps(self, stdout, rc=0):
        calls = []

        def fake_run(argv, **kwargs):
            calls.append(argv)
            return self._Rc(rc, stdout)

        with mock.patch("subprocess.run", fake_run):
            got = cli._caps()
        self.assertEqual(calls, [["supermox-node-caps", "--json"]],
                         "_caps must ask the caps helper for json")
        return got

    def test_only_true_and_yes_keys_are_kept(self):
        got = self._caps(json.dumps({"gpu": True, "onion": "yes",
                                     "kvm": False, "x": "no"}))
        self.assertEqual(got, ["gpu", "onion"])

    def test_a_failed_helper_is_no_tiers(self):
        self.assertEqual(self._caps(json.dumps({"gpu": True}), rc=1), [])

    def test_undecodable_stdout_is_no_tiers(self):
        self.assertEqual(self._caps("not json at all"), [])

    def test_a_missing_binary_is_no_tiers(self):
        with mock.patch("subprocess.run",
                        side_effect=OSError("not installed")):
            self.assertEqual(cli._caps(), [])


class GuestsTest(unittest.TestCase):
    """_guests: how many VMs and containers this node runs, via pvesh.

    Upstream refuses a node that runs guests as a core member, so the count
    and every failure mode of the check are pinned: a node whose guests cannot
    be counted must not be waved through. The _run_argv call is the scripted
    answer; no pvesh is ever run here.
    """

    def _guests(self, answer):
        with mock.patch.object(cli, "_run_argv", lambda argv: answer):
            return cli._guests()

    def test_counts_only_vm_and_lxc_entries(self):
        payload = json.dumps([{"type": "vm"}, {"type": "lxc"},
                              {"type": "storage"}, {"type": "vm"}])
        self.assertEqual(self._guests((0, payload)), (3, None))

    def test_a_failed_pvesh_is_not_an_answer_of_no_guests(self):
        self.assertEqual(
            self._guests((1, "boom")),
            (None, "pvesh get /cluster/resources failed (rc=1)"))

    def test_non_json_answer_is_unknown(self):
        self.assertEqual(
            self._guests((0, "not json at all")),
            (None, "pvesh get /cluster/resources did not answer with json"))

    def test_a_dict_answer_is_unknown(self):
        self.assertEqual(
            self._guests((0, "{}")),
            (None, "pvesh get /cluster/resources answered with dict"))


if __name__ == "__main__":
    unittest.main()
