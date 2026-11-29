#!/usr/bin/env python3
"""Offline CLI-level tests for bin/supermox-sync.

`tests/test-sync-live.sh` is the only test that runs this CLI, and it SKIPS
(exit 0) when Syncthing is absent or not 1.29.x — so on a CI box without
Syncthing nothing about this CLI's argv contract, exit codes or output is
pinned. `tests/py/test_sync.py` exercises src/supermox/sync.py against a
FakeApi, never the CLI glue in bin/supermox-sync. This module closes that gap:
it loads the suffix-less CLI through SourceFileLoader (the `if __name__ ==
"__main__"` guard keeps main() from running at load time), patches the LOADED
module's HttpApi / ensure_daemon / sync_mod entry points so a real Syncthing is
never started and no socket is ever opened, and pins:

  * the argv contract (global defaults vs the per-subcommand SUPPRESS
    overrides, --state-dir, the required subcommand, the node-resolution
    failure line);
  * gui_address / api_key reading and HttpApi's URL rejection, verbatim;
  * every subcommand's output, exit code and call shape against a fake api;
  * two tamper self-tests on scratch COPIES of the source (the source itself
    is never edited — md5 stays 6403aadee1d8f2b1c075f2c7162413b9).

Part of supermox-ve (AGPLv3).
"""

import contextlib
import hashlib
import importlib.machinery
import importlib.util
import io
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))

from supermox import state as node_state  # noqa: E402
from supermox import sync as sync_mod  # noqa: E402

SRC_PATH = str(ROOT / "bin" / "supermox-sync")
SRC_MD5 = "6403aadee1d8f2b1c075f2c7162413b9"

# A valid 12-word BIP39 phrase (the same one test_join_cli uses), so
# create_cluster can build a real node state under a scratch state dir.
PHRASE = "abandon " * 11 + "about"

# A member's Syncthing device id, used as this instance's own id too.
MY_ID = "0000-local-0000"


def _b64(raw: bytes) -> str:
    import base64
    return base64.b64encode(raw).decode("ascii")


def _load_cli(name="supermox_sync_cli", path=SRC_PATH):
    """Load bin/supermox-sync (no .py suffix) without running main()."""
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


cli = _load_cli()


def _member_entry(name, syncthing_id=None):
    """A membership entry shaped as joind would store it, with an optional id."""
    entry = {
        "name": name,
        "wg_pub": _b64(bytes((len(name) * 3 + i) & 0xFF for i in range(32))),
        "ed_pub": _b64(bytes((len(name) * 7 + i) & 0xFF for i in range(32))),
        "overlay_addr": "fd00:1:%x::1" % (len(name) + 1),
        "endpoints": [],
        "arch": "amd64",
        "caps": [],
        "role": "edge",
    }
    if syncthing_id:
        entry["syncthing_id"] = syncthing_id
    return entry


def write_home(home, address="127.0.0.1:9999", apikey="KEY123"):
    """A scratch Syncthing home with a minimal config.xml carrying <gui>."""
    os.makedirs(home, exist_ok=True)
    with open(os.path.join(home, "config.xml"), "w", encoding="utf-8") as fh:
        fh.write(
            "<configuration>\n"
            "  <gui>\n"
            "    <address>%s</address>\n"
            "    <apikey>%s</apikey>\n"
            "  </gui>\n"
            "</configuration>\n" % (address, apikey))
    return home


class FakeApi:
    """Stands in for Syncthing 1.29.x's REST API for the CLI glue.

    Records every get/put/post so a test can assert the exact path the CLI
    used (shutdown's /rest/system/shutdown, status/verify's config views) and
    returns canned bodies for the reads cmd_status/cmd_verify/wait depend on.
    It never touches a socket: the CLI's HttpApi is patched to hand out this
    object, so the real HTTP client is never constructed on the request path.
    """

    def __init__(self, devices=None, folders=None, options=None,
                 db_status=None, my_id=MY_ID, stignore=None, ping={}):
        self.devices = devices if devices is not None else []
        self.folders = folders if folders is not None else []
        self.options = options if options is not None else {}
        self.db_status = db_status if db_status is not None else {}
        self.my_id = my_id
        self.stignore = stignore if stignore is not None else {}
        self.ping = ping
        self.gets = []
        self.puts = []
        self.posts = []

    def get(self, path):
        self.gets.append(path)
        if path == "%s/config/devices" % sync_mod.API_ROOT:
            return [dict(d) for d in self.devices]
        if path == "%s/config/folders" % sync_mod.API_ROOT:
            return [dict(f) for f in self.folders]
        if path == "%s/config/options" % sync_mod.API_ROOT:
            return dict(self.options)
        if path == "%s/system/status" % sync_mod.API_ROOT:
            return {"myID": self.my_id, "pendingChanges": 0}
        if path.startswith("%s/db/status?folder=" % sync_mod.API_ROOT):
            fid = path.split("=", 1)[1]
            return dict(self.db_status[fid]) if fid in self.db_status else None
        if path == "%s/system/ping" % sync_mod.API_ROOT:
            return self.ping
        return None

    def put(self, path, obj):
        self.puts.append((path, obj))
        return True

    def post(self, path, obj=None):
        self.posts.append((path, obj))
        return True

    def read_stignore(self, folder_path):
        val = self.stignore.get(folder_path)
        return list(val) if val is not None else None

    def write_stignore(self, folder_path, patterns):
        self.stignore[folder_path] = list(patterns)
        return True


class SyncCliTest(unittest.TestCase):
    """Drives cli.main(argv) with a fake api and scratch homes/state dirs."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        # Scratch home root: sync_mod.home_for(node) -> <root>/<node> without
        # ever pointing at a real /home.
        self.home_root = os.path.join(self.root, "homes")
        os.makedirs(self.home_root, exist_ok=True)
        self.saved = dict(os.environ)
        self.addCleanup(self._restore_env, self.saved)
        os.environ["SUPERMOX_SYNC_HOME_ROOT"] = self.home_root
        for var in ("SUPERMOX_ETC",):
            os.environ.pop(var, None)

    def _restore_env(self, saved):
        for var in ("SUPERMOX_SYNC_HOME_ROOT", "SUPERMOX_ETC"):
            if var in saved:
                os.environ[var] = saved[var]
            else:
                os.environ.pop(var, None)

    def _empty_state_dir(self):
        path = os.path.join(self.root, "state-empty")
        os.makedirs(path, exist_ok=True)
        return path

    def _empty_state(self):
        """Point the join state (SUPERMOX_ETC) at an empty dir, no membership."""
        path = self._empty_state_dir()
        os.environ["SUPERMOX_ETC"] = path
        return path

    def _state_dir(self, local_name, others=()):
        """A real node state whose membership carries syncthing_id entries."""
        path = os.path.join(self.root, "state-%s" % local_name)
        st = node_state.NodeState(path)
        st.create_cluster(PHRASE, local_name, ["10.0.0.1:8743"], "amd64", [])
        st.membership = [_member_entry(local_name, "aaaa-0000")] + \
            [_member_entry(name, sid) for name, sid in others]
        st.save()
        return path

    def _state(self, local_name, others=()):
        """_state_dir plus exporting it as the active join state dir."""
        path = self._state_dir(local_name, others)
        os.environ["SUPERMOX_ETC"] = path
        return path

    def _run(self, argv, fake=None):
        """Run cli.main(argv) with HttpApi patched to hand out `fake`.

        Returns (rc, output, http_mock) where http_mock records the exact
        (url, api_key) the CLI built HttpApi with — the handle on the
        home/url resolution and the SUPPRESS overrides.
        """
        http = mock.Mock(return_value=fake if fake is not None else FakeApi())
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(cli, "HttpApi", http):
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = cli.main(list(argv))
        return rc, out.getvalue() + err.getvalue(), http


class ArgvContractTest(SyncCliTest):
    """The argparse surface: defaults, SUPPRESS overrides, exit codes."""

    def test_missing_subcommand_is_an_argparse_error_exit_2(self):
        with self.assertRaises(SystemExit) as cm:
            cli.main([])
        self.assertEqual(cm.exception.code, 2)

    def test_global_home_reaches_the_api_url(self):
        home = write_home(os.path.join(self.home_root, "explicit"),
                          address="127.0.0.1:7001", apikey="KGLOBAL")
        self._empty_state()
        rc, _, http = self._run(
            ["--home", home, "--node", "n", "reconcile"], FakeApi(ping={}))
        self.assertEqual(rc, 0)
        self.assertEqual(http.call_args[0][0], "http://127.0.0.1:7001")
        self.assertEqual(http.call_args[0][1], "KGLOBAL")

    def test_subcommand_home_overrides_the_global_one(self):
        g = write_home(os.path.join(self.home_root, "g"), address="127.0.0.1:7010")
        s = write_home(os.path.join(self.home_root, "s"), address="127.0.0.1:7011",
                       apikey="KSUB")
        self._empty_state()
        rc, _, http = self._run(
            ["--home", g, "--node", "n", "reconcile", "--home", s],
            FakeApi(ping={}))
        self.assertEqual(rc, 0)
        # SUPPRESS: the subparser's --home wins over the global --home.
        self.assertEqual(http.call_args[0][0], "http://127.0.0.1:7011")
        self.assertEqual(http.call_args[0][1], "KSUB")

    def test_global_url_beats_config_but_subcommand_url_wins_all(self):
        home = write_home(os.path.join(self.home_root, "u"),
                         address="127.0.0.1:7020")
        self._empty_state()
        rc, _, http = self._run(
            ["--url", "http://global:1", "--node", "n", "reconcile",
             "--url", "http://sub:2", "--home", home], FakeApi(ping={}))
        self.assertEqual(rc, 0)
        self.assertEqual(http.call_args[0][0], "http://sub:2")

    def test_home_defaults_to_home_for_node_from_home_root(self):
        # No --home: home = sync_mod.home_for(node) under SUPERMOX_SYNC_HOME_ROOT,
        # and --url is read from that home's config.xml.
        node_home = write_home(os.path.join(self.home_root, "solo"),
                               address="127.0.0.1:7030", apikey="KHOME")
        self._empty_state()
        rc, _, http = self._run(["--node", "solo", "reconcile"], FakeApi(ping={}))
        self.assertEqual(rc, 0)
        self.assertEqual(http.call_args[0][0], "http://127.0.0.1:7030")
        self.assertEqual(http.call_args[0][1], "KHOME")
        self.assertTrue(node_home)

    def test_state_dir_selects_the_node_state_for_resolution(self):
        # No --node: resolve_node_name(st) uses the state in --state-dir (which
        # overrides SUPERMOX_ETC) and finds this node's own membership entry.
        home = write_home(os.path.join(self.home_root, "alpha"),
                         address="127.0.0.1:7040")
        self._empty_state()  # would resolve to nothing if --state-dir is ignored
        state = self._state_dir("alpha", others=[("beta", "bbbb-1111")])
        fake = FakeApi(devices=[], folders=[])
        rc, out, _ = self._run(
            ["--home", home, "--state-dir", state, "status"], fake)
        self.assertEqual(rc, 0, out)
        self.assertIn("node alpha", out)

    def test_node_resolution_failure_prints_the_exact_line(self):
        # No --node, empty state (no identity, no membership) -> resolve None.
        self._empty_state()
        rc, out, http = self._run(["status"], FakeApi())
        self.assertEqual(rc, 1)
        self.assertEqual(
            out.strip(), "cannot tell which member this node is; pass --node")
        http.assert_not_called()


class ConfigReadTest(SyncCliTest):
    """gui_address / api_key read <home>/config.xml, and HttpApi rejects bad URLs."""

    def test_gui_address_falls_back_to_the_default_when_no_address(self):
        home = os.path.join(self.home_root, "noaddr")
        os.makedirs(home, exist_ok=True)
        with open(os.path.join(home, "config.xml"), "w", encoding="utf-8") as fh:
            fh.write("<configuration>\n<gui>\n<apikey>K</apikey>\n</gui>\n"
                     "</configuration>\n")
        self.assertEqual(cli.gui_address(home), "http://127.0.0.1:8384")

    def test_gui_address_keeps_an_existing_scheme(self):
        home = write_home(os.path.join(self.home_root, "sch"),
                         address="https://127.0.0.1:8443")
        self.assertEqual(cli.gui_address(home), "https://127.0.0.1:8443")

    def test_api_key_reads_the_gui_element(self):
        home = write_home(os.path.join(self.home_root, "key"), apikey="SECRET-9")
        self.assertEqual(cli.api_key(home), "SECRET-9")

    def test_missing_apikey_raises_the_exact_message(self):
        home = os.path.join(self.home_root, "nokey")
        os.makedirs(home, exist_ok=True)
        with open(os.path.join(home, "config.xml"), "w", encoding="utf-8") as fh:
            fh.write("<configuration>\n<gui>\n<address>127.0.0.1:9001</address>\n"
                     "</gui>\n</configuration>\n")
        with self.assertRaises(cli.ApiError) as cm:
            cli.api_key(home)
        self.assertEqual(cm.exception.args[0],
                         "%s/config.xml: no <apikey> in <gui>" % home)

    def test_httpapi_rejects_a_non_http_url_with_the_exact_message(self):
        with self.assertRaises(cli.ApiError) as cm:
            cli.HttpApi("https://x:1", "KEY")
        self.assertEqual(cm.exception.args[0],
                         "instance address must be http://host:port, got "
                         "'https://x:1'")

    def test_httpapi_accepts_http_and_fills_host_port(self):
        api = cli.HttpApi("http://127.0.0.1:8384", "KEY")
        self.assertEqual(api.host, "127.0.0.1")
        self.assertEqual(api.port, 8384)
        self.assertEqual(api.api_key, "KEY")


class ReconcileTest(SyncCliTest):
    """reconcile: ping-miss starts the daemon once; membership drives output."""

    def test_ping_miss_starts_the_service_exactly_once(self):
        home = write_home(os.path.join(self.home_root, "rec"))
        self._empty_state()
        started = mock.Mock(return_value=True)
        with mock.patch.object(cli, "ensure_daemon", started):
            rc, out, _ = self._run(
                ["--home", home, "--node", "n", "reconcile"], FakeApi(ping=None))
        self.assertEqual(rc, 0, out)
        started.assert_called_once_with(home)
        # No write against a real instance was made (HttpApi is a Mock).

    def test_ping_present_does_not_start_the_service(self):
        home = write_home(os.path.join(self.home_root, "rec2"))
        self._empty_state()
        started = mock.Mock(return_value=True)
        with mock.patch.object(cli, "ensure_daemon", started):
            rc, out, _ = self._run(
                ["--home", home, "--node", "n", "reconcile"], FakeApi(ping={}))
        self.assertEqual(rc, 0, out)
        started.assert_not_called()

    def test_empty_membership_prints_the_exact_line_and_zero(self):
        home = write_home(os.path.join(self.home_root, "rec3"))
        self._empty_state()
        rc, out, _ = self._run(
            ["--home", home, "--node", "n", "reconcile"], FakeApi(ping={}))
        self.assertEqual(rc, 0, out)
        self.assertEqual(out.strip(),
                         "no membership list; nothing to configure")

    def test_reconcile_prints_only_wrote_and_skipped_lines(self):
        home = write_home(os.path.join(self.home_root, "rec4"))
        self._state("n", others=[("b", "bbbb-1")])
        summary = {"devices": ["bbbb-1"], "folders": ["home-b"],
                   "skipped": ["late"], "wrote": ["devices", "folders"]}
        with mock.patch.object(sync_mod, "reconcile",
                               return_value=summary) as rec:
            rc, out, _ = self._run(
                ["--home", home, "--node", "n", "reconcile"], FakeApi(ping={}))
        self.assertEqual(rc, 0, out)
        rec.assert_called_once()
        self.assertEqual(
            out.splitlines(),
            ["wrote: devices, folders", "skipped: late"])
        # devices/folders from the summary are never echoed.
        self.assertNotIn("bbbb-1", out)
        self.assertNotIn("home-b\n", out)


class StatusTest(SyncCliTest):
    """status: node header, skip the local device, folder state lines."""

    def _fake(self, folder_path):
        devices = [
            {"deviceID": MY_ID, "name": "this-node", "addresses": []},
            {"deviceID": "cccc-2222", "name": "beta",
             "addresses": ["tcp://[fd00:1:2::2]:22000"]},
        ]
        folders = [{"id": "home-beta", "path": folder_path,
                    "devices": [{"deviceID": "cccc-2222"}]}]
        return FakeApi(devices=devices, folders=folders,
                       db_status={"home-beta": {"state": "idle",
                                                "needTotalItems": 0}},
                       my_id=MY_ID)

    def test_status_prints_node_skips_local_and_shows_folder_state(self):
        home = write_home(os.path.join(self.home_root, "st"))
        folder_path = os.path.join(self.root, "folder-beta")
        os.makedirs(folder_path, exist_ok=True)
        fake = self._fake(folder_path)
        self._empty_state()
        rc, out, _ = self._run(
            ["--home", home, "--node", "n", "status"], fake)
        self.assertEqual(rc, 0, out)
        self.assertIn("node n", out)
        # The other member is listed, this instance's own device is skipped.
        self.assertIn("cccc-2222 (beta) tcp://[fd00:1:2::2]:22000", out)
        self.assertNotIn(MY_ID, out)
        self.assertIn("home-beta -> %s" % folder_path, out)
        self.assertIn("state idle, 0 items to transfer, 0 peers", out)


class WaitTest(SyncCliTest):
    """wait: folder/timeout defaults, both idle and transferring lines + codes."""

    def _run_wait(self, argv_extra, synced):
        home = write_home(os.path.join(self.home_root, "wt"))
        self._empty_state()
        fake = FakeApi()
        with mock.patch.object(sync_mod, "wait_until_synced",
                               return_value=synced) as w:
            rc, out, _ = self._run(
                ["--home", home, "--node", "n", "wait"] + argv_extra, fake)
        return rc, out, w

    def test_idle_default_folder_and_timeout(self):
        rc, out, w = self._run_wait([], True)
        self.assertEqual(rc, 0, out)
        self.assertEqual(out.strip(), "home-n: idle, nothing to transfer")
        # Defaults pinned: folder_id(node) and 60.0.
        self.assertEqual(w.call_args[0][1], "home-n")
        self.assertEqual(w.call_args[0][2], 60.0)

    def test_still_transfering_default_timeout_exit_1(self):
        rc, out, w = self._run_wait([], False)
        self.assertEqual(rc, 1, out)
        self.assertEqual(out.strip(), "home-n: still transferring after 60s")
        self.assertEqual(w.call_args[0][2], 60.0)

    def test_explicit_folder_and_timeout_override_defaults(self):
        rc, out, w = self._run_wait(
            ["--folder", "home-custom", "--timeout", "0.5"], True)
        self.assertEqual(rc, 0, out)
        self.assertEqual(out.strip(), "home-custom: idle, nothing to transfer")
        self.assertEqual(w.call_args[0][1], "home-custom")
        self.assertEqual(w.call_args[0][2], 0.5)


class ShutdownTest(SyncCliTest):
    """shutdown: POSTs the exact path, prints the exact line, exits 0."""

    def test_shutdown_posts_and_reports(self):
        home = write_home(os.path.join(self.home_root, "sd"))
        fake = FakeApi()
        self._empty_state()
        rc, out, _ = self._run(
            ["--home", home, "--node", "n", "shutdown"], fake)
        self.assertEqual(rc, 0, out)
        self.assertEqual(fake.posts,
                         [("%s/system/shutdown" % sync_mod.API_ROOT, None)])
        self.assertEqual(out.strip(),
                         "shutdown requested; the service will start it again")


class VerifyTest(SyncCliTest):
    """verify: diff lines, .stignore check, terminal line and exit codes."""

    def test_empty_membership_prints_and_exits_1(self):
        home = write_home(os.path.join(self.home_root, "v0"))
        self._empty_state()
        rc, out, _ = self._run(
            ["--home", home, "--node", "n", "verify"], FakeApi())
        self.assertEqual(rc, 1, out)
        self.assertEqual(out.strip(), "no membership list")

    def test_verify_ok_exits_0(self):
        home = write_home(os.path.join(self.home_root, "node-a"))
        self._state("node-a", others=[("b", "bbbb-2222")])
        pa = os.path.join(self.home_root, "node-a")
        pb = os.path.join(self.home_root, "b")
        devices = [{"deviceID": "bbbb-2222"}, {"deviceID": MY_ID}]
        folders = [{"id": "home-b"}, {"id": "home-node-a"}]
        fake = FakeApi(devices=devices, folders=folders, my_id=MY_ID,
                       stignore={pa: list(sync_mod.DEFAULT_IGNORES),
                                 pb: list(sync_mod.DEFAULT_IGNORES)})
        rc, out, _ = self._run(
            ["--home", home, "--node", "node-a", "verify"], fake)
        self.assertEqual(rc, 0, out)
        self.assertEqual(out.strip(), "verify: ok")

    def test_verify_reports_every_difference_and_exits_1(self):
        home = write_home(os.path.join(self.home_root, "node-a"))
        self._state("node-a", others=[("b", "bbbb-2222"), ("c", None)])
        pa = os.path.join(self.home_root, "node-a")
        pb = os.path.join(self.home_root, "b")
        # Wrong device and folder sets, a member without an id, and a folder
        # whose .stignore differs from the built-in list.
        devices = [{"deviceID": "aaaa-0000"}, {"deviceID": MY_ID}]
        folders = [{"id": "home-node-a"}]
        fake = FakeApi(devices=devices, folders=folders, my_id=MY_ID,
                       stignore={pa: ["different"], pb: None})
        rc, out, _ = self._run(
            ["--home", home, "--node", "node-a", "verify"], fake)
        self.assertEqual(rc, 1, out)
        self.assertIn("devices differ: expected bbbb-2222, have aaaa-0000", out)
        self.assertIn("no device id for member c", out)
        self.assertIn("folders differ: expected home-b, home-node-a, "
                      "have home-node-a", out)
        self.assertIn("%s: .stignore differs from the built-in list" % pb, out)
        self.assertEqual(out.strip().splitlines()[-1],
                         "verify: differences found")


def _src_text():
    with open(SRC_PATH, "r", encoding="utf-8") as fh:
        return fh.read()


def _md5():
    with open(SRC_PATH, "rb") as fh:
        return hashlib.md5(fh.read()).hexdigest()


class TamperTest(SyncCliTest):
    """Self-tests on scratch COPIES: a dropped skip / a rewritten default
    must break the matching pin, while the real source is never touched."""

    def _load_copy(self, name, patched_text):
        path = os.path.join(self.root, name)
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(patched_text)
        return _load_cli(name=name.replace("-", "_").replace(".", "_"),
                         path=path)

    def test_dropping_the_local_device_skip_prints_this_nodes_own_device(self):
        before = _md5()
        self.assertEqual(before, SRC_MD5)

        skip = '        if d.get("deviceID") == my_id:\n            continue\n'
        self.assertIn(skip, _src_text())
        tampered = self._load_copy("tamper-skip",
                                   _src_text().replace(skip,
                                                       skip.replace("continue",
                                                                    "pass")))

        home = write_home(os.path.join(self.home_root, "tp"))
        devices = [{"deviceID": MY_ID, "name": "this-node", "addresses": []},
                   {"deviceID": "cccc-9", "name": "beta", "addresses": []}]
        folder_path = os.path.join(self.root, "tp-folder")
        os.makedirs(folder_path, exist_ok=True)
        fake = FakeApi(devices=devices,
                       folders=[{"id": "home-b", "path": folder_path,
                                 "devices": [{"deviceID": "cccc-9"}]}],
                       db_status={"home-b": {"state": "idle",
                                             "needTotalItems": 0}},
                       my_id=MY_ID)
        self._empty_state()
        rc, out, _ = self._run_on(
            tampered, ["--home", home, "--node", "n", "status"], fake)
        self.assertEqual(rc, 0, out)
        # With the skip dropped, status prints this node's OWN device id, which
        # the StatusTest skip pin would (correctly) reject.
        self.assertIn(MY_ID, out)
        self.assertEqual(_md5(), SRC_MD5)

    def test_rewriting_the_wait_default_breaks_the_default_timeout_pin(self):
        before = _md5()
        self.assertEqual(before, SRC_MD5)

        old = 'timeout = getattr(args, "timeout", None) or 60.0'
        self.assertIn(old, _src_text())
        tampered = self._load_copy("tamper-timeout",
                                   _src_text().replace(old, old.replace("60.0",
                                                                        "5.0")))

        home = write_home(os.path.join(self.home_root, "tt"))
        fake = FakeApi()
        self._empty_state()
        with mock.patch.object(sync_mod, "wait_until_synced",
                               return_value=True) as w:
            rc, out, _ = self._run_on(
                tampered, ["--home", home, "--node", "n", "wait"], fake)
        self.assertEqual(rc, 0, out)
        # The tampered default is 5.0, so a pin that expects 60.0 would fail.
        self.assertEqual(w.call_args[0][2], 5.0)
        self.assertEqual(_md5(), SRC_MD5)

    def _run_on(self, module, argv, fake):
        http = mock.Mock(return_value=fake)
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(module, "HttpApi", http):
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = module.main(list(argv))
        return rc, out.getvalue() + err.getvalue(), http


if __name__ == "__main__":
    unittest.main()
