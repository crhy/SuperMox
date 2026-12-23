"""Tests for supermox.identity (node keypairs and the identity.json file contract).

Scratch paths live under tempfile.TemporaryDirectory only: no network, no
syncthing, no /home, no root, ZERO systemd.  The two tamper self-tests copy
src/supermox/identity.py next to the scratch copy and never touch the source;
the source md5 is pinned before and after every tamper.
"""

import base64
import hashlib
import importlib.util
import json
import os
import stat
import tempfile
import unittest

from nacl.public import PrivateKey as X25519Private
from nacl.signing import SigningKey

from supermox import identity

KEYS = ("wg_priv", "wg_pub", "ed_priv", "ed_pub")
SOURCE_MD5 = "58de47b32dd5d805c4b2ceaf5a590257"
SOURCE_PATH = os.path.abspath(identity.__file__)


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
    """The file contract's mode pin; raises AssertionError when it fails."""
    mode = stat.S_IMODE(os.stat(path).st_mode)
    assert mode == 0o600, "saved mode is %s, not 0o600" % oct(mode)


def assert_fingerprint_contract(fp: bytes, ed_pub: bytes) -> None:
    """The fingerprint contract's pin; raises AssertionError when it fails."""
    assert len(fp) == 16, "fingerprint is %d bytes, not 16" % len(fp)
    assert fp == hashlib.sha256(ed_pub).digest()[:16]


class SourceMd5Tests(unittest.TestCase):
    def test_source_md5_pinned(self):
        # identity.py must NOT be edited; re-checked around each tamper run.
        self.assertEqual(
            hashlib.md5(source_text().encode("utf-8")).hexdigest(), SOURCE_MD5
        )


class NewIdentityTests(unittest.TestCase):
    def test_exactly_four_keys_of_32_raw_bytes(self):
        ident = identity.new_identity()
        self.assertEqual(set(ident), set(KEYS))
        self.assertEqual(len(ident), 4)
        for key in KEYS:
            self.assertIsInstance(ident[key], bytes)
            self.assertEqual(len(ident[key]), 32)

    def test_wg_pub_is_x25519_public_key_of_wg_priv(self):
        ident = identity.new_identity()
        priv = X25519Private(ident["wg_priv"])
        self.assertEqual(bytes(priv.public_key), ident["wg_pub"])

    def test_ed_pub_is_verify_key_of_ed_priv(self):
        ident = identity.new_identity()
        signing = SigningKey(ident["ed_priv"])
        self.assertEqual(bytes(signing.verify_key), ident["ed_pub"])

    def test_two_calls_differ_in_every_key(self):
        a = identity.new_identity()
        b = identity.new_identity()
        for key in KEYS:
            self.assertNotEqual(a[key], b[key])


class FingerprintTests(unittest.TestCase):
    def test_exact_16_bytes_equals_sha256_prefix(self):
        ed_pub = identity.new_identity()["ed_pub"]
        fp = identity.fingerprint(ed_pub)
        self.assertIsInstance(fp, bytes)
        self.assertEqual(len(fp), 16)
        self.assertEqual(fp, hashlib.sha256(ed_pub).digest()[:16])

    def test_stable_and_distinct_per_key(self):
        a = identity.new_identity()
        b = identity.new_identity()
        self.assertEqual(
            identity.fingerprint(a["ed_pub"]), identity.fingerprint(a["ed_pub"])
        )
        self.assertNotEqual(
            identity.fingerprint(a["ed_pub"]), identity.fingerprint(b["ed_pub"])
        )


class SaveLoadContractTests(unittest.TestCase):
    def save_under_permissive_umask(self, ident: dict, path: str) -> None:
        prev = os.umask(0o022)
        try:
            identity.save(ident, path)
        finally:
            os.umask(prev)

    def test_save_is_json_with_exactly_four_base64_string_keys(self):
        ident = identity.new_identity()
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "identity.json")
            self.save_under_permissive_umask(ident, path)
            with open(path, "r") as f:
                data = json.load(f)
            self.assertEqual(set(data), set(KEYS))
            self.assertEqual(len(data), 4)
            for key in KEYS:
                self.assertIsInstance(data[key], str)
                decoded = base64.b64decode(data[key])
                self.assertEqual(decoded, ident[key])
                # Canonical base64 round-trip, not sloppy padding.
                self.assertEqual(base64.b64encode(decoded).decode("ascii"), data[key])

    def test_save_mode_is_exactly_0600_under_permissive_umask(self):
        ident = identity.new_identity()
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "identity.json")
            self.save_under_permissive_umask(ident, path)
            assert_mode_0600(path)

    def test_save_leaves_no_tmp_file_in_dir(self):
        ident = identity.new_identity()
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "identity.json")
            self.save_under_permissive_umask(ident, path)
            self.assertEqual(os.listdir(d), ["identity.json"])
            self.assertNotIn("identity.json.tmp", os.listdir(d))

    def test_load_round_trips_equal_to_saved_identity(self):
        ident = identity.new_identity()
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "identity.json")
            self.save_under_permissive_umask(ident, path)
            self.assertEqual(identity.load(path), ident)

    def test_load_missing_path_raises_file_not_found(self):
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaises(FileNotFoundError):
                identity.load(os.path.join(d, "absent-identity.json"))


class TamperSelfTests(unittest.TestCase):
    """Scratch COPIES of identity.py must break the pins; the source is never touched."""

    def tamper_source(self) -> None:
        before = hashlib.md5(source_text().encode("utf-8")).hexdigest()
        self.assertEqual(before, SOURCE_MD5)

    def check_md5_unchanged(self) -> None:
        self.assertEqual(
            hashlib.md5(source_text().encode("utf-8")).hexdigest(), SOURCE_MD5
        )

    def test_tamper_a_missing_chmod_makes_the_mode_pin_fail(self):
        # Measured fact: dropping ONLY the chmod line keeps 0600, because
        # os.open already requests 0o600.  The 0644-under-umask-022 bug the
        # task describes needs the atomic-write gate gone as well: the
        # tamper loosens the os.open mode to 0o644 AND drops the chmod.
        text = source_text()
        self.tamper_source()
        tampered = text.replace(
            "os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)",
            "os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)",
        )
        self.assertNotEqual(tampered, text)
        tampered = tampered.replace("    os.chmod(path, 0o600)\n", "")
        self.assertNotEqual(tampered, text)
        self.assertNotEqual(
            hashlib.md5(tampered.encode("utf-8")).hexdigest(), SOURCE_MD5
        )
        mod = load_tampered("identity_tampered_a", tampered)
        ident = mod.new_identity()
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "identity.json")
            prev = os.umask(0o022)
            try:
                mod.save(ident, path)
            finally:
                os.umask(prev)
            self.assertEqual(stat.S_IMODE(os.stat(path).st_mode), 0o644)
            with self.assertRaises(AssertionError):
                assert_mode_0600(path)
        self.check_md5_unchanged()

    def test_tamper_b_full_digest_makes_the_16_byte_pin_fail(self):
        text = source_text()
        self.tamper_source()
        tampered = text.replace(
            "hashlib.sha256(ed_pub).digest()[:16]",
            "hashlib.sha256(ed_pub).digest()",
        )
        self.assertNotEqual(tampered, text)
        self.assertNotEqual(
            hashlib.md5(tampered.encode("utf-8")).hexdigest(), SOURCE_MD5
        )
        mod = load_tampered("identity_tampered_b", tampered)
        ed_pub = identity.new_identity()["ed_pub"]
        fp = mod.fingerprint(ed_pub)
        self.assertEqual(len(fp), 32)
        with self.assertRaises(AssertionError):
            assert_fingerprint_contract(fp, ed_pub)
        self.check_md5_unchanged()


if __name__ == "__main__":
    unittest.main()
