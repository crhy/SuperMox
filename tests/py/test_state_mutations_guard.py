#!/usr/bin/env python3
"""Per-function guards for the never-tested membership/pending mutations of
src/supermox/state.py: remove_member, set_syncthing_id, accept_membership,
take_pending.

A word-boundary grep over tests/ (py AND sh) finds ZERO references to these
four (set_syncthing_id appears only in tests/test-sync-live.sh, a live
two-VM test). create_cluster/add_member/new_invite/save_nonces/trusted_
ed_pubs/find_member/my_name/add_pending ARE driven by test_joind/test_onion/
test_join_cli, so they are not re-tested here; only these four mutations and
their re-sign + persist behaviour are pinned offline: generated keys, a
per-test tempdir as NodeState base, no network, no VMs.
"""

import os
import shutil
import tempfile
import unittest

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import identity, joinproto
from supermox import state as state_mod

ZERO_PHRASE = "abandon " * 11 + "about"


class MutationsBase(unittest.TestCase):
    """A NodeState in a private tempdir holding alice (this node) + bob."""

    def setUp(self):
        self.base = tempfile.mkdtemp(prefix="supermox-state-mut-")
        st = state_mod.NodeState(base=self.base)
        st.create_cluster(ZERO_PHRASE, "alice", ["10.0.0.1:8743"])
        self.identity = st.identity
        bob_ed = identity.new_identity()["ed_pub"]
        st.membership = [
            st.membership[0],
            {
                "name": "bob",
                "wg_pub": state_mod._b64(identity.new_identity()["wg_pub"]),
                "ed_pub": state_mod._b64(bob_ed),
                "overlay_addr": "fd12:3400:0000::2",
                "endpoints": ["10.0.0.2:8743"],
                "arch": "amd64",
                "caps": [],
                "role": "core",
            },
        ]
        st.save()
        self.st = state_mod.NodeState(base=self.base)
        self.st.load()

    def tearDown(self):
        shutil.rmtree(self.base, ignore_errors=True)

    def reload(self):
        """A fresh NodeState over the same base dir, fully loaded."""
        fresh = state_mod.NodeState(base=self.base)
        self.assertTrue(fresh.load())
        return fresh

    def names(self, membership):
        return [m["name"] for m in membership]


class RemoveMemberTests(MutationsBase):
    """remove_member: drop, unknown-name no-op, re-signed and persisted."""

    def test_drop_returns_list_without_the_member(self):
        out = self.st.remove_member("bob")
        self.assertEqual(self.names(out), ["alice"])
        self.assertEqual(self.names(self.st.membership), ["alice"])

    def test_persisted_through_a_fresh_load(self):
        self.st.remove_member("bob")
        fresh = self.reload()
        self.assertEqual(self.names(fresh.membership), ["alice"])
        # the surviving list is the re-signed one, not a stale copy
        self.assertIsNotNone(fresh.signer_ed_pub)

    def test_unknown_name_is_a_noop_with_no_error(self):
        before = [dict(m) for m in self.st.membership]
        out = self.st.remove_member("ghost")
        self.assertEqual(out, before)
        self.assertEqual(self.names(self.reload().membership),
                         ["alice", "bob"])


class SetSyncthingIdTests(MutationsBase):
    """set_syncthing_id: stamps the entry, rejects non-members, persisted."""

    def test_stamps_the_members_entry(self):
        out = self.st.set_syncthing_id("alice", "SYNCH123")
        alice = [m for m in out if m["name"] == "alice"][0]
        self.assertEqual(alice["syncthing_id"], "SYNCH123")

    def test_other_entries_untouched(self):
        self.st.set_syncthing_id("alice", "SYNCH123")
        bob = self.st.find_member("bob")
        self.assertNotIn("syncthing_id", bob)

    def test_non_member_raises_value_error(self):
        with self.assertRaises(ValueError) as cm:
            self.st.set_syncthing_id("ghost", "SYNCH123")
        self.assertIn("'ghost' is not a member of this cluster",
                      str(cm.exception))

    def test_stamp_is_persisted(self):
        self.st.set_syncthing_id("bob", "SYNCH456")
        fresh = self.reload()
        self.assertEqual(fresh.find_member("bob")["syncthing_id"], "SYNCH456")


class TakePendingTests(MutationsBase):
    """take_pending: returns + clears, None for unknown id, persisted."""

    def test_returns_the_record_and_empties_pending(self):
        rid = self.st.add_pending({"kind": "join", "ip": "10.0.0.9"})
        record = self.st.take_pending(rid)
        self.assertEqual(record["ip"], "10.0.0.9")
        self.assertEqual(self.st.pending, {})

    def test_unknown_id_returns_none_without_raising(self):
        self.assertIsNone(self.st.take_pending("nope"))

    def test_take_is_persisted(self):
        rid = self.st.add_pending({"kind": "join"})
        self.st.take_pending(rid)
        self.assertEqual(self.reload().pending, {})

    def test_second_take_of_same_id_is_none(self):
        rid = self.st.add_pending({"kind": "join"})
        self.st.take_pending(rid)
        self.assertIsNone(self.st.take_pending(rid))


class AcceptMembershipTests(MutationsBase):
    """accept_membership: adopt a signed list; reject tampered/untrusted."""

    def signed_by(self, ident, lst):
        return joinproto.sign_membership(lst, ident)

    def test_adopt_a_correctly_signed_list(self):
        wanted = [dict(m) for m in self.st.membership]
        wanted[1]["role"] = "spare"
        signed = self.signed_by(self.identity, wanted)
        adopted = self.st.accept_membership(signed)
        self.assertEqual(adopted, wanted)
        self.assertEqual(self.st.membership, wanted)
        fresh = self.reload()
        self.assertEqual(fresh.membership, wanted)
        self.assertEqual(fresh.signer_ed_pub, self.identity["ed_pub"])

    def test_tampered_signature_raises_bad_signature(self):
        wanted = [dict(m) for m in self.st.membership]
        signed = self.signed_by(self.identity, wanted)
        signed["list"][1]["role"] = "tampered"  # changed after signing
        with self.assertRaises(ValueError) as cm:
            self.st.accept_membership(signed)
        self.assertEqual(str(cm.exception), "bad signature")

    def test_untrusted_signer_raises(self):
        stranger = identity.new_identity()
        signed = self.signed_by(stranger, self.st.membership)
        with self.assertRaises(ValueError) as cm:
            self.st.accept_membership(signed)
        self.assertEqual(str(cm.exception), "signer not in trusted set")

    def test_rejected_change_does_not_adopt_or_persist(self):
        before = [dict(m) for m in self.st.membership]
        stranger = identity.new_identity()
        tampered = [dict(m) for m in before]
        tampered[0]["name"] = "evil-alice"
        signed = self.signed_by(stranger, tampered)
        with self.assertRaises(ValueError):
            self.st.accept_membership(signed)
        self.assertEqual(self.st.membership, before)
        self.assertEqual(self.reload().membership, before)


if __name__ == "__main__":
    unittest.main()
