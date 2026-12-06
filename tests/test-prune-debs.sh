#!/usr/bin/env bash
# Contract guard for scripts/prune-debs.sh (task f374).
#
# prune-debs.sh removes superseded .deb files from a local repo directory: for
# each (Package, Architecture) it keeps ONLY the highest Version and deletes the
# rest. It reads the real fields with `dpkg-deb -f` (filenames are unreliable --
# the Rust toolchain embeds underscores in the version), and orders versions
# with `dpkg --compare-versions ... gt`, i.e. the exact epoch/tilde ordering
# apt/dpkg use. For each pruned file it prints
# `prune: <base> superseded by <base>` to STDERR before `rm -f`-ing it.
#
# No dedicated offline test references this script on ANY ref (the only test
# that touches it, tests/test-vm-build-tooling.sh, is a VM/live test), so the
# dedup/keep-highest contract is otherwise unguarded offline. THIS guard pins it:
#   * argc: zero or two args -> `usage: <script> <dir>` on stderr + exit 2;
#   * a missing dir -> exit 0 (no work); an empty dir (no .deb) -> exit 0;
#   * same (Package, Arch), two Versions -> only the highest survives, the
#     lower is deleted and the `prune: ... superseded by ...` line is on stderr;
#   * same Package at DIFFERENT architectures are kept independently (key is
#     pkg|arch), so amd64 1.0 and arm64 1.0 both survive;
#   * a dpkg epoch case (`1:1.0` vs `2.0`) keeps the epoch one -- dpkg ordering,
#     NOT a naive string compare (which would keep the wrong file).
#
# Finally, tamper self-tests run COPIES of the script with the dpkg version
# compare swapped for a naive string compare, the missing-dir `exit 0` turned
# into a hard error, and the prune `rm -f` turned into `:` -- each tampered copy
# MUST fail its matching assertion, proving this guard is not vacuous.
set -euo pipefail

cd "$(dirname "$0")/.."

SCRIPT="scripts/prune-debs.sh"
if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi

fail=0

TMP="$(pwd)/build/test-prune-debs"
rm -rf "$TMP"
mkdir -p "$TMP/stage"

# Build a FAKE .deb in $1 named <name>.deb whose real fields are
# Package/Version/Architecture ($2/$3/$4). dpkg-deb --build is fully offline;
# --root-owner-group keeps it warning-free under a non-root uid.
build_deb() {
  local out="$1" name="$2" pkg="$3" ver="$4" arch="$5"
  local stage="$TMP/stage/$name"
  rm -rf "$stage"
  mkdir -p "$stage/DEBIAN"
  {
    printf 'Package: %s\n' "$pkg"
    printf 'Version: %s\n' "$ver"
    printf 'Architecture: %s\n' "$arch"
    printf 'Maintainer: prune-debs guard <guard@example.com>\n'
    printf 'Description: offline prune-debs guard fixture\n'
  } > "$stage/DEBIAN/control"
  dpkg-deb --root-owner-group --build "$stage" "$out/$name.deb" >/dev/null 2>&1
}

# ===========================================================================
# Contract predicates: each builds its own fixture, runs $1 (the script under
# test) on it, and returns 0 when the contract holds, non-zero when it does
# not. Each runs against the shipped script (must pass) and a tampered copy
# (must fail), so the guard cannot be vacuous.
# ===========================================================================

# same Package + arch, two Versions -> only the highest survives; the lower is
# deleted and the prune notice is on stderr.
chk_prune_keeps_highest() {
  local s="$1" d="$TMP/keep-hi" err="$TMP/keep-hi.err"
  rm -rf "$d"; mkdir -p "$d"
  build_deb "$d" drop-1.0 alpha 1.0 amd64
  build_deb "$d" keep-2.0 alpha 2.0 amd64
  bash "$s" "$d" >/dev/null 2>"$err" || true
  [ -f "$d/keep-2.0.deb" ] || return 1
  [ ! -e "$d/drop-1.0.deb" ] || return 1
  grep -qF 'prune: drop-1.0.deb superseded by keep-2.0.deb' "$err"
}

# same Package, DIFFERENT architectures -> both survive (the key is pkg|arch).
chk_different_arch_both_kept() {
  local s="$1" d="$TMP/arch"
  rm -rf "$d"; mkdir -p "$d"
  build_deb "$d" g-amd64-1.0 gamma 1.0 amd64
  build_deb "$d" g-arm64-1.0 gamma 1.0 arm64
  bash "$s" "$d" >/dev/null 2>&1 || true
  [ -f "$d/g-amd64-1.0.deb" ] && [ -f "$d/g-arm64-1.0.deb" ]
}

# dpkg epoch ordering: `1:1.0` outranks `2.0`, so the epoch file survives and
# the plain 2.0 is pruned -- a naive string compare would keep the wrong one.
chk_epoch_order() {
  local s="$1" d="$TMP/epoch"
  rm -rf "$d"; mkdir -p "$d"
  build_deb "$d" epoch-keep epoch-pkg 1:1.0 amd64
  build_deb "$d" plain-drop epoch-pkg 2.0 amd64
  bash "$s" "$d" >/dev/null 2>&1 || true
  [ -f "$d/epoch-keep.deb" ] && [ ! -e "$d/plain-drop.deb" ]
}

# a missing dir is not an error: exit 0, nothing done.
chk_missing_dir_exit0() {
  local s="$1" miss="$TMP/no-such-dir" rc=0
  rm -rf "$miss"
  bash "$s" "$miss" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ]
}

# an empty dir (no .deb, nullglob) is not an error: exit 0.
chk_empty_dir_exit0() {
  local s="$1" d="$TMP/empty" rc=0
  rm -rf "$d"; mkdir -p "$d"
  bash "$s" "$d" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ]
}

# zero args -> usage on stderr + exit 2.
chk_no_arg_usage2() {
  local s="$1" err="$TMP/noarg.err" rc=0
  bash "$s" 2>"$err" >/dev/null || rc=$?
  [ "$rc" -eq 2 ] && grep -q 'usage:' "$err"
}

# two args -> usage on stderr + exit 2.
chk_two_args_usage2() {
  local s="$1" err="$TMP/twoarg.err" rc=0
  bash "$s" a b 2>"$err" >/dev/null || rc=$?
  [ "$rc" -eq 2 ] && grep -q 'usage:' "$err"
}

# ===========================================================================
# 1) the shipped script must hold every contract predicate
# ===========================================================================
assert_ok() { # $1 = predicate fn, $2 = description
  if ! "$1" "$SCRIPT"; then
    echo "FAIL: $SCRIPT breaks: $2"
    fail=1
  fi
}

assert_ok chk_prune_keeps_highest      "keep highest Version, prune lower + stderr notice"
assert_ok chk_different_arch_both_kept "same Package, different Arch both survive"
assert_ok chk_epoch_order              "dpkg epoch ordering (1:1.0 beats 2.0)"
assert_ok chk_missing_dir_exit0        "missing dir exits 0"
assert_ok chk_empty_dir_exit0          "empty dir exits 0"
assert_ok chk_no_arg_usage2            "zero args -> usage + exit 2"
assert_ok chk_two_args_usage2          "two args -> usage + exit 2"

# ===========================================================================
# 2) tamper self-tests: every tampered COPY MUST break its matching assertion,
#    proving the guard above is not vacuous. The shipped script is never edited.
# ===========================================================================
assert_tamper() { # $1 = predicate fn, $2 = tampered copy, $3 = description
  if "$1" "$2"; then
    echo "FAIL: guard for $3 is vacuous -- the tampered copy still passed"
    fail=1
  fi
}

# (a) swap the dpkg version compare for a naive string compare: epoch case
#     keeps the wrong file (2.0) and prunes 1:1.0.
awk '/^[[:space:]]*if .*dpkg --compare-versions/{
       print "  if [ -z \"${best_ver[$key]:-}\" ] || [[ \"$ver\" > \"${best_ver[$key]}\" ]]; then";
       next
     } {print}' "$SCRIPT" > "$TMP/tamper-string.sh"
assert_tamper chk_epoch_order "$TMP/tamper-string.sh" "dpkg epoch ordering (naive string compare)"

# (b) turn the missing-dir `exit 0` into a hard error -> exit-0 pin fails.
sed 's#^\[ -d "\$dir" \] || exit 0$#[ -d "$dir" ] || { echo "prune-debs: no such dir" >\&2; exit 1; }#' \
  "$SCRIPT" > "$TMP/tamper-missing.sh"
assert_tamper chk_missing_dir_exit0 "$TMP/tamper-missing.sh" "missing dir exits 0"

# (c) turn the prune `rm -f` into `:` -> the superseded file survives.
sed 's#^[[:space:]]*rm -f "\$f"$#    :#' "$SCRIPT" > "$TMP/tamper-rm.sh"
assert_tamper chk_prune_keeps_highest "$TMP/tamper-rm.sh" "prune deletes the superseded file"

rm -rf "$TMP"

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: prune-debs.sh keeps the highest Version per (Package,Arch) (deleting the lower + pruning notice on stderr), keeps same-Package/different-Arch independently, uses dpkg epoch ordering (1:1.0 beats 2.0), exits 0 on missing/empty dirs, and usage+exit 2 on wrong argc; tampered copies (naive string compare, missing-dir error, prune no-op) each fail"
