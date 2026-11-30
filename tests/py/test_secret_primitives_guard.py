#!/usr/bin/env python3
"""Offline guard for the never-tested primitives of supermox.secret (f516).

src/supermox/secret.py already has end-to-end coverage in tests/py/test_secret.py
(zero-vector entropy, checksum/word-count failures, derive()/node_address()
containment, pinned cluster_id/join_key). A word-boundary grep over tests/py
showed ZERO refs for the three primitives pinned here: normalize, _hkdf and
_prefix_bytes. This file guards ONLY those three and never re-drives
derive()/node_address()/validate() end-to-end.

Everything is offline and deterministic: the fixed 12-word zero phrase ("abandon"
x11 + "about") decodes to 16 zero bytes, so every value is reproducible with no
network, no state files and no entropy source. secret.py is protocol constants
(labels and the salt version "must never change"), so it is NOT edited: the test
pins measured behaviour. One measured deviation from a docstring is recorded in
the notes (normalize's docstring promises "Lowercase" but the code preserves
case), not papered over with a code change.
"""
import os
import sys
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

from supermox import secret

ZERO_PHRASE = "abandon " * 11 + "about"
ZERO_ENTROPY = b"\x00" * 16


def independent_hkdf(info: bytes, length: int, e: bytes) -> bytes:
    """HKDF-SHA256 recomputed with the fixed module salt, for comparison."""
    return HKDF(
        algorithm=hashes.SHA256(),
        length=length,
        salt=secret._SALT,
        info=info,
    ).derive(e)


class NormalizeTests(unittest.TestCase):
    """normalize collapses any whitespace run to single spaces and strips."""

    def test_collapses_every_whitespace_run_and_strips(self):
        self.assertEqual(secret.normalize("  a  b\tc\nd "), "a b c d")

    def test_leading_and_trailing_whitespace_is_dropped(self):
        self.assertEqual(secret.normalize("\n\nfoo\t\tbar\n\n"), "foo bar")

    def test_empty_string_stays_empty(self):
        self.assertEqual(secret.normalize(""), "")

    def test_idempotent(self):
        once = secret.normalize("  a   b  c  ")
        self.assertEqual(secret.normalize(once), once)
        self.assertEqual(secret.normalize(secret.normalize(" x \t y ")), "x y")

    def test_case_is_preserved_not_lowercased(self):
        # MEASURED: the code is " ".join(phrase.split()), which keeps case. The
        # docstring says "Lowercase" but the code does NOT lowercase; pin the
        # measured behaviour. The docstring mismatch is recorded in the notes.
        self.assertEqual(secret.normalize("Abandon About"), "Abandon About")
        self.assertEqual(secret.normalize("ZZ TOP"), "ZZ TOP")
        # And it is NOT equal to the lowercased form, which is what a reader
        # would expect from the docstring.
        self.assertNotEqual(secret.normalize("Abandon About"), "abandon about")


class HkdfTests(unittest.TestCase):
    """_hkdf is deterministic, length-exact, label-distinct and salt-fixed."""

    def test_deterministic_for_one_info_and_entropy(self):
        for info, length in secret._LABELS.values():
            a = secret._hkdf(info, length, ZERO_ENTROPY)
            b = secret._hkdf(info, length, ZERO_ENTROPY)
            self.assertEqual(a, b)

    def test_exact_length_for_every_label(self):
        for name, (info, length) in secret._LABELS.items():
            out = secret._hkdf(info, length, ZERO_ENTROPY)
            self.assertEqual(len(out), length, name)

    def test_labels_are_the_named_protocol_pairs(self):
        # _LABELS pairs (info label, length) exactly as the protocol fixes them.
        self.assertEqual(
            secret._LABELS,
            {
                "cluster_id": (b"cluster-id", 16),
                "join_key": (b"join-key", 32),
                "invite_key": (b"invite-key", 32),
                "wg_psk": (b"wireguard-psk", 32),
                "overlay_prefix": (b"overlay-prefix", 5),
            },
        )

    def test_distinct_output_per_info_label(self):
        outs = [secret._hkdf(info, length, ZERO_ENTROPY)
                for info, length in secret._LABELS.values()]
        self.assertEqual(len(set(outs)), len(outs))

    def test_same_length_labels_still_differ(self):
        # join_key and invite_key are both 32 bytes but from different info.
        self.assertNotEqual(
            secret._hkdf(b"join-key", 32, ZERO_ENTROPY),
            secret._hkdf(b"invite-key", 32, ZERO_ENTROPY),
        )

    def test_equals_independent_hkdf_with_fixed_salt(self):
        # Recompute HKDF-SHA256(salt=_SALT, info) with cryptography and compare.
        self.assertEqual(secret._SALT, b"supermox-cluster-v1")
        for info, length in secret._LABELS.values():
            self.assertEqual(
                secret._hkdf(info, length, ZERO_ENTROPY),
                independent_hkdf(info, length, ZERO_ENTROPY),
            )

    def test_different_entropy_gives_different_key(self):
        self.assertNotEqual(
            secret._hkdf(b"join-key", 32, ZERO_ENTROPY),
            secret._hkdf(b"join-key", 32, b"\x01" * 16),
        )


class PrefixBytesTests(unittest.TestCase):
    """_prefix_bytes recovers the 6 ULA prefix bytes from the /48 string."""

    def test_zero_phrase_prefix_is_six_bytes_starting_fd(self):
        pb = secret._prefix_bytes(secret.derive(ZERO_PHRASE))
        self.assertEqual(len(pb), 6)
        self.assertEqual(pb[0], 0xFD)

    def test_tail_equals_overlay_prefix_hkdf(self):
        pb = secret._prefix_bytes(secret.derive(ZERO_PHRASE))
        self.assertEqual(pb[1:], secret._hkdf(b"overlay-prefix", 5, ZERO_ENTROPY))

    def test_zero_phrase_pin_stable_across_two_derives(self):
        a = secret._prefix_bytes(secret.derive(ZERO_PHRASE))
        b = secret._prefix_bytes(secret.derive(ZERO_PHRASE))
        self.assertEqual(a, b)
        self.assertEqual(a.hex(), "fd2131293360")

    def test_works_on_hand_built_prefix_dict(self):
        hand = {"overlay_prefix": "fdde:adbe:ef00::/48"}
        self.assertEqual(secret._prefix_bytes(hand), bytes.fromhex("fddeadbeef00"))
        self.assertEqual(secret._prefix_bytes(hand)[0], 0xFD)

    def test_returns_plain_bytes_from_hex_string(self):
        d = {"overlay_prefix": "fd00:1111:2222::/48"}
        pb = secret._prefix_bytes(d)
        self.assertIsInstance(pb, bytes)
        self.assertEqual(pb, b"\xfd\x00\x11\x11\x22\x22")


if __name__ == "__main__":
    unittest.main()
