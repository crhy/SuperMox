#!/usr/bin/env bash
set -euo pipefail

# Offline guard for scripts/supermox-onion-setup.sh (f330): the script gives a
# node a Tor onion service for its join daemon and ships with NO test. It has a
# documented cross-language invariant — its two HiddenService lines "mirror
# supermox.onion.torrc_snippet() in src/supermox/onion.py; keep them in sync"
# — and today nothing pins it. This test pins:
#
#   1. the whole --dry-run plan (snippet header, both HiddenService lines, the
#      %include torrc.d plan, the 0700 plan, the <hs>/hostname read) and that a
#      dry run exits 0;
#   2. the shell-vs-python snippet EQUALITY (the drift a guard must pin): the
#      two HiddenService lines the script prints must equal
#      onion.torrc_snippet(hs, port) for the same hs_dir/port;
#   3. the arg parser offline (--port abc, --hs-dir with no value, an unknown
#      flag all exit non-zero);
#   4. the sysvinit gate (a non-executable $INIT -> "install tor first"; and the
#      script text calls no systemctl and references /etc/init.d).
#
# Every path is env-overridable (SUPERMOX_ONION_*), so the whole script runs
# OFFLINE against a temp tree under the gitignored build/ — no real tor, no
# chown, no network, no sudo, no /tmp. Scratch is trap-cleaned.
#
# Rule 5/10: sysvinit only — the script must reload tor through /etc/init.d/tor
# and never call systemctl. The "no systemctl" check is comment-aware: the
# script's own header comment says "(never systemctl)", which is documentation
# of the rule, not a call. The guard flags a systemctl COMMAND on a non-comment
# line; the tamper self-test inserts one to prove that guard is load-bearing.
#
# The tamper self-tests at the end patch scratch COPIES of the script (never the
# real one) to break each pin — drift the shell port so it no longer matches the
# python snippet, drop the %include plan, swap 0700 for 0755, and insert a
# systemctl call — and prove the matching assertion actually fails, so the
# guard is not vacuous.

cd "$(dirname "$0")/.."

SCRIPT="scripts/supermox-onion-setup.sh"
ONION_PY="src/supermox/onion.py"
root="build/onion-test"
PORT=8743

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
if [ ! -f "$ONION_PY" ]; then
  echo "FAIL: $ONION_PY does not exist"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

fail=0

# --- temp tree: stub $INIT, temp $TORRC, temp $TORRC_D -----------------------
init="$root/init"
init_noexec="$root/init-noexec"
torrc="$root/torrc"
torrc_d="$root/torrc.d"
hs="$root/hs"
mkdir -p "$torrc_d"
printf '#!/bin/sh\nexit 0\n' >"$init"
chmod +x "$init"
printf '#!/bin/sh\nexit 0\n' >"$init_noexec"   # deliberately NOT executable
: >"$torrc"                                     # no include line yet

# env_overrides: point every SUPERMOX_ONION_* path at the temp tree so a run,
# dry or not, never touches the real /etc, /var/lib or a real tor.
env_overrides() {
  printf '%s\n' \
    "SUPERMOX_ONION_TORRC=$torrc" \
    "SUPERMOX_ONION_TORRC_D=$torrc_d" \
    "SUPERMOX_ONION_INIT=$init" \
    "SUPERMOX_ONION_HS_DIR=$hs" \
    "SUPERMOX_ONION_PORT=$PORT" \
    "SUPERMOX_ONION_WAIT=1"
}

# run_dry <script> [extra args...]: run a dry run under the overrides, echo
# combined output, and leave the exit code in $? via the caller's run_rc.
run_rc=0
run_out=""
run_dry() {
  local script="$1"
  shift
  run_rc=0
  # shellcheck disable=SC2046  # one KEY=VAL word per line, exactly the plan
  run_out="$(env $(env_overrides) bash "$script" --dry-run "$@" 2>&1)" || run_rc=$?
}

# --- assertion helpers (return 0 = pin holds, 1 = pin broken) ---------------

# check_plan_contains <out>: the printed plan holds every pinned piece.
check_plan_contains() {
  local out="$1" rc=0 needle
  for needle in \
    '# SuperMox: onion service for the join daemon (supermox-joind)' \
    "HiddenServiceDir $hs" \
    "HiddenServicePort $PORT 127.0.0.1:$PORT" \
    'append %include' \
    "chmod 0700 $hs" \
    "read $hs/hostname"; do
    if ! printf '%s\n' "$out" | grep -qF -- "$needle"; then
      echo "   plan missing: $needle"
      rc=1
    fi
  done
  return "$rc"
}

# shell_snippet_lines <out>: the two HiddenService lines a dry run printed.
shell_snippet_lines() {
  printf '%s\n' "$1" | grep -E '^HiddenService' || true
}

# py_snippet_lines <hs> <port>: onion.torrc_snippet(hs, port) for the same args.
py_snippet_lines() {
  python3 -c 'import sys; sys.path.insert(0,"src"); from supermox import onion; print(onion.torrc_snippet(sys.argv[1], int(sys.argv[2])), end="")' "$1" "$2"
}

# check_snippet_eq <out> <hs> <port>: the shell lines EQUAL the python snippet.
check_snippet_eq() {
  local out="$1" hs_arg="$2" port="$3" diff_out
  diff_out="$(diff -u <(py_snippet_lines "$hs_arg" "$port") <(shell_snippet_lines "$out") || true)"
  if [ -n "$diff_out" ]; then
    echo "   shell HiddenService lines != onion.torrc_snippet():"
    printf '%s\n' "$diff_out"
    return 1
  fi
  return 0
}

# check_no_systemctl_call <file>: no systemctl COMMAND on a non-comment line.
check_no_systemctl_call() {
  local f="$1" offenders
  offenders="$(grep -E 'systemctl' "$f" | grep -vE '^[[:space:]]*#' || true)"
  if [ -n "$offenders" ]; then
    echo "   non-comment systemctl call present:"
    printf '%s\n' "$offenders"
    return 1
  fi
  return 0
}

# check_uses_init_d <file>: the script references /etc/init.d (sysvinit path).
check_uses_init_d() {
  if ! grep -qF -- '/etc/init.d' "$1"; then
    echo "   script does not reference /etc/init.d"
    return 1
  fi
  return 0
}

# --- 1. the real --dry-run: exit 0, plan holds every pinned piece ------------
run_dry "$SCRIPT" --hs-dir "$hs" --port "$PORT"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: $SCRIPT --dry-run exited $run_rc"
  printf '%s\n' "$run_out"
  exit 1
fi
if ! check_plan_contains "$run_out"; then
  echo "FAIL: $SCRIPT --dry-run plan is missing pinned steps"
  fail=1
fi

# --- 2. the cross-language pin: shell == onion.py torrc_snippet --------------
if ! check_snippet_eq "$run_out" "$hs" "$PORT"; then
  echo "FAIL: $SCRIPT shell snippet drifted from src/supermox/onion.py"
  fail=1
fi

# --- 3. arg parser, offline (dies at parse time, touches nothing) -----------
arg_rc=0
arg_out=""
arg_run() {
  arg_rc=0
  # shellcheck disable=SC2046
  arg_out="$(env $(env_overrides) bash "$SCRIPT" --dry-run "$@" 2>&1)" || arg_rc=$?
}

arg_run --port abc
if [ "$arg_rc" -eq 0 ]; then
  echo "FAIL: $SCRIPT --port abc exited 0, expected non-zero"
  fail=1
elif ! printf '%s\n' "$arg_out" | grep -qF 'needs a port number'; then
  echo "FAIL: $SCRIPT --port abc did not report 'needs a port number'"
  printf '%s\n' "$arg_out"
  fail=1
fi

arg_run --hs-dir
if [ "$arg_rc" -eq 0 ]; then
  echo "FAIL: $SCRIPT --hs-dir with no value exited 0, expected non-zero"
  fail=1
elif ! printf '%s\n' "$arg_out" | grep -qF 'needs a path'; then
  echo "FAIL: $SCRIPT --hs-dir with no value did not report 'needs a path'"
  printf '%s\n' "$arg_out"
  fail=1
fi

arg_run --bogus-flag
if [ "$arg_rc" -eq 0 ]; then
  echo "FAIL: $SCRIPT unknown flag exited 0, expected non-zero"
  fail=1
elif ! printf '%s\n' "$arg_out" | grep -qF 'unknown argument'; then
  echo "FAIL: $SCRIPT unknown flag did not report 'unknown argument'"
  printf '%s\n' "$arg_out"
  fail=1
fi

# --- 4. sysvinit gate: a non-executable $INIT must die "install tor first" ---
gate_rc=0
gate_out=""
# shellcheck disable=SC2046
gate_out="$(env $(env_overrides | grep -v SUPERMOX_ONION_INIT=) SUPERMOX_ONION_INIT="$init_noexec" \
  bash "$SCRIPT" --dry-run --hs-dir "$hs" --port "$PORT" 2>&1)" || gate_rc=$?
if [ "$gate_rc" -eq 0 ]; then
  echo "FAIL: $SCRIPT accepted a non-executable \$INIT, expected to die"
  fail=1
elif ! printf '%s\n' "$gate_out" | grep -qF 'install tor first'; then
  echo "FAIL: $SCRIPT did not report 'install tor first' for a non-executable \$INIT"
  printf '%s\n' "$gate_out"
  fail=1
fi

if ! check_no_systemctl_call "$SCRIPT"; then
  echo "FAIL: $SCRIPT contains a systemctl call (sysvinit-only, rule 5/10)"
  fail=1
fi
if ! check_uses_init_d "$SCRIPT"; then
  echo "FAIL: $SCRIPT does not reference /etc/init.d (rule 5/10)"
  fail=1
fi

# --- 5. tamper self-tests: each pin must actually catch its own drift --------
# Scratch COPIES of the script (never the real one), patched to break one pin
# each, then re-checked with the SAME assertion used above. A pin that still
# PASSES the tampered run would be vacuous; these prove they are not.

# (a) drift the shell port literal so it no longer matches the python snippet.
ta="$root/tamper-port.sh"
cp -a "$SCRIPT" "$ta"
sed -i 's/"\$JOIN_PORT" "\$JOIN_PORT"/9999 9999/' "$ta"
run_dry "$ta" --hs-dir "$hs" --port "$PORT"
if check_snippet_eq "$run_out" "$hs" "$PORT" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - snippet_eq missed a drifted shell port"
  fail=1
else
  echo "tamper self-test: snippet_eq flagged the drifted shell port (expected)"
fi

# (b) drop the %include plan step.
tb="$root/tamper-include.sh"
cp -a "$SCRIPT" "$tb"
sed -i 's/append %%include/append XXINCLUDE/' "$tb"
run_dry "$tb" --hs-dir "$hs" --port "$PORT"
if check_plan_contains "$run_out" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_plan missed a dropped %include step"
  fail=1
else
  echo "tamper self-test: check_plan flagged the dropped %include step (expected)"
fi

# (c) swap 0700 for 0755.
tc="$root/tamper-0755.sh"
cp -a "$SCRIPT" "$tc"
sed -i 's/chmod 0700/chmod 0755/' "$tc"
run_dry "$tc" --hs-dir "$hs" --port "$PORT"
if check_plan_contains "$run_out" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_plan missed 0700 -> 0755"
  fail=1
else
  echo "tamper self-test: check_plan flagged the 0700 -> 0755 swap (expected)"
fi

# (d) insert a systemctl call (the script must never call systemctl).
td="$root/tamper-systemctl.sh"
cp -a "$SCRIPT" "$td"
printf '\nsystemctl reload tor\n' >>"$td"
if check_no_systemctl_call "$td" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - no-systemctl guard missed an inserted systemctl call"
  fail=1
else
  echo "tamper self-test: no-systemctl guard flagged the inserted systemctl call (expected)"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: supermox-onion-setup.sh --dry-run prints the pinned plan, its two HiddenService lines equal onion.py torrc_snippet, the arg parser/sysvinit gate behave, and no-systemctl/0700/%include guards are proven non-vacuous by tamper self-tests"
