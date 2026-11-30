#!/usr/bin/env python3
"""Offline guard for the text-parsing layer of supermox.corosync_cluster (f500).

The four functions pinned here are the half of the module that never talks
to a cluster: wg_pub_bytes normalises the WireGuard public key for the
membership comparison (state.identity holds raw bytes, membership.json holds
base64 text - a comparison that skips it calls a member a stranger),
count_nodes and nodelist_names read a corosync.conf, and node_name names
this node after its hostname. A word-boundary grep over tests/ showed zero
refs for all four before this file. Every fixture is a plain file in a
temporary directory: never /etc/corosync, no root, no corosync, no pmxcfs.
The live half of the module is already excerpted by tests/test-init-corosync.sh
(f425) and tests/py/test_corosync_cluster.py and stays out of this guard.
"""
import os
import sys
import tempfile
import unittest
from unittest import mock

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox import corosync_cluster

TWO_NODE_CONF = """totem {
    config_version: 2
    version: 2
}
quorum {
    provider: corosync_votequorum
}
nodelist {
    node {
        name: node1
        nodeid: 1
        ring0_addr: fd00::1
    }
    node {
        name: node-2_x
        nodeid: 2
        ring0_addr: fd00::2
    }
}
"""


class Paths:
    """A temporary directory for fixture files (never /etc/corosync)."""

    def __init__(self, test):
        self.tmp = tempfile.TemporaryDirectory()
        test.addCleanup(self.tmp.cleanup)

    def write(self, name, text):
        path = os.path.join(self.tmp.name, name)
        with open(path, "w") as fh:
            fh.write(text)
        return path

    def missing(self, name="absent.conf"):
        """A path that cannot be read: it is not there."""
        return os.path.join(self.tmp.name, name)


class WgPubBytesTests(unittest.TestCase):
    """The membership comparison normaliser (measured on this tip)."""

    def test_raw_bytes_pass_through_unchanged(self):
        # state.identity holds the key as raw bytes.
        self.assertEqual(corosync_cluster.wg_pub_bytes(b"\x01\x02"),
                         b"\x01\x02")

    def test_base64_text_is_decoded(self):
        # membership.json stores the same key as base64 text (state._b64).
        self.assertEqual(corosync_cluster.wg_pub_bytes("AQI="), b"\x01\x02")

    def test_junk_text_becomes_empty(self):
        # validate=True: junk that is not base64 at all is no member's key.
        self.assertEqual(corosync_cluster.wg_pub_bytes("!!"), b"")
        self.assertEqual(corosync_cluster.wg_pub_bytes("not base64!"), b"")

    def test_none_becomes_empty(self):
        self.assertEqual(corosync_cluster.wg_pub_bytes(None), b"")


class CountNodesTests(unittest.TestCase):
    def setUp(self):
        self.paths = Paths(self)

    def test_two_node_conf_counts_two(self):
        path = self.paths.write("corosync.conf", TWO_NODE_CONF)
        self.assertEqual(corosync_cluster.count_nodes(path), 2)

    def test_node_entries_outside_nodelist_still_count(self):
        # The match is ^\\s*node\\s*\\{ over the WHOLE file, so a stray node
        # block outside any nodelist is counted too (measured: counts 2).
        path = self.paths.write("stray.conf",
                                "totem { version: 2 }\nnode { x }\nnode { x }\n")
        self.assertEqual(corosync_cluster.count_nodes(path), 2)

    def test_unreadable_path_counts_zero(self):
        self.assertEqual(corosync_cluster.count_nodes(self.paths.missing()), 0)


class NodelistNamesTests(unittest.TestCase):
    def setUp(self):
        self.paths = Paths(self)

    def test_two_node_conf_names_in_order(self):
        path = self.paths.write("corosync.conf", TWO_NODE_CONF)
        self.assertEqual(corosync_cluster.nodelist_names(path),
                         ["node1", "node-2_x"])

    def test_values_are_kept_verbatim_not_sanitised(self):
        # nodelist_names reads the conf; sanitising node names is the job
        # of sanitise_node_name (pinned in test_corosync_cluster.py), not here.
        path = self.paths.write("odd.conf",
                                "nodelist {\n"
                                "  node {\n"
                                "    name: node.two~x\n"
                                "    nodeid: 1\n"
                                "  }\n"
                                "}\n")
        self.assertEqual(corosync_cluster.nodelist_names(path), ["node.two~x"])

    def test_no_nodelist_block_returns_empty(self):
        path = self.paths.write("no-nodelist.conf",
                                "totem { version: 2 }\n"
                                "node { name: nope }\n"
                                "node { name: nope2 }\n")
        self.assertEqual(corosync_cluster.nodelist_names(path), [])
        # ... while the plain count still sees both entries.
        self.assertEqual(corosync_cluster.count_nodes(path), 2)

    def test_unreadable_path_returns_empty(self):
        self.assertEqual(corosync_cluster.nodelist_names(self.paths.missing()),
                         [])

    def test_node_block_after_the_nodelist_is_never_captured(self):
        # The walk stops at the brace matching nodelist's own '{'.
        path = self.paths.write("after.conf",
                                "nodelist {\n"
                                "  node {\n"
                                "    name: node1\n"
                                "    nodeid: 1\n"
                                "  }\n"
                                "}\n"
                                "node {\n"
                                "  name: nope\n"
                                "  nodeid: 9\n"
                                "}\n")
        self.assertEqual(corosync_cluster.nodelist_names(path), ["node1"])
        self.assertEqual(corosync_cluster.count_nodes(path), 2)


class NodeNameTests(unittest.TestCase):
    """node_name names this node after its hostname (PVE keys nodes by it)."""

    def test_hostname_becomes_the_sanitised_node_name(self):
        with mock.patch.object(corosync_cluster.socket, "gethostname",
                               return_value="node-1.local"):
            name = corosync_cluster.node_name(None)  # state is not read
        self.assertEqual(name, corosync_cluster.sanitise_node_name(
            "node-1.local"))
        self.assertEqual(name, "node-1-local")


if __name__ == "__main__":
    unittest.main()
