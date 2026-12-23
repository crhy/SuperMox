#!/usr/bin/env bash
# Offline guard for the pve-manager ifupdown2-devuan patch:
# patches/pve-manager/0005-network-ifupdown2-devuan.patch.
#
# The fixture (tests/fixtures/pve-manager-network-ifupdown2/pve-manager/
# PVE/API2/Network.pm) is the verbatim pre-image the CURRENT patch applies to
# with --fuzz=0, reconstructed ONLY from the patch's own context/'-' lines
# (never by reading upstream/): the ifupdown2_version() unpack, the die, the
# incompatible-version message and the '... || !$pve;' guard, padded with
# blank lines up to the hunk's own old-start 876 so the hunk matches at its
# suggested position. On Devuan/ifupdown2 the $pve flag (set only by the
# Proxmox-built ifupdown2) is never true, so the old die rejected every
# SuperMox node; the fork keeps only the version floor. The basename
# 0005-network-ifupdown2-devuan.patch is referenced by NO test, so this guard
# pins by FULL PATH + md5. No perl execution (text pins only), no network,
# ZERO systemd (the fixture proves the $pve Proxmox-repo requirement was
# present, the patched tree proves it gone).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-manager/0005-network-ifupdown2-devuan.patch"
md5_1="7854418f65c98aaba7daeed50deb28a8"
fixtures="tests/fixtures/pve-manager-network-ifupdown2/pve-manager"
root="build/test-pve-manager-network-ifupdown2"
tree="$root/tree"
net="$tree/PVE/API2/Network.pm"

guard='        if $v < (1 * 100000 + 2 * 1000 + 8 * 10);'
oldguard='        if $v < (1 * 100000 + 2 * 1000 + 8 * 10) || !$pve;'
unpack='    my ($v, $pve, $v_str) = ifupdown2_version();'
msg='"incompatible '"'"'ifupdown2'"'"' package version '"'"'$v_str'"'"'! Did you install from Proxmox repositories?\n"'

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$fixtures/PVE/API2/Network.pm" ] || {
  echo "FAIL: fixture missing: $fixtures/PVE/API2/Network.pm"; exit 1; }

# the shipped patch must be byte-identical (full path + md5, never basename:
# no test references 0005-network-ifupdown2-devuan.patch at all, so a
# basename pin would be pinned by nothing)
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"
  md5sum "$p1"
  exit 1
fi

# fresh scratch tree: the fixture file at the path the patch carries
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/PVE/API2"
  cp "$fixtures/PVE/API2/Network.pm" "$t/PVE/API2/Network.pm"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0 < "$p" ) 2>&1
}

# --- the patch applies to the fixture with --fuzz=0 -----------------------------
rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- the guard line is exactly the floor-only line, the '|| !$pve' term is GONE -
if ! grep -qxF -- "$guard" "$net"; then
  err "patched Network.pm does not carry the exact floor-only guard line"
fi
if grep -qF -- '!$pve' "$net"; then
  err "patched Network.pm still carries the \$pve Proxmox-repo requirement"
fi

# --- the ifupdown2_version() unpack and the incompatible-version message intact -
if ! grep -qF -- "$unpack" "$net"; then
  err "patched Network.pm lost the ifupdown2_version() unpack"
fi
if ! grep -qF -- "$msg" "$net"; then
  err "patched Network.pm lost the incompatible-version message"
fi
if ! grep -qF -- 'Did you install from Proxmox repositories?' "$net"; then
  err "patched Network.pm lost the Proxmox-repositories hint"
fi

# --- the fixture proves the \$pve requirement was present -----------------------
if ! grep -qxF -- "$oldguard" "$fixtures/PVE/API2/Network.pm"; then
  err "fixture does not even carry the original '... || !\$pve;' guard"
fi
if ! grep -qF -- "$unpack" "$fixtures/PVE/API2/Network.pm"; then
  err "fixture does not even carry the ifupdown2_version() unpack"
fi
if ! grep -qF -- "$msg" "$fixtures/PVE/API2/Network.pm"; then
  err "fixture does not even carry the incompatible-version message"
fi

# --- fixture discipline ---------------------------------------------------------
# (1) applying the patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi

# (2) a one-character context mutation must make --fuzz=0 application FAIL
prep_tree "$root/mut-pve"
sed 's/|| !\$pve;/|| !$pvee;/' "$fixtures/PVE/API2/Network.pm" \
  > "$root/mut-pve/PVE/API2/Network.pm"
rc=0
out="$(apply_patch "$root/mut-pve" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated '|| !\$pve' guard line (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch applies to the pinned fixture and pins the ifupdown2-devuan relaxation (the guard line is exactly the floor-only 'if \$v < (1 * 100000 + 2 * 1000 + 8 * 10);' with the '|| !\$pve' term gone, while the ifupdown2_version() unpack and the incompatible-version message with the Proxmox-repositories hint stay intact)"

# --- tamper self-tests: the pins are non-vacuous (the real patch untouched) -----
# (a) a copy of 0005 whose hunk re-adds the removed '|| !$pve;' guard
#     (the + line rewritten identical to the - line, counts unchanged) ->
#     zero-fuzz apply still succeeds, so the tree keeps the '$pve' term and
#     the no-'|| !$pve' pin must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ('-        if $v < (1 * 100000 + 2 * 1000 + 8 * 10) || !$pve;\n'
       '+        if $v < (1 * 100000 + 2 * 1000 + 8 * 10);\n')
assert src.count(old) == 1, 'floor-only guard pair not found in 0005'
removed = old.splitlines(keepends=True)[0]
new = src.replace(old, removed + '+' + removed[1:])
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A ($p1 re-adding the removed || !\$pve guard) should still apply, but it failed (exit $rc)"
elif ! grep -qF -- '!$pve' "$root/tA/PVE/API2/Network.pm"; then
  err "tamper A: the no-|| !\$pve pin is vacuous (the \$pve term did not reappear)"
else
  echo "OK: tamper A (0005 re-adding the removed || !\$pve guard) applies but the no-|| !\$pve pin fails"
fi

# (b) a copy of 0005 whose hunk changes the version floor (8 * 10 -> 9 * 10)
#     -> zero-fuzz apply still succeeds, but the tree carries the floored
#     line, so the exact-guard-line pin must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p1" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+        if $v < (1 * 100000 + 2 * 1000 + 8 * 10);\n'
assert src.count(old) == 1, 'floor line not found in 0005'
new = src.replace(old, '+        if $v < (1 * 100000 + 2 * 1000 + 9 * 10);\n')
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B ($p1 with the version floor raised to 9 * 10) should still apply, but it failed (exit $rc)"
elif grep -qxF -- "$guard" "$root/tB/PVE/API2/Network.pm"; then
  err "tamper B: the exact guard-line pin is vacuous (the floored line still matches)"
else
  echo "OK: tamper B (0005 with the floor raised to 9 * 10) applies but the exact guard-line pin fails"
fi

# the real patch must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0005 changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-manager network ifupdown2-devuan patch guard (tests/test-pve-manager-network-ifupdown2.sh)"
