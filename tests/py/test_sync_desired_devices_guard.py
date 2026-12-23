#!/usr/bin/env python3
"""Per-function guard for the never-tested desired_devices() of src/supermox/sync.py.

A word-boundary grep over tests/py pins every other sync-config helper
already (test_sync_config_guard.py pins home_for, device_address, is_full_copy,
synced_members, folder_id, desired_folders and folder_body; test_sync.py pins
home_root and home_folders) except exactly one module-level function of
sync.py: desired_devices, the Syncthing "devices" list builder. It only ever
ran inside reconcile() end to end, where a wrong entry hides behind a full
round trip. Pin it alone here -- offline, stdlib only, plain dict membership
entries.
"""

import os
import unittest

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import sync as sync_mod


def _member(name, syncthing_id=None, overlay_addr="fd00::1", **extra):
    """A membership entry as desired_devices sees it (only the keys it uses)."""
    entry = {"name": name,
             "overlay_addr": overlay_addr}
    if syncthing_id is not None:
        entry["syncthing_id"] = syncthing_id
    entry.update(extra)
    return entry


class DesiredDevicesLocalNodeExclusion(unittest.TestCase):
    """A node never lists itself as a device."""

    def test_local_entry_absent_others_present_once(self):
        membership = [
            _member("alpha", "aaaa"),
            _member("beta", "bbbb"),
            _member("gamma", "cccc"),
        ]
        out = sync_mod.desired_devices(membership, "beta")
        names = [d["name"] for d in out]
        self.assertNotIn("beta", names)
        self.assertEqual(sorted(names), ["alpha", "gamma"])
        # every other synced member appears exactly once
        self.assertEqual(names.count("alpha"), 1)
        self.assertEqual(names.count("gamma"), 1)

    def test_only_local_member_yields_empty_list(self):
        membership = [_member("solo", "zzzz")]
        self.assertEqual(sync_mod.desired_devices(membership, "solo"), [])


class DesiredDevicesUnsyncedSkipped(unittest.TestCase):
    """A member with no syncthing_id never becomes a device entry."""

    def test_missing_syncthing_id_dropped(self):
        membership = [
            _member("with-id", "aaaa"),
            _member("no-id", None),
        ]
        out = sync_mod.desired_devices(membership, "with-id")
        self.assertEqual([d["name"] for d in out], [])

    def test_empty_syncthing_id_dropped(self):
        membership = [
            _member("with-id", "aaaa"),
            _member("empty-id", ""),
        ]
        out = sync_mod.desired_devices(membership, "with-id")
        self.assertEqual([d["name"] for d in out], [])


class DesiredDevicesSyncModeIgnored(unittest.TestCase):
    """Unlike desired_folders, the device set is NOT full-copy only.

    A member that has a syncthing_id is reachable and must be listed even
    when it is a selective or untrusted (non-full-copy) member.
    """

    def test_selective_and_untrusted_still_devices(self):
        membership = [
            _member("full", "aaaa"),
            _member("phone", "bbbb", sync_mode="selective"),
            _member("backup", "cccc", sync_mode="untrusted"),
        ]
        out = sync_mod.desired_devices(membership, "full")
        names = [d["name"] for d in out]
        self.assertIn("phone", names)
        self.assertIn("backup", names)

    def test_non_full_copy_without_id_still_skipped(self):
        # sync_mode does not rescue a member that has no syncthing_id.
        membership = [_member("phone", None, sync_mode="selective")]
        self.assertEqual(sync_mod.desired_devices(membership, "other"), [])


class DesiredDevicesEntryShape(unittest.TestCase):
    """Exact entry shape: deviceID, name, port_forwarded False, one address."""

    def test_shape_for_bare_overlay_addr(self):
        membership = [_member("alpha", "aaaa", overlay_addr="fd00::1")]
        out = sync_mod.desired_devices(membership, "someone-else")
        self.assertEqual(len(out), 1)
        entry = out[0]
        self.assertEqual(entry["deviceID"], "aaaa")
        self.assertEqual(entry["name"], "alpha")
        self.assertIs(entry["port_forwarded"], False)
        self.assertEqual(entry["addresses"], ["tcp://[fd00::1]:22000"])
        self.assertEqual(set(entry), {"deviceID", "name", "addresses",
                                      "port_forwarded"})

    def test_bare_address_wrapped_with_default_port(self):
        membership = [_member("alpha", "aaaa", overlay_addr="fd00::2")]
        out = sync_mod.desired_devices(membership, "local")
        self.assertEqual(out[0]["addresses"], ["tcp://[fd00::2]:22000"])

    def test_scheme_address_verbatim(self):
        membership = [_member("alpha", "aaaa",
                              overlay_addr="http://10.0.0.5:8384")]
        out = sync_mod.desired_devices(membership, "local")
        self.assertEqual(out[0]["addresses"], ["http://10.0.0.5:8384"])


class DesiredDevicesOrdering(unittest.TestCase):
    """The list is sorted by deviceID, not by input order."""

    def test_sorted_by_device_id_not_input_order(self):
        membership = [
            _member("zulu", "z3"),
            _member("mike", "m2"),
            _member("alpha", "a1"),
        ]
        out = sync_mod.desired_devices(membership, "nobody")
        self.assertEqual([d["deviceID"] for d in out], ["a1", "m2", "z3"])
        self.assertEqual([d["name"] for d in out], ["alpha", "mike", "zulu"])


if __name__ == "__main__":
    unittest.main()
