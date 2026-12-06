#!/usr/bin/env python3
"""Per-function guards for the never-directly-tested .stignore file I/O of
src/supermox/sync.py.

stignore_lines and stignore_file are already pinned by test_sync_config_guard.py,
and test_sync.py exercises read_stignore/write_stignore only through its FakeApi
stub (the def read_stignore/write_stignore on that stub), never the real file
functions in sync.py. A word-boundary grep over tests/py for a qualified
``sync_mod.read_stignore(`` / ``sync_mod.write_stignore(`` call finds none: the
real read/write of the file inside the shared folder has no direct assertion at
all. That file is the only way the ignore list reaches a real Syncthing instance,
so its round trip, its strip-and-drop behaviour, where the file lands, and what
write does when the path cannot be written are pinned here individually --
offline, stdlib only, tempfile.mkdtemp, never a real instance directory, no sudo,
no network, no syncthing binary, no systemd.
"""

import os
import shutil
import tempfile
import unittest

import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "..", "src"))

from supermox import sync as sync_mod


class StignoreRoundTripTest(unittest.TestCase):
    """write_stignore writes the file, read_stignore reads it back unchanged."""

    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="smox-stignore-")
        self.addCleanup(shutil.rmtree, self.folder, ignore_errors=True)

    def test_written_list_reads_back_equal_and_in_order(self):
        ignores = ["/cache", "/Downloads/*.iso", "!/keep", "/.git"]
        self.assertTrue(sync_mod.write_stignore(self.folder, ignores))
        self.assertEqual(sync_mod.read_stignore(self.folder), ignores)

    def test_file_lands_exactly_at_folder_dot_stignore(self):
        self.assertTrue(sync_mod.write_stignore(self.folder, ["/cache"]))
        expected = os.path.join(self.folder, ".stignore")
        self.assertTrue(os.path.isfile(expected))
        # Only one file is created, and it is the hidden one.
        self.assertEqual(os.listdir(self.folder), [".stignore"])

    def test_written_file_content_matches_stignore_lines(self):
        ignores = ["/a", "/b"]
        sync_mod.write_stignore(self.folder, ignores)
        with open(sync_mod.stignore_file(self.folder), encoding="utf-8") as fh:
            self.assertEqual(fh.read(), sync_mod.stignore_lines(ignores))

    def test_empty_list_writes_just_a_newline_and_reads_empty(self):
        self.assertTrue(sync_mod.write_stignore(self.folder, []))
        self.assertEqual(sync_mod.read_stignore(self.folder), [])


class StignoreStripTest(unittest.TestCase):
    """read_stignore strips each line and drops blank/whitespace-only lines."""

    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="smox-stignore-")
        self.addCleanup(shutil.rmtree, self.folder, ignore_errors=True)

    def test_leading_trailing_spaces_stripped_on_read(self):
        # write_stignore writes the list verbatim; a pattern with spaces comes
        # back stripped, and blank / whitespace-only entries are dropped.
        self.assertTrue(sync_mod.write_stignore(
            self.folder, ["  /cache  ", "", "build", "   "]))
        self.assertEqual(sync_mod.read_stignore(self.folder),
                         ["/cache", "build"])

    def test_whitespace_in_file_is_stripped_and_blanks_dropped(self):
        # Build the file by hand so the raw bytes are unambiguous.
        with open(sync_mod.stignore_file(self.folder), "w",
                  encoding="utf-8") as fh:
            fh.write("  /a  \n\n\t\n/b\n   \n")
        self.assertEqual(sync_mod.read_stignore(self.folder), ["/a", "/b"])


class StignoreMissingTest(unittest.TestCase):
    """read_stignore returns None when there is no .stignore to read."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="smox-stignore-")
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)

    def test_missing_folder_returns_none(self):
        missing = os.path.join(self.root, "never-created")
        self.assertIsNone(sync_mod.read_stignore(missing))

    def test_existing_folder_without_file_returns_none(self):
        empty = os.path.join(self.root, "no-ignore-here")
        os.makedirs(empty)
        self.assertIsNone(sync_mod.read_stignore(empty))


class WriteStignoreCreatesFolderTest(unittest.TestCase):
    """write_stignore makes the folder directory when Syncthing has not yet."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="smox-stignore-")
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)

    def test_creates_not_yet_existing_folder_and_returns_true(self):
        new_folder = os.path.join(self.root, "sub", "deeper", "folder")
        self.assertFalse(os.path.exists(new_folder))
        self.assertTrue(sync_mod.write_stignore(new_folder, ["/cache"]))
        self.assertTrue(os.path.isdir(new_folder))
        self.assertEqual(
            os.listdir(new_folder), [".stignore"])
        self.assertEqual(sync_mod.read_stignore(new_folder), ["/cache"])

    def test_existing_folder_is_left_in_place(self):
        existing = os.path.join(self.root, "already-there")
        os.makedirs(existing)
        open(os.path.join(existing, "sentinel"), "w").close()
        self.assertTrue(sync_mod.write_stignore(existing, ["/cache"]))
        self.assertTrue(os.path.isfile(os.path.join(existing, "sentinel")))


class WriteStignoreFailureTest(unittest.TestCase):
    """write_stignore returns False (and does not raise) when the path is bad."""

    def setUp(self):
        self.root = tempfile.mkdtemp(prefix="smox-stignore-")
        self.addCleanup(shutil.rmtree, self.root, ignore_errors=True)

    def test_path_that_is_an_existing_file_returns_false(self):
        blocker = os.path.join(self.root, "not-a-dir")
        open(blocker, "w").close()  # a regular file: os.makedirs raises OSError
        self.assertFalse(sync_mod.write_stignore(blocker, ["/cache"]))
        # nothing was written next to it
        self.assertEqual(os.listdir(self.root), ["not-a-dir"])


class StignoreOrderSelfTest(unittest.TestCase):
    """read_stignore keeps the file's order; it does not sort or set-ify it."""

    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="smox-stignore-")
        self.addCleanup(shutil.rmtree, self.folder, ignore_errors=True)

    def test_multi_pattern_order_is_preserved_not_sorted(self):
        ignores = ["zulu", "alpha", "mike", "delta", "bravo"]
        self.assertTrue(sync_mod.write_stignore(self.folder, ignores))
        self.assertEqual(sync_mod.read_stignore(self.folder), ignores)

    def test_strip_is_real(self):
        # The guard's stripped expectation only holds because read_stignore
        # calls .strip() on each line; if it were dropped, a padded pattern
        # would come back padded and this assert would fail.
        self.assertTrue(sync_mod.write_stignore(self.folder, ["  /keep  "]))
        self.assertEqual(sync_mod.read_stignore(self.folder), ["/keep"])


if __name__ == "__main__":
    unittest.main()
