#!/usr/bin/env python3
"""Per-function guards for the Syncthing-config helpers of src/supermox/sync.py.

test_sync.py covers reconcile() end to end through a FakeApi, so these
helpers only run as part of a whole-cluster round trip. A word-boundary grep
over the test tree shows home_for, device_address, is_full_copy,
synced_members, folder_id, desired_folders, folder_body, stignore_lines,
stignore_file, _devices_changed, _folders_changed and local_device_id have no
direct test at all. Each one is a small pure decision that a reconcile can get
subtly wrong without any single assertion noticing, so they are pinned here
individually -- offline, stdlib only, a tiny FakeApi for local_device_id.
"""

import os
import unittest

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import sync as sync_mod


def _member(name, syncthing_id=None, sync_mode=None, overlay_addr=None):
    """A membership entry as these helpers see it (only the keys they use)."""
    entry = {"name": name,
             "overlay_addr": overlay_addr or ("fd00::%d" % len(name))}
    if syncthing_id:
        entry["syncthing_id"] = syncthing_id
    if sync_mode:
        entry["sync_mode"] = sync_mode
    return entry


class LocalApi:
    """The smallest stand-in for the instance's /rest/system/status.

    local_device_id only ever reads one endpoint, so this carries nothing but
    the status body it should hand back (None means "the call found nothing").
    """

    def __init__(self, status):
        self.status = status

    def get(self, path):
        if path == "%s/system/status" % sync_mod.API_ROOT:
            return self.status
        return None


class HomeForTest(unittest.TestCase):
    """home_for joins the user onto the (overridable) home root."""

    def setUp(self):
        os.environ.pop("SUPERMOX_SYNC_HOME_ROOT", None)

    def tearDown(self):
        os.environ.pop("SUPERMOX_SYNC_HOME_ROOT", None)

    def test_default_root_is_home(self):
        self.assertEqual(sync_mod.home_for("alice"), "/home/alice")

    def test_env_root_is_followed(self):
        os.environ["SUPERMOX_SYNC_HOME_ROOT"] = "/srv/build/f15b/homes"
        self.assertEqual(sync_mod.home_for("bob"),
                         "/srv/build/f15b/homes/bob")

    def test_env_root_applies_to_desired_path_default(self):
        os.environ["SUPERMOX_SYNC_HOME_ROOT"] = "/srv/homes"
        folders = sync_mod.desired_folders(
            [_member("carol", "c-1")],
            [{"users": ["carol"], "ignore": []}],
            local_node="carol")
        self.assertEqual(folders[0]["path"], "/srv/homes/carol")


class DeviceAddressTest(unittest.TestCase):
    """A bare overlay address becomes the BEP address on the default port;
    an address already carrying a scheme is used verbatim (several instances
    on one host cannot share one port)."""

    def test_bare_address_is_wrapped_with_default_port(self):
        self.assertEqual(
            sync_mod.device_address(_member("a", overlay_addr="fd00::1234")),
            "tcp://[fd00::1234]:22000")

    def test_full_address_is_returned_verbatim(self):
        addr = "quic://[fd00::1234]:22001"
        self.assertEqual(
            sync_mod.device_address(_member("a", overlay_addr=addr)), addr)

    def test_scheme_address_is_not_re_wrapped(self):
        addr = "tcp://10.0.0.5:22000"
        self.assertEqual(
            sync_mod.device_address(_member("a", overlay_addr=addr)), addr)


class IsFullCopyTest(unittest.TestCase):
    """Full copy is the default; selective and untrusted opt out."""

    def test_default_is_full(self):
        self.assertTrue(sync_mod.is_full_copy(_member("a")))

    def test_explicit_full_is_full(self):
        self.assertTrue(sync_mod.is_full_copy(_member("a", sync_mode="full")))

    def test_selective_opts_out(self):
        self.assertFalse(
            sync_mod.is_full_copy(_member("phone", sync_mode="selective")))

    def test_untrusted_opts_out(self):
        self.assertFalse(
            sync_mod.is_full_copy(_member("holder", sync_mode="untrusted")))


class SyncedMembersTest(unittest.TestCase):
    """Only members that already carry a Syncthing device id are synced."""

    def test_drops_entries_without_an_id(self):
        members = [_member("a", "id-a"), _member("b"), _member("c", "id-c")]
        kept = sync_mod.synced_members(members)
        self.assertEqual([m["name"] for m in kept], ["a", "c"])

    def test_survivor_set_excludes_the_nameless_entry(self):
        members = [_member("a", "id-a"), _member("newbie"),
                   _member("c", "id-c")]
        names = {m["name"] for m in sync_mod.synced_members(members)}
        self.assertEqual(names, {"a", "c"})
        self.assertNotIn("newbie", names)

    def test_all_unsynced_yields_empty(self):
        self.assertEqual(
            sync_mod.synced_members([_member("x"), _member("y")]), [])


class FolderIdTest(unittest.TestCase):
    def test_id_is_home_prefixed_name(self):
        self.assertEqual(sync_mod.folder_id("alice"), "home-alice")


class DesiredFoldersTest(unittest.TestCase):
    """The share set is every full-copy synced member's id except this node's;
    the folder entry carries the SuperMox fields and the ignore list."""

    def setUp(self):
        os.environ.pop("SUPERMOX_SYNC_HOME_ROOT", None)

    def tearDown(self):
        os.environ.pop("SUPERMOX_SYNC_HOME_ROOT", None)

    def test_share_set_excludes_nonfull_and_local(self):
        members = [
            _member("home-server", "id-local", sync_mode="full"),
            _member("vps", "id-vps", sync_mode="full"),
            _member("phone", "id-phone", sync_mode="selective"),
            _member("holder", "id-holder", sync_mode="untrusted"),
        ]
        folders = sync_mod.desired_folders(
            members, [{"users": ["home-server"], "ignore": [".cache"]}],
            local_node="home-server")
        got = sorted(d["deviceID"] for d in folders[0]["devices"])
        # vps is full-copy and not local; phone/holder opted out; local node
        # never shares a folder to itself.
        self.assertEqual(got, ["id-vps"])

    def test_defaults_from_first_user(self):
        folders = sync_mod.desired_folders(
            [_member("alice", "id-a")],
            [{"users": ["alice"]}, {"users": ["bob"], "ignore": ["*.iso"]}],
            local_node="alice")
        by_id = {f["id"]: f for f in folders}
        self.assertEqual(by_id["home-alice"]["path"], "/home/alice")
        self.assertEqual(by_id["home-alice"]["ignore_list"],
                         list(sync_mod.DEFAULT_IGNORES))
        self.assertEqual(by_id["home-bob"]["path"], "/home/bob")
        self.assertEqual(by_id["home-bob"]["ignore_list"], ["*.iso"])

    def test_explicit_id_and_path_win(self):
        folders = sync_mod.desired_folders(
            [_member("alice", "id-a")],
            [{"id": "shared-docs", "path": "/srv/docs", "users": ["alice"],
              "ignore": []}],
            local_node="alice")
        self.assertEqual(folders[0]["id"], "shared-docs")
        self.assertEqual(folders[0]["label"], "shared-docs")
        self.assertEqual(folders[0]["path"], "/srv/docs")

    def test_fixed_fields_and_versioning_copy(self):
        folders = sync_mod.desired_folders(
            [_member("alice", "id-a")],
            [{"users": ["alice"], "ignore": []}],
            local_node="alice")
        f = folders[0]
        self.assertEqual(f["type"], "sendreceive")
        self.assertTrue(f["ignorePerms"])
        self.assertEqual(f["versioning"], sync_mod.VERSIONING)
        # versioning is a copy, not the module dict aliased into the entry.
        self.assertIsNot(f["versioning"], sync_mod.VERSIONING)
        f["versioning"]["type"] = "changed"
        self.assertEqual(sync_mod.VERSIONING["type"], "staggered")

    def test_sorted_by_id(self):
        folders = sync_mod.desired_folders(
            [_member("alice", "id-a"), _member("bob", "id-b")],
            [{"users": ["bob"]}, {"users": ["alice"]},
             {"id": "aaa", "path": "/x", "users": ["alice"], "ignore": []}],
            local_node="alice")
        self.assertEqual([f["id"] for f in folders],
                         ["aaa", "home-alice", "home-bob"])


class FolderBodyTest(unittest.TestCase):
    """The PUT body drops the ignore list (it lives in .stignore) and keeps
    every other field, including versioning and ignorePerms."""

    def test_ignore_list_stripped(self):
        want = {
            "id": "home-alice",
            "label": "home-alice",
            "path": "/home/alice",
            "type": "sendreceive",
            "devices": [{"deviceID": "id-b"}],
            "versioning": dict(sync_mod.VERSIONING),
            "ignorePerms": True,
            "ignore_list": [".cache", "*.iso"],
        }
        body = sync_mod.folder_body(want)
        self.assertNotIn("ignore_list", body)
        self.assertEqual(body["id"], "home-alice")
        self.assertEqual(body["type"], "sendreceive")
        self.assertEqual(body["versioning"], want["versioning"])
        self.assertTrue(body["ignorePerms"])
        self.assertEqual(body["devices"], [{"deviceID": "id-b"}])


class StignoreTest(unittest.TestCase):
    def test_lines_joined_with_trailing_newline(self):
        self.assertEqual(sync_mod.stignore_lines([".cache", "*.iso"]),
                         ".cache\n*.iso\n")

    def test_single_pattern(self):
        self.assertEqual(sync_mod.stignore_lines(["build"]), "build\n")

    def test_empty_list_is_just_a_newline(self):
        self.assertEqual(sync_mod.stignore_lines([]), "\n")

    def test_stignore_file_is_inside_the_folder(self):
        self.assertEqual(sync_mod.stignore_file("/home/alice"),
                         "/home/alice/.stignore")


class DevicesChangedTest(unittest.TestCase):
    def _want(self, dev_id, name, addr):
        return {"deviceID": dev_id, "name": name, "addresses": [addr],
                "port_forwarded": False}

    def test_local_device_dropped_from_have_before_compare(self):
        have = [{"deviceID": "local-id", "name": "this-node", "addresses": []},
                self._want("id-b", "b", "tcp://[fd00::2]:22000")]
        want = [self._want("id-b", "b", "tcp://[fd00::2]:22000")]
        self.assertFalse(sync_mod._devices_changed(
            have, want, local_id="local-id"))

    def test_count_difference_is_a_change(self):
        have = [self._want("id-b", "b", "tcp://[fd00::2]:22000")]
        want = [self._want("id-b", "b", "tcp://[fd00::2]:22000"),
                self._want("id-c", "c", "tcp://[fd00::3]:22000")]
        self.assertTrue(sync_mod._devices_changed(have, want, local_id="id-a"))

    def test_device_id_difference_is_a_change(self):
        have = [self._want("id-b", "b", "tcp://[fd00::2]:22000")]
        want = [self._want("id-x", "b", "tcp://[fd00::2]:22000")]
        self.assertTrue(sync_mod._devices_changed(have, want, local_id=None))

    def test_address_difference_is_a_change(self):
        have = [self._want("id-b", "b", "tcp://[fd00::2]:22000")]
        want = [self._want("id-b", "b", "tcp://[fd00::9]:22000")]
        self.assertTrue(sync_mod._devices_changed(have, want, local_id=None))

    def test_missing_addresses_treated_as_empty(self):
        have = [{"deviceID": "id-b", "name": "b"}]
        want = [self._want("id-b", "b", "tcp://[fd00::2]:22000")]
        self.assertTrue(sync_mod._devices_changed(have, want, local_id=None))

    def test_name_change_after_reinstall_is_a_change(self):
        have = [self._want("id-b", "old-name", "tcp://[fd00::2]:22000")]
        want = [self._want("id-b", "new-name", "tcp://[fd00::2]:22000")]
        self.assertTrue(sync_mod._devices_changed(have, want, local_id=None))

    def test_identical_is_no_change(self):
        entry = self._want("id-b", "b", "tcp://[fd00::2]:22000")
        self.assertFalse(sync_mod._devices_changed(
            [dict(entry)], [dict(entry)], local_id=None))


class FoldersChangedTest(unittest.TestCase):
    def _want_folder(self, dev_ids=("id-b",)):
        return {
            "id": "home-alice",
            "path": "/home/alice",
            "type": "sendreceive",
            "devices": [{"deviceID": d} for d in dev_ids],
            "versioning": dict(sync_mod.VERSIONING),
            "ignorePerms": True,
        }

    def _faithful_have(self, dev_ids=("id-b",)):
        """A folder as the API reads it back after a SuperMox PUT: number
        params, API-only extras, and this node's own device in the list."""
        params = {k: int(v) for k, v in
                  sync_mod.VERSIONING["params"].items()}
        return {
            "id": "home-alice",
            "path": "/home/alice",
            "type": "sendreceive",
            "devices": [{"deviceID": d} for d in dev_ids]
                       + [{"deviceID": "local-id"}],
            "versioning": dict(sync_mod.VERSIONING, params=params,
                               cleanupIntervalS=3600, fsPath="",
                               fsType="basic"),
            "ignorePerms": True,
            "paused": False,
        }

    def test_faithful_round_trip_is_no_change(self):
        want = [self._want_folder()]
        have = [self._faithful_have()]
        self.assertFalse(sync_mod._folders_changed(
            have, want, local_id="local-id"))

    def test_api_only_extras_and_own_device_do_not_force_change(self):
        # The extras and this node's device are planted in _faithful_have;
        # they must never make reconcile rewrite the folder.
        want = [self._want_folder()]
        have = [self._faithful_have()]
        self.assertIn("cleanupIntervalS", have[0]["versioning"])
        self.assertIn("fsType", have[0]["versioning"])
        self.assertIn("local-id",
                      [d["deviceID"] for d in have[0]["devices"]])
        self.assertFalse(sync_mod._folders_changed(have, want,
                                                   local_id="local-id"))

    def test_count_difference_is_a_change(self):
        want = [self._want_folder(), self._want_folder(("id-c",))]
        want[1]["id"] = "home-bob"
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_id_difference_is_a_change(self):
        want = [self._want_folder()]
        want[0]["id"] = "home-carol"
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_path_difference_is_a_change(self):
        want = [self._want_folder()]
        want[0]["path"] = "/srv/elsewhere"
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_type_difference_is_a_change(self):
        want = [self._want_folder()]
        want[0]["type"] = "sendonly"
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_device_set_difference_is_a_change(self):
        want = [self._want_folder(("id-b", "id-c"))]
        have = [self._faithful_have(("id-b",))]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_versioning_type_difference_is_a_change(self):
        want = [self._want_folder()]
        want[0]["versioning"] = dict(want[0]["versioning"], type="keep")
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_versioning_params_difference_is_a_change(self):
        want = [self._want_folder()]
        want[0]["versioning"] = dict(
            want[0]["versioning"],
            params=dict(sync_mod.VERSIONING["params"], max_versions="9"))
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_ignore_perms_difference_is_a_change(self):
        want = [self._want_folder()]
        want[0]["ignorePerms"] = False
        have = [self._faithful_have()]
        self.assertTrue(sync_mod._folders_changed(have, want,
                                                  local_id="local-id"))

    def test_number_vs_string_params_are_not_a_change(self):
        # versioning params are sent as strings and read back as numbers;
        # they must be compared as strings, so the round trip is faithful.
        want = [self._want_folder()]
        self.assertTrue(all(isinstance(v, str)
                            for v in want[0]["versioning"]["params"].values()))
        have = [self._faithful_have()]
        self.assertTrue(all(isinstance(v, int)
                            for v in have[0]["versioning"]["params"].values()))
        self.assertFalse(sync_mod._folders_changed(have, want,
                                                   local_id="local-id"))


class LocalDeviceIdTest(unittest.TestCase):
    def test_reads_my_id_from_status(self):
        self.assertEqual(sync_mod.local_device_id(
            LocalApi({"myID": "0000-local-0000"})), "0000-local-0000")

    def test_missing_status_is_none(self):
        self.assertIsNone(sync_mod.local_device_id(LocalApi(None)))

    def test_empty_status_is_none(self):
        self.assertIsNone(sync_mod.local_device_id(LocalApi({})))

    def test_status_without_my_id_is_none(self):
        self.assertIsNone(sync_mod.local_device_id(
            LocalApi({"pendingChanges": 0})))


if __name__ == "__main__":
    unittest.main()
