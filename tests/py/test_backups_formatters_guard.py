#!/usr/bin/env python3
"""Offline guards for the never-tested pure formatters of the backups page,
supermox_manager.pages.backups (f554): _yes, _retention and _retention_form.

A word-boundary grep over tests/ finds ZERO references to these three names.
The page's other names (_node, _storages, _jobs_rows, _load_jobs, _create_job,
_change_job, _delete_job, _run_now, render) drive GTK widgets and the PVE
client and stay OUT of this file; the ops params (f551/f537/f538), api/logic
primitives and access/terminal helpers are not re-guarded here. The module
imports offline (stdlib + GTK via `gi`, no network, nothing at import touches
root or sockets), so each formatter is called directly on plain values. The
pins below were re-probed at this tip before writing them; they pin what the
code measures, they do not reshape it.

Nothing here needs root, a network, or a running node.
"""
import os
import sys

import pytest

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
sys.path.insert(0, os.path.join(ROOT, "src"))

from supermox_manager.pages import backups

EM_DASH = "\u2014"


# --- backups._yes: str(value).strip().lower() in ("1", "yes", "true", "on") ---

def test_yes_one_string_is_true():
    assert backups._yes("1") is True


def test_yes_yes_string_is_true():
    assert backups._yes("yes") is True


def test_yes_true_string_is_true_any_case():
    assert backups._yes("True") is True


def test_yes_on_string_is_true_with_surrounding_spaces():
    assert backups._yes(" ON ") is True


def test_yes_zero_string_is_false():
    assert backups._yes("0") is False


def test_yes_no_string_is_false():
    assert backups._yes("no") is False


def test_yes_empty_string_is_false():
    assert backups._yes("") is False


def test_yes_none_is_false():
    assert backups._yes(None) is False


def test_yes_other_digit_is_false():
    assert backups._yes("2") is False


# --- backups._retention: prune-backups dict -> sorted "k=v", string verbatim --

def test_retention_dict_joins_sorted_key_value_pairs_with_comma_space():
    assert backups._retention(
        {"prune-backups": {"keep-last": 3, "keep-daily": 7}}
    ) == "keep-daily=7, keep-last=3"


def test_retention_dict_sorts_all_keys():
    assert backups._retention(
        {"prune-backups": {"keep-monthly": 1, "keep-daily": 7, "keep-last": 3}}
    ) == "keep-daily=7, keep-last=3, keep-monthly=1"


def test_retention_string_passes_through_verbatim():
    assert backups._retention({"prune-backups": "keep-forever"}) == "keep-forever"


def test_retention_none_prune_gives_em_dash():
    assert backups._retention({"prune-backups": None}) == EM_DASH


def test_retention_missing_prune_gives_em_dash():
    assert backups._retention({}) == EM_DASH


# --- backups._retention_form: {key: int} for non-blank RETENTION values, else None

def test_retention_form_all_keys_build_ints():
    assert backups._retention_form({k: "3" for k in backups.RETENTION}) == {
        "keep-last": 3,
        "keep-hourly": 3,
        "keep-daily": 3,
        "keep-weekly": 3,
        "keep-monthly": 3,
    }


def test_retention_form_blanks_dropped_value_stripped_to_int():
    assert backups._retention_form({"keep-last": " 2", "keep-hourly": ""}) == {
        "keep-last": 2
    }


def test_retention_form_empty_dict_gives_none():
    assert backups._retention_form({}) is None


def test_retention_form_all_blank_gives_none():
    assert backups._retention_form({k: " " for k in backups.RETENTION}) is None


def test_retention_form_keys_outside_retention_ignored():
    assert backups._retention_form({"keep-all": "1", "keep-last": "4"}) == {
        "keep-last": 4
    }


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-q"]))
