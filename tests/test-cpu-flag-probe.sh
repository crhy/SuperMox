#!/usr/bin/env bash
# Offline check for the shipped SuperMox#12 fix in patches/qemu-server/: the
# bounded QEMU CPU-flag probe pvestatd runs on the first boot after an install.
#
# The fix is a pair: 0004-bound-cpu-flag-probe.patch carries the code (the
# bounded probe start, the bounded QMP query and the teardown on every path) and
# 0004-cpu-flag-probe-timeout.patch + 0005-changelog-supermox3.patch carry the
# two changelog stanzas that describe it. This test applies all three in the
# order scripts/apply-patches.sh uses, to the verbatim pinned pre-images, and
# pins what the stanzas promise.
#
# Pre-images: tests/fixtures/qemu-server-cpu-flag-probe.pl is the pinned
# src/PVE/QemuServer.pm excerpt (lines 2983-3056); the first three lines of
# tests/fixtures/qemu-server-probe-timeout.pl are the pinned debian/changelog
# pre-image of @@ -1,3. No upstream checkout is needed.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

code_patch="patches/qemu-server/0004-bound-cpu-flag-probe.patch"
chlog_patch="patches/qemu-server/0004-cpu-flag-probe-timeout.patch"
chlog_patch3="patches/qemu-server/0005-changelog-supermox3.patch"
code_fixture="tests/fixtures/qemu-server-cpu-flag-probe.pl"
chlog_fixture="tests/fixtures/qemu-server-probe-timeout.pl"

code_md5="a3485a4b33231b9be28718cf0b6d2b48"
chlog_md5="b4a1d35619a8a75ef499376c25394ff7"
chlog3_md5="6c9267f2a9bc51335ddb27eca506f103"

root="build/test-cpu-flag-probe"
tree="$root/tree"
target="$tree/src/PVE/QemuServer.pm"
chlog="$tree/debian/changelog"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$code_patch" "$chlog_patch" "$chlog_patch3" "$code_fixture" "$chlog_fixture"; do
  [ -f "$f" ] || { echo "FAIL: missing: $f"; exit 1; }
done

# the three patches must be byte-identical to the shipped #12 fix
for pair in "$code_patch:$code_md5" "$chlog_patch:$chlog_md5" "$chlog_patch3:$chlog3_md5"; do
  p="${pair%%:*}"; want="${pair##*:}"
  if ! md5sum "$p" | grep -q "$want"; then
    echo "FAIL: $p md5 changed (expected $want)"
    md5sum "$p"
    exit 1
  fi
done

# fresh scratch tree: each fixture at the path its patch applies to
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/src/PVE" "$t/debian"
  cp "$code_fixture" "$t/src/PVE/QemuServer.pm"
  head -3 "$chlog_fixture" > "$t/debian/changelog"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --fuzz=0 < "$repo_root/$p" ) 2>&1
}

apply_shipped() {
  local t="$1" rc=0 out
  for p in "$code_patch" "$chlog_patch" "$chlog_patch3"; do
    out="$(apply_patch "$t" "$p")" || { rc=$?; break; }
    if printf '%s\n' "$out" | grep -qE 'FAILED|garbage'; then
      printf '%s\n' "$out"
      return 1
    fi
  done
  return "$rc"
}

rm -rf "$root"
prep_tree "$tree"
if ! apply_shipped "$tree"; then
  echo "FAIL: the shipped #12 patch set does not apply to the pinned fixtures with --fuzz=0"
  exit 1
fi

check_file() {
  local desc="$1"; shift
  if ! grep -q "$@" -- "$target"; then
    err "patched text missing: $desc"
  fi
}

line_of() {
  local pat="$1"
  grep -nE -- "$pat" "$target" | head -1 | cut -d: -f1
}

# --- the probe START is bounded and its stderr cannot hold run_command open ---
check_file "the probe runs through a wrapper that puts its stderr on /dev/null" \
  -F 'exec "$@" 2>/dev/null'
check_file "the start carries the named timeout" \
  -F 'noerr => 1, quiet => 0, timeout => $CPU_FLAG_PROBE_TIMEOUT);'

start_line="$(line_of '^ *my \$rc = run_command\(')"
to_line="$(line_of '^ *noerr => 1, quiet => 0, timeout => \$CPU_FLAG_PROBE_TIMEOUT\);$')"
eval_line="$(line_of '^ *eval \{$')"
die_rc_line="$(line_of '^ *die "QEMU flag querying VM exited with code " \. \$rc if \$rc;$')"
if [ -z "$start_line" ] || [ -z "$to_line" ] || [ -z "$eval_line" ] || [ -z "$die_rc_line" ]; then
  err "could not locate the bounded probe start markers"
elif [ "$eval_line" -lt "$start_line" ] && [ "$start_line" -lt "$to_line" ] && \
     [ "$to_line" -lt "$die_rc_line" ]; then
  :
else
  err "the probe start is not bounded inside the guarded block" \
      "(eval=$eval_line run=$start_line timeout=$to_line die_rc=$die_rc_line)"
fi

# --- the QMP query is bounded, and a timeout is a failed probe not empty flags -
check_file "the QMP query carries the named timeout" \
  -F 'timeout => $CPU_FLAG_PROBE_TIMEOUT,'
check_file "a QMP error or timeout is reported as a failed probe" \
  -E 'die .*cmd_result->\{error\}'

# --- the teardown runs on every exit path -------------------------------------
check_file "the probe pid is read from the pidfile" -F 'IO::File->new("<$pidfile")'
check_file "the probe pid gets SIGTERM" -F "kill 'TERM', \$pid;"
check_file "the probe pid gets SIGKILL" -F "kill 'KILL', \$pid;"
check_file "vm_stop still force-stops vmid -1" \
  -F 'vm_stop(undef, $fakevmid, 1, 1, 10, 0, 1);'

err_line="$(line_of '^ *my \$err = \$@;$')"
kill_line="$(line_of '^ *\$kill_probe_vm->\(\);$')"
stop_line="$(line_of '^ *vm_stop\(undef, \$fakevmid, 1, 1, 10, 0, 1\);$')"
die_line="$(line_of '^ *die \$err if \$err;$')"
if [ -z "$err_line" ] || [ -z "$kill_line" ] || [ -z "$stop_line" ] || [ -z "$die_line" ]; then
  err "could not locate the teardown order markers"
elif [ "$err_line" -lt "$kill_line" ] && [ "$kill_line" -lt "$stop_line" ] && \
     [ "$stop_line" -lt "$die_line" ]; then
  :
else
  err "teardown is not on the timeout path (err=$err_line kill=$kill_line stop=$stop_line die=$die_line)"
fi

# --- the two changelog stanzas the patch pair adds, in order -------------------
grep -q '9.2.24+supermox2' "$chlog" || err "patched debian/changelog lacks the 9.2.24+supermox2 stanza"
grep -q '9.2.24+supermox3' "$chlog" || err "patched debian/changelog lacks the 9.2.24+supermox3 stanza"
s2="$(grep -n '9.2.24+supermox2' "$chlog" | head -1 | cut -d: -f1)"
s3="$(grep -n '9.2.24+supermox3' "$chlog" | head -1 | cut -d: -f1)"
if [ -n "$s2" ] && [ -n "$s3" ] && [ "$s3" -lt "$s2" ]; then
  :
else
  err "changelog stanzas are out of order (supermox3=$s3 supermox2=$s2)"
fi

# --- fixture discipline -------------------------------------------------------
# (1) applying the shipped set twice must fail (--forward no-op)
rc=0
apply_shipped "$tree" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying the shipped patch set a second time should fail, but it succeeded"
fi

# (2) a one-character mutation of the code fixture must make --fuzz=0 application FAIL
prep_tree "$root/mut"
mut="$root/code.mut"
sed 's/always stop, even if QMP failed/always stop, even if QMP faileD/' "$code_fixture" > "$mut"
cp "$mut" "$root/mut/src/PVE/QemuServer.pm"
rc=0
out="$(apply_patch "$root/mut" "$code_patch")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "the code patch applied to a one-character-mutated fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the shipped #12 patch set applies to the pinned fixtures and pins the probe (bounded start, stderr on /dev/null, bounded QMP, teardown on every path, both changelog stanzas)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -----
# (a) a copy with the start's timeout deleted -> the bounded-start pin FAILS
tamA="$root/tamper-a.patch"
sed 's/, timeout => \$CPU_FLAG_PROBE_TIMEOUT);/);/' "$code_patch" > "$tamA"
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (start timeout deleted) should still apply, but it failed (exit $rc)"
elif grep -qF 'noerr => 1, quiet => 0, timeout => $CPU_FLAG_PROBE_TIMEOUT);' "$root/tA/src/PVE/QemuServer.pm"; then
  err "tamper A: the bounded-start pin is vacuous (the timeout is still there)"
fi

# (b) a copy with the probe kill moved ABOVE 'my $err = $@;' -> the order pin FAILS
tamB="$root/tamper-b.patch"
python3 - "$code_patch" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ('         };\n'
       '         my $err = $@;\n'
       ' \n'
       "-        # force stop with 10 sec timeout and 'nocheck', always stop, even if QMP failed\n"
       "+        # force stop with 10 sec timeout and 'nocheck', always stop, even if QMP\n"
       "+        # failed or timed out - and kill the probe VM by pid first, since a QEMU\n"
       "+        # that never served QMP has no working 'stop'/'quit' path\n"
       "+        $kill_probe_vm->();\n")
new = ('         };\n'
       '+        $kill_probe_vm->();\n'
       '         my $err = $@;\n'
       ' \n'
       "-        # force stop with 10 sec timeout and 'nocheck', always stop, even if QMP failed\n"
       "+        # force stop with 10 sec timeout and 'nocheck', always stop, even if QMP\n"
       "+        # failed or timed out - and kill the probe VM by pid first, since a QEMU\n"
       "+        # that never served QMP has no working 'stop'/'quit' path\n")
assert src.count(old) == 1, "could not locate the teardown block to reorder"
open(sys.argv[2], 'w').write(src.replace(old, new))
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (teardown moved) should still apply, but it failed (exit $rc)"
else
  b_err="$(grep -nE '^ *my \$err = \$@;$' "$root/tB/src/PVE/QemuServer.pm" | head -1 | cut -d: -f1)"
  b_kill="$(grep -nE '^ *\$kill_probe_vm->\(\);$' "$root/tB/src/PVE/QemuServer.pm" | head -1 | cut -d: -f1)"
  if [ -n "$b_err" ] && [ -n "$b_kill" ] && [ "$b_err" -lt "$b_kill" ]; then
    err "tamper B: the order pin is vacuous (the kill is still below my \$err)"
  fi
fi

# the real patches must be untouched by every tamper
for pair in "$code_patch:$code_md5" "$chlog_patch:$chlog_md5" "$chlog_patch3:$chlog3_md5"; do
  p="${pair%%:*}"; want="${pair##*:}"
  md5sum "$p" | grep -q "$want" || err "the real patch $p changed during the tamper tests"
done

rm -rf "$root"
echo "OK: cpu-flag probe guard (tests/test-cpu-flag-probe.sh)"