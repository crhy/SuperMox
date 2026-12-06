#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/patch-save.sh (f400).
# git ls-tree showed NO test-patch-save.sh on ANY ref, so this is a fresh
# contract test, not a re-guard. It pins six facts read from the script:
#   1. wrong argument count -> usage line to stderr, exit 2 (not 1, not 0);
#   2. workspace guard fires FIRST: build/work/<component>/orig or /new absent
#      -> "ERROR: workspace missing; run patch-workspace.sh <component> first"
#      exit 2 WITHOUT touching patches/;
#   3. patch numbering: max [0-9][0-9][0-9][0-9]-*.patch prefix in
#      patches/<component> parsed with 10# (decimal), +1, %04d -> with fixtures
#      0007-a.patch and 0100-b.patch the next file MUST be 0101-<slug>.patch
#      (not 101, not 01010);
#   4. next path already exists -> "ERROR: patch file already exists" exit 1;
#   5. orig and new identical (diff -ruN exit 0) -> "ERROR: no changes between
#      orig and new; nothing to save" exit 1;
#   6. the saved patch rewrites "--- orig/" / "+++ new/" to "--- a/" / "+++ b/".
#
# Rule 14: bounded and OFFLINE - the script is copied into scratch roots under
# the gitignored build/ (trap-cleaned), fixtures are planted there, and only
# `diff` is needed. No upstream/pxvirt or upstream/debian-src trees, no
# fetch-upstream.sh, no sudo, no /tmp. scripts/patch-save.sh is NOT edited.
#
# Rule 10: sysvinit only - nothing here adds or names systemd.
#
# Tamper self-tests prove non-vacuity: bumping a fixture patch's numeric prefix
# from 0100 to 0099 must change the computed next number (0101 -> 0100), and
# deleting the "already exists" exit-1 branch from a scratch copy must make
# the second save silently clobber instead of erroring.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/patch-save.sh"
root="build/test-patch-save"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() {
  rm -rf "$root"
}
trap cleanup EXIT

fail=0
save_rc=0
save_out=""

# run_save <script> [args...]: run a patch-save.sh (real scratch copy or
# tampered copy), capturing exit code and combined output.
run_save() {
  save_rc=0
  save_out="$(bash "$@" 2>&1)" || save_rc=$?
}

# mk_scratch <name>: scratch repo root (the copy's dirname/..) holding an
# untouched copy of the script; echoes its path. repo_root, the workspace and
# PATCHES_DIR all resolve inside it, so nothing outside build/ is touched.
mk_scratch() {
  local tree="$checkout/$root/$1"
  mkdir -p "$tree/scripts"
  cp "$SCRIPT" "$tree/scripts/patch-save.sh"
  printf '%s\n' "$tree"
}

# mk_work <scratch> <component> <orig-body> <new-body>: build/work/<c>/orig
# and /new trees with one file each.
mk_work() {
  local tree="$1" comp="$2" obody="$3" nbody="$4"
  mkdir -p "$tree/build/work/$comp/orig" "$tree/build/work/$comp/new"
  printf '%s\n' "$obody" >"$tree/build/work/$comp/orig/app.txt"
  printf '%s\n' "$nbody" >"$tree/build/work/$comp/new/app.txt"
}

# mk_patches <scratch> <component> <file>...: plant numbered fixture patches.
mk_patches() {
  local tree="$1" comp="$2"
  shift 2
  mkdir -p "$tree/patches/$comp"
  local f
  for f in "$@"; do
    printf 'fixture %s\n' "$f" >"$tree/patches/$comp/$f"
  done
}

# 1. wrong argument count: exit 2 + usage line, nothing written.
s1="$(mk_scratch usage)"
run_save "$s1/scripts/patch-save.sh"
if [ "$save_rc" -ne 2 ]; then
  echo "FAIL: no args must exit 2, got $save_rc"
  printf '%s\n' "$save_out"
  fail=1
fi
if ! printf '%s\n' "$save_out" | grep -qF 'usage: patch-save.sh <component> <slug>'; then
  echo "FAIL: no args did not print the usage line"
  printf '%s\n' "$save_out"
  fail=1
fi
run_save "$s1/scripts/patch-save.sh" onlyone
if [ "$save_rc" -ne 2 ]; then
  echo "FAIL: one arg must exit 2, got $save_rc"
  fail=1
fi
if [ -e "$s1/patches" ]; then
  echo "FAIL: usage errors must not create patches/"
  fail=1
fi

# 2. workspace guard fires FIRST: absent orig/new -> exit 2, no patches/ touch.
s2="$(mk_scratch workspace)"
run_save "$s2/scripts/patch-save.sh" widget probe
if [ "$save_rc" -ne 2 ]; then
  echo "FAIL: missing workspace must exit 2, got $save_rc"
  printf '%s\n' "$save_out"
  fail=1
fi
if ! printf '%s\n' "$save_out" | grep -qF 'ERROR: workspace missing; run patch-workspace.sh widget first'; then
  echo "FAIL: missing workspace did not report 'run patch-workspace.sh widget first'"
  printf '%s\n' "$save_out"
  fail=1
fi
if [ -e "$s2/patches" ]; then
  echo "FAIL: the workspace guard touched patches/"
  ls -R "$s2/patches" || true
  fail=1
fi
# and with only /orig present the guard still fires.
mkdir -p "$s2/build/work/widget/orig"
run_save "$s2/scripts/patch-save.sh" widget probe
if [ "$save_rc" -ne 2 ]; then
  echo "FAIL: present orig but absent new must exit 2, got $save_rc"
  fail=1
fi

# 3 + 6. numbering contract and the a/ b/ prefix rewrite.
# Fixtures 0007-a.patch and 0100-b.patch -> next MUST be 0101-probe.patch.
s3="$(mk_scratch numbering)"
mk_work "$s3" widget "a" "b"
mk_patches "$s3" widget 0007-a.patch 0100-b.patch
run_save "$s3/scripts/patch-save.sh" widget probe
if [ "$save_rc" -ne 0 ]; then
  echo "FAIL: valid save exited $save_rc"
  printf '%s\n' "$save_out"
  fail=1
fi
if ! printf '%s\n' "$save_out" | grep -qF '0101-probe.patch'; then
  echo "FAIL: next patch is not 0101 (fixtures 0007 + 0100 -> max 100 + 1)"
  printf '%s\n' "$save_out"
  fail=1
fi
if [ ! -f "$s3/patches/widget/0101-probe.patch" ]; then
  echo "FAIL: 0101-probe.patch was not written where PATCHES_DIR resolves"
  ls -l "$s3/patches/widget/" || true
  fail=1
fi
if [ "$(find "$s3/patches/widget" -maxdepth 1 -type f | wc -l)" -ne 3 ]; then
  echo "FAIL: expected exactly fixtures + 0101-probe.patch in patches/widget"
  ls -l "$s3/patches/widget/" || true
  fail=1
fi
patch3="$s3/patches/widget/0101-probe.patch"
if [ -f "$patch3" ]; then
  if ! grep -qF -- '--- a/app.txt' "$patch3" || ! grep -qF -- '+++ b/app.txt' "$patch3"; then
    echo "FAIL: saved patch lacks the '--- a/' / '+++ b/' prefix rewrite"
    grep -E '^(---|\+\+\+)' "$patch3" || true
    fail=1
  fi
  if grep -qE '^--- orig/' "$patch3" || grep -qE '^\+\+\+ new/' "$patch3"; then
    echo "FAIL: saved patch still carries '--- orig/' or '+++ new/' headers"
    grep -E '^(---|\+\+\+)' "$patch3" || true
    fail=1
  fi
fi

# 4. next path already exists -> exit 1, existing path untouched. Measured:
# a plain regular file at the next name would also raise max and move next
# on, so the guard fires on a next-named path the find skips but [ -e ] sees:
# a directory named 0101-taken.patch.
s4="$(mk_scratch exists)"
mk_work "$s4" widget "a" "b"
mk_patches "$s4" widget 0007-a.patch 0100-b.patch
mkdir -p "$s4/patches/widget/0101-taken.patch"
run_save "$s4/scripts/patch-save.sh" widget taken
if [ "$save_rc" -ne 1 ]; then
  echo "FAIL: existing next patch must exit 1, got $save_rc"
  printf '%s\n' "$save_out"
  fail=1
fi
if ! printf '%s\n' "$save_out" | grep -qF 'ERROR: patch file already exists: '; then
  echo "FAIL: existing next patch did not report 'patch file already exists'"
  printf '%s\n' "$save_out"
  fail=1
fi
if [ ! -d "$s4/patches/widget/0101-taken.patch" ]; then
  echo "FAIL: the already-exists guard touched the existing path"
  fail=1
fi
if [ "$(find "$s4/patches/widget" -maxdepth 1 | wc -l)" -ne 4 ]; then
  echo "FAIL: the already-exists guard wrote extra files"
  ls -l "$s4/patches/widget/" || true
  fail=1
fi

# 5. orig and new identical -> exit 1, no patch file written.
s5="$(mk_scratch nochanges)"
mk_work "$s5" widget "same" "same"
run_save "$s5/scripts/patch-save.sh" widget probe
if [ "$save_rc" -ne 1 ]; then
  echo "FAIL: identical orig/new must exit 1, got $save_rc"
  printf '%s\n' "$save_out"
  fail=1
fi
if ! printf '%s\n' "$save_out" | grep -qF 'ERROR: no changes between orig and new; nothing to save'; then
  echo "FAIL: identical orig/new did not report 'no changes between orig and new'"
  printf '%s\n' "$save_out"
  fail=1
fi
if [ -n "$(find "$s5/patches" -name '*.patch' -print -quit 2>/dev/null)" ]; then
  echo "FAIL: the no-changes guard wrote a patch file"
  fail=1
fi

# Tamper T1: bump a fixture prefix from 0100 to 0099; the computed next number
# must follow (0101 -> 0100). Proves the numbers are parsed, never hardcoded.
t1="$(mk_scratch t1-number-prefix)"
mk_work "$t1" widget "a" "b"
mk_patches "$t1" widget 0007-a.patch 0099-b.patch
run_save "$t1/scripts/patch-save.sh" widget probe
if [ "$save_rc" -ne 0 ]; then
  echo "FAIL: tamper T1 setup: scratch save exited $save_rc"
  printf '%s\n' "$save_out"
  fail=1
fi
if [ ! -f "$t1/patches/widget/0100-probe.patch" ]; then
  echo "FAIL: tamper T1 inconclusive - the 0100 -> 0099 fixture bump did not move the next number to 0100:"
  ls -l "$t1/patches/widget/" || true
  fail=1
fi
if [ -e "$t1/patches/widget/0101-probe.patch" ]; then
  echo "FAIL: tamper T1 inconclusive - 0101-probe.patch appeared despite the 0099 fixture"
  fail=1
fi
echo "tamper T1 flagged: fixture prefix 0100 -> 0099 moved the next number 0101 -> 0100"

# Tamper T2: delete the "already exists" exit-1 branch from a scratch copy;
# the save at a taken next path must silently clobber instead of erroring.
# The taken next path is a symlink to a file find -type f never scans, so the
# real script exits 1 (the case-4 trigger again) while the guardless copy
# writes straight through the link.
t2="$(mk_scratch t2-exists-branch)"
mk_work "$t2" widget "a" "clobbered-body"
mk_patches "$t2" widget 0007-a.patch 0100-b.patch
mkdir -p "$t2/elsewhere"
printf 'SENTINEL-do-not-rewrite\n' >"$t2/elsewhere/target.patch"
ln -s "$t2/elsewhere/target.patch" "$t2/patches/widget/0101-probe.patch"
run_save "$t2/scripts/patch-save.sh" widget probe
if [ "$save_rc" -ne 1 ]; then
  echo "FAIL: tamper T2 setup: the real script did not exit 1 on the taken path (got $save_rc)"
  printf '%s\n' "$save_out"
  fail=1
fi
if ! grep -qF 'SENTINEL-do-not-rewrite' "$t2/elsewhere/target.patch"; then
  echo "FAIL: tamper T2 setup: the real script wrote through the symlink"
  fail=1
fi
sed '/if \[ -e "\$out" \]; then/,/^fi$/d' \
  "$t2/scripts/patch-save.sh" >"$t2/scripts/patch-save-tampered.sh"
if grep -qF 'patch file already exists' "$t2/scripts/patch-save-tampered.sh"; then
  echo "FAIL: tamper T2 setup: the sed did not remove the already-exists branch"
  fail=1
fi
run_save "$t2/scripts/patch-save-tampered.sh" widget probe
if [ "$save_rc" -ne 0 ]; then
  echo "FAIL: tamper T2 inconclusive - the tampered copy still refuses the taken path (exit $save_rc):"
  printf '%s\n' "$save_out"
  fail=1
fi
if printf '%s\n' "$save_out" | grep -qF 'patch file already exists'; then
  echo "FAIL: tamper T2 inconclusive - the tampered copy still reports 'already exists'"
  fail=1
fi
if grep -qF 'SENTINEL-do-not-rewrite' "$t2/elsewhere/target.patch" || ! grep -qF 'clobbered-body' "$t2/elsewhere/target.patch"; then
  echo "FAIL: tamper T2 inconclusive - the tampered copy did not clobber the taken path's target"
  fail=1
fi
echo "tamper T2 flagged: dropping the already-exists branch makes the save clobber the taken path (exit 0, content replaced)"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: patch-save.sh pins usage exit 2, workspace-missing exit 2 (no patches/ touch), 0007+0100 -> 0101 decimal numbering, already-exists exit 1, no-changes exit 1, orig/new -> a/ b/ rewrite; tampers T1+T2 flagged"
