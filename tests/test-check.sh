#!/usr/bin/env bash
set -euo pipefail

# Offline guard for the master quality gate scripts/check.sh's aggregator
# contract. It pins that check.sh, when it finds a problem, actually sets
# `fail` and exits 1 (never silently printing "All checks passed.").
#
# Rule 14: this test must NEVER run the real check.sh against the real tests/
# dir (that would loop every test-*.sh). Instead it copies check.sh into a
# scratch repo layout under build/test-check/ and runs the copy, so the scope
# is bounded and deterministic. check.sh does `cd "$(dirname "$0")/.."` first,
# so a copy at <root>/scripts/check.sh operates on <root>.
#
# Rule 10: sysvinit only - nothing here names systemd. No network, no audio, no
# sudo. Scratch trees live under build/ and are trap-cleaned.

cd "$(dirname "$0")/.."

REAL="scripts/check.sh"
root="build/test-check"
rm -rf "$root"
trap 'rm -rf "$root"' EXIT

if [ ! -f "$REAL" ]; then
  echo "FAIL: $REAL does not exist"
  exit 1
fi

fail=0

# A syntactically-valid, shellcheck-clean script body for the "clean" fixtures.
GOOD_SH='#!/usr/bin/env bash
set -euo pipefail
exit 0'

# Valid bash that trips `shellcheck -S warning` (SC2046, word splitting).
SLOPPY_SH='#!/usr/bin/env bash
echo $(date)'

# A file with a genuine bash syntax error (fails `bash -n`).
BROKEN_SH='#!/usr/bin/env bash
if true
'

# mk_tree <name> [layout]: create <root>/<name>/{scripts,tests,init.d} and copy
# the aggregator under scripts/. Extra args after <name> are "<relpath>=<body>"
# pairs written into the tree.
mk_tree() {
  local name="$1"
  shift
  local tree="$root/$name"
  mkdir -p "$tree/scripts" "$tree/tests" "$tree/init.d"
  cp "$REAL" "$tree/scripts/check.sh"
  chmod +x "$tree/scripts/check.sh"
  local pair path body
  for pair in "$@"; do
    path="${pair%%=*}"
    body="${pair#*=}"
    mkdir -p "$tree/$(dirname "$path")"
    printf '%s\n' "$body" > "$tree/$path"
  done
}

# run_tree <name>: run that tree's copied check.sh, capture rc and output.
run_tree() {
  local tree="$root/$1"
  run_rc=0
  run_out="$(bash "$tree/scripts/check.sh" 2>&1)" || run_rc=$?
}

expect_rc() {
  local want="$1"
  if [ "$run_rc" -ne "$want" ]; then
    echo "FAIL: expected exit $want, got $run_rc"
    printf '%s\n' "$run_out"
    fail=1
  fi
}

expect_has() {
  local needle="$1"
  if ! printf '%s\n' "$run_out" | grep -qF -- "$needle"; then
    echo "FAIL: output missing: $needle"
    printf '%s\n' "$run_out"
    fail=1
  fi
}

expect_no_has() {
  local needle="$1"
  if printf '%s\n' "$run_out" | grep -qF -- "$needle"; then
    echo "FAIL: output unexpectedly contains: $needle"
    printf '%s\n' "$run_out"
    fail=1
  fi
}

# A trivial passing test-*.sh and a trivial passing init.d script, reused by
# the clean fixture and by the broken-input fixtures (so only the intended
# defect varies). Both are shellcheck-clean and bash-valid.
PASS_TEST='#!/usr/bin/env bash
exit 0'
INITD_OK='#!/bin/sh
exit 0'

# (a) clean scratch tree: only valid scripts + one passing test -> exit 0,
#     "All checks passed."
mk_tree clean \
  "scripts/ok.sh=$GOOD_SH" \
  "tests/test-ok.sh=$PASS_TEST" \
  "init.d/svc=$INITD_OK"
run_tree clean
expect_rc 0
expect_has "All checks passed."
expect_no_has "FAIL:"

# (b) a scripts/*.sh with a bash syntax error -> "FAIL: bash -n ..." + exit 1
mk_tree broken-bash \
  "scripts/ok.sh=$GOOD_SH" \
  "scripts/broken.sh=$BROKEN_SH" \
  "tests/test-ok.sh=$PASS_TEST" \
  "init.d/svc=$INITD_OK"
run_tree broken-bash
expect_rc 1
expect_has "FAIL: bash -n scripts/broken.sh"

# (c) a scripts/*.sh that passes bash -n but trips shellcheck -S warning ->
#     "FAIL: shellcheck ..." + exit 1
mk_tree bad-shellcheck \
  "scripts/ok.sh=$GOOD_SH" \
  "scripts/sloppy.sh=$SLOPPY_SH" \
  "tests/test-ok.sh=$PASS_TEST" \
  "init.d/svc=$INITD_OK"
run_tree bad-shellcheck
expect_rc 1
expect_has "FAIL: shellcheck scripts/sloppy.sh"

# (d) a tests/test-*.sh that exits 1 -> "FAIL: test ..." + exit 1
mk_tree failing-test \
  "scripts/ok.sh=$GOOD_SH" \
  "tests/test-ok.sh=$PASS_TEST" \
  "tests/test-fail.sh=$(printf '#!/usr/bin/env bash\nexit 1')" \
  "init.d/svc=$INITD_OK"
run_tree failing-test
expect_rc 1
expect_has "FAIL: test tests/test-fail.sh"

# (e) the aggregator keeps going after the first failure (no short-circuit):
#     two broken scripts -> both "FAIL: bash -n" lines reported.
mk_tree two-failures \
  "scripts/one.sh=$BROKEN_SH" \
  "scripts/two.sh=$BROKEN_SH" \
  "tests/test-ok.sh=$PASS_TEST" \
  "init.d/svc=$INITD_OK"
run_tree two-failures
expect_rc 1
expect_has "FAIL: bash -n scripts/one.sh"
expect_has "FAIL: bash -n scripts/two.sh"

# Tamper self-tests (negative controls) on scratch copies of check.sh. These
# prove the assertions above are load-bearing: if someone breaks the real
# check.sh in one of these ways, the matching (b)/(c)/(d) case would start
# failing here. Each tampered copy, run against the tree whose defect it no
# longer detects, must wrongly report "All checks passed." (exit 0).

# T1: drop the shellcheck step -> the shellcheck-only offender goes undetected.
tamper="$root/tamper-shellcheck-removed"
mkdir -p "$tamper/scripts" "$tamper/tests" "$tamper/init.d"
# remove the whole "if ! shellcheck ...; then ...; fi" block from the copy
python3 - "$REAL" "$tamper/scripts/check.sh" <<'PY'
import sys, re
src = open(sys.argv[1]).read()
out = re.sub(
    r'[ \t]*if ! shellcheck -S warning "\$f"; then\n'
    r'[ \t]*echo "FAIL: shellcheck \$f"\n'
    r'[ \t]*fail=1\n'
    r'[ \t]*fi\n',
    '', src)
open(sys.argv[2], 'w').write(out)
PY
chmod +x "$tamper/scripts/check.sh"
printf '%s\n' "$GOOD_SH" > "$tamper/scripts/ok.sh"
printf '%s\n' "$SLOPPY_SH" > "$tamper/scripts/sloppy.sh"
printf '%s\n' "$PASS_TEST" > "$tamper/tests/test-ok.sh"
printf '%s\n' "$INITD_OK" > "$tamper/init.d/svc"
run_tree tamper-shellcheck-removed
# the tampered aggregator must no longer catch the shellcheck offender
if [ "$run_rc" -ne 0 ] || ! printf '%s\n' "$run_out" | grep -qF "All checks passed."; then
  echo "FAIL: tamper self-test T1 inconclusive - removing the shellcheck step did not defeat detection (rc=$run_rc)"
  printf '%s\n' "$run_out"
  fail=1
fi

# T2: drop the fail=1 assignment in the failing-test branch -> a failing test
#     is reported but does not force exit 1.
tamper2="$root/tamper-test-fail-dropped"
mkdir -p "$tamper2/scripts" "$tamper2/tests" "$tamper2/init.d"
python3 - "$REAL" "$tamper2/scripts/check.sh" <<'PY'
import sys
src = open(sys.argv[1]).read()
# Remove only the fail=1 that follows the FAIL: test line.
src = src.replace(
    'echo "FAIL: test $t"\n      fail=1',
    'echo "FAIL: test $t"\n      :')
open(sys.argv[2], 'w').write(src)
PY
chmod +x "$tamper2/scripts/check.sh"
printf '%s\n' "$GOOD_SH" > "$tamper2/scripts/ok.sh"
printf '%s\n' "$PASS_TEST" > "$tamper2/tests/test-ok.sh"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tamper2/tests/test-fail.sh"
printf '%s\n' "$INITD_OK" > "$tamper2/init.d/svc"
run_tree tamper-test-fail-dropped
# the tampered aggregator must still print the FAIL line but exit 0.
if ! printf '%s\n' "$run_out" | grep -qF "FAIL: test tests/test-fail.sh"; then
  echo "FAIL: tamper self-test T2 did not reach the failing-test branch"
  printf '%s\n' "$run_out"
  fail=1
elif [ "$run_rc" -ne 0 ]; then
  echo "FAIL: tamper self-test T2 inconclusive - dropping the test-branch fail=1 still exited $run_rc"
  printf '%s\n' "$run_out"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: check.sh lints+tests and forces exit 1 on a broken script, a shellcheck warning, or a failing test"
