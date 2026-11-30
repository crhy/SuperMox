#!/usr/bin/env python3
"""Offline guards for the never-tested param/parse helpers of
supermox_manager.ops (f551): ha._nodes, pools._members, access._acl_params,
terminal._base_path and terminal.Session._chunks.

A word-boundary grep over tests/py (the offline suite) finds ZERO references
to these five names; the live tests that call ha._rid (so ha._rid stays out)
and that define their own _members method are not references to these helpers.
Nothing here is re-guarded from earlier tasks (access._subject and friends are
f537, the firewall helpers f538) and the websocket/network Session I/O and the
pages/*.py UI stay out: only the five pure helpers. The modules import offline
(re, `from .. import api`) with no GTK, no network, no PVE call and nothing run
at import, so each helper is called directly on plain values. The pins below
were re-probed at this tip before writing them; they pin what the code
measures, they do not reshape it.

Nothing here needs root, a network, or a running node.
"""
import os
import sys

import pytest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager.ops import access, ha, pools, terminal

_NODE_SHELL_MSG = "A node shell does not take a guest id."
_KIND_MSG = "Unknown terminal kind: xyz."
_VMID_MSG = "A guest console needs a vmid."


# --- ha._nodes: a comma-separated node list, blanks dropped -------------------

def test_nodes_none_gives_empty_list():
    assert ha._nodes(None) == []


def test_nodes_empty_string_gives_empty_list():
    assert ha._nodes("") == []


def test_nodes_comma_string_is_split_and_stripped():
    assert ha._nodes(" a , b, c ") == ["a", "b", "c"]


def test_nodes_list_parts_str_stripped_blanks_dropped():
    assert ha._nodes(["a ", 1, " "]) == ["a", "1"]


# --- pools._members: ids travel as a list, one int still becomes a list -------

def test_members_none_gives_empty_list():
    assert pools._members(None) == []


def test_members_empty_string_gives_empty_list():
    assert pools._members("") == []


def test_members_string_splits_on_commas_first():
    assert pools._members("a,, b") == ["a", "b"]


def test_members_bare_int_becomes_one_element_list():
    assert pools._members(5) == ["5"]


def test_members_list_parts_str_stripped_blanks_dropped():
    assert pools._members([7, " x "]) == ["7", "x"]


# --- access._acl_params: the PUT /access/acl query the grant calls build ------

def test_acl_params_base_dict_only_when_every_piece_is_none():
    assert access._acl_params("/p", "admin", None, None, None, None, False) == {
        "path": "/p", "roles": "admin",
    }


def test_acl_params_every_non_none_piece_goes_through_subject():
    assert access._acl_params("/p", "admin", "root", "", 0, True, True) == {
        "path": "/p", "roles": "admin",
        "users": "root", "groups": "", "tokens": "0",
        "propagate": 1, "delete": 1,
    }


def test_acl_params_empty_string_stays_empty_string():
    params = access._acl_params("/p", "admin", "", None, None, None, False)
    assert params["users"] == ""


def test_acl_params_list_selectors_join_by_comma():
    params = access._acl_params("/p", "admin", ["a", "b"], None, None, None, False)
    assert params["users"] == "a,b"


def test_acl_params_propagate_is_int_of_bool():
    params = access._acl_params("/p", "admin", None, None, None, False, False)
    assert params["propagate"] == 0
    assert access._acl_params("/p", "admin", None, None, None, 1, False)[
        "propagate"] == 1


def test_acl_params_delete_present_only_when_truthy():
    assert "delete" not in access._acl_params("/p", "admin", None, None, None, None, False)
    assert access._acl_params("/p", "admin", None, None, None, None, True)["delete"] == 1


# --- terminal._base_path: the session URL prefix, node first, guest second ----

def test_base_path_ssh_is_the_node_shell():
    assert terminal._base_path("n1", None, "ssh") == "/nodes/n1"


def test_base_path_qemu_is_the_guest_console():
    assert terminal._base_path("n1", 100, "qemu") == "/nodes/n1/qemu/100"


def test_base_path_lxc_is_the_guest_console():
    assert terminal._base_path("n1", 100, "lxc") == "/nodes/n1/lxc/100"


def test_base_path_escapes_slash_as_one_segment():
    assert terminal._base_path("n/1", 100, "qemu") == "/nodes/n%2F1/qemu/100"


def test_base_path_escapes_percent_so_it_stays_literal():
    assert terminal._base_path("n%1", None, "ssh") == "/nodes/n%251"


def test_base_path_ssh_with_vmid_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        terminal._base_path("n1", 5, "ssh")
    assert str(exc.value) == _NODE_SHELL_MSG


def test_base_path_unknown_kind_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        terminal._base_path("n1", 5, "xyz")
    assert str(exc.value) == _KIND_MSG


def test_base_path_guest_console_without_vmid_raises_exact_message():
    with pytest.raises(ValueError) as exc:
        terminal._base_path("n1", None, "lxc")
    assert str(exc.value) == _VMID_MSG


# --- terminal.Session._chunks: <=4096-byte chunks, never inside a character ---

def test_chunks_of_empty_input_are_empty():
    assert terminal.Session._chunks("") == []


def test_chunks_str_is_utf8_encoded():
    assert terminal.Session._chunks("abc") == [b"abc"]


def test_chunks_bytes_pass_through():
    assert terminal.Session._chunks(b"abc") == [b"abc"]


def test_chunks_back_off_a_utf8_continuation_byte():
    chunks = terminal.Session._chunks("a" * 4095 + "é")
    assert [len(chunk) for chunk in chunks] == [4095, 2]
    assert chunks[1] == b"\xc3\xa9"


def test_chunks_whole_characters_split_at_4096():
    chunks = terminal.Session._chunks("é" * 4096)
    assert [len(chunk) for chunk in chunks] == [4096, 4096]
    assert b"".join(chunks) == "é".encode("utf-8") * 4096


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
