"""Guard the never-tested membership discovery member ``logic.discover_nodes``.

``discover_nodes()`` is the manager's only way to learn which nodes exist
without being told: it reads the root-controlled public membership file
``$SUPERMOX_ETC/membership.json`` (default ``/etc/supermox/membership.json``)
and turns it into ``(name, url, fingerprint)`` rows. That file is a *trust
anchor* - it carries the TLS fingerprints the manager will pin - so it must
be root-owned and not group/world writable before a single row is believed.
Everything else in ``logic.py`` (``membership``, ``entry_for``, ``pin_local``,
``pin_for``, ``node_list``, ``node_url``, ``bare_host``, ``cert_file``,
``pin_from_cert_file``, ``decide``, the fingerprints and the settings) is
covered by ``test_manager_pin.py``; this file only pins the rules of
``discover_nodes`` itself, all of them measured at this tip:

* the path is ``os.path.join(os.environ.get("SUPERMOX_ETC", "/etc/supermox"),
  "membership.json")``; a missing file yields ``[]``;
* the ownership gate runs on the opened stream
  (``os.fstat(stream.fileno())``) and refuses the file unless
  ``st_uid == 0`` and neither ``S_IWGRP`` nor ``S_IWOTH`` is set in
  ``st_mode``;
* a complete entry yields exactly ``(name,
  node_url(bare_host(overlay_addr)), tls_fingerprint)`` in file order;
  entries missing a name, an overlay address or a fingerprint are filtered
  out;
* every failure path - unreadable file, bad ownership, malformed JSON, a
  missing ``list`` key, any type error inside the JSON - yields ``[]``;
  nothing may ever be raised at the GUI.

No root, no chown, no sudo and no file under ``/etc`` is needed: ownership
and mode are faked by patching ``logic.os.fstat`` (always restored), and
``SUPERMOX_ETC`` is pointed at a temp directory under the repo's ``build/``
dir (never ``/tmp``) and restored in ``tearDown``, so other tests are
unaffected.
"""

import json
import os
import shutil
import tempfile
import types
import unittest
from unittest import mock

from supermox_manager import logic

# Temp files live under the repo's build/ dir, never in /tmp.
_BUILD_TMP = os.path.join(
    os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))),
    "build", "tmp")

_COMPLETE = [
    {"name": "n1", "overlay_addr": "10.0.0.1:8006", "tls_fingerprint": "AA:BB"},
    {"name": "n2", "overlay_addr": "10.0.0.2", "tls_fingerprint": "CC"},
]

_INCOMPLETE = [
    {"name": None, "overlay_addr": "10.0.0.3", "tls_fingerprint": "DD"},
    {"overlay_addr": "10.0.0.4", "tls_fingerprint": "EE"},
    {"name": "n5", "tls_fingerprint": "FF"},
    {"name": "n6", "overlay_addr": "", "tls_fingerprint": "GG"},
    {"name": "n7", "overlay_addr": "10.0.0.7"},
]


class DiscoverNodesGuardTests(unittest.TestCase):
    def setUp(self):
        os.makedirs(_BUILD_TMP, exist_ok=True)
        self.etc = tempfile.mkdtemp(prefix="f582-", dir=_BUILD_TMP)
        self.path = os.path.join(self.etc, "membership.json")
        self._old_etc = os.environ.get("SUPERMOX_ETC")
        os.environ["SUPERMOX_ETC"] = self.etc
        self._patchers = []

    def tearDown(self):
        # Unpatch before deleting the temp dir: shutil.rmtree calls os.fstat.
        while self._patchers:
            self._patchers.pop().stop()
        if self._old_etc is None:
            os.environ.pop("SUPERMOX_ETC", None)
        else:
            os.environ["SUPERMOX_ETC"] = self._old_etc
        shutil.rmtree(self.etc, ignore_errors=True)
        self.assertIs(logic.os.fstat, os.fstat)

    def _write(self, payload):
        """Write membership.json: a str is written raw, anything else as JSON."""
        with open(self.path, "w") as fh:
            if isinstance(payload, str):
                fh.write(payload)
            else:
                json.dump(payload, fh)

    def _faked_stat(self, st_uid=0, st_mode=0o644):
        """A stand-in for the stat of a root-owned, read-only file."""
        return types.SimpleNamespace(st_uid=st_uid, st_mode=st_mode)

    def _as_root(self, st_uid=0, st_mode=0o644):
        """Fake the ownership gate for the rest of this test (restored in tearDown)."""
        patcher = mock.patch.object(logic.os, "fstat",
                                    return_value=self._faked_stat(st_uid, st_mode))
        patcher.start()
        self._patchers.append(patcher)

    def _refuse_open(self, opened):
        """Record the path ``open`` is asked for, then fail like a missing file."""
        def _record_and_refuse(file, *args, **kwargs):
            opened.append(file)
            raise FileNotFoundError(2, "No such file or directory", file)
        return _record_and_refuse

    # --- the path and the missing file ------------------------------------

    def test_membership_file_is_under_supermox_etc(self):
        opened = []
        with mock.patch("builtins.open", side_effect=self._refuse_open(opened)):
            self.assertEqual(logic.discover_nodes(), [])
        self.assertEqual(opened, [os.path.join(self.etc, "membership.json")])

    def test_default_supermox_etc_is_slash_etc_supermox(self):
        opened = []
        os.environ.pop("SUPERMOX_ETC", None)
        with mock.patch("builtins.open", side_effect=self._refuse_open(opened)):
            self.assertEqual(logic.discover_nodes(), [])
        self.assertEqual(opened, ["/etc/supermox/membership.json"])

    def test_missing_membership_file_yields_nothing(self):
        self.assertFalse(os.path.exists(self.path))
        self.assertEqual(logic.discover_nodes(), [])

    # --- the ownership gate ----------------------------------------------

    @unittest.skipIf(os.geteuid() == 0, "the running user is root")
    def test_file_owned_by_the_running_user_yields_nothing(self):
        self._write({"list": _COMPLETE})
        self.assertNotEqual(os.stat(self.path).st_uid, 0)
        self.assertEqual(logic.discover_nodes(), [])

    def test_nonzero_uid_yields_nothing_even_with_a_clean_mode(self):
        self._write({"list": _COMPLETE})
        self._as_root(st_uid=1000, st_mode=0o644)
        self.assertEqual(logic.discover_nodes(), [])

    def test_group_or_world_writable_mode_yields_nothing(self):
        self._write({"list": _COMPLETE})
        for mode in (0o606, 0o620, 0o660, 0o666, 0o2):
            with self.subTest(mode=oct(mode)):
                with mock.patch.object(logic.os, "fstat",
                                       return_value=self._faked_stat(st_mode=mode)):
                    self.assertEqual(logic.discover_nodes(), [])
        self.assertIs(logic.os.fstat, os.fstat)

    def test_root_owned_read_only_modes_are_believed(self):
        self._write({"list": _COMPLETE})
        for mode in (0o644, 0o600, 0o604, 0o444):
            with self.subTest(mode=oct(mode)):
                with mock.patch.object(logic.os, "fstat",
                                       return_value=self._faked_stat(st_mode=mode)):
                    self.assertEqual(len(logic.discover_nodes()), len(_COMPLETE))

    def test_gate_runs_on_the_opened_file_not_on_the_path(self):
        real_fstat = logic.os.fstat
        seen = []

        def _fake_fstat(fileno, *args):
            seen.append((fileno, real_fstat(fileno).st_ino))
            return self._faked_stat()

        self._write({"list": _COMPLETE})
        with mock.patch.object(logic.os, "fstat", side_effect=_fake_fstat):
            self.assertEqual(len(logic.discover_nodes()), len(_COMPLETE))
        self.assertEqual(len(seen), 1)
        fileno, st_ino = seen[0]
        self.assertIsInstance(fileno, int)
        self.assertEqual(st_ino, os.stat(self.path).st_ino)

    # --- the rows ---------------------------------------------------------

    def test_complete_entries_become_exact_rows_in_order(self):
        self._write({"list": _COMPLETE})
        self._as_root()
        self.assertEqual(logic.discover_nodes(),
                         [("n1", "https://10.0.0.1:8006/", "AA:BB"),
                          ("n2", "https://10.0.0.2:8006/", "CC")])

    def test_incomplete_entries_are_filtered_out(self):
        self._write({"list": _COMPLETE + _INCOMPLETE})
        self._as_root()
        self.assertEqual(logic.discover_nodes(),
                         [("n1", "https://10.0.0.1:8006/", "AA:BB"),
                          ("n2", "https://10.0.0.2:8006/", "CC")])

    def test_row_is_name_node_url_of_bare_host_and_fingerprint(self):
        entries = [
            {"name": "pc-1", "overlay_addr": "10.0.0.9:4433", "tls_fingerprint": "dd"},
            {"name": "phone-1", "overlay_addr": "phone-1.example.org:9",
             "tls_fingerprint": "ab12"},
        ]
        self._write({"list": entries})
        self._as_root()
        rows = logic.discover_nodes()
        self.assertEqual([(row[0], row[2]) for row in rows],
                         [("pc-1", "dd"), ("phone-1", "ab12")])
        self.assertEqual(rows,
                         [(e["name"],
                           logic.node_url(logic.bare_host(e["overlay_addr"])),
                           e["tls_fingerprint"]) for e in entries])
        self.assertEqual([row[1] for row in rows],
                         ["https://10.0.0.9:8006/",
                          "https://phone-1.example.org:8006/"])

    def test_other_entry_keys_are_ignored_and_never_returned(self):
        entries = [dict(_COMPLETE[0], secret="hunter2",
                        passphrase="phrase", token="tok")]
        self._write({"list": entries})
        self._as_root()
        rows = logic.discover_nodes()
        self.assertEqual(rows, [("n1", "https://10.0.0.1:8006/", "AA:BB")])
        joined = "".join(str(field) for row in rows for field in row)
        for word in ("hunter2", "phrase", "tok"):
            self.assertNotIn(word, joined)

    def test_empty_membership_list_yields_nothing(self):
        self._write({"list": []})
        self._as_root()
        self.assertEqual(logic.discover_nodes(), [])

    # --- the failure paths ------------------------------------------------

    def test_malformed_json_yields_nothing(self):
        self._write("{not json")
        self._as_root()
        self.assertEqual(logic.discover_nodes(), [])

    def test_empty_file_yields_nothing(self):
        self._write("")
        self._as_root()
        self.assertEqual(logic.discover_nodes(), [])

    def test_missing_list_key_yields_nothing(self):
        self._write({"nodes": _COMPLETE})
        self._as_root()
        self.assertEqual(logic.discover_nodes(), [])

    def test_json_type_errors_yield_nothing(self):
        payloads = [
            _COMPLETE,                    # a list cannot be indexed by "list"
            {"list": ["plain string"]},   # an entry has no .get
            {"list": {"a": 1}},           # iterating a dict yields keys
            {"list": [dict(_COMPLETE[0], overlay_addr=5)]},   # bare_host of an int
            {"list": {"name": "n1", "overlay_addr": "10.0.0.1",
                      "tls_fingerprint": "AA"}},              # entry is a key
            ["not", "a", "mapping"],
        ]
        for payload in payloads:
            with self.subTest(payload=payload):
                self._write(payload if isinstance(payload, str)
                            else json.dumps(payload))
                self._as_root()
                self.assertEqual(logic.discover_nodes(), [])


if __name__ == "__main__":
    unittest.main()
