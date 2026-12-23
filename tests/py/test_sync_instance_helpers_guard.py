#!/usr/bin/env python3
"""Offline guards for the never-tested instance-reading and identity
helpers of bin/supermox-sync: config_text, gui_address, resolve_node_name
and record_device_id.

A word-boundary grep of tests/ at this tip shows ZERO refs for all four
(measured), so nothing pins what the operator's handle on the home-sync
layer reads out of an instance's config.xml, how it turns an <address> into
an API base, which membership entry this node is, or how a Syncthing device
id lands in the signed list -- all of which main() runs on every reconcile.
The script has no .py suffix, so it is loaded through SourceFileLoader (a
plain spec_from_file_location returns a None loader for it); its __main__
guard keeps main() from running. It is loaded with only PYTHONPATH=src, so
its own `sys.path.insert(0, "/usr/lib/supermox")` stays harmless.

Measured contracts (probes re-run by task f586 step 1):
  - config_text returns <home>/config.xml verbatim (read, never parsed); a
    missing/unreadable file raises ApiError with the exact '%s: %s' %
    (path, strerror) string.
  - gui_address regexes <gui[^>]*>.*?<address>([^<]+)</address> with re.S,
    strips the match, falls back to 127.0.0.1:8384 on no-match/empty, and
    only prepends http:// when the address has no '://' yet.
  - resolve_node_name returns None on identity-is-None or empty membership
    without calling my_name(); otherwise it returns st.my_name() verbatim.
  - record_device_id is False with no identity or an unknown member, True
    with NO write when the found member already carries the id, and
    otherwise calls set_syncthing_id(node_name, device_id) exactly once.

If a probe here shows different behaviour, that is a change to the contract:
pin what the code does and record it, do not edit the script to please this
test.
"""

import importlib.machinery
import importlib.util
import os
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "src"))


def _load_sync_cli():
    name = "smsync"
    path = str(ROOT / "bin" / "supermox-sync")
    loader = importlib.machinery.SourceFileLoader(name, path)
    spec = importlib.util.spec_from_loader(name, loader)
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


smsync = _load_sync_cli()


class InstanceHomeBase(unittest.TestCase):
    """A fresh temp dir holding a config.xml, never a real instance home."""

    def setUp(self):
        self.home = tempfile.mkdtemp(prefix="smsync-home-")
        self.addCleanup(shutil.rmtree, self.home, True)

    def write_config(self, text):
        path = os.path.join(self.home, "config.xml")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(text)
        return path


class ConfigTextTest(InstanceHomeBase):
    """config_text returns the file's TEXT verbatim, never a parsed form."""

    def test_verbatim_round_trip_preserves_doctype_and_ignore(self):
        raw = (
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<configuration xmlns="http://www.wan-to-be/syncthing">\n'
            '  <folder id="x"><path>/srv/x</path></folder>\n'
            '  <ignore>data/</ignore>\n'
            '  <gui>\n    <address>0.0.0.0:8384</address>\n  </gui>\n'
            '</configuration>\n'
        )
        self.write_config(raw)
        self.assertEqual(smsync.config_text(self.home), raw)

    def test_missing_file_raises_api_error_with_strerror(self):
        missing = os.path.join(self.home, "missing")
        path = os.path.join(missing, "config.xml")
        with self.assertRaises(smsync.ApiError) as caught:
            smsync.config_text(missing)
        self.assertEqual(
            str(caught.exception),
            "%s: No such file or directory" % path,
        )

    def test_unreadable_file_raises_api_error_with_strerror(self):
        if hasattr(os, "geteuid") and os.geteuid() == 0:
            self.skipTest("chmod 0o000 is not unreadable for root")
        path = self.write_config("<configuration/>\n")
        os.chmod(path, 0o000)
        try:
            with self.assertRaises(smsync.ApiError) as caught:
                smsync.config_text(self.home)
        finally:
            os.chmod(path, 0o600)
        self.assertEqual(str(caught.exception), "%s: Permission denied" % path)


class GuiAddressTest(InstanceHomeBase):
    """gui_address turns <gui><address> into the API base, or the default."""

    def assertAddress(self, text, expected):
        self.write_config(text)
        self.assertEqual(smsync.gui_address(self.home), expected)

    def test_bare_host_port_gets_http_scheme(self):
        self.assertAddress(
            "<configuration><gui><address>0.0.0.0:8384</address></gui>"
            "</configuration>",
            "http://0.0.0.0:8384",
        )

    def test_no_gui_element_falls_back_to_default(self):
        self.assertAddress("<configuration/>", "http://127.0.0.1:8384")

    def test_full_scheme_is_returned_untouched(self):
        self.assertAddress(
            "<configuration><gui>"
            "<address>https://10.0.0.5:8384</address></gui>"
            "</configuration>",
            "https://10.0.0.5:8384",
        )

    def test_multiline_gui_block_strips_address_whitespace(self):
        self.assertAddress(
            "<configuration>\n"
            "  <gui>\n"
            "    <address>  :8384 </address>\n"
            "  </gui>\n"
            "</configuration>\n",
            "http://:8384",
        )

    def test_whitespace_only_address_falls_back_to_default(self):
        self.assertAddress(
            "<configuration><gui><address>   </address></gui>"
            "</configuration>",
            "http://127.0.0.1:8384",
        )


class FakeState:
    """Carries only the attributes the two identity helpers touch and
    records every call, so the guard can assert what was and was not run.

    No real NodeState, no sudo/chown, no sockets, no network, no syncthing
    binary, no systemd."""

    def __init__(self, identity=None, membership=None, my_name_value="node-a"):
        self.identity = identity
        self.membership = membership if membership is not None else []
        self._my_name_value = my_name_value
        self.my_name_calls = 0
        self.find_member_calls = 0
        self.set_syncthing_id_calls = []

    def my_name(self):
        self.my_name_calls += 1
        return self._my_name_value

    def find_member(self, name):
        self.find_member_calls += 1
        for member in self.membership:
            if member.get("name") == name:
                return member
        return None

    def set_syncthing_id(self, name, syncthing_id):
        self.set_syncthing_id_calls.append((name, syncthing_id))
        for member in self.membership:
            if member.get("name") == name:
                member["syncthing_id"] = syncthing_id


class ResolveNodeNameTest(unittest.TestCase):
    """resolve_node_name never guesses: it returns st.my_name() only when
    both an identity and a membership exist, otherwise None without
    consulting my_name()."""

    def test_no_identity_returns_none_without_calling_my_name(self):
        st = FakeState(identity=None, membership=[{"name": "node-a"}])
        self.assertIsNone(smsync.resolve_node_name(st))
        self.assertEqual(st.my_name_calls, 0)

    def test_empty_membership_returns_none_without_calling_my_name(self):
        st = FakeState(identity={"ed_pub": "K"}, membership=[])
        self.assertIsNone(smsync.resolve_node_name(st))
        self.assertEqual(st.my_name_calls, 0)

    def test_hit_returns_my_name_verbatim(self):
        st = FakeState(identity={"ed_pub": "K"},
                       membership=[{"name": "node-b"}],
                       my_name_value="node-b")
        self.assertEqual(smsync.resolve_node_name(st), "node-b")
        self.assertEqual(st.my_name_calls, 1)


class RecordDeviceIdTest(unittest.TestCase):
    """record_device_id writes the device id into the signed list only when
    this node can sign and the member is known; an id that is already there
    is a no-op, not a re-sign."""

    def test_no_identity_returns_false_without_lookup(self):
        st = FakeState(identity=None, membership=[{"name": "node-a"}])
        self.assertFalse(smsync.record_device_id(st, "node-a", "DEV1"))
        self.assertEqual(st.find_member_calls, 0)
        self.assertEqual(st.set_syncthing_id_calls, [])

    def test_unknown_member_returns_false_without_write(self):
        st = FakeState(identity={"ed_pub": "K"}, membership=[{"name": "node-a"}])
        self.assertFalse(smsync.record_device_id(st, "other", "DEV1"))
        self.assertEqual(st.set_syncthing_id_calls, [])

    def test_unchanged_id_returns_true_without_write(self):
        st = FakeState(identity={"ed_pub": "K"},
                       membership=[{"name": "node-a", "syncthing_id": "DEV1"}])
        self.assertTrue(smsync.record_device_id(st, "node-a", "DEV1"))
        self.assertEqual(st.set_syncthing_id_calls, [])
        self.assertEqual(st.membership[0]["syncthing_id"], "DEV1")

    def test_new_id_writes_exactly_once_with_right_args(self):
        st = FakeState(identity={"ed_pub": "K"},
                       membership=[{"name": "node-a", "syncthing_id": "OLD"}])
        self.assertTrue(smsync.record_device_id(st, "node-a", "DEV1"))
        self.assertEqual(st.set_syncthing_id_calls, [("node-a", "DEV1")])
        self.assertEqual(len(st.set_syncthing_id_calls), 1)
        self.assertEqual(st.membership[0]["syncthing_id"], "DEV1")


if __name__ == "__main__":
    unittest.main()
