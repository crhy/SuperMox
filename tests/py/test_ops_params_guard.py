#!/usr/bin/env python3
"""Offline guards for the never-tested selector/param helpers of
supermox_manager.ops (f537): access._subject, jobs._id/_prune/_fields,
network._params, pools._poolid and create._is_volid.

A word-boundary grep over tests/ finds ZERO references to these seven names.
The already-tested commands are not re-guarded here (join-cli helpers are f531,
cluster rows f534, joinproto primitives f522) and the still-unguarded firewall
helpers are out of scope. The modules import offline (re, `from .. import api`,
and create also `from . import guests`) with no GTK, no network, no PVE call and
nothing run at import, so each helper is called directly on plain values. The
pins below were re-probed at this tip before writing them; they pin what the
code measures, they do not reshape it.

Nothing here needs root, a network, or a running node.
"""
import os
import sys

import pytest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager.ops import access, jobs, network, pools, create

_ID_MSG = ("The job name may not be empty and may not contain "
           "a slash or control characters.")
_POOL_MSG = ("A pool name may only contain letters, digits, dots, "
             "dashes and underscores.")


# --- access._subject: a users/groups/tokens selector -> the comma string --------

def test_subject_none_stays_none():
    assert access._subject(None) is None


def test_subject_list_joins_by_comma():
    assert access._subject(["a", "b"]) == "a,b"


def test_subject_tuple_joins_by_comma_and_str_each_part():
    assert access._subject(("x", 1)) == "x,1"


def test_subject_other_value_goes_through_str():
    assert access._subject("solo") == "solo"


# --- create._is_volid: absolute path or <storage>:<path> -----------------------

def test_is_volid_absolute_path_is_true():
    assert create._is_volid("/dev/sda") is True


def test_is_volid_storage_colon_path_is_true():
    assert create._is_volid("local:sub/vm-100") is True


def test_is_volid_relative_path_is_false():
    assert create._is_volid("relative/path") is False


# --- jobs._id: one path segment, no slash or control chars --------------------

def test_id_ok_value_passes_through():
    assert jobs._id("nightly") == "nightly"


def test_id_allows_spaces():
    assert jobs._id("nightly job") == "nightly job"


def test_id_empty_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        jobs._id("")
    assert str(exc.value) == _ID_MSG


def test_id_slash_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        jobs._id("bad/name")
    assert str(exc.value) == _ID_MSG


def test_id_control_char_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        jobs._id("x\x01y")
    assert str(exc.value) == _ID_MSG


# --- pools._poolid: name starts alnum, then alnum/dot/dash/underscore ---------

def test_poolid_ok_value_passes_through():
    assert pools._poolid("team.a-b_1") == "team.a-b_1"


def test_poolid_space_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        pools._poolid("bad name")
    assert str(exc.value) == _POOL_MSG


def test_poolid_empty_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        pools._poolid("")
    assert str(exc.value) == _POOL_MSG


def test_poolid_leading_dash_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        pools._poolid("-lead")
    assert str(exc.value) == _POOL_MSG


# --- jobs._prune: dict renders sorted key=value, string passes through --------

def test_prune_dict_renders_sorted_key_value_pairs():
    assert jobs._prune({"keep-daily": 2, "keep-all": 1}) == "keep-all=1,keep-daily=2"


def test_prune_string_passes_through_unchanged():
    assert jobs._prune("keep-all=1") == "keep-all=1"


# --- jobs._fields: allow-list only, ""/None dropped, prune-backups via _prune --

def test_fields_only_allow_list_and_drops_empty_or_none():
    out = jobs._fields({
        "storage": "local",
        "prune-backups": {"keep-daily": 2},
        "mode": "x",
        "empty": "",
        "compress": None,
        "notes-template": "t{DATE}",
    })
    assert out == {
        "storage": "local",
        "mode": "x",
        "notes-template": "t{DATE}",
        "prune-backups": "keep-daily=2",
    }


def test_fields_prune_backups_goes_through_prune():
    assert jobs._fields({"prune-backups": {"keep-all": 1, "keep-daily": 2}}) == {
        "prune-backups": "keep-all=1,keep-daily=2"
    }


# --- network._params: drop None defaults, int() coercion, 0 kept --------------

def test_params_empty_call_gives_empty_dict():
    assert network._params() == {}


def test_params_drops_none_keeps_zero_and_int_coerces():
    assert network._params(
        iface="eth0", autostart=True, comments=0,
        cidr="10.0.0.0/24", address=None,
    ) == {"iface": "eth0", "cidr": "10.0.0.0/24", "autostart": 1, "comments": 0}


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
