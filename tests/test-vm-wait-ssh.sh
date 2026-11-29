#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-wait-ssh.sh (f408).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-wait-ssh` prints 0 on EVERY ref: this script has no test on any ref,
# so this is a fresh contract test, not a re-guard. It pins the contracts read
# from the script source (scripts/vm-wait-ssh.sh is NOT edited; its md5
# ed6fc1d799c46b277349659d8a82e4de is re-checked at the end):
#   (A) the validation gate fires BEFORE any vm-ssh call: SUPERMOX_WAIT_SECS in
#       {abc, 4, 5x, 1e5} -> stderr "ERROR: SUPERMOX_WAIT_SECS must be an
#       integer >= 5: <verbatim value>" exit 2, and BOTH stub counters stay 0
#       (no timeout wrapper, no vm-ssh call);
#   (B) accepted values: 5 passes the gate (>= 5) and 100 is the default,
#       pinned by grep of the real script's `${SUPERMOX_WAIT_SECS:-100}` line
#       (a 20-iteration run is never executed - rule 14). Measured divergence
#       from the task text: an EMPTY SUPERMOX_WAIT_SECS is NOT an error -
#       `${VAR:-100}` treats empty like unset, so it falls to the accepted
#       default 100 (verified with an instant-success stub: exit 0, "ssh OK
#       after about 5 s"); the "must be an integer >= 5: <empty>" line is
#       unreachable without editing the script.
#   (C) success paths: an immediately-reachable vm-ssh -> "ssh OK after about
#       5 s" exit 0 with EXACTLY one vm-ssh call (no second call); reaching on
#       call 2 with SUPERMOX_WAIT_SECS=20 -> "ssh OK after about 10 s" exit 0
#       with exactly two calls; the timeout wrapper is pinned to first
#       argument EXACTLY 5 around the command
#       `bash <scratch>/scripts/vm-ssh.sh true`.
#   (D) exhaustion: SUPERMOX_WAIT_SECS=10 with an always-failing vm-ssh ->
#       EXACTLY 2 attempts recorded (WAIT_SECS/5 iterations) then
#       "ssh not answering after 10 s (run again, or check scripts/vm-status.sh)"
#       exit 1.
#   (E/F) tamper self-tests prove the pinned gate and loop are non-vacuous:
#       sed `-lt 5` to `-lt 0` wrongly ACCEPTS SUPERMOX_WAIT_SECS=4
#       (seq 1 0 -> zero attempts -> the exhaustion message exit 1 instead of
#       the ERROR exit 2); deleting the success branch's `exit 0` keeps a
#       reachable ssh looping (stub call count > 1 and the final exit is 1
#       with the exhaustion message).
#
# Rule 14: bounded and OFFLINE. The script computes repo_root from
# `dirname $0/..`, so it is copied to build/test-vm-wait-ssh/<name>/scripts/
# and runs the scratch scripts/vm-ssh.sh there. A STUB scripts/vm-ssh.sh logs
# every call to a counter file and exits 0 only on call VM_SSH_SUCC_AT (never
# by default). A PATH-stub `timeout` (placed FIRST on PATH) logs its full
# arguments and execs /usr/bin/timeout. Every pinned path uses
# SUPERMOX_WAIT_SECS 5-20 (<= ~20 s wall each); no VM, no KVM, no sudo, no
# network, no /tmp. trap-cleaned.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-wait-ssh.sh"
MD5_EXPECTED="ed6fc1d799c46b277349659d8a82e4de"

root="build/test-vm-wait-ssh"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

unset SUPERMOX_WAIT_SECS

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""
vmssh_calls=0
timeout_calls=0

# mk_skeleton <name>: a scratch repo layout under $root holding a copy of the
# script, a counting STUB scripts/vm-ssh.sh (logs every call to $VM_SSH_LOG and
# succeeds only on call $VM_SSH_SUCC_AT) and a PATH-stub bin/timeout (logs its
# full arguments to $TIMEOUT_LOG, then execs /usr/bin/timeout). The caller runs
# "$root/<name>/scripts/vm-wait-ssh.sh" with "$s/bin" FIRST on PATH.
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin"
  cp "$SCRIPT" "$s/scripts/vm-wait-ssh.sh"

  # Stub vm-ssh.sh: record every call, then exit 0 only when this call number
  # equals VM_SSH_SUCC_AT (default: never).
  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
log="${VM_SSH_LOG:?}"
printf '%s\n' "$*" >>"$log"
n=$(grep -c . "$log")
if [ "${VM_SSH_SUCC_AT:-never}" = "$n" ]; then exit 0; else exit 1; fi
STUB_VMSSH

  # PATH-stub timeout: log the whole invocation (first argument + command),
  # then run the real coreutils timeout so the 5 s budget is honoured.
  cat >"$s/bin/timeout" <<'STUB_TIMEOUT'
#!/usr/bin/env bash
if [ -n "${TIMEOUT_LOG:-}" ]; then printf '%s\n' "$*" >>"$TIMEOUT_LOG"; fi
exec /usr/bin/timeout "$@"
STUB_TIMEOUT

  chmod +x "$s/scripts/vm-ssh.sh" "$s/bin/timeout"
}

# run_wait <name> <succ-at> <wait-secs>: run the scratch copy of the script
# with the stub logs reset; sets rc, out, vmssh_calls and timeout_calls.
run_wait() {
  local s="$checkout/$root/$1" succ="$2" wait_secs="$3"
  rm -f "$s/stub-vmssh" "$s/stub-timeout"
  : >"$s/stub-vmssh"
  : >"$s/stub-timeout"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      VM_SSH_LOG="$s/stub-vmssh" TIMEOUT_LOG="$s/stub-timeout" \
      VM_SSH_SUCC_AT="$succ" SUPERMOX_WAIT_SECS="$wait_secs" \
      bash "$s/scripts/vm-wait-ssh.sh" 2>&1
  )" || rc=$?
  vmssh_calls=$(grep -c . "$s/stub-vmssh" 2>/dev/null || true)
  timeout_calls=$(grep -c . "$s/stub-timeout" 2>/dev/null || true)
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (output: $out)"
  fi
}

check_has() {
  if ! printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: output does not contain: $1 (output: $out)"
  fi
}

check_not_has() {
  if printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: output must NOT contain: $1 (output: $out)"
  fi
}

check_calls() {
  if [ "$vmssh_calls" -ne "$1" ]; then
    fail "$2: vm-ssh stub calls $vmssh_calls, expected $1 (output: $out)"
  fi
  if [ "$timeout_calls" -ne "$1" ]; then
    fail "$2: timeout stub calls $timeout_calls, expected $1 (output: $out)"
  fi
}

# ---------------------------------------------------------------------------
# (A) validation gate BEFORE any vm-ssh call: bad values -> ERROR exit 2 with
# the verbatim value, and both stub counters stay 0.
mk_skeleton a
for bad in abc 4 5x 1e5; do
  run_wait a never "$bad"
  check_rc 2 "(A) SUPERMOX_WAIT_SECS='$bad' exit code"
  check_has "ERROR: SUPERMOX_WAIT_SECS must be an integer >= 5: $bad" "(A) '$bad' rejected with verbatim value"
  check_not_has "ssh OK after" "(A) '$bad' printed no success line"
  check_not_has "ssh not answering" "(A) '$bad' printed no exhaustion line"
  check_calls 0 "(A) '$bad' never reached the vm-ssh/timeout loop"
done
ok "(A) invalid/non-integer/wait-too-small values exit 2 with the ERROR line before any vm-ssh call"

# (B) accepted values: 5 passes the >= 5 bound; the default 100 is pinned by
# grep of the real script (never by a 20-iteration run); an EMPTY value falls
# to the default 100 (measured: `${VAR:-100}` treats empty as unset).
run_wait a never 5
check_rc 1 "(B) SUPERMOX_WAIT_SECS=5 passes the gate and enters the loop"
check_has "ssh not answering after 5 s (run again, or check scripts/vm-status.sh)" "(B) 5 accepted: reached exhaustion (gate is >= 5, not > 5)"
check_calls 1 "(B) SUPERMOX_WAIT_SECS=5 ran exactly WAIT_SECS/5 = 1 attempt"
if grep -qF -- 'WAIT_SECS="${SUPERMOX_WAIT_SECS:-100}"' "$SCRIPT" &&
  grep -qF -- 'default 100' "$SCRIPT"; then
  ok "(B) default 100 pinned by grep of the real script (a 20-iteration run is never executed)"
else
  fail "(B) the real script no longer defaults SUPERMOX_WAIT_SECS to 100"
fi
run_wait a 1 ""
check_rc 0 "(B) empty SUPERMOX_WAIT_SECS exit code"
check_has "ssh OK after about 5 s" "(B) empty SUPERMOX_WAIT_SECS falls to the accepted default 100 (measured; the '<empty> ERROR' line is unreachable)"
check_calls 1 "(B) empty value ran the default loop"

# (C) success paths + the pinned timeout wrapper.
mk_skeleton c
run_wait c 1 10
check_rc 0 "(C) immediately-reachable ssh exit code"
check_has "ssh OK after about 5 s" "(C) reachable ssh prints the success line"
check_calls 1 "(C) reachable ssh makes NO second call"
if [ "$timeout_calls" -eq 1 ] &&
  grep -qxF -- "5 bash $checkout/$root/c/scripts/vm-ssh.sh true" "$checkout/$root/c/stub-timeout"; then
  ok "(C) timeout wrapper pinned: first argument exactly 5, command 'bash <scratch>/scripts/vm-ssh.sh true'"
else
  fail "(C) timeout wrapper call is not '5 bash <scratch>/scripts/vm-ssh.sh true' ($(cat "$checkout/$root/c/stub-timeout"))"
fi
run_wait c 2 20
check_rc 0 "(C) ssh reachable on call 2 exit code"
check_has "ssh OK after about 10 s" "(C) reachable on call 2 prints 'ssh OK after about 10 s'"
check_calls 2 "(C) reachable on call 2 stops after call 2 (no third attempt)"

# (D) exhaustion: SUPERMOX_WAIT_SECS=10, always-failing stub -> exactly 2
# attempts recorded, then the exhaustion message exit 1.
mk_skeleton d
run_wait d never 10
check_rc 1 "(D) unreachable ssh exit code"
check_has "ssh not answering after 10 s (run again, or check scripts/vm-status.sh)" "(D) exhaustion message names the budget and the vm-status hint"
check_not_has "ssh OK after" "(D) unreachable ssh printed no success line"
check_calls 2 "(D) SUPERMOX_WAIT_SECS=10 ran exactly WAIT_SECS/5 = 2 attempts"

# ---------------------------------------------------------------------------
# Tamper (E): sed `-lt 5` to `-lt 0` -> SUPERMOX_WAIT_SECS=4 is WRONGLY
# accepted (seq 1 0 -> zero attempts -> exhaustion message exit 1, not ERROR
# exit 2).
ta=$(mk_skeleton tamper_e; printf '%s\n' "$checkout/$root/tamper_e")
sed -i 's/\[ "\$WAIT_SECS" -lt 5 \]/[ "$WAIT_SECS" -lt 0 ]/' "$ta/scripts/vm-wait-ssh.sh"
if grep -qF -- '-lt 5 ]' "$ta/scripts/vm-wait-ssh.sh" ||
  [ "$(grep -c 'WAIT_SECS" -lt 0' "$ta/scripts/vm-wait-ssh.sh")" -ne 1 ]; then
  fail "(E) tamper did not replace exactly the -lt 5 bound"
fi
bash -n "$ta/scripts/vm-wait-ssh.sh"
run_wait tamper_e never 4
if [ "$rc" -eq 1 ] &&
  ! printf '%s\n' "$out" | grep -qF -- "ERROR: SUPERMOX_WAIT_SECS" &&
  printf '%s\n' "$out" | grep -qF -- "ssh not answering after 4 s (run again, or check scripts/vm-status.sh)" &&
  [ "$vmssh_calls" -eq 0 ]; then
  echo "TAMPER FLAGGED (E): without the -lt 5 bound SUPERMOX_WAIT_SECS=4 is accepted, runs seq 1 0 (zero attempts) and exits 1 with the exhaustion message instead of the ERROR exit 2"
else
  fail "(E) tamper NOT flagged: rc=$rc; stub calls=$vmssh_calls; output: $out"
fi

# Tamper (F): delete the success branch's `exit 0` -> a reachable ssh keeps
# looping (stub call count > 1, final exit 1 with the exhaustion message).
tf=$(mk_skeleton tamper_f; printf '%s\n' "$checkout/$root/tamper_f")
sed -i '/exit 0/d' "$tf/scripts/vm-wait-ssh.sh"
if grep -qF -- 'exit 0' "$tf/scripts/vm-wait-ssh.sh" ||
  [ "$(grep -c 'ssh OK after about' "$tf/scripts/vm-wait-ssh.sh")" -ne 1 ]; then
  fail "(F) tamper did not remove exactly the success exit 0"
fi
bash -n "$tf/scripts/vm-wait-ssh.sh"
run_wait tamper_f 1 10
if [ "$rc" -ne 0 ] && [ "$vmssh_calls" -gt 1 ] &&
  printf '%s\n' "$out" | grep -qF -- "ssh OK after about 5 s" &&
  printf '%s\n' "$out" | grep -qF -- "ssh not answering after 10 s (run again, or check scripts/vm-status.sh)"; then
  echo "TAMPER FLAGGED (F): without the success branch's exit 0 a reachable ssh keeps looping ($vmssh_calls stub calls, final exit $rc with the exhaustion message instead of exit 0)"
else
  fail "(F) tamper NOT flagged: rc=$rc; stub calls=$vmssh_calls; output: $out"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-wait-ssh.sh contracts pinned (A validation gate before any vm-ssh call, B 5/100/empty accepted, C success paths + timeout wrapper '5 bash <scratch>/scripts/vm-ssh.sh true', D exhaustion after WAIT_SECS/5 attempts) + tamper (E)/(F) flagged; offline via scratch layout + counting stub vm-ssh + PATH-stub timeout, trap-cleaned, no VM/KVM/sudo/network/tmp"
