#!/usr/bin/env bash
# f451: guard for config/systemd-baseline.txt, the shipped ratchet value that
# scripts/check-no-systemd.sh --source compares its COUNT against. Pins the
# md5, the one-line format and the verbatim number 56, and drives the real
# (never edited) script offline through the SHIPPED file as the DEFAULT
# baseline: the <= boundary, the exceed rule and the no-number rule.
# The shipped file is never edited; tampers run on scratch COPIES.
set -euo pipefail

cd "$(dirname "$0")/.."

script="scripts/check-no-systemd.sh"
target="config/systemd-baseline.txt"
root="build/test-systemd-baseline-contract"
md5="a074c5929fb80888a09bc6fa0878b08d"

rm -rf "$root"
mkdir -p "$root"

fail=0
out=""
rc=0

run() {
  rc=0
  out="$(bash "$script" "$@" 2>&1)" || rc=$?
}

assert_rc() {
  local want="$1"
  if [ "$rc" -ne "$want" ]; then
    echo "FAIL: exit code $rc, expected $want"
    printf '%s\n' "$out"
    fail=1
  fi
}

assert_has() {
  local needle="$1"
  if ! printf '%s' "$out" | grep -qF -- "$needle"; then
    echo "FAIL: output missing: $needle"
    printf '%s\n' "$out"
    fail=1
  fi
}

check_md5() {
  if ! md5sum "$target" | grep -q "$md5"; then
    echo "FAIL: $target md5 changed (expected $md5)"
    fail=1
  fi
}

unset SYSTEMD_BASELINE_FILE

# 1: md5-pin the shipped ratchet file; re-checked after every tamper
check_md5

# 2: content contract: the file carries EXACTLY ONE line and it is VERBATIM 56
if [ "$(wc -l < "$target")" -ne 1 ]; then
  echo "FAIL: $target must carry exactly one line"
  fail=1
fi
if [ "$(sed -n '1p' "$target")" != "56" ]; then
  echo "FAIL: $target line 1 must be verbatim 56"
  fail=1
fi
if ! printf '56\n' | cmp -s - "$target"; then
  echo "FAIL: $target must be byte-exactly one line: 56"
  fail=1
fi
# the consumer's own extraction of the shipped file must equal 56
if [ "$(tr -dc '0-9' < "$target")" != "56" ]; then
  echo "FAIL: tr -dc 0-9 of $target must extract 56"
  fail=1
fi

# 3: boundary contracts through the REAL script with the SHIPPED file as the
# DEFAULT baseline (no env override); scratch trees are scan inputs only.
# (3a) EXACTLY 56 unit files -> COUNT 56, rc 0 (n -le baseline passes)
f56="$root/fx56"
mkdir -p "$f56"
for i in $(seq 0 55); do
  touch "$f56/$(printf 'unit_%02d' "$i").service"
done
run --source "$f56"
assert_rc 0
assert_has "COUNT 56"

# (3b) the same plus one more .service -> rc 1, message pins both numbers
cp -a "$f56" "$root/fx57"
touch "$root/fx57/unit_56.service"
run --source "$root/fx57"
assert_rc 1
assert_has "FAIL: systemd references 57 exceed baseline 56"

# 4: tamper self-tests on scratch COPIES via SYSTEMD_BASELINE_FILE (target
# untouched, md5 re-checked after each)
printf '55\n' > "$root/baseline-55.txt"
export SYSTEMD_BASELINE_FILE="$root/baseline-55.txt"
run --source "$f56"
assert_rc 1
assert_has "FAIL: systemd references 56 exceed baseline 55"
unset SYSTEMD_BASELINE_FILE
check_md5

printf '# ratchet number placeholder, no digits in this copy\n' > "$root/baseline-nodigits.txt"
export SYSTEMD_BASELINE_FILE="$root/baseline-nodigits.txt"
run --source "$f56"
assert_rc 2
assert_has "ERROR: no number in baseline file"
unset SYSTEMD_BASELINE_FILE
check_md5

rm -rf "$root"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/systemd-baseline.txt is pinned to 56 and the --source ratchet contracts hold at the boundary"
