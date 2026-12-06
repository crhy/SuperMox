#!/usr/bin/env python3
"""Offline guards for the never-tested firewall id/pos/param helpers of
supermox_manager.ops.firewall (f538): _vmid, _pos and _rule_params.

A word-boundary grep over tests/ finds ZERO references to these three names.
Every other firewall helper (base_for, add_rule, update_rule, move_rule,
delete_rule, options, set_options, aliases, add_alias, delete_alias, ipsets,
ipset_members, _name) already carries test refs (the f164/f166/f208/f215
family) and is not re-guarded here; the ops params guarded in f537 are out of
scope. firewall.py imports offline (`import re`, `from .. import api`) with no
GTK, no network, no PVE call and nothing run at import, so each helper is
called directly on plain values. The pins below were re-probed at this tip
before writing them; they pin what the code measures, they do not reshape it.

Nothing here needs root, a network, or a running node.
"""
import os
import sys

import pytest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager.ops import firewall as fw

_VMID_MSG = "The machine id must be a number."
_POS_MSG = "A rule position must be a whole number."


# --- firewall._vmid: int(value) >= 0, else the exact message -------------------

def test_vmid_int_passes_through():
    assert fw._vmid(100) == 100


def test_vmid_numeric_string_is_int():
    assert fw._vmid("100") == 100


def test_vmid_zero_string_is_zero():
    assert fw._vmid("0") == 0


def test_vmid_float_truncates():
    assert fw._vmid(3.7) == 3


def test_vmid_negative_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        fw._vmid(-5)
    assert str(exc.value) == _VMID_MSG


def test_vmid_non_number_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        fw._vmid("abc")
    assert str(exc.value) == _VMID_MSG


def test_vmid_none_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        fw._vmid(None)
    assert str(exc.value) == _VMID_MSG


# --- firewall._pos: int(value) >= 0, else the exact message --------------------

def test_pos_zero_passes_through():
    assert fw._pos(0) == 0


def test_pos_numeric_string_is_int():
    assert fw._pos("3") == 3


def test_pos_int_passes_through():
    assert fw._pos(5) == 5


def test_pos_negative_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        fw._pos(-1)
    assert str(exc.value) == _POS_MSG


def test_pos_non_number_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        fw._pos("x")
    assert str(exc.value) == _POS_MSG


def test_pos_none_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        fw._pos(None)
    assert str(exc.value) == _POS_MSG


# --- firewall._rule_params: the copied block, the passthrough block, _pos ------

def test_rule_params_empty_call_gives_empty_dict():
    assert fw._rule_params() == {}


def test_rule_params_copies_action_and_type():
    assert fw._rule_params(action="ACCEPT", type="in") == {
        "action": "ACCEPT", "type": "in",
    }


def test_rule_params_enables_by_int_coercion():
    assert fw._rule_params(enable=True) == {"enable": 1}


def test_rule_params_passthrough_is_verbatim_and_adds_no_action_type_enable():
    out = fw._rule_params(
        source="10.0.0.0/8", dest="10.0.0.1", proto="tcp", dport="80",
        sport="1024", iface="eth0", comment="c", log=1, macro="m", digest="d",
    )
    assert out == {
        "source": "10.0.0.0/8", "dest": "10.0.0.1", "proto": "tcp",
        "dport": "80", "sport": "1024", "iface": "eth0", "comment": "c",
        "log": 1, "macro": "m", "digest": "d",
    }
    assert "action" not in out
    assert "type" not in out
    assert "enable" not in out


def test_rule_params_icmp_type_lands_on_hyphenated_key():
    assert fw._rule_params(icmp_type="echo") == {"icmp-type": "echo"}


def test_rule_params_pos_goes_through_pos():
    assert fw._rule_params(pos="2") == {"pos": 2}


def test_rule_params_negative_pos_raises_pos_message():
    with pytest.raises(ValueError) as exc:
        fw._rule_params(pos=-1)
    assert str(exc.value) == _POS_MSG


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
