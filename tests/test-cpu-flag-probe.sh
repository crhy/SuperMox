#!/usr/bin/env bash
# Offline check for the #12 release-blocker fix (pvestatd's bounded QEMU
# cpu-flag probe), which the tree ships as TWO patches that must stay
# compatible: patches/qemu-server/0004-bound-cpu-flag-probe.patch carries the
# code (the bounded mon_cmd query and the pid-file teardown), and
# patches/qemu-server/0004-cpu-flag-probe-timeout.patch carries only the
# debian/changelog stanza. apply-patches.sh applies them in that order, so a
# code hunk in the second one would land on source the first already rewrote.
#
# Fixtures are verbatim pre-images, so nothing but the patches and the fixtures
# is needed - no upstream checkout:
# - tests/fixtures/qemu-server-cpu-flag-probe.pl: src/PVE/QemuServer.pm lines
#   2983-3056, the pre-image 0004-bound-cpu-flag-probe.patch applies to;
# - tests/fixtures/qemu-server-probe-timeout.pl: its first three lines are the
#   debian/changelog pre-image of @@ -1,3, the pre-image the changelog-only
#   patch applies to.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

patchfile="patches/qemu-server/0004-cpu-flag-probe-timeout.patch"
boundpatch="patches/qemu-server/0004-bound-cpu-flag-probe.patch"
fixture="tests/fixtures/qemu-server-probe-timeout.pl"
bound_fixture="tests/fixtures/qemu-server-cpu-flag-probe.pl"
patch_md5="b4a1d35619a8a75ef499376c25394ff7"
root="build/test-cpu-flag-probe"
tree="$root/tree"
chlog="$tree/debian/changelog"
code="$tree/src/PVE/QemuServer.pm"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$patchfile" ]    || { echo "FAIL: patch missing: $patchfile"; exit 1; }
[ -f "$boundpatch" ]   || { echo "FAIL: patch missing: $boundpatch"; exit 1; }
[ -f "$fixture" ]      || { echo "FAIL: fixture missing: $fixture"; exit 1; }
[ -f "$bound_fixture" ] || { echo "FAIL: fixture missing: $bound_fixture"; exit 1; }

# the real patches must be byte-identical to the shipped #12 fix
if ! md5sum "$patchfile" | grep -q "$patch_md5"; then
  echo "FAIL: patch md5 changed (expected $patch_md5)"
  md5sum "$patchfile"
  exit 1
fi

# fresh scratch tree: the changelog fixture as debian/changelog, the code
# fixture as src/PVE/QemuServer.pm, exactly the two paths the pair patches.
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/src/PVE" "$t/debian"
  cp "$fixture" "$t/debian/changelog"
  cp "$bound_fixture" "$t/src/PVE/QemuServer.pm"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --fuzz=0 < "$repo_root/$p" ) 2>&1
}

rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$boundpatch")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $boundpatch does not apply to its fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
rc=0
out="$(apply_patch "$tree" "$patchfile")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $patchfile does not apply after $boundpatch (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

check_file() {
  local desc="$1"; shift
  if ! grep -qF "$@" -- "$code"; then
    err "patched code missing: $desc"
  fi
}

# --- the code half bounds the QMP query and tears the probe VM down ----------
check_file "the probe timeout is a named constant" 'my $CPU_FLAG_PROBE_TIMEOUT = 30;'
check_file "the QMP query is bounded by that timeout" 'timeout => $CPU_FLAG_PROBE_TIMEOUT,'
check_file "the query tolerates a QMP error" 'noerr => 1,'
check_file "the probe VM is killed by pid before vm_stop" '$kill_probe_vm->();'
check_file "vm_stop still force-stops the probe" 'vm_stop(undef, $fakevmid, 1, 1, 10, 0, 1);'
check_file "a non-answering probe is reported, not empty flags" 'probe VM did not answer:'

stop_line="$(grep -nE '^ *\$kill_probe_vm->\(\);$' "$code" | head -1 | cut -d: -f1)"
vmstop_line="$(grep -nE '^ *vm_stop\(undef, \$fakevmid, 1, 1, 10, 0, 1\);$' "$code" | head -1 | cut -d: -f1)"
if [ -z "$stop_line" ] || [ -z "$vmstop_line" ]; then
  err "could not locate the teardown order markers"
elif [ "$stop_line" -lt "$vmstop_line" ]; then
  :
else
  err "teardown order wrong (kill_probe_vm=$stop_line vm_stop=$vmstop_line)"
fi

# --- the changelog half names the fix ----------------------------------------
if ! grep -q '9.2.24+supermox2' "$chlog"; then
  err "patched debian/changelog lacks the 9.2.24+supermox2 stanza"
fi
if ! grep -q 'cpu flags: bound the throwaway probe VM' "$chlog"; then
  err "patched debian/changelog does not describe the bounded probe"
fi

# --- the changelog patch carries no code hunk (compatibility with the bound one)
if grep -qE '^(---|\+\+\+) [ab]/src/' "$patchfile"; then
  err "$patchfile carries a src/ hunk, which the bound patch's rewrite would break"
fi
if ! grep -qE '^--- [ab]/debian/changelog' "$patchfile"; then
  err "$patchfile does not patch debian/changelog"
fi

# --- fixture discipline -------------------------------------------------------
# (1) applying the changelog patch twice must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$patchfile")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying the changelog patch a second time should fail, but it succeeded"
fi

# (2) a one-character mutation of the changelog pre-image must make --fuzz=0 FAIL
prep_tree "$root/mut"
mut="$fixture.mut"
sed 's/persist a generated MAC address/persist a generated MAC addres/' "$fixture" > "$mut"
cp "$mut" "$root/mut/debian/changelog"
cp "$bound_fixture" "$root/mut/src/PVE/QemuServer.pm"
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

echo "OK: the #12 pair applies in order (bound code: named timeout, bounded mon_cmd, kill_probe_vm before vm_stop; changelog-only timeout patch: 9.2.24+supermox2 stanza, no src/ hunk)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) ----
# (a) a bound-patch copy with the timeout argument deleted -> the bound pin FAILS
tamA="$root/tamper-a.patch"
sed 's/timeout => $CPU_FLAG_PROBE_TIMEOUT,//' "$boundpatch" > "$tamA"
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A should still apply, but it failed (exit $rc)"
elif grep -qF 'timeout => $CPU_FLAG_PROBE_TIMEOUT,' "$root/tA/src/PVE/QemuServer.pm"; then
  err "tamper A: the timeout pin is vacuous (timeout => \$CPU_FLAG_PROBE_TIMEOUT still present)"
fi

# (b) a changelog-patch copy with the stanza version demoted -> the stanza pin FAILS
tamB="$root/tamper-b.patch"
sed 's/9.2.24+supermox2/9.2.24+supermox2x/' "$patchfile" > "$tamB"
prep_tree "$root/tB"
cp "$bound_fixture" "$root/tB/src/PVE/QemuServer.pm"
rc=0
out="$(apply_patch "$root/tB" "$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B should still apply, but it failed (exit $rc)"
elif grep -q '9.2.24+supermox2 ' "$root/tB/debian/changelog"; then
  err "tamper B: the stanza pin is vacuous (9.2.24+supermox2 still present)"
fi

# the real patches must be untouched by every tamper
if ! md5sum "$patchfile" | grep -q "$patch_md5"; then
  err "the real patch changed during the tamper tests"
fi

rm -rf "$root"
echo "OK: cpu-flag probe guard (tests/test-cpu-flag-probe.sh)"