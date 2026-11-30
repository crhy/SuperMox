#!/usr/bin/env python3
"""Offline guard for the never-tested pure helpers of supermox_manager.ops.cluster:
parse_rows and endpoint_from_interfaces (f534).

A word-boundary grep over tests/ finds ZERO references to these two names. The
other cluster helpers (option_params, join_command, the create/invite/decide/core
commands, page_actions, core_allowed, age_text, log_time, option_text, cluster_row,
node_rows, log, cluster_tasks, parse_members, parse_pending, run_shell, _arg)
already carry test refs, and the join-cli helpers are guarded in
test_join_cli_helpers_guard.py (f531), so only these two are guarded here.

cluster.py imports offline (json/re/time and `from . import terminal`; no GTK,
no network, no PVE call, nothing runs at import), so each helper is called
directly on plain values. The pins are what the code measured when re-probed at
this tip before writing the asserts: parse_rows projects ONLY the named keys
(missing key -> None, extra key dropped), returns None for garbage, for a dict
where a list was expected and for a non-dict row, and [] for an empty list;
endpoint_from_interfaces skips loopback (127.x, 169.254.x, 0.0.0.0) and IPv6,
drops a /nnn network prefix, tries the cidr field after address, and returns ""
when nothing usable is found. Nothing here needs root, a network, or a PVE call.
"""
import os
import sys
import unittest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager.ops import cluster


class ParseRowsTests(unittest.TestCase):
    """parse_rows(text, keys): the projected rows, or None when text is not one."""

    def test_projects_only_named_keys_missing_becomes_none_extra_dropped(self):
        self.assertEqual(
            cluster.parse_rows(
                '[{"name":"a","role":"core","extra":9},{"name":"b"}]',
                ("name", "role")),
            [{"name": "a", "role": "core"}, {"name": "b", "role": None}])

    def test_non_json_returns_none(self):
        self.assertIsNone(cluster.parse_rows("not json", ("name",)))

    def test_dict_instead_of_list_returns_none(self):
        self.assertIsNone(cluster.parse_rows('{"a":1}', ("name",)))

    def test_non_dict_row_returns_none(self):
        self.assertIsNone(cluster.parse_rows('[1,2]', ("name",)))

    def test_empty_list_is_a_valid_empty_answer(self):
        self.assertEqual(cluster.parse_rows("[]", ("name",)), [])


class EndpointFromInterfacesTests(unittest.TestCase):
    """endpoint_from_interfaces(rows): first usable non-loopback IPv4 host, or ""."""

    def test_no_rows_returns_empty(self):
        self.assertEqual(cluster.endpoint_from_interfaces([]), "")
        self.assertEqual(cluster.endpoint_from_interfaces(None), "")

    def test_none_address_returns_empty(self):
        self.assertEqual(cluster.endpoint_from_interfaces([{"address": None}]), "")

    def test_loopback_addresses_are_skipped(self):
        self.assertEqual(cluster.endpoint_from_interfaces([{"address": "127.0.0.1"}]), "")
        self.assertEqual(cluster.endpoint_from_interfaces([{"address": "169.254.1.1"}]), "")
        self.assertEqual(cluster.endpoint_from_interfaces([{"address": "0.0.0.0"}]), "")

    def test_slash_prefix_is_dropped(self):
        self.assertEqual(
            cluster.endpoint_from_interfaces([{"address": "10.0.0.5/24"}]),
            "10.0.0.5")

    def test_cidr_field_is_tried_too(self):
        self.assertEqual(
            cluster.endpoint_from_interfaces([{"cidr": "172.16.0.2/16"}]),
            "172.16.0.2")

    def test_ipv6_is_skipped_and_the_next_ipv4_wins(self):
        self.assertEqual(
            cluster.endpoint_from_interfaces(
                [{"address": "fe80::1"}, {"address": "192.168.1.7"}]),
            "192.168.1.7")


if __name__ == "__main__":
    unittest.main()
