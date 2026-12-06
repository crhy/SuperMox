#!/usr/bin/env bash
# Offline check for patches/qemu-server/0004-cpu-flag-probe-timeout.patch (the
# shipped #12 release-blocker fix: pvestatd's bounded QEMU cpu-flag probe).
#
# The fixture (tests/fixtures/qemu-server-probe-timeout.pl) is the verbatim
# pre-image the CURRENT patch applies to with --fuzz=0: the debian/changelog
# pre-image of @@ -1,3, then the src/PVE/QemuServer.pm pre-image spanning
# lines 3027-3062 (hunk @@ -3030,8 context through hunk @@ -3054,9 tail),
# reconstructed from the patch's own context/'-' lines. The patch is applied to
# it as BOTH debian/changelog and src/PVE/QemuServer.pm in a scratch tree, so
# nothing but the patch and the fixture is needed - no upstream checkout.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

patchfile="patches/qemu-server/0004-cpu-flag-probe-timeout.patch"
fixture="tests/fixtures/qemu-server-probe-timeout.pl"
patch_md5="0296f8afef551e10da697687abce646b"
root="build/test-cpu-flag-probe"
tree="$root/tree"
target="$tree/src/PVE/QemuServer.pm"
chlog="$tree/debian/changelog"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$patchfile" ] || { echo "FAIL: patch missing: $patchfile"; exit 1; }
[ -f "$fixture" ]   || { echo "FAIL: fixture missing: $fixture"; exit 1; }

# the real patch must be byte-identical to the shipped #12 fix
if ! md5sum "$patchfile" | grep -q "$patch_md5"; then
  echo "FAIL: patch md5 changed (expected $patch_md5)"
  md5sum "$patchfile"
  exit 1
fi

# fresh scratch tree: the fixture copied to BOTH patched paths
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/src/PVE" "$t/debian"
  cp "$fixture" "$t/src/PVE/QemuServer.pm"
  cp "$fixture" "$t/debian/changelog"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --fuzz=0 < "$repo_root/$p" ) 2>&1
}

rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$patchfile")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $patchfile does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

check_file() {
  local desc="$1"; shift
  if ! grep -qF "$@" -- "$target"; then
    err "patched text missing: $desc"
  fi
}

line_of() {
  local pat="$1"
  grep -nE -- "$pat" "$target" | head -1 | cut -d: -f1
}

# --- the probe runs through the bounded sh wrapper, captured in an eval --------
check_file "run_command timeout => 30" 'timeout => 30'
check_file "the probe sh wrapper" 'exec "$@" 2>/dev/null'
check_file "the probe wrapper is /bin/sh -c" "/bin/sh"
check_file "the probe call keeps noerr/quiet" 'noerr => 1, quiet => 0'
check_file "the probe error is captured into \$start_err" '$start_err = $@;'

# --- the teardown ordering ----------------------------------------------------
check_file "vm_stop still force-stops the probe" 'vm_stop(undef, $fakevmid, 1, 1, 10, 0, 1);'

stop_line="$(line_of '^ *vm_stop\(undef, \$fakevmid, 1, 1, 10, 0, 1\);$')"
start_err_die_line="$(line_of '^ *die \$start_err if \$start_err;$')"
err_die_line="$(line_of '^ *die \$err if \$err;$')"

if [ -z "$stop_line" ] || [ -z "$start_err_die_line" ] || [ -z "$err_die_line" ]; then
  err "could not locate the teardown order markers"
elif [ "$stop_line" -lt "$start_err_die_line" ] && [ "$start_err_die_line" -lt "$err_die_line" ]; then
  :
else
  err "teardown order wrong (vm_stop=$stop_line die_start_err=$start_err_die_line die_err=$err_die_line)"
fi

# --- the changelog stanza the patch adds --------------------------------------
if ! grep -q '9.2.13+supermox2' "$chlog"; then
  err "patched debian/changelog lacks the 9.2.13+supermox2 stanza"
fi

# --- fixture discipline -------------------------------------------------------
# (1) applying the patch twice must fail (--forward no-op on an already-applied tree)
rc=0
out="$(apply_patch "$tree" "$patchfile")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying the patch a second time should fail, but it succeeded"
fi

# (2) a one-character mutation of the fixture must make --fuzz=0 application FAIL
prep_tree "$root/mut"
mut="$fixture.mut"
sed 's/always stop, even if QMP failed/always stop, even if QMP faileD/' "$fixture" > "$mut"
cp "$mut" "$root/mut/src/PVE/QemuServer.pm"
cp "$mut" "$root/mut/debian/changelog"
rc=0
out="$(apply_patch "$root/mut" "$patchfile")" || rc=$?
rm -f "$mut"
if [ "$rc" -eq 0 ]; then
  err "the patch applied to a one-character-mutated fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: 0004 applies to the pinned fixture and pins the probe (timeout => 30, sh wrapper, \$start_err, vm_stop before both dies, changelog stanza)"

# --- tamper self-tests: the pins are non-vacuous (real patch untouched) -------
# (a) a patch copy with 'timeout => 30' deleted -> the timeout pin FAILS
tamA="$root/tamper-a.patch"
sed 's/, timeout => 30)/)/' "$patchfile" > "$tamA"
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (timeout deleted) should still apply, but it failed (exit $rc)"
elif grep -qF 'timeout => 30' "$root/tA/src/PVE/QemuServer.pm"; then
  err "tamper A: timeout pin is vacuous (timeout => 30 still present)"
fi

# (b) a patch copy with 'die $start_err if $start_err;' moved ABOVE vm_stop
tamB="$root/tamper-b.patch"
python3 - "$patchfile" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ('         vm_stop(undef, $fakevmid, 1, 1, 10, 0, 1);\n'
       ' \n'
       '+        die $start_err if $start_err;\n'
       '         die $err if $err;\n')
new = ('+        die $start_err if $start_err;\n'
       '         vm_stop(undef, $fakevmid, 1, 1, 10, 0, 1);\n'
       ' \n'
       '         die $err if $err;\n')
assert src.count(old) == 1, "could not locate hunk 2 teardown block to reorder"
open(sys.argv[2], 'w').write(src.replace(old, new))
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (die moved) should still apply, but it failed (exit $rc)"
else
  b_stop="$(grep -nE '^ *vm_stop\(undef, \$fakevmid, 1, 1, 10, 0, 1\);$' "$root/tB/src/PVE/QemuServer.pm" | head -1 | cut -d: -f1)"
  b_se="$(grep -nE '^ *die \$start_err if \$start_err;$' "$root/tB/src/PVE/QemuServer.pm" | head -1 | cut -d: -f1)"
  if [ -n "$b_stop" ] && [ -n "$b_se" ] && [ "$b_stop" -lt "$b_se" ]; then
    err "tamper B: order pin is vacuous (die \$start_err still below vm_stop)"
  fi
fi

# the real patch must be untouched by every tamper
if ! md5sum "$patchfile" | grep -q "$patch_md5"; then
  err "the real patch changed during the tamper tests"
fi

rm -rf "$root"
echo "OK: cpu-flag probe timeout guard (tests/test-cpu-flag-probe.sh)"
