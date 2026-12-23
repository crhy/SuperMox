#!/usr/bin/env python3
"""Per-function guard for the never-tested seal and wg-config helpers of
src/supermox/joind.py.

A word-boundary grep over tests/py and tests/*.sh pins every other
module-level helper of joind.py except exactly seven: seal_for_joiner,
open_from_member, seal_core_ack, wg_initd_path, _apply_wg_conf_logged,
_drop_legacy_conf and _peer_wg_endpoint. All of them only ever ran inside a
full join over a real TCP socket (test_joind.py), where a wrong byte hides
behind the round trip. open_core_ack is pinned there only (line 1005), so it
is used here as the opening end of one seal_core_ack round trip and not
guarded on its own.

Pin them alone here -- offline (nacl + stdlib, no network, no daemon), with
fresh identity.new_identity() keypairs and a scratch dir under build/.
"""

import base64
import logging
import os
import shutil
import tempfile
import unittest
from unittest import mock

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from nacl.exceptions import CryptoError

from supermox import identity
from supermox import joinproto
from supermox import joind
from supermox import state as node_state

REPO = os.path.dirname(os.path.dirname(os.path.dirname(
    os.path.abspath(__file__))))
BUILD = os.path.join(REPO, "build")


def _scratch(tag: str) -> str:
    """A scratch dir under the repo's build/ (never /tmp)."""
    os.makedirs(BUILD, exist_ok=True)
    path = tempfile.mkdtemp(prefix="joind-seal-guard-%s-" % tag, dir=BUILD)
    return path


class CurveSealRoundTrip(unittest.TestCase):
    """seal_for_joiner / open_from_member: only the joiner reads it, only the
    member wrote it."""

    OBJ = {
        "t": "invite_ack",
        "keys": {"join_key": "aB+/=", "wg_psk": "x" * 8},
        "nested": {"list": [1, "two", {"unicode": "café \u2603 \U0001f600"}],
                   "unicode_name": "node-\u00e4\u00f6\u00fc \u5c4b"},
        "empty": [],
    }

    def test_round_trip_returns_exactly_the_object(self):
        member = identity.new_identity()
        joiner = identity.new_identity()
        blob = joind.seal_for_joiner(member, joiner["wg_pub"], self.OBJ)
        self.assertIsInstance(blob, bytes)
        # sealed, not serialized in the clear
        self.assertNotIn(b"cafe", blob)
        opened = joind.open_from_member(joiner, member["wg_pub"], blob)
        self.assertEqual(opened, self.OBJ)

    def test_tampered_blob_fails_the_mac(self):
        member = identity.new_identity()
        joiner = identity.new_identity()
        blob = joind.seal_for_joiner(member, joiner["wg_pub"], self.OBJ)
        for pos in (0, len(blob) // 2, len(blob) - 1):
            tampered = blob[:pos] + bytes([blob[pos] ^ 0x01]) + blob[pos + 1:]
            with self.subTest(pos=pos), self.assertRaises(CryptoError):
                joind.open_from_member(joiner, member["wg_pub"], tampered)

    def test_blob_from_another_member_is_rejected(self):
        """The curve check pins the writer: some other node's wg_priv cannot
        produce a blob this joiner opens."""
        member = identity.new_identity()
        impostor = identity.new_identity()
        joiner = identity.new_identity()
        blob = joind.seal_for_joiner(impostor, joiner["wg_pub"], self.OBJ)
        with self.assertRaises(CryptoError):
            joind.open_from_member(joiner, member["wg_pub"], blob)


class SealCoreAck(unittest.TestCase):
    """seal_core_ack wraps seal_for_joiner; open_core_ack decodes the key."""

    CONF = ("[MAIN]\ntottem pestopp term\n"
            "version: 2\ntransport: udpu\n")
    AUTHKEY = bytes(range(256)) * 2
    NAME = "SuperMox \u00e9cole"

    def test_sealed_frame_contents(self):
        member = identity.new_identity()
        joiner = identity.new_identity()
        blob = joind.seal_core_ack(member, joiner["wg_pub"], self.CONF,
                                   self.AUTHKEY, self.NAME)
        raw = joind.open_from_member(joiner, member["wg_pub"], blob)
        self.assertEqual(raw["v"], joinproto.VERSION)
        self.assertEqual(raw["t"], joinproto.CORE_ACK_T)
        self.assertEqual(raw["corosync_conf"], self.CONF)
        self.assertEqual(raw["corosync_authkey"],
                         base64.b64encode(self.AUTHKEY).decode())
        self.assertEqual(raw["cluster_name"], self.NAME)

    def test_open_core_ack_decodes_the_authkey(self):
        member = identity.new_identity()
        joiner = identity.new_identity()
        blob = joind.seal_core_ack(member, joiner["wg_pub"], self.CONF,
                                   self.AUTHKEY, self.NAME)
        ack = joind.open_core_ack(joiner, member["wg_pub"], blob)
        self.assertEqual(ack, {
            "corosync_conf": self.CONF,
            "corosync_authkey": self.AUTHKEY,
            "cluster_name": self.NAME,
        })


class WgInitdPath(unittest.TestCase):
    """SUPERMOX_WG_INITD overrides the service script; the real path does not
    move when it is unset."""

    def test_env_override(self):
        with mock.patch.dict(os.environ, {"SUPERMOX_WG_INITD": "/srv/wg.sh"}):
            self.assertEqual(joind.wg_initd_path(), "/srv/wg.sh")

    def test_default_when_unset(self):
        env = dict(os.environ)
        env.pop("SUPERMOX_WG_INITD", None)
        with mock.patch.dict(os.environ, env, clear=True):
            self.assertEqual(joind.wg_initd_path(), joind.WG_INITD_PATH)
            self.assertEqual(joind.WG_INITD_PATH, "/etc/init.d/supermox-wg")

    def test_empty_env_falls_back_to_default(self):
        with mock.patch.dict(os.environ, {"SUPERMOX_WG_INITD": ""}):
            self.assertEqual(joind.wg_initd_path(), joind.WG_INITD_PATH)


class PeerWgEndpoint(unittest.TestCase):
    """A member with no wg_endpoint: first join endpoint's host at 51820."""

    def test_ipv4_host_at_the_wg_port(self):
        self.assertEqual(joind._peer_wg_endpoint(
            {"endpoints": ["10.0.0.5:8743"]}), "10.0.0.5:51820")

    def test_first_endpoint_wins(self):
        self.assertEqual(joind._peer_wg_endpoint(
            {"endpoints": ["10.0.0.5:8743", "10.0.0.9:8743"]}),
            "10.0.0.5:51820")

    def test_ipv6_host_gets_brackets(self):
        self.assertEqual(joind._peer_wg_endpoint(
            {"endpoints": ["[fd12:3456::1]:8743"]}), "[fd12:3456::1]:51820")

    def test_bare_ipv6_host_needs_brackets_to_be_a_host(self):
        """parse_endpoint reads an unbracketed IPv6 as host:port (documented),
        so only the bracketed form yields the [host]:51820 shape."""
        self.assertEqual(joind._peer_wg_endpoint(
            {"endpoints": ["[fd12:3456::1]:8743"]}), "[fd12:3456::1]:51820")

    def test_no_endpoint_advertised(self):
        self.assertEqual(joind._peer_wg_endpoint({}), "")
        self.assertEqual(joind._peer_wg_endpoint({"endpoints": []}), "")


class DropLegacyConf(unittest.TestCase):
    """_drop_legacy_conf clears <state dir>/wg0.conf, once the new config
    exists, and never touches the new location."""

    def setUp(self):
        self.base = _scratch("legacy")
        self.addCleanup(shutil.rmtree, self.base, True)
        self.state = node_state.NodeState(base=self.base)

    def test_removes_the_legacy_config_next_to_the_new_one(self):
        old = os.path.join(self.base, joind.WG_CONF_NAME)
        with open(old, "w") as fh:
            fh.write("[Interface]\n")
        new = os.path.join(self.base, "nodes", "node-a", joind.WG_CONF_NAME)
        os.makedirs(os.path.dirname(new))
        with open(new, "w") as fh:
            fh.write("[Interface]\n")
        joind._drop_legacy_conf(self.state, new)
        self.assertFalse(os.path.exists(old))
        self.assertTrue(os.path.exists(new))

    def test_keeps_the_file_when_legacy_is_the_path(self):
        path = os.path.join(self.base, joind.WG_CONF_NAME)
        with open(path, "w") as fh:
            fh.write("[Interface]\n")
        joind._drop_legacy_conf(self.state, path)
        self.assertTrue(os.path.exists(path))

    def test_absent_legacy_config_is_a_silent_noop(self):
        new = os.path.join(self.base, "nodes", "node-b", joind.WG_CONF_NAME)
        os.makedirs(os.path.dirname(new))
        with open(new, "w") as fh:
            fh.write("[Interface]\n")
        joind._drop_legacy_conf(self.state, new)  # no exception
        self.assertTrue(os.path.exists(new))


class ApplyWgConfLogged(unittest.TestCase):
    """_apply_wg_conf_logged runs the stubbed service script and logs the
    outcome on the daemon's logger, never raising."""

    def setUp(self):
        self.dir = _scratch("initd")
        self.addCleanup(shutil.rmtree, self.dir, True)
        self.script = os.path.join(self.dir, "supermox-wg")

    def _stub(self, body: str) -> None:
        with open(self.script, "w") as fh:
            fh.write("#!/bin/sh\n" + body)
        os.chmod(self.script, 0o755)

    def test_success_is_logged_at_info_with_the_script_output(self):
        # the stub records the directory apply_wg_conf handed it, then prints
        # one line the daemon must put in its log.
        envout = os.path.join(self.dir, "env.out")
        self._stub('echo "$SUPERMOX_WG_DIR" > "%s"\n'
                   'echo "overlay reloaded"\n' % envout)
        with mock.patch.dict(os.environ,
                             {"SUPERMOX_WG_INITD": self.script,
                              "SUPERMOX_WG_DIR": self.dir}), \
                self.assertLogs("supermox-joind", level="INFO") as logs:
            joind._apply_wg_conf_logged(action="reload")
        self.assertEqual([r.levelno for r in logs.records],
                         [logging.INFO])
        msg = logs.output[0]
        self.assertIn("%s reload" % self.script, msg)
        self.assertIn("overlay reloaded", msg)
        # the script is told which directory this node's config lives in
        with open(envout) as fh:
            self.assertEqual(fh.read().strip(), self.dir)

    def test_default_action_is_reload(self):
        self._stub('echo "overlay reloaded"\n')
        with mock.patch.dict(os.environ,
                             {"SUPERMOX_WG_INITD": self.script,
                              "SUPERMOX_WG_DIR": self.dir}), \
                self.assertLogs("supermox-joind", level="INFO") as logs:
            joind._apply_wg_conf_logged()
        self.assertIn("reload", logs.output[0])

    def test_nonzero_exit_is_a_warning_with_the_rc(self):
        self._stub('echo "wg-quick: permission denied"\nexit 3\n')
        with mock.patch.dict(os.environ,
                             {"SUPERMOX_WG_INITD": self.script,
                              "SUPERMOX_WG_DIR": self.dir}), \
                self.assertLogs("supermox-joind", level="WARNING") as logs:
            joind._apply_wg_conf_logged(action="reload")
        self.assertEqual([r.levelno for r in logs.records],
                         [logging.WARNING])
        msg = logs.output[0]
        self.assertIn("failed (rc=3)", msg)
        self.assertIn("wg-quick: permission denied", msg)

    def test_missing_script_is_a_warning_telling_the_operator_to_act(self):
        gone = os.path.join(self.dir, "no-such-script")
        with mock.patch.dict(os.environ,
                             {"SUPERMOX_WG_INITD": gone,
                              "SUPERMOX_WG_DIR": self.dir}), \
                self.assertLogs("supermox-joind", level="WARNING") as logs:
            joind._apply_wg_conf_logged(action="reload")
        self.assertEqual([r.levelno for r in logs.records],
                         [logging.WARNING])
        msg = logs.output[0]
        self.assertIn("bring the overlay up by hand", msg)
        self.assertIn(gone, msg)


if __name__ == "__main__":
    unittest.main()
