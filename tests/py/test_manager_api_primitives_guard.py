#!/usr/bin/env python3
"""Offline guard for the pure transport helpers of supermox_manager.api (f504).

These helpers are the half of the PVE-compatible client that never opens a
socket: segment/volume quote a URL path segment versus a volume id (the node
parses volumes as a raw path, so a percent-encoded ':' is rejected), _form
serialises API parameters (PVE list options travel comma-separated), guest_path
names a guest's REST path, _transport_error renders a connection failure the
safe way, human_bytes sizes a value for humans, and Client._multipart_prefix
builds the form-data head of an upload. A word-boundary grep over tests/py
showed zero refs for all seven before this file (the live client is exercised
over a Mock transport in test_manager_api.py, never these pure helpers).

No network, TLS, GTK or root: every call is a plain function on a plain value.
The task forbids editing api.py to make a test pass; a real bug would be
recorded in the notes, not papered over here.
"""
import os
import sys
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager import api
from supermox_manager.api import Client


class SegmentVolumeTests(unittest.TestCase):
    """segment escapes '/' and ':'; volume keeps them literal (safe=":/")."""

    def test_segment_percent_encodes_colon_and_slash(self):
        self.assertEqual(api.segment("/a b"), "%2Fa%20b")
        self.assertEqual(api.segment("a:b"), "a%3Ab")

    def test_volume_keeps_colon_and_slash_literal(self):
        self.assertEqual(api.volume("lvm:srv/disk"), "lvm:srv/disk")

    def test_volume_escapes_only_unsafe_characters(self):
        self.assertEqual(api.volume("a b"), "a%20b")
        # ':' and '/' stay, a space does not.
        self.assertEqual(api.volume("a:b/c d"), "a:b/c%20d")

    def test_segment_and_volume_differ_on_the_slash(self):
        # The one difference the whole guard is about.
        self.assertEqual(api.segment("a/b"), "a%2Fb")
        self.assertEqual(api.volume("a/b"), "a/b")

    def test_both_stringify_non_strings(self):
        self.assertEqual(api.segment(12), "12")
        self.assertEqual(api.volume(12), "12")


class FormTests(unittest.TestCase):
    """_form joins list/tuple values with ',' and passes scalars through."""

    def test_list_and_tuple_join_with_comma(self):
        out = api._form({"a": [1, 2], "b": ("x", "y")})
        self.assertEqual(out["a"], "1,2")
        self.assertEqual(out["b"], "x,y")

    def test_scalars_pass_through_unchanged(self):
        out = api._form({"s": "str", "i": 5, "b": True, "n": None})
        self.assertEqual(out["s"], "str")
        self.assertEqual(out["i"], 5)
        self.assertIs(out["b"], True)
        self.assertIsNone(out["n"])

    def test_returns_a_new_dict_not_the_argument(self):
        src = {"a": [1, 2]}
        out = api._form(src)
        self.assertIsNot(out, src)
        self.assertEqual(src, {"a": [1, 2]})  # source untouched

    def test_empty_params_gives_empty_dict(self):
        self.assertEqual(api._form({}), {})


class GuestPathTests(unittest.TestCase):
    """guest_path builds /nodes/<seg(node)>/<type>/<int(vmid)>, type-checked."""

    def test_qemu_path_uses_segment_and_int_vmid(self):
        self.assertEqual(
            api.guest_path({"type": "qemu", "node": "n1", "vmid": "123"}),
            "/nodes/n1/qemu/123")

    def test_lxc_path_is_accepted(self):
        self.assertEqual(
            api.guest_path({"type": "lxc", "node": "n1", "vmid": 42}),
            "/nodes/n1/lxc/42")

    def test_node_is_percent_encoded(self):
        self.assertEqual(
            api.guest_path({"type": "qemu", "node": "n/1", "vmid": 1}),
            "/nodes/n%2F1/qemu/1")

    def test_bad_type_raises_value_error(self):
        with self.assertRaises(ValueError):
            api.guest_path({"type": "storage", "node": "n", "vmid": 1})

    def test_missing_type_raises_value_error(self):
        with self.assertRaises(ValueError):
            api.guest_path({"node": "n", "vmid": 1})


class TransportErrorTests(unittest.TestCase):
    """_transport_error collapses, caps and prefixes the exception text."""

    def test_reason_is_collapsed_to_one_line(self):
        exc = OSError("connect\n  timed\tout   on port")
        self.assertEqual(
            api._transport_error(exc),
            "Cannot reach the node over HTTPS: OSError (connect timed out on port)")

    def test_empty_reason_gives_bare_type_name(self):
        self.assertEqual(
            api._transport_error(ValueError()),
            "Cannot reach the node over HTTPS: ValueError")

    def test_reason_is_capped_at_120_characters(self):
        exc = OSError("x" * 200)
        detail = "Cannot reach the node over HTTPS: OSError (" + "x" * 120 + ")"
        self.assertEqual(api._transport_error(exc), detail)

    def test_prefix_is_always_the_https_sentence(self):
        self.assertTrue(
            api._transport_error(RuntimeError("boom")).startswith(
                "Cannot reach the node over HTTPS: "))


class HumanBytesTests(unittest.TestCase):
    """human_bytes runs the B/KiB/MiB/GiB/TiB ladder with one decimal."""

    def test_zero_and_empty_are_zero_bytes(self):
        self.assertEqual(api.human_bytes(0), "0.0 B")
        self.assertEqual(api.human_bytes(""), "0.0 B")
        self.assertEqual(api.human_bytes(None), "0.0 B")

    def test_first_step_of_each_unit(self):
        self.assertEqual(api.human_bytes(1024), "1.0 KiB")
        self.assertEqual(api.human_bytes(1024 ** 2), "1.0 MiB")
        self.assertEqual(api.human_bytes(5 * 1024 ** 3), "5.0 GiB")

    def test_float_input_and_string_number(self):
        self.assertEqual(api.human_bytes("1024"), "1.0 KiB")
        self.assertEqual(api.human_bytes(1023), "1023.0 B")

    def test_tib_terminates_the_ladder(self):
        # Anything past TiB still reports in TiB, never a fake PB.
        self.assertEqual(api.human_bytes(1024 ** 4), "1.0 TiB")
        self.assertEqual(api.human_bytes(4000 * 1024 ** 4), "4000.0 TiB")

    def test_format_is_one_decimal(self):
        self.assertEqual(api.human_bytes(1536), "1.5 KiB")


class MultipartPrefixTests(unittest.TestCase):
    """Client._multipart_prefix builds the field parts + octet-stream head."""

    def test_returns_utf8_bytes(self):
        self.assertIsInstance(
            Client._multipart_prefix("B", {}, "f.bin"), bytes)

    def test_one_field_part_per_entry(self):
        prefix = Client._multipart_prefix(
            "BOUND", {"action": "upload", "n": 1}, "f.bin").decode("utf-8")
        self.assertIn(
            '--BOUND\r\nContent-Disposition: form-data; name="action"\r\n'
            '\r\nupload\r\n', prefix)
        self.assertIn(
            '--BOUND\r\nContent-Disposition: form-data; name="n"\r\n'
            '\r\n1\r\n', prefix)

    def test_filename_part_carries_octet_stream(self):
        prefix = Client._multipart_prefix("B", {}, "f.bin").decode("utf-8")
        self.assertIn(
            '--B\r\nContent-Disposition: form-data; name="filename"; '
            'filename="f.bin"\r\n'
            "Content-Type: application/octet-stream\r\n\r\n", prefix)

    def test_filename_escaping_backslash_and_quote(self):
        # a backslash and a double quote in the name are escaped.
        prefix = Client._multipart_prefix("B", {}, 'a\\b"c').decode("utf-8")
        self.assertIn('filename="a\\\\b\\"c"', prefix)

    def test_no_fields_gives_only_the_filename_part(self):
        prefix = Client._multipart_prefix("B", {}, "x").decode("utf-8")
        self.assertTrue(prefix.startswith('--B\r\nContent-Disposition: form-data; name="filename"'))

    def test_is_a_static_method_no_instance_needed(self):
        self.assertTrue(isinstance(
            Client.__dict__["_multipart_prefix"], staticmethod))


if __name__ == "__main__":
    unittest.main()
