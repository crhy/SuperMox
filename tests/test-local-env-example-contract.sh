#!/usr/bin/env bash
# f453: contract guard for config/local.env.example, the shipped example of the
# machine-local knobs (consumed through scripts/local-env.sh, which sources
# config/local.env and carries the Level-3 defaults). Pins the md5, the
# precedence header line and the syntax/REPO header sentence VERBATIM, the
# EXACTLY FIVE 'SUPERMOX_[A-Z_]+=' assignments VERBATIM, and the drift
# contract: the five names assigned in the example equal EXACTLY the names
# carrying a ': "${SUPERMOX_...:=' default in scripts/local-env.sh (sort -u
# both sets, diff -u). Offline behaviour in a scratch repo (the
# tests/test-local-env.sh precedent: a COPY of scripts/local-env.sh under
# build/test-local-env-example-contract/repo/scripts/, /tmp unused): each of
# the five names resolves to the example's value with $REPO replaced by the
# scratch repo root (SUPERMOX_SPACED_REPO after normalising the single '..'
# once, SUPERMOX_DEBS_DIR measured at the scratch build/vm/debs). Two tamper
# self-tests on scratch COPIES, each measured FAIL: (a) the example without
# its SUPERMOX_TEST_DIR assignment trips the five-name drift contract; (b) a
# local-env.sh whose SUPERMOX_TEST_DIR default reads $REPO/build/test-data-X
# trips the behaviour pin against the UNCHANGED example. config/local.env.example
# and scripts/local-env.sh are never edited (md5s re-checked after every
# tamper); tests/test-local-env.sh runs once as an untouched rc=0 neighbour.
set -euo pipefail

cd "$(dirname "$0")/.."

target="config/local.env.example"
target_md5="198a2057849c3b92d00701d7a8d50d45"
consumer="scripts/local-env.sh"
consumer_md5="b46eb4f38be68dc7f5eebfe06c0b39e4"
root="build/test-local-env-example-contract"

fail=0

# No probe may be influenced by the developer's own environment: an exported
# SUPERMOX_* variable would win over the Level-3 defaults inside the copied
# local-env.sh (clean slate, same as tests/test-local-env.sh: config/local.env
# may set any SUPERMOX_* variable, not just the five documented ones).
while IFS= read -r _smx_var; do
  unset "$_smx_var"
done < <(compgen -e | grep -E '^SUPERMOX_[A-Za-z_][A-Za-z0-9_]*$')
unset _smx_var

check_md5() {
  if ! md5sum "$target" | grep -q "$target_md5"; then
    echo "FAIL: $target md5 changed (expected $target_md5); the example must never be edited"
    fail=1
  fi
  if ! md5sum "$consumer" | grep -q "$consumer_md5"; then
    echo "FAIL: $consumer md5 changed (expected $consumer_md5); the consumer must never be edited"
    fail=1
  fi
}

# 1: md5-pin the example and the consumer; re-checked after every tamper.
check_md5

# 2: the example holds EXACTLY FIVE assignments, each pinned VERBATIM (name
# and value), and the header contract is pinned VERBATIM. Renaming, retargeting
# or dropping any knob changes these strings.
count="$(grep -cE '^SUPERMOX_[A-Z_]+=' "$target" || true)"
if [ "$count" -ne 5 ]; then
  echo "FAIL: $target must hold exactly five SUPERMOX assignments, found $count"
  fail=1
fi
for line in \
  'SUPERMOX_VM_DIR="$REPO/build/vm"' \
  'SUPERMOX_TEST_DIR="$REPO/build/test-data"' \
  'SUPERMOX_DEBS_DIR="$REPO/build/vm/debs"' \
  'SUPERMOX_SPACED_REPO="$REPO/../spaced"' \
  'SUPERMOX_SPACED_WORKTREE="$REPO/build/spaced-iso"'
do
  if ! grep -Fxq -- "$line" "$target"; then
    echo "FAIL: $target must hold this line VERBATIM: $line"
    fail=1
  fi
done
for line in \
  '# Precedence: exported environment variable > config/local.env > default below.' \
  '# Syntax is plain bash assignment; no export keyword needed (local-env.sh exports' \
  '# these four itself). scripts/local-env.sh sets REPO (the repo root) before sourcing' \
  '# this file, so a value may be written as "$REPO/something" or as an absolute path.'
do
  if ! grep -Fxq -- "$line" "$target"; then
    echo "FAIL: $target must hold this header line VERBATIM: $line"
    fail=1
  fi
done

# 3: drift contract: the names assigned in the example must equal EXACTLY the
# names carrying a ': "${SUPERMOX_...:=' default in the consumer - the example
# must document precisely the knobs local-env.sh defaults.
example_names() {
  grep -E '^SUPERMOX_[A-Z_]+=' "$1" | cut -d= -f1 | sort -u
}
default_names() {
  grep -E '^: "\$\{SUPERMOX_' "$1" \
    | sed -E 's/^: "\$\{(SUPERMOX_[A-Za-z0-9_]+):.*/\1/' | sort -u
}
drift() {
  diff -u <(example_names "$1") <(default_names "$2")
}
if ! diff_out="$(drift "$target" "$consumer")"; then
  echo "FAIL: the knob set of $target drifted from the defaults of $consumer:"
  printf '%s\n' "$diff_out"
  fail=1
fi

# 4: offline behaviour on a scratch repo (tests/test-local-env.sh precedent,
# gitignored build/, /tmp unused). The COPY of the consumer computes its own
# REPO from its location; probe each of the five names and compare against the
# example's value with $REPO replaced by the scratch copy's REPO.
rm -rf "$root"
mkdir -p "$root/repo/scripts"
cp "$consumer" "$root/repo/scripts/local-env.sh"
copy_root="$(cd "$root/repo" && pwd)"

probe_value() { # what the copied local-env.sh resolves a name to
  bash -c 'source "$1"; printf "%s\n" "${!2}"' _ "$1" "$2"
}
example_value() { # the example's value with $REPO replaced by this root
  bash -c 'REPO="$1"; source "$2"; printf "%s\n" "${!3}"' _ "$3" "$1" "$2"
}

behaviour_failure=0
check_behaviour() {
  local desc="$1" ex="$2" le="$3" le_root var want got
  le_root="$(cd "$(dirname "$le")/.." && pwd)"
  behaviour_failure=0
  for var in SUPERMOX_VM_DIR SUPERMOX_TEST_DIR SUPERMOX_DEBS_DIR \
    SUPERMOX_SPACED_REPO SUPERMOX_SPACED_WORKTREE
  do
    want="$(example_value "$ex" "$var" "$le_root")"
    if [ "$var" = SUPERMOX_SPACED_REPO ]; then
      # the example writes "$REPO/../spaced"; local-env.sh resolves that to a
      # measured absolute path with the single '..' normalised once.
      want="$(cd "$(dirname "$want")" && pwd)/spaced"
    fi
    got="$(probe_value "$le" "$var")"
    if [ "$got" != "$want" ]; then
      echo "measured: $desc: $var resolves to [$got], the example promises [$want]"
      behaviour_failure=1
    fi
  done
  return 0
}

check_behaviour "behaviour of $consumer against $target" "$target" "$root/repo/scripts/local-env.sh"
if [ "$behaviour_failure" -ne 0 ]; then
  echo "FAIL: the resolved defaults of $consumer drifted from the values shipped in $target"
  fail=1
fi
# measured resolved strings, pinned against the scratch repo explicitly:
if [ "$(probe_value "$root/repo/scripts/local-env.sh" SUPERMOX_DEBS_DIR)" \
  != "$copy_root/build/vm/debs" ]; then
  echo "FAIL: SUPERMOX_DEBS_DIR must resolve to the scratch build/vm/debs"
  fail=1
fi
if [ "$(probe_value "$root/repo/scripts/local-env.sh" SUPERMOX_SPACED_REPO)" \
  != "$(cd "$copy_root/.." && pwd)/spaced" ]; then
  echo "FAIL: SUPERMOX_SPACED_REPO must resolve to the scratch parent's spaced"
  fail=1
fi
check_md5

# 5a: tamper on a scratch COPY of the example: SUPERMOX_TEST_DIR assignment
# dropped -> the five-name drift contract against the UNCHANGED consumer must
# FAIL (measured - the example must document every defaulted knob). Originals
# untouched, md5s re-checked.
sed '/^SUPERMOX_TEST_DIR=/d' "$target" > "$root/example-without-test-dir"
if drift "$root/example-without-test-dir" "$consumer" >/dev/null; then
  echo "FAIL: tamper (a) not caught: drift contract passed with SUPERMOX_TEST_DIR removed from the example"
  fail=1
fi
check_md5

# 5b: tamper on a scratch COPY of the consumer: the SUPERMOX_TEST_DIR default
# reads $REPO/build/test-data-X -> the behaviour pin against the UNCHANGED
# example must FAIL (measured - the example is what the scripts promise, drift
# either way is caught). Originals untouched, md5s re-checked.
mkdir -p "$root/tamper-b/scripts"
sed 's|\$REPO/build/test-data\}"|$REPO/build/test-data-X}"|' "$consumer" \
  > "$root/tamper-b/scripts/local-env.sh"
check_behaviour "tamper (b) against $target" "$target" "$root/tamper-b/scripts/local-env.sh"
if [ "$behaviour_failure" -eq 0 ]; then
  echo "FAIL: tamper (b) not caught: behaviour pin passed with the SUPERMOX_TEST_DIR default moved to build/test-data-X"
  fail=1
fi
check_md5

# 6: neighbour, untouched, once (rc=0 expected); no whole tests/test-*.sh loop.
neighbour_out="$(bash tests/test-local-env.sh 2>&1)" && neighbour_rc=0 || neighbour_rc=$?
if [ "$neighbour_rc" -ne 0 ]; then
  echo "FAIL: neighbour tests/test-local-env.sh exited $neighbour_rc"
  printf '%s\n' "$neighbour_out"
  fail=1
fi
if ! printf '%s\n' "$neighbour_out" | grep -qF -- "OK: local-env.sh precedence env > config/local.env > build/ default"; then
  echo "FAIL: neighbour tests/test-local-env.sh did not pass"
  printf '%s\n' "$neighbour_out"
  fail=1
fi
check_md5

rm -rf "$root"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/local.env.example is pinned (md5, five assignments VERBATIM, precedence header) and its knob set and resolved values are load-bearing against scripts/local-env.sh's defaults"
