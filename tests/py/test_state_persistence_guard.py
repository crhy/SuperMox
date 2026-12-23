#!/usr/bin/env python3
"""Per-function guards for the node-state persistence of src/supermox/state.py.

test_joind.py, test_join_cli.py, test_onion.py and test_corosync_cluster.py
only drive the module end to end; a per-function word-boundary grep over
tests/py finds ZERO references to _b64d, _write_json, _read_json, my_endpoints,
used_invite_ids, mark_invite_used, _local_arch, _dump_keys, _load_keys,
_dump_invite, _load_invite, _dump_nonces or _load_nonces, and no
tests/py/test_state.py ever existed in this checkout. Each helper turns bytes
or dicts into one of the JSON files under $SUPERMOX_ETC (or back), so a silent
regression corrupts a node's own state: keys written unquoted, a private
_keys list leaking into invites.json, or a nonce file that cannot be loaded.
Pinned offline here: stdlib only, tempfile.mkdtemp dirs, never /etc/supermox.
"""

import json
import os
import platform
import tempfile
import unittest
from unittest import mock

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import invite as invite_mod
from supermox import joinproto, secret
from supermox import state as state_mod

ZERO_PHRASE = "abandon " * 11 + "about"


def _derived_sample():
    """A derived dict exactly as NodeState keeps it (phrase + entropy)."""
    derived = secret.derive(ZERO_PHRASE)
    derived["entropy"] = secret.entropy(ZERO_PHRASE)
    return derived


class WriteReadJsonTests(unittest.TestCase):
    """_write_json / _read_json: the atomic, mode-pinned JSON both ways."""

    def setUp(self):
        self.base = tempfile.mkdtemp()

    def path(self, name):
        return os.path.join(self.base, name)

    def test_write_json_mode_0600(self):
        """Default mode is 0600 even when the process umask would allow more."""
        p = self.path("obj.json")
        state_mod._write_json(p, {"a": 1})
        self.assertEqual(os.stat(p).st_mode & 0o777, 0o600)

    def test_write_json_explicit_mode_override(self):
        """An explicit mode= is honoured (measured: 0o644 comes back 0o644)."""
        p = self.path("loose.json")
        state_mod._write_json(p, {}, mode=0o644)
        self.assertEqual(os.stat(p).st_mode & 0o777, 0o644)

    def test_write_json_sorted_and_indented_text(self):
        """The file text is json.dumps(obj, indent=2, sort_keys=True)."""
        p = self.path("sorted.json")
        state_mod._write_json(p, {"b": 2, "a": 1})
        with open(p, "r") as f:
            self.assertEqual(f.read(), '{\n  "a": 1,\n  "b": 2\n}')

    def test_write_json_no_tmp_left_behind(self):
        """The os.replace() rename leaves no "path.tmp" litter."""
        p = self.path("atomic.json")
        state_mod._write_json(p, {"a": 1})
        self.assertFalse(os.path.exists(p + ".tmp"))
        self.assertTrue(os.path.exists(p))

    def test_read_json_absent_is_none(self):
        """An absent file returns None (the FileNotFoundError is caught)."""
        self.assertIsNone(state_mod._read_json(self.path("nope.json")))

    def test_read_json_present_round_trips(self):
        """A written file parses back equal."""
        p = self.path("rt.json")
        state_mod._write_json(p, {"b": 2, "a": 1})
        self.assertEqual(state_mod._read_json(p), {"a": 1, "b": 2})


class B64PairTests(unittest.TestCase):
    """_b64 / _b64d: every stored byte value goes through this pair."""

    def test_pair_round_trip(self):
        self.assertEqual(state_mod._b64(b"\x01\x02"), "AQI=")
        self.assertEqual(state_mod._b64d("AQI="), b"\x01\x02")


class DumpLoadKeysTests(unittest.TestCase):
    """_dump_keys / _load_keys: the cluster.keys file, base64 but never the phrase."""

    def setUp(self):
        self.derived = {
            "overlay_prefix": "fd12:3400:0000::/48",
            "cluster_id": b"\xaa" * 16,
            "join_key": b"\x01\x02",
            "invite_key": b"\x11" * 32,
            "wg_psk": b"\x22" * 32,
            "entropy": b"\x33" * 16,
        }

    def test_dump_keys_shape_and_base64(self):
        """v:1 is added, overlay_prefix stays verbatim, bytes become base64."""
        dumped = state_mod._dump_keys(self.derived)
        self.assertEqual(
            set(dumped),
            {"v", "overlay_prefix", "cluster_id", "join_key", "invite_key",
             "wg_psk", "entropy"},
        )
        self.assertEqual(dumped["v"], 1)
        self.assertEqual(dumped["overlay_prefix"], "fd12:3400:0000::/48")
        self.assertEqual(dumped["join_key"], "AQI=")
        for name in ("cluster_id", "invite_key", "wg_psk", "entropy"):
            self.assertIsInstance(dumped[name], str)
            self.assertEqual(state_mod._b64d(dumped[name]), self.derived[name])

    def test_load_keys_exact_round_trip(self):
        """_load_keys(_dump_keys(derived)) == derived for a real derivation."""
        derived = _derived_sample()
        self.assertEqual(state_mod._load_keys(state_mod._dump_keys(derived)),
                         derived)

    def test_dump_keys_never_contains_phrase(self):
        """The 12-word phrase appears nowhere in the serialized keys file."""
        dumped = state_mod._dump_keys(_derived_sample())
        serialized = json.dumps(dumped)
        self.assertNotIn(ZERO_PHRASE, serialized)
        self.assertNotIn(" ".join(ZERO_PHRASE.split()), serialized)


class DumpLoadInviteTests(unittest.TestCase):
    """_dump_invite / _load_invite: public parts only, the _keys list never."""

    def setUp(self):
        self.derived = _derived_sample()
        self.inv = invite_mod.create(self.derived, ["10.0.0.1:8743"],
                                     b"\x05" * 16, now=1000000)

    def test_dump_invite_public_parts_only(self):
        """Exactly the public parts are serialised; no keys/_keys member."""
        dumped = state_mod._dump_invite(self.inv)
        self.assertEqual(
            set(dumped),
            {"invite_id", "expiry", "token", "cluster_id",
             "signer_fingerprint", "endpoints"},
        )
        self.assertNotIn("keys", dumped)
        self.assertNotIn("_keys", dumped)

    def test_dump_invite_base64s_the_bytes(self):
        """Every byte field is base64; endpoints and expiry stay as they were."""
        dumped = state_mod._dump_invite(self.inv)
        for name in ("invite_id", "token", "cluster_id", "signer_fingerprint"):
            self.assertEqual(dumped[name], state_mod._b64(self.inv[name]))
        self.assertEqual(dumped["expiry"], self.inv["expiry"])
        self.assertEqual(dumped["endpoints"], ["10.0.0.1:8743"])

    def test_load_invite_exact_inverse(self):
        """_load_invite rebuilds the public invite with raw bytes back."""
        loaded = state_mod._load_invite(state_mod._dump_invite(self.inv))
        self.assertNotIn("_keys", loaded)
        self.assertEqual(set(loaded),
                         set(self.inv) - {"_keys"})
        for name in ("invite_id", "token", "cluster_id", "signer_fingerprint"):
            self.assertIsInstance(loaded[name], bytes)
            self.assertEqual(loaded[name], self.inv[name])
        self.assertEqual(loaded["expiry"], self.inv["expiry"])
        self.assertEqual(loaded["endpoints"], self.inv["endpoints"])


class DumpLoadNoncesTests(unittest.TestCase):
    """_dump_nonces / _load_nonces: window pruning, base64 keys, skip don't raise."""

    def setUp(self):
        self.now = 2000000
        self.window = joinproto.NONCE_WINDOW

    def test_dump_nonces_base64_keys_and_window_pruning(self):
        """Keys are base64 of the raw nonce; t < now - NONCE_WINDOW is dropped."""
        seen = {b"new": self.now - 10, b"old": self.now - (self.window + 1)}
        dumped = state_mod._dump_nonces(seen, now=self.now)
        self.assertEqual(dumped,
                         {"v": 1, "nonces": {"bmV3": self.now - 10}})

    def test_dump_nonces_window_boundary_kept(self):
        """An entry exactly at the window cutoff survives the dump."""
        dumped = state_mod._dump_nonces(
            {b"edge": self.now - self.window}, now=self.now)
        self.assertEqual(dumped["nonces"],
                         {state_mod._b64(b"edge"): self.now - self.window})

    def test_load_nonces_skips_malformed_key(self):
        """A non-base64 key is skipped, NOT loaded as an empty nonce.

        This assertion drove the one state.py fix in this change: at tip
        b833238 _load_nonces kept {"!!!": now-10} as {b"": now-10}, because
        plain b64decode silently drops non-alphabet characters instead of
        raising. Measured before the fix: {b'': 1999990}.
        """
        data = {"v": 1, "nonces": {"!!!": self.now - 10}}
        self.assertEqual(state_mod._load_nonces(data, now=self.now), {})

    def test_load_nonces_skips_non_int_time(self):
        """A non-integer time is skipped rather than raising."""
        data = {"v": 1, "nonces": {"bmV3": "notanint"}}
        self.assertEqual(state_mod._load_nonces(data, now=self.now), {})

    def test_load_nonces_skips_stale_entry(self):
        """An entry older than the replay window is dropped on load too."""
        data = {"v": 1, "nonces": {"bmV3": self.now - (self.window + 1)}}
        self.assertEqual(state_mod._load_nonces(data, now=self.now), {})

    def test_load_nonces_good_entry_keyed_by_raw_bytes(self):
        """The surviving entry is keyed by the raw nonce BYTES, not the text."""
        data = {"v": 1, "nonces": {"bmV3": self.now - 10}}
        self.assertEqual(state_mod._load_nonces(data, now=self.now),
                         {b"new": self.now - 10})

    def test_load_nonces_missing_nonces_member(self):
        """No "nonces" member loads as an empty set, not a raise."""
        self.assertEqual(state_mod._load_nonces({"v": 1}, now=self.now), {})


class LocalArchTests(unittest.TestCase):
    """_local_arch: uname -m, never raises, never blank."""

    def test_local_arch_matches_platform_machine(self):
        arch = state_mod._local_arch()
        self.assertEqual(arch, platform.machine())
        self.assertNotEqual(arch, "")
        self.assertIsInstance(arch, str)


class BaseDirTests(unittest.TestCase):
    """base_dir(): $SUPERMOX_ETC wins, else DEFAULT_BASE; NodeState(base=) uses base."""

    def test_env_wins(self):
        with mock.patch.dict(os.environ, {"SUPERMOX_ETC": "/x/mine"}):
            self.assertEqual(state_mod.base_dir(), "/x/mine")

    def test_default_base(self):
        with mock.patch.dict(os.environ):
            os.environ.pop("SUPERMOX_ETC", None)
            self.assertEqual(state_mod.base_dir(), state_mod.DEFAULT_BASE)
            self.assertEqual(state_mod.NodeState().base,
                             state_mod.DEFAULT_BASE)

    def test_explicit_base_wins_over_env(self):
        tmp = tempfile.mkdtemp()
        with mock.patch.dict(os.environ, {"SUPERMOX_ETC": "/x/not-used"}):
            self.assertEqual(state_mod.NodeState(base=tmp).base, tmp)
        self.assertNotEqual(state_mod.NodeState(base=tmp).base,
                            state_mod.DEFAULT_BASE)
        self.assertEqual(state_mod.NodeState(base=tmp).path("keys"),
                         os.path.join(tmp, "cluster.keys"))


class NodeStateInviteBookkeepingTests(unittest.TestCase):
    """my_endpoints / used_invite_ids / mark_invite_used on a tmp-dir NodeState."""

    def setUp(self):
        self.base = tempfile.mkdtemp()
        self.state = state_mod.NodeState(base=self.base)

    def test_my_endpoints_without_membership_is_empty(self):
        """No membership at all means no advertised endpoints."""
        self.assertEqual(self.state.my_endpoints(), [])

    def test_used_invite_ids_returns_fresh_copy(self):
        """Mutating the returned set must not touch the node's state."""
        first = self.state.used_invite_ids()
        first.add("aGk=")
        self.assertEqual(self.state.used_invite_ids(), set())
        self.assertIsNot(self.state.used_invite_ids(),
                         self.state.used_invite_ids())

    def test_mark_invite_used_grows_used_drops_open_and_saves(self):
        """used gains the base64 id, open loses it, and invites.json agrees."""
        derived = _derived_sample()
        inv = invite_mod.create(derived, ["10.0.0.1:8743"], b"\x05" * 16,
                                now=1000000)
        key = state_mod._b64(inv["invite_id"])
        self.state.open_invites[key] = inv

        self.state.mark_invite_used(inv["invite_id"])

        self.assertEqual(self.state.used_invites, {key})
        self.assertEqual(self.state.open_invites, {})
        self.assertEqual(self.state.used_invite_ids(), {key})
        with open(os.path.join(self.base, "invites.json"), "r") as f:
            on_disk = json.load(f)
        self.assertEqual(on_disk["used"], [key])
        self.assertEqual(on_disk["open"], [])

    def test_mark_invite_used_of_unknown_id_still_records(self):
        """An id that was never open is still recorded, and never crashes."""
        unknown = state_mod._b64(b"never-opened")
        self.state.mark_invite_used(b"never-opened")
        self.assertEqual(self.state.used_invite_ids(), {unknown})
        with open(os.path.join(self.base, "invites.json"), "r") as f:
            self.assertEqual(json.load(f)["used"], [unknown])


if __name__ == "__main__":
    unittest.main()
