"""Tests for supermox.state (NodeState: the files one node keeps under its base dir).

Every NodeState is built with an explicit scratch base under
tempfile.TemporaryDirectory: no network, no syncthing, no /home, no root,
ZERO systemd.  The two tamper self-tests copy src/supermox/state.py into a
scratch dir and never touch the source; the source md5 is pinned before and
after every tamper run.
"""

import base64
import hashlib
import importlib.util
import json
import os
import platform
import stat
import tempfile
import time
import unittest

from supermox import identity as node_identity
from supermox import joinproto, secret
from supermox import state as state_mod

PHRASE = "abandon " * 11 + "about"
SOURCE_MD5 = "1eeb14cd8215929debcb5e09d8cc96ab"
SOURCE_PATH = os.path.abspath(state_mod.__file__)

_FILES = {
    "keys": "cluster.keys",
    "identity": "identity.json",
    "membership": "membership.json",
    "invites": "invites.json",
    "pending": "pending.json",
    "nonces": "nonces.json",
}

_BYTES_KEYS = ("cluster_id", "join_key", "invite_key", "wg_psk", "entropy")
_BYTES_KEY_LEN = {"cluster_id": 16, "join_key": 32, "invite_key": 32,
                  "wg_psk": 32, "entropy": 16}


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def b64d(s: str) -> bytes:
    return base64.b64decode(s)


def source_text() -> str:
    with open(SOURCE_PATH, "r") as f:
        return f.read()


def load_tampered(name: str, text: str):
    """Import `text` as a module named `name` from a scratch dir (source untouched)."""
    with tempfile.TemporaryDirectory() as d:
        path = os.path.join(d, name + ".py")
        with open(path, "w") as f:
            f.write(text)
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        return mod


def assert_mode_0600(path: str) -> None:
    """The cluster.keys mode pin; raises AssertionError when it fails."""
    mode = stat.S_IMODE(os.stat(path).st_mode)
    assert mode == 0o600, "saved mode is %s, not 0o600" % oct(mode)


def assert_membership_rejected(state, forged: dict) -> None:
    """The accept_membership rejection pin; raises AssertionError when the
    rejection is missing or its message is wrong."""
    try:
        state.accept_membership(forged)
    except ValueError as exc:
        assert "signer not in trusted set" in str(exc), str(exc)
        return
    raise AssertionError("a membership signed by an untrusted key was adopted")


class ScratchCase(unittest.TestCase):
    """Scratch base directory wired into every test, cleaned after it."""

    def scratch(self) -> str:
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        return d.name

    def new_state(self, base: str, mod=state_mod) -> "state_mod.NodeState":
        st = mod.NodeState(base=base)
        st.create_cluster(PHRASE, "node1", ["http://10.0.0.1:8743"])
        return st

    def read_json(self, base: str, name: str) -> dict:
        with open(os.path.join(base, name), "r") as f:
            return json.load(f)


class SourceMd5Tests(unittest.TestCase):
    def test_source_md5_pinned(self):
        # state.py must NOT be edited; re-checked around each tamper run.
        self.assertEqual(
            hashlib.md5(source_text().encode("utf-8")).hexdigest(), SOURCE_MD5
        )


class BaseDirTests(ScratchCase):
    def test_supermox_etc_env_wins_else_default(self):
        base = self.scratch()
        prev = os.environ.get("SUPERMOX_ETC")
        try:
            os.environ["SUPERMOX_ETC"] = base
            self.assertEqual(state_mod.base_dir(), base)
            if prev is None:
                del os.environ["SUPERMOX_ETC"]
            else:
                os.environ["SUPERMOX_ETC"] = prev
            self.assertEqual(state_mod.base_dir(), "/etc/supermox")
        finally:
            if prev is None:
                os.environ.pop("SUPERMOX_ETC", None)
            else:
                os.environ["SUPERMOX_ETC"] = prev

    def test_path_joins_under_base(self):
        base = self.scratch()
        st = state_mod.NodeState(base=base)
        for name, fname in _FILES.items():
            self.assertEqual(st.path(name), os.path.join(base, fname))


class CreateClusterContractTests(ScratchCase):
    def test_short_phrase_raises_valueerror(self):
        st = state_mod.NodeState(base=self.scratch())
        with self.assertRaises(ValueError) as ctx:
            st.create_cluster("abandon about", "n", [])
        self.assertIn("12 words", str(ctx.exception))

    def test_bad_checksum_raises_valueerror(self):
        st = state_mod.NodeState(base=self.scratch())
        with self.assertRaises(ValueError) as ctx:
            st.create_cluster("abandon " * 12, "n", [])
        self.assertIn("checksum", str(ctx.exception))

    def test_member_entry_has_exactly_the_contract_keys(self):
        st = self.new_state(self.scratch())
        entry = st.membership[0]
        self.assertEqual(
            set(entry),
            {"name", "wg_pub", "ed_pub", "overlay_addr", "endpoints",
             "arch", "caps", "role"},
        )

    def test_member_entry_values(self):
        base = self.scratch()
        st = self.new_state(base)
        entry = st.membership[0]
        ident = st.identity
        self.assertEqual(entry["name"], "node1")
        self.assertEqual(b64d(entry["wg_pub"]), ident["wg_pub"])
        self.assertEqual(len(b64d(entry["wg_pub"])), 32)
        self.assertEqual(b64d(entry["ed_pub"]), ident["ed_pub"])
        self.assertEqual(
            entry["overlay_addr"], secret.node_address(PHRASE, ident["wg_pub"])
        )
        self.assertEqual(entry["endpoints"], ["http://10.0.0.1:8743"])
        self.assertEqual(entry["arch"], platform.machine())
        self.assertEqual(entry["caps"], [])
        self.assertEqual(entry["role"], "core")

    def test_arch_and_caps_when_passed(self):
        st = state_mod.NodeState(base=self.scratch())
        entry = st.create_cluster(PHRASE, "node2", [], arch="arm64",
                                  caps=["gpu"])
        self.assertEqual(entry["arch"], "arm64")
        self.assertEqual(entry["caps"], ["gpu"])

    def test_wg_endpoint_and_onion_only_when_passed(self):
        plain = state_mod.NodeState(base=self.scratch())
        entry = plain.create_cluster(PHRASE, "n", [])
        self.assertNotIn("wg_endpoint", entry)
        self.assertNotIn("onion", entry)

        armed = state_mod.NodeState(base=self.scratch())
        entry = armed.create_cluster(PHRASE, "n", [],
                                     wg_endpoint="10.0.0.1:51820",
                                     onion="abc.onion")
        self.assertEqual(entry["wg_endpoint"], "10.0.0.1:51820")
        self.assertEqual(entry["onion"], "abc.onion")

    def test_load_fresh_base_returns_true_same_entry(self):
        base = self.scratch()
        st = self.new_state(base)
        entry = st.membership[0]
        st2 = state_mod.NodeState(base=base)
        self.assertTrue(st2.load())
        self.assertEqual(st2.membership, [entry])
        self.assertEqual(st2.signer_ed_pub, st.identity["ed_pub"])

    def test_load_false_without_cluster_keys(self):
        base = self.scratch()
        self.assertFalse(state_mod.NodeState(base=base).load())

        base = self.scratch()
        self.new_state(base)
        os.remove(os.path.join(base, "cluster.keys"))
        st = state_mod.NodeState(base=base)
        self.assertFalse(st.load())
        # missing files are tolerated: the other files still loaded
        self.assertEqual(st.membership[0]["name"], "node1")


class PersistenceTests(ScratchCase):
    def test_all_six_files_exist_with_their_names(self):
        base = self.scratch()
        self.new_state(base)
        present = set(os.listdir(base))
        self.assertEqual(present, set(_FILES.values()))

    def test_keys_and_identity_are_mode_0600_under_permissive_umask(self):
        base = self.scratch()
        prev = os.umask(0o022)
        try:
            self.new_state(base)
        finally:
            os.umask(prev)
        assert_mode_0600(os.path.join(base, "cluster.keys"))
        assert_mode_0600(os.path.join(base, "identity.json"))

    def test_cluster_keys_json_shape_no_phrase_words(self):
        base = self.scratch()
        st = self.new_state(base)
        data = self.read_json(base, "cluster.keys")
        self.assertEqual(data["v"], 1)
        self.assertEqual(data["overlay_prefix"], st.derived["overlay_prefix"])
        self.assertEqual(set(data),
                         {"v", "overlay_prefix"} | set(_BYTES_KEYS))
        for name in _BYTES_KEYS:
            self.assertEqual(len(b64d(data[name])), _BYTES_KEY_LEN[name])
            self.assertEqual(data[name], b64(st.derived[name]))
        with open(os.path.join(base, "cluster.keys"), "r") as f:
            text = f.read()
        for word in PHRASE.split():
            self.assertNotIn(word, text)

    def test_membership_json_verifies_against_trusted_ed_pubs(self):
        base = self.scratch()
        st = self.new_state(base)
        signed = self.read_json(base, "membership.json")
        self.assertEqual(set(signed), {"list", "signature", "signer"})
        lst = joinproto.verify_membership(signed, st.trusted_ed_pubs())
        self.assertEqual(lst, st.membership)
        self.assertEqual(b64d(signed["signer"]), st.identity["ed_pub"])

    def test_invites_json_used_is_sorted(self):
        base = self.scratch()
        st = self.new_state(base)
        ids = [st.new_invite()["invite_id"] for _ in range(3)]
        # mark them used in the reverse of their base64 order
        for inv_id in sorted(ids, key=b64, reverse=True):
            st.mark_invite_used(inv_id)
        used = self.read_json(base, "invites.json")["used"]
        self.assertEqual(used, sorted(used))
        self.assertEqual(set(used), {b64(i) for i in ids})

    def test_nonces_keeps_fresh_prunes_old(self):
        base = self.scratch()
        st = self.new_state(base)
        now = int(time.time())
        fresh = b"\x01" * 16
        stale = b"\x02" * 16
        st.seen_nonces = {fresh: now, stale: now - joinproto.NONCE_WINDOW - 1}
        st.save_nonces()
        data = self.read_json(base, "nonces.json")
        self.assertEqual(data["v"], 1)
        self.assertEqual(set(data["nonces"]), {b64(fresh)})
        self.assertEqual(data["nonces"][b64(fresh)], now)
        # load() prunes the stale nonce again
        st2 = state_mod.NodeState(base=base)
        self.assertTrue(st2.load())
        self.assertEqual(st2.seen_nonces, {fresh: now})


class MembershipApiTests(ScratchCase):
    def test_add_member_duplicate_raises_exact_text(self):
        base = self.scratch()
        st = self.new_state(base)
        dup = dict(st.membership[0], name="node1")
        with self.assertRaises(ValueError) as ctx:
            st.add_member(dup)
        self.assertEqual(str(ctx.exception),
                         "member 'node1' already in the cluster")

    def test_set_syncthing_id_unknown_name_raises_exact_text(self):
        base = self.scratch()
        st = self.new_state(base)
        with self.assertRaises(ValueError) as ctx:
            st.set_syncthing_id("ghost", "abc")
        self.assertEqual(str(ctx.exception),
                         "'ghost' is not a member of this cluster")

    def test_membership_re_signed_after_each_op(self):
        base = self.scratch()
        st = self.new_state(base)
        sig = self.read_json(base, "membership.json")["signature"]

        other = node_identity.new_identity()
        entry = {"name": "node2", "wg_pub": b64(other["wg_pub"]),
                 "ed_pub": b64(other["ed_pub"]), "endpoints": [],
                 "arch": "amd64", "caps": [], "role": "joiner"}
        lst = st.add_member(entry)
        self.assertEqual([m["name"] for m in lst], ["node1", "node2"])
        signed = self.read_json(base, "membership.json")
        self.assertNotEqual(signed["signature"], sig)
        joinproto.verify_membership(signed, st.trusted_ed_pubs())
        sig = signed["signature"]

        st.set_syncthing_id("node2", "sync-id")
        signed = self.read_json(base, "membership.json")
        self.assertNotEqual(signed["signature"], sig)
        joinproto.verify_membership(signed, st.trusted_ed_pubs())
        sig = signed["signature"]

        lst = st.remove_member("node2")
        self.assertEqual([m["name"] for m in lst], ["node1"])
        signed = self.read_json(base, "membership.json")
        self.assertNotEqual(signed["signature"], sig)
        joinproto.verify_membership(signed, st.trusted_ed_pubs())

    def test_accept_membership_rejects_forged_signer(self):
        base = self.scratch()
        st = self.new_state(base)
        stranger = node_identity.new_identity()
        forged = joinproto.sign_membership(
            [{"name": "evil", "wg_pub": b64(stranger["wg_pub"]),
              "ed_pub": b64(stranger["ed_pub"]), "endpoints": [],
              "arch": "amd64", "caps": [], "role": "core"}], stranger)
        with self.assertRaises(ValueError) as ctx:
            st.accept_membership(forged)
        self.assertEqual(str(ctx.exception), "signer not in trusted set")

    def test_accept_membership_rejects_tampered_list(self):
        base = self.scratch()
        st = self.new_state(base)
        signed = joinproto.sign_membership(
            [dict(m) for m in st.membership], st.identity)
        signed["list"][0]["name"] = "evil"
        with self.assertRaises(ValueError) as ctx:
            st.accept_membership(signed)
        self.assertEqual(str(ctx.exception), "bad signature")

    def test_accept_membership_adopts_valid_change(self):
        base = self.scratch()
        st = self.new_state(base)
        other = node_identity.new_identity()
        lst = [dict(m) for m in st.membership]
        lst.append({"name": "node2", "wg_pub": b64(other["wg_pub"]),
                    "ed_pub": b64(other["ed_pub"]), "endpoints": [],
                    "arch": "amd64", "caps": [], "role": "joiner"})
        signed = joinproto.sign_membership(lst, st.identity)
        adopted = st.accept_membership(signed)
        self.assertEqual(adopted, lst)
        st2 = state_mod.NodeState(base=base)
        self.assertTrue(st2.load())
        self.assertEqual(st2.membership, lst)


class InviteApiTests(ScratchCase):
    def test_new_invite_stored_under_b64_id(self):
        base = self.scratch()
        st = self.new_state(base)
        inv = st.new_invite()
        self.assertEqual(set(st.open_invites), {b64(inv["invite_id"])})
        self.assertEqual(st.open_invites[b64(inv["invite_id"])]["token"],
                         inv["token"])
        data = self.read_json(base, "invites.json")
        self.assertEqual([e["invite_id"] for e in data["open"]],
                         [b64(inv["invite_id"])])

    def test_mark_invite_used_moves_the_id(self):
        base = self.scratch()
        st = self.new_state(base)
        inv = st.new_invite()
        st.mark_invite_used(inv["invite_id"])
        self.assertEqual(st.used_invite_ids(), {b64(inv["invite_id"])})
        self.assertEqual(st.open_invites, {})
        st2 = state_mod.NodeState(base=base)
        self.assertTrue(st2.load())
        self.assertEqual(st2.used_invites, {b64(inv["invite_id"])})
        self.assertEqual(st2.open_invites, {})

    def test_pending_round_trip(self):
        base = self.scratch()
        st = self.new_state(base)
        request_id = st.add_pending({"name": "joiner", "decision": "open"})
        self.assertEqual(len(b64d(request_id)), 8)
        self.assertNotEqual(request_id, st.add_pending({"name": "other"}))
        data = self.read_json(base, "pending.json")
        self.assertIn(request_id, data["pending"])
        record = st.take_pending(request_id)
        self.assertEqual(record, {"name": "joiner", "decision": "open"})
        self.assertIsNone(st.take_pending(request_id))
        data = self.read_json(base, "pending.json")
        self.assertNotIn(request_id, data["pending"])

    def test_my_name_rules(self):
        base = self.scratch()
        st = self.new_state(base)
        self.assertEqual(st.my_name(), "node1")

        other = node_identity.new_identity()
        foreign = dict(st.membership[0], name="other",
                       ed_pub=b64(other["ed_pub"]))
        st.membership = [foreign, st.membership[0]]
        self.assertEqual(st.my_name(), "node1")
        st.membership = [foreign]
        self.assertEqual(st.my_name(), "other")
        st.membership = []
        self.assertIsNone(st.my_name())


class TamperSelfTests(ScratchCase):
    """Scratch COPIES of state.py must break the pins; the source is never touched."""

    def check_md5_unchanged(self) -> None:
        self.assertEqual(
            hashlib.md5(source_text().encode("utf-8")).hexdigest(), SOURCE_MD5
        )

    def test_tamper_a_missing_chmod_makes_the_mode_pin_fail(self):
        # Measured fact: dropping ONLY the chmod line keeps 0600, because
        # os.open already requests the mode.  The 0644-under-umask-022 bug
        # the task describes needs the atomic-write mode gate gone too: the
        # tamper loosens the os.open mode to 0o644 AND drops the chmod.
        text = source_text()
        self.check_md5_unchanged()
        tampered = text.replace(
            "os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)",
            "os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)",
        )
        self.assertNotEqual(tampered, text)
        tampered = tampered.replace("    os.chmod(path, mode)\n", "")
        self.assertNotEqual(tampered, text)
        self.assertNotEqual(
            hashlib.md5(tampered.encode("utf-8")).hexdigest(), SOURCE_MD5
        )
        mod = load_tampered("state_tampered_a", tampered)
        base = self.scratch()
        prev = os.umask(0o022)
        try:
            self.new_state(base, mod=mod)
        finally:
            os.umask(prev)
        keys = os.path.join(base, "cluster.keys")
        self.assertEqual(stat.S_IMODE(os.stat(keys).st_mode), 0o644)
        with self.assertRaises(AssertionError):
            assert_mode_0600(keys)
        self.check_md5_unchanged()

    def test_tamper_b_dropped_verify_adopted_forged_membership(self):
        text = source_text()
        self.check_md5_unchanged()
        tampered = text.replace(
            "lst = joinproto.verify_membership(signed, self.trusted_ed_pubs())",
            "lst = signed[\"list\"]",
        )
        self.assertNotEqual(tampered, text)
        self.assertNotEqual(
            hashlib.md5(tampered.encode("utf-8")).hexdigest(), SOURCE_MD5
        )
        mod = load_tampered("state_tampered_b", tampered)
        base = self.scratch()
        st = self.new_state(base, mod=mod)
        stranger = node_identity.new_identity()
        forged = joinproto.sign_membership(
            [{"name": "evil", "wg_pub": b64(stranger["wg_pub"]),
              "ed_pub": b64(stranger["ed_pub"]), "endpoints": [],
              "arch": "amd64", "caps": [], "role": "core"}], stranger)
        adopted = st.accept_membership(forged)
        self.assertEqual(adopted, forged["list"])
        self.assertEqual([m["name"] for m in st.membership], ["evil"])
        with self.assertRaises(AssertionError):
            assert_membership_rejected(st, forged)
        self.check_md5_unchanged()


if __name__ == "__main__":
    unittest.main()
