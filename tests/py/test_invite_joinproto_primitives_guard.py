"""Offline guards for the never-tested primitives of the join stack.

These are the small encoding/shape helpers that create_invite / parse /
verify, sign_membership, seal_for_joiner and the Cluster machinery depend on,
but that no existing test names directly:

  invite._b32_decode / invite._build_uri
  joinproto._canonical / joinproto._b64s
  onion.is_onion_address
  locator._utc_day
  gossip._wellformed

Everything here is offline: bytes, dicts and strings only.  No network, no
key material, no crypto.  The values are the ones measured against the code
as it ships; they are assertions about the code, not a re-derivation of it.
"""

import base64
import datetime
import unittest

from supermox import gossip
from supermox import invite
from supermox import joinproto
from supermox import locator
from supermox import onion


class InviteB32Tests(unittest.TestCase):
    """invite._b32_decode round-trips invite._b32 and unpads no-padding input."""

    def test_b32_sample_value(self):
        """The measured lowercase RFC 2638 encoding, no padding."""
        self.assertEqual(invite._b32(b"\x00\x11\x22"), "aaise")

    def test_decode_sample(self):
        """_b32_decode turns the measured sample back into its bytes."""
        self.assertEqual(invite._b32_decode("aaise"), b"\x00\x11\x22")

    def test_round_trip_various_lengths(self):
        """_b32_decode(_b32(b)) == b across every byte length (pad math)."""
        for n in range(0, 17):
            data = bytes(range(n))
            self.assertEqual(invite._b32_decode(invite._b32(data)), data,
                             "round-trip broke at length %d" % n)

    def test_unpad_math_explicit(self):
        """The decoder pads exactly as the code documents: (8 - len%8) % 8."""
        for n in range(0, 17):
            data = bytes(range(n))
            encoded = invite._b32(data)          # lowercase, no padding
            pad = "=" * ((8 - len(encoded) % 8) % 8)
            # Feeding the un-padded text plus its computed pad decodes back.
            self.assertEqual(
                base64.b32decode(encoded.upper() + pad), data)
            self.assertEqual(invite._b32_decode(encoded), data)


class InviteBuildUriTests(unittest.TestCase):
    """invite._build_uri emits the exact supermox://join URI."""

    INVITE = {
        "cluster_id": b"\xaa",
        "invite_id": b"\xbb",
        "expiry": 1700000000,
        "token": b"\xcc",
        "signer_fingerprint": b"\xdd",
        "endpoints": ["onion/abc:443"],
    }

    def test_exact_uri(self):
        """The measured URI string, one e= per endpoint, quote(ep, safe='')."""
        self.assertEqual(
            invite._build_uri(dict(self.INVITE)),
            "supermox://join?v=1&c=vi&i=xm&x=1700000000"
            "&t=zq&f=3u&e=onion%2Fabc%3A443")

    def test_one_e_per_endpoint(self):
        """Each endpoint becomes its own percent-quoted e= field."""
        invite_dict = dict(self.INVITE)
        invite_dict["endpoints"] = ["a b", "c/d"]
        uri = invite._build_uri(invite_dict)
        self.assertEqual(uri.count("&e="), 2)
        self.assertIn("&e=a%20b", uri)
        self.assertIn("&e=c%2Fd", uri)

    def test_no_endpoints_has_no_e(self):
        """An invite with no endpoints carries no e= field."""
        invite_dict = dict(self.INVITE)
        invite_dict["endpoints"] = []
        uri = invite._build_uri(invite_dict)
        self.assertNotIn("e=", uri)


class JoinProtoCanonicalTests(unittest.TestCase):
    """joinproto._canonical is sorted, compact, utf-8 bytes."""

    def test_sorted_keys_compact_bytes(self):
        """The measured canonical form: sort_keys, no spaces, bytes."""
        self.assertEqual(
            joinproto._canonical({"b": 2, "a": {"d": 1, "c": None}}),
            b'{"a":{"c":null,"d":1},"b":2}')

    def test_returns_bytes(self):
        """_canonical hands back utf-8 bytes, not a str."""
        out = joinproto._canonical({"x": 1})
        self.assertIsInstance(out, bytes)
        self.assertEqual(out, b'{"x":1}')

    def test_key_order_invariant(self):
        """Insertion order never changes the bytes: keys are sorted."""
        a = joinproto._canonical({"a": 1, "b": 2, "c": 3})
        b = joinproto._canonical({"c": 3, "a": 1, "b": 2})
        self.assertEqual(a, b'{"a":1,"b":2,"c":3}')
        self.assertEqual(a, b)


class JoinProtoB64sTests(unittest.TestCase):
    """joinproto._b64s is plain base64 into an ascii str."""

    def test_sample(self):
        """The measured value for the two high bytes."""
        self.assertEqual(joinproto._b64s(b"\xfb\xff"), "+/8=")

    def test_is_ascii_str(self):
        """_b64s returns a str, not bytes."""
        self.assertIsInstance(joinproto._b64s(b"\x00"), str)


class OnionAddressTests(unittest.TestCase):
    """onion.is_onion_address accepts only well-formed Tor v3 addresses."""

    def valid_local(self):
        """A lowercase base32 local part encoding 35 bytes (== 56 chars)."""
        return base64.b32encode(b"\x00" * 35).decode("ascii").lower().rstrip("=")

    def test_valid_v3_true(self):
        """A 56-char lowercase base32 local part plus .onion is accepted."""
        local = self.valid_local()
        self.assertEqual(len(local), 56)
        self.assertTrue(onion.is_onion_address(local + ".onion"))

    def test_wrong_local_length_false(self):
        """A local part of the wrong length is rejected (measured sample)."""
        self.assertFalse(onion.is_onion_address("example1234.onion"))

    def test_too_short_false(self):
        """A one-char local part is rejected."""
        self.assertFalse(onion.is_onion_address("x.onion"))

    def test_missing_suffix_false(self):
        """The .onion label is required."""
        self.assertFalse(onion.is_onion_address(self.valid_local()))

    def test_uppercase_local_false(self):
        """The local part must be lowercase base32 (measured edge)."""
        self.assertFalse(onion.is_onion_address(self.valid_local().upper()
                                                + ".onion"))


class LocatorUtcDayTests(unittest.TestCase):
    """locator._utc_day maps a POSIX timestamp to its UTC calendar day."""

    def test_measured_day(self):
        """1700000000 is 2023-11-14 UTC."""
        self.assertEqual(locator._utc_day(1700000000),
                         datetime.date(2023, 11, 14))

    def test_none_is_today_never_frozen(self):
        """_utc_day(None) is today's UTC date, compared to the live clock."""
        self.assertEqual(locator._utc_day(None),
                         datetime.datetime.now(datetime.timezone.utc).date())


class GossipWellformedTests(unittest.TestCase):
    """gossip._wellformed checks the record shape, keys node/endpoints/seq/time/sig."""

    GOOD = {"node": "n", "endpoints": ["e"], "seq": 1, "time": 2, "sig": "s"}

    def test_good_record_true(self):
        """A record with every field of the right type is well-formed."""
        self.assertTrue(gossip._wellformed(dict(self.GOOD)))

    def test_node_non_str_false(self):
        bad = dict(self.GOOD)
        bad["node"] = 1
        self.assertFalse(gossip._wellformed(bad))

    def test_endpoints_non_list_false(self):
        bad = dict(self.GOOD)
        bad["endpoints"] = "e"
        self.assertFalse(gossip._wellformed(bad))

    def test_seq_bool_false(self):
        bad = dict(self.GOOD)
        bad["seq"] = True
        self.assertFalse(gossip._wellformed(bad))

    def test_time_float_false(self):
        bad = dict(self.GOOD)
        bad["time"] = 2.0
        self.assertFalse(gossip._wellformed(bad))

    def test_sig_non_str_false(self):
        bad = dict(self.GOOD)
        bad["sig"] = 123
        self.assertFalse(gossip._wellformed(bad))

    def test_empty_false(self):
        """A bare dict carries no fields (the key is 'time', not 'timestamp')."""
        self.assertFalse(gossip._wellformed({}))


if __name__ == "__main__":
    unittest.main()
