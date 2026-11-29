#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/patch-workspace.sh (f401).
# git ls-tree showed NO test-patch-workspace.sh on ANY ref, so this is a fresh
# contract test, not a re-guard. It pins six facts read from the script:
#   1. wrong argument count -> usage line to stderr, exit 2 (not 1, not 0),
#      and nothing under build/ is created;
#   2. component-source-missing: the script runs
#      bash scripts/fetch-upstream.sh --src-dir <component> to resolve $src;
#      if that dir is absent it prints "ERROR: component source not found:
#      <src>" and exits 2 WITHOUT creating build/work/<component>;
#   3. workspace layout: rm -rf build/work/<component>, mkdir orig new, then
#      rsync -a --delete --exclude .git <src>/ into BOTH orig/ and new/ ->
#      byte-identical fresh copies of <src> with .git excluded (a planted
#      <src>/.git/HEAD marker must not appear in either copy) and any stale
#      file in an old work dir removed;
#   4. patch-apply loop: if patches/<component>/ exists, its *.patch files are
#      found at maxdepth 1 (a nested patch file is NOT applied), sorted with
#      LC_ALL=C sort, and EACH is applied with patch -p1 --forward --batch to
#      BOTH orig/ and new/. Fixtures B-first.patch + a-second.patch chain so
#      only the C order (B before a) applies cleanly; the case runs under
#      LC_ALL=en_US.UTF-8, where a plain sort would take a-second first and
#      fail - so a green run pins the LC_ALL=C sort. Re-running the whole
#      script on the same fixtures leaves the trees identical (idempotent);
#   5. a patch that fails to apply -> "ERROR: patch failed to apply:
#      <pfile> (in <dir>)" and the script exits non-zero (measured 1);
#   6. success prints "Workspace ready: <work> (edit files under new/ only)".
#
# Rule 14: bounded and OFFLINE - the script is copied into scratch roots under
# the gitignored build/ (trap-cleaned) and scripts/fetch-upstream.sh is a stub
# that just resolves --src-dir <component> to a fixture dir, so there are no
# real upstream/pxvirt or upstream/debian-src trees, no real fetch and no
# network. rsync + patch are the only external tools; patch files come from
# scratch fixtures. No sudo, no /tmp. scripts/patch-workspace.sh is NOT edited.
#
# Rule 10: sysvinit only - nothing here adds or names systemd.
#
# Tamper self-tests prove non-vacuity: (a) dropping the rsync --exclude .git
# flag must make the planted .git/HEAD marker appear in the copies; (b)
# deleting the "if [ ! -d "$src" ]" source-missing guard must make the
# missing-component case create the work dir and reach rsync (measured exit
# 23) instead of exiting 2. Both tampers must be flagged.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/patch-workspace.sh"
root="build/test-patch-workspace"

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
pw_rc=0
pw_out=""

# run_pw <script> [args...]: run a patch-workspace.sh (real scratch copy or
# tampered copy), capturing exit code and combined output.
run_pw() {
  pw_rc=0
  pw_out="$(bash "$@" 2>&1)" || pw_rc=$?
}

# mk_scratch <name>: scratch repo root (the copy's dirname/..) with an
# untouched copy of the script plus a stub scripts/fetch-upstream.sh that
# resolves --src-dir <component> to <scratch>/fixture/<component> (no fetch,
# no upstream trees). repo_root and PATCHES_DIR all resolve inside it, so
# nothing outside build/ is touched. Echoes the scratch path.
mk_scratch() {
  local tree="$checkout/$root/$1"
  mkdir -p "$tree/scripts"
  cp "$SCRIPT" "$tree/scripts/patch-workspace.sh"
  cat >"$tree/scripts/fetch-upstream.sh" <<'STUB'
#!/usr/bin/env bash
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
if [ "${1:-}" != "--src-dir" ] || [ -z "${2:-}" ]; then
  printf 'stub fetch-upstream: want --src-dir <component>\n' >&2
  exit 9
fi
printf '%s/fixture/%s\n' "$repo_root" "$2"
STUB
  printf '%s\n' "$tree"
}

# mk_src <scratch> <component>: fixture source tree with app.txt, a nested
# file, an executable script and a .git/HEAD marker that must never be copied.
mk_src() {
  local src="$1/fixture/$2"
  mkdir -p "$src/sub" "$src/.git"
  printf 'line1\nline2\nline3\n' >"$src/app.txt"
  printf 'deep\n' >"$src/sub/deep.txt"
  printf '#!/bin/sh\necho hi\n' >"$src/script.sh"
  chmod 755 "$src/script.sh"
  printf 'GITMARKER\n' >"$src/.git/HEAD"
}

# mk_patch <from-label> <to-label> <from-file> <to-file> <out>: unified diff.
mk_patch() {
  diff -u --label "$1" --label "$2" "$3" "$4" >"$5" || true
}

# Staging trees for the fixture patches (app.txt chain, see contract 4).
stage="$checkout/$root/stage"
mkdir -p "$stage"
printf 'line1\nline2\nline3\n' >"$stage/base.txt"
printf 'line1\nMIDDLE\nline3\n' >"$stage/middle.txt"
printf 'line1\nMIDDLE2\nline3\n' >"$stage/final.txt"

# 1. wrong argument count: exit 2 + usage line, nothing under build/.
s1="$(mk_scratch usage)"
run_pw "$s1/scripts/patch-workspace.sh"
if [ "$pw_rc" -ne 2 ]; then
  echo "FAIL: no args must exit 2, got $pw_rc"
  printf '%s\n' "$pw_out"
  fail=1
fi
if ! printf '%s\n' "$pw_out" | grep -qF 'usage: patch-workspace.sh <component>'; then
  echo "FAIL: no args did not print the usage line"
  printf '%s\n' "$pw_out"
  fail=1
fi
run_pw "$s1/scripts/patch-workspace.sh" widget extra
if [ "$pw_rc" -ne 2 ]; then
  echo "FAIL: two args must exit 2, got $pw_rc"
  fail=1
fi
if [ -e "$s1/build" ]; then
  echo "FAIL: the usage errors created build/"
  ls -R "$s1/build" || true
  fail=1
fi

# 2. component source missing: exit 2 with the exact error and NO work dir.
# The stub resolves ghost to fixture/ghost, which is not planted.
s2="$(mk_scratch missing)"
run_pw "$s2/scripts/patch-workspace.sh" ghost
if [ "$pw_rc" -ne 2 ]; then
  echo "FAIL: missing component source must exit 2, got $pw_rc"
  printf '%s\n' "$pw_out"
  fail=1
fi
if ! printf '%s\n' "$pw_out" | grep -qxF "ERROR: component source not found: $s2/fixture/ghost"; then
  echo "FAIL: missing component source did not report 'component source not found: <src>'"
  printf '%s\n' "$pw_out"
  fail=1
fi
if [ -e "$s2/build" ]; then
  echo "FAIL: the source-missing guard created build/ anyway"
  ls -R "$s2/build" || true
  fail=1
fi

# 3. workspace layout: fresh byte-identical orig/new copies with .git
# excluded, stale work dir removed, exec bit kept, and the success banner.
s3="$(mk_scratch layout)"
mk_src "$s3" widget
mkdir -p "$s3/build/work/widget/orig"
printf 'STALE\n' >"$s3/build/work/widget/orig/stale.txt"
run_pw "$s3/scripts/patch-workspace.sh" widget
if [ "$pw_rc" -ne 0 ]; then
  echo "FAIL: valid run exited $pw_rc"
  printf '%s\n' "$pw_out"
  fail=1
fi
work3="$s3/build/work/widget"
if ! printf '%s\n' "$pw_out" | grep -qxF "Workspace ready: $work3 (edit files under new/ only)"; then
  echo "FAIL: valid run did not print the success banner"
  printf '%s\n' "$pw_out"
  fail=1
fi
if [ ! -d "$work3/orig" ] || [ ! -d "$work3/new" ]; then
  echo "FAIL: no orig/ and new/ under $work3"
  ls -lR "$work3" || true
  fail=1
fi
if ! diff -r --exclude .git "$s3/fixture/widget" "$work3/orig" >/dev/null 2>&1; then
  echo "FAIL: orig/ is not a fresh byte-identical copy of the fixture src"
  diff -r --exclude .git "$s3/fixture/widget" "$work3/orig" || true
  fail=1
fi
if ! diff -r "$work3/orig" "$work3/new" >/dev/null 2>&1; then
  echo "FAIL: orig/ and new/ are not byte-identical"
  diff -r "$work3/orig" "$work3/new" || true
  fail=1
fi
if [ -e "$work3/orig/.git" ] || [ -e "$work3/new/.git" ] ||
   find "$work3" -name 'GITMARKER*' -print -quit | grep -q .; then
  echo "FAIL: the .git exclusion leaked the src/.git marker into a copy"
  fail=1
fi
if [ -e "$work3/orig/stale.txt" ]; then
  echo "FAIL: an old work dir was not rm -rf'ed before the copies"
  fail=1
fi
if [ ! -x "$work3/orig/script.sh" ]; then
  echo "FAIL: rsync -a did not preserve the exec bit"
  fail=1
fi

# 4. patch loop under LC_ALL=en_US.UTF-8: maxdepth 1 (nested patch not
# applied), LC_ALL=C sort order (B-first before a-second - plain sort here
# would take a-second first and fail), each patch applied to BOTH trees,
# and an idempotent re-run leaving the trees identical.
s4="$(mk_scratch patches)"
mk_src "$s4" widget
mkdir -p "$s4/patches/widget/nested"
mk_patch a/app.txt b/app.txt "$stage/base.txt" "$stage/middle.txt" \
  "$s4/patches/widget/B-first.patch"
mk_patch a/app.txt b/app.txt "$stage/middle.txt" "$stage/final.txt" \
  "$s4/patches/widget/a-second.patch"
printf 'this nested patch must not be found (maxdepth 1)\n' \
  >"$s4/patches/widget/nested/00-nested.patch"
pw_rc=0
pw_out="$(LC_ALL=en_US.UTF-8 bash "$s4/scripts/patch-workspace.sh" widget 2>&1)" || pw_rc=$?
if [ "$pw_rc" -ne 0 ]; then
  echo "FAIL: valid chained patches under LC_ALL=en_US.UTF-8 exited $pw_rc (LC_ALL=C sort not pinned)"
  printf '%s\n' "$pw_out"
  fail=1
fi
work4="$s4/build/work/widget"
if ! diff "$stage/final.txt" "$work4/orig/app.txt" >/dev/null 2>&1; then
  echo "FAIL: patches were not applied to orig/ in LC_ALL=C order"
  diff "$stage/final.txt" "$work4/orig/app.txt" || true
  fail=1
fi
if ! diff "$stage/final.txt" "$work4/new/app.txt" >/dev/null 2>&1; then
  echo "FAIL: patches were not applied to new/"
  diff "$stage/final.txt" "$work4/new/app.txt" || true
  fail=1
fi
if ! diff -r "$work4/orig" "$work4/new" >/dev/null 2>&1; then
  echo "FAIL: orig/ and new/ differ after the patch loop"
  diff -r "$work4/orig" "$work4/new" || true
  fail=1
fi
if find "$work4" -name '*.rej' -print -quit | grep -q .; then
  echo "FAIL: patch left a .rej file"
  find "$work4" -name '*.rej' || true
  fail=1
fi
if ! printf '%s\n' "$pw_out" | grep -qxF "Workspace ready: $work4 (edit files under new/ only)"; then
  echo "FAIL: patched run did not print the success banner"
  printf '%s\n' "$pw_out"
  fail=1
fi
# Idempotent re-run: a second invocation must exit 0 and leave identical trees.
snap4="$s4/after-run1"
cp -a "$work4/orig" "$snap4"
pw_rc=0
pw_out="$(LC_ALL=en_US.UTF-8 bash "$s4/scripts/patch-workspace.sh" widget 2>&1)" || pw_rc=$?
if [ "$pw_rc" -ne 0 ]; then
  echo "FAIL: idempotent re-run exited $pw_rc"
  printf '%s\n' "$pw_out"
  fail=1
fi
if ! diff -r "$snap4" "$work4/orig" >/dev/null 2>&1; then
  echo "FAIL: the re-run changed the trees"
  diff -r "$snap4" "$work4/orig" || true
  fail=1
fi
if ! diff -r "$work4/orig" "$work4/new" >/dev/null 2>&1; then
  echo "FAIL: the re-run left orig/ and new/ different"
  diff -r "$work4/orig" "$work4/new" || true
  fail=1
fi

# 5. a patch that fails to apply: exact ERROR line and non-zero exit.
s5="$(mk_scratch badpatch)"
mk_src "$s5" widget
mkdir -p "$s5/patches/widget"
printf 'this is not a patch\n' >"$s5/patches/widget/99-bad.patch"
run_pw "$s5/scripts/patch-workspace.sh" widget
if [ "$pw_rc" -eq 0 ]; then
  echo "FAIL: a failing patch must exit non-zero"
  printf '%s\n' "$pw_out"
  fail=1
fi
if ! printf '%s\n' "$pw_out" | grep -qF "ERROR: patch failed to apply: $s5/patches/widget/99-bad.patch (in $s5/build/work/widget/orig)"; then
  echo "FAIL: failing patch did not report 'patch failed to apply: <pfile> (in <dir>)'"
  printf '%s\n' "$pw_out"
  fail=1
fi

# Tamper T1: drop the rsync --exclude .git flag; the planted .git/HEAD marker
# must appear in the copies. Proves the exclusion, not just the banner.
t1="$(mk_scratch t1-git-exclude)"
mk_src "$t1" widget
sed 's/ --exclude \.git//' "$t1/scripts/patch-workspace.sh" \
  >"$t1/scripts/patch-workspace-tampered.sh"
if grep -qF -- '--exclude .git' "$t1/scripts/patch-workspace-tampered.sh"; then
  echo "FAIL: tamper T1 setup: the sed did not drop --exclude .git"
  fail=1
fi
run_pw "$t1/scripts/patch-workspace-tampered.sh" widget
if [ "$pw_rc" -ne 0 ]; then
  echo "FAIL: tamper T1 setup: the guardless copy exited $pw_rc, expected 0"
  printf '%s\n' "$pw_out"
  fail=1
fi
if [ ! -e "$t1/build/work/widget/orig/.git/HEAD" ] ||
   ! grep -qF 'GITMARKER' "$t1/build/work/widget/orig/.git/HEAD" ||
   [ ! -e "$t1/build/work/widget/new/.git/HEAD" ]; then
  echo "FAIL: tamper T1 inconclusive - dropping --exclude .git did not leak the marker into the copies:"
  ls -lR "$t1/build/work/widget" || true
  fail=1
fi
echo "tamper T1 flagged: dropping the rsync --exclude .git flag leaks the src/.git marker into orig/ and new/"

# Tamper T2: delete the source-missing guard; the missing-component case must
# create the work dir and reach rsync (measured exit 23) instead of exiting 2.
t2="$(mk_scratch t2-source-guard)"
sed '/if \[ ! -d "\$src" \]; then/,/^fi$/d' "$t2/scripts/patch-workspace.sh" \
  >"$t2/scripts/patch-workspace-tampered.sh"
if grep -qF 'component source not found' "$t2/scripts/patch-workspace-tampered.sh"; then
  echo "FAIL: tamper T2 setup: the sed did not remove the source-missing guard"
  fail=1
fi
run_pw "$t2/scripts/patch-workspace-tampered.sh" ghost
if [ "$pw_rc" -eq 2 ]; then
  echo "FAIL: tamper T2 inconclusive - the guardless copy still exits 2 on a missing src"
  printf '%s\n' "$pw_out"
  fail=1
fi
if [ ! -d "$t2/build/work/ghost/orig" ] || [ ! -d "$t2/build/work/ghost/new" ]; then
  echo "FAIL: tamper T2 inconclusive - the guardless copy did not create the work dir before rsync:"
  ls -lR "$t2/build" || true
  fail=1
fi
if printf '%s\n' "$pw_out" | grep -qF 'component source not found'; then
  echo "FAIL: tamper T2 inconclusive - the guardless copy still reports the error"
  fail=1
fi
echo "tamper T2 flagged: dropping the source-missing guard makes the missing case create the work dir and hit rsync (exit $pw_rc, not 2)"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: patch-workspace.sh pins usage exit 2 (no build/), source-missing exit 2 (no work dir), fresh orig/new rsync copies with .git excluded and stale work removed, patches at maxdepth 1 applied to BOTH trees in LC_ALL=C order with an idempotent re-run, failed patch 'ERROR: patch failed to apply: <pfile> (in <dir>)' non-zero, success banner; tampers T1+T2 flagged"
