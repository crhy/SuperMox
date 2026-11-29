#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-stop.sh (f416).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-stop\.sh` prints 0 on EVERY ref (measured HERE): vm-stop.sh has no
# test on any ref, so this is a fresh contract test, not a re-guard. The two
# scenarios tests/test-vm-scripts.sh already owns (the pidfile-less command-line
# stop + isolation and its text greps) stay owned by that file and are NOT
# re-run or re-pinned here; they must still pass on the unedited script. This
# guard pins the branches test-vm-scripts.sh never EXECUTES:
#   (1) the pidfile gate:
#         - no pidfile, no cmdline match -> EXACTLY "No pidfile: <canon>/qemu.pid"
#           then "Not running: <canon>" exit 0 (a relative SUPERMOX_VM_DIR still
#           prints the canonical absolute path);
#         - empty pidfile -> EXACTLY "ERROR: empty pidfile: <pidfile>" exit 1;
#         - pidfile names a live BASH pid (comm bash != expected qemu-system-x86)
#           -> EXACTLY "ERROR: pid <p> is bash, not qemu-system-x86; refusing to
#           kill" exit 1 and the foreign bash is left alive;
#         - pidfile names a planted-then-reaped DEAD pid -> "Pidfile pid <p> is
#           not running; searching the command line instead", then with the PATH
#           stub pgrep printing a fake-qemu pid carrying that -pidfile marker,
#           "Stopping qemu pid <p> (found by command line: -pidfile <pidfile>)"
#           and (no hostfwd -> no sync) "Stopped." exit 0.
#   (2) the pidfile HIT path: the fake-qemu's live pid in the pidfile (its comm
#       really is qemu-system-x86, the kernel truncates the copied binary name to
#       15 chars, which is exactly supermox_qemu_comm for amd64) ->
#       "Stopping qemu pid <p> (found in <pidfile>)".
#   (3) the guest-sync branches, driven by the fake qemu's REAL /proc/<pid>/cmdline:
#         - hostfwd=tcp:127.0.0.1:2244-:22 in argv + a PATH stub sshpass -> the EXACT
#           `timeout 30 sshpass -p supermox ssh -p 2244 -o StrictHostKeyChecking=no
#           -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5
#           root@127.0.0.1 sync` is recorded (port 2244, literal sync) and
#           "Guest filesystems synced (ssh port 2244)" prints (stub exit 0);
#         - stub ssh exit 1 -> EXACT "WARN: could not sync the guest over ssh port
#           2244; stopping anyway" on STDERR, TERM still sent, exit 0;
#         - fake WITHOUT hostfwd -> ZERO sshpass records, exit 0;
#         - SUPERMOX_VM_SSH_PORT=9999 exported must NOT change the port read
#           (the cmdline wins: 2244 stays, 9999 never appears).
#   (4) tamper self-tests on scratch COPIES flag non-vacuity:
#         (a) delete the sync block -> the hostfwd-armed fake stops with ZERO
#             sshpass records yet still exit 0 (the page-cache data-loss bug the
#             comment describes);
#         (b) drop the comm!=expected_comm refusal -> the bash-pid pidfile case
#             KILLS the foreign bash and prints "Stopped." exit 0;
#         (c) sed 'seq 1 30' -> 'seq 1 1' on a copy with a live unkillable-by-TERM
#             qemu-comm pid -> EXACT "WARN: pid <p> still running after 30s" exit 1.
#
# The script is executed directly (never edited): its md5 f4bd7530a2eaf2690e40ff4cfc0b89b9
# is re-checked at the end. It sources the UNEDITED arch.sh / local-env.sh / vm-pid.sh
# through `dirname $0`, so the REAL scripts/vm-stop.sh runs against a scratch VM_DIR with
# PATH-stub pgrep (prints env-toggled pid lists, records EXACTLY '-x qemu-system-x86') and
# PATH-stub sshpass (records the FULL ssh argv, canned exit SSHPASS_RC). The ssh_port comes
# from the fake qemu's REAL /proc/<pid>/cmdline, so the fakes are copies of bash named
# qemu-system-x86_64 whose argv literally carries -pidfile <pidfile> and (when armed)
# hostfwd=tcp:...; rhY's live build VM (pgrep -x qemu-system-x86 -> pid 31401, -pidfile in a
# different VM_DIR) is NEVER listed by the stub pgrep, never seen or touched. trap-cleaned;
# no /tmp, sudo, VM, KVM or network. Rule 5/10: sysvinit only - nothing adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-stop.sh"
MD5_EXPECTED="f4bd7530a2eaf2690e40ff4cfc0b89b9"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before="$(md5sum "$SCRIPT" | awk '{print $1}')"
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi

# amd64 expected comm = ${bin:0:15} = 'qemu-system-x86' (supermox_qemu_comm).
expected_comm="qemu-system-x86"

root="$checkout/build/test-vm-stop"
stub="$root/bin"
fake_bin="$root/qemu-system-x86_64"

rm -rf "$root"
mkdir -p "$root" "$stub"

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok()   { echo "OK: $1"; }

# planted pids of fake-qemu / foreign-bash processes (the ONLY pids the stub pgrep
# ever prints, so rhY's live VM 31401 is never in the sweep).
pids=()
cleanup() {
  local p
  for p in ${pids[@]+"${pids[@]}"}; do
    kill -KILL "$p" 2>/dev/null || true
    pkill -KILL -P "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
  rm -rf "$root"
}
trap cleanup EXIT

# fake-qemu: a copy of bash NAMED qemu-system-x86_64, so its /proc/<pid>/comm is the
# 15-char truncation 'qemu-system-x86' (== supermox_qemu_comm for amd64). It blocks
# (sleep) so the pid stays alive; its argv literally carries -pidfile <pidfile> and,
# when armed, hostfwd=tcp:127.0.0.1:<port>-:22 (the script reads /proc for real).
cp /bin/bash "$fake_bin"

# plant_qemu <pidfile> [hostfwd ...]: start a fake qemu whose cmdline carries the
# bounded -pidfile <pidfile> marker (and optional hostfwd=... argv). Echoes its pid.
# $2 (or empty) is the hostfwd argv token, e.g. hostfwd=tcp:127.0.0.1:2244-:22.
# The fake loops 'sleep 1' so an untrapped bash processes the pending SIGTERM
# between commands and dies within ~1s (vm-stop's /proc wait loop must NOT burn
# its full 30x1s on a stopped VM); a trapped one (plant_trapqemu) ignores TERM and
# survives it. comm stays qemu-system-x86 either way.
plant_qemu() {
  local pf="$1" fwd="${2:-}"
  if [ -n "$fwd" ]; then
    "$fake_bin" -c 'while :; do sleep 1; done' myname -pidfile "$pf" "$fwd" >/dev/null 2>&1 &
  else
    "$fake_bin" -c 'while :; do sleep 1; done' myname -pidfile "$pf" >/dev/null 2>&1 &
  fi
  local p=$!
  pids+=("$p")
  printf '%s\n' "$p"
}

# plant_trapqemu <pidfile>: a fake qemu that IGNORES TERM (trap "" TERM) so it
# survives kill -TERM and the stop loop must reach its exhaustion WARN.
plant_trapqemu() {
  local pf="$1"
  "$fake_bin" -c 'trap "" TERM; while :; do sleep 1; done' myname -pidfile "$pf" >/dev/null 2>&1 &
  local p=$!
  pids+=("$p")
  printf '%s\n' "$p"
}

# PATH stub pgrep: records every call's args (must be EXACTLY '-x qemu-system-x86'),
# prints the PGREP_PIDS list (space separated; empty -> nothing). The REAL pgrep is
# never used, so rhY's live VM is never swept.
cat > "$stub/pgrep" <<'STUB_PGREP'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PGREP_LOG"
if [ -n "${PGREP_PIDS:-}" ]; then
  printf '%s\n' $PGREP_PIDS
fi
exit 0
STUB_PGREP

# PATH stub sshpass: records the FULL argv (CALL + one 'A <arg>' per argv token), then
# exits SSHPASS_RC. It NEVER execs ssh (no network); the script reaches it via
# `timeout 30 sshpass ...`, so 'timeout' is real and sshpass is this stub.
cat > "$stub/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
{
  printf 'CALL sshpass\n'
  for a in "$@"; do printf 'A %s\n' "$a"; done
} >> "$SSHPASS_LOG"
exit "${SSHPASS_RC:-0}"
STUB_SSHPASS

chmod +x "$stub/pgrep" "$stub/sshpass"

# mk_tamper_scripts <letter>: a scratch repo layout build/test-vm-stop/tamper-<letter>/
# holding the UNEDITED arch.sh / local-env.sh / vm-pid.sh beside a COPY of vm-stop.sh
# (so its `$(dirname $0)` sourcing finds them). Prints the path to the copy, which the
# caller tampers (never the real script).
mk_tamper_scripts() {
  local d="$root/tamper-$1"
  rm -rf "$d"
  mkdir -p "$d/scripts"
  cp scripts/arch.sh scripts/local-env.sh scripts/vm-pid.sh "$d/scripts/"
  cp "$SCRIPT" "$d/scripts/vm-stop.sh"
  printf '%s\n' "$d/scripts/vm-stop.sh"
}

# run_stop <vm-dir>: run the REAL scripts/vm-stop.sh against a scratch VM_DIR with the
# stub PATH. PGREP_PIDS / SSHPASS_RC / extra env come from the caller's environment.
# Sets rc, out (stdout), err (stderr); sshpass_records = number of 'CALL sshpass' lines.
rc=0; out=""; err=""; sshpass_records=0; pgrep_calls=""
run_stop() {
  local vmdir="$1"
  rm -f "$root/pgrep.log" "$root/sshpass.log"
  : > "$root/pgrep.log"
  : > "$root/sshpass.log"
  rc=0
  out="$(
    PATH="$stub:$PATH" PGREP_LOG="$root/pgrep.log" SSHPASS_LOG="$root/sshpass.log" \
      PGREP_PIDS="${PGREP_PIDS:-}" SSHPASS_RC="${SSHPASS_RC:-0}" \
      SUPERMOX_VM_DIR="$vmdir" SUPERMOX_VM_SSH_PORT="${SUPERMOX_VM_SSH_PORT-}" \
      bash "$SCRIPT" 2> "$root/stderr"
  )" || rc=$?
  err="$(cat "$root/stderr")"
  sshpass_records=$(grep -c '^CALL sshpass$' "$root/sshpass.log" 2>/dev/null || true)
  pgrep_calls="$(tr '\n' '|' < "$root/pgrep.log" 2>/dev/null)"
  export PGREP_PIDS="" SSHPASS_RC=""
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (stdout: [$out] stderr: [$err])"
  fi
}
check_out_exact() {
  if [ "$out" != "$1" ]; then
    fail "$2: stdout [$out] != expected [$1]"
  fi
}
check_out_has() {
  if ! printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: stdout does not contain: $1 (stdout: [$out])"
  fi
}
check_out_not_has() {
  if printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: stdout must NOT contain: $1 (stdout: [$out])"
  fi
}
check_err_has() {
  if ! printf '%s\n' "$err" | grep -qF -- "$1"; then
    fail "$2: stderr does not contain: $1 (stderr: [$err])"
  fi
}
check_err_not_has() {
  if printf '%s\n' "$err" | grep -qF -- "$1"; then
    fail "$2: stderr must NOT contain: $1 (stderr: [$err])"
  fi
}

# ---------------------------------------------------------------------------
# (1a) no pidfile, no cmdline match -> EXACTLY the two offline lines, exit 0.
# A RELATIVE SUPERMOX_VM_DIR still prints canonical absolute paths.
mkdir -p "$root/vm1"
PGREP_PIDS=""
run_stop "build/test-vm-stop/vm1"
canon_vm1="$root/vm1"
check_rc 0 "(1a) no pidfile exit code"
check_out_exact "$(printf 'No pidfile: %s/qemu.pid\nNot running: %s' "$canon_vm1" "$canon_vm1")" \
  "(1a) relative VM_DIR prints canonical 'No pidfile' then 'Not running' (both absolute)"
if printf '%s\n' "$out" | grep -qF -- "$checkout/build/test-vm-stop/vm1"; then
  ok "(1a) relative SUPERMOX_VM_DIR printed the absolute canonical VM_DIR"
else
  fail "(1a) VM_DIR not canonicalised to an absolute path: [$out]"
fi
if [ "$sshpass_records" -eq 0 ] && ! printf '%s\n' "$out" | grep -qF -- "Stopping qemu pid"; then
  ok "(1a) no pidfile, no match: exit 0, no stop line, ZERO sshpass records"
else
  fail "(1a) empty offline path tried to stop/sync: sshpass=$sshpass_records out=[$out]"
fi
if [ "$pgrep_calls" = "-x qemu-system-x86|" ]; then
  ok "(1a) stub pgrep called EXACTLY '-x qemu-system-x86' (comm gate), never the real pgrep"
else
  fail "(1a) stub pgrep args drifted: [$pgrep_calls]"
fi

# ---------------------------------------------------------------------------
# (1b) empty pidfile -> EXACT 'ERROR: empty pidfile: <pidfile>' exit 1.
mkdir -p "$root/vm2"
: > "$root/vm2/qemu.pid"
PGREP_PIDS=""
run_stop "$root/vm2"
check_rc 1 "(1b) empty pidfile exit code"
check_err_has "ERROR: empty pidfile: $root/vm2/qemu.pid" "(1b) empty pidfile -> ERROR on stderr"
check_out_not_has "Stopping qemu pid" "(1b) an empty pidfile never stops anything"
if [ "$sshpass_records" -eq 0 ]; then
  ok "(1b) empty pidfile: exit 1, ERROR line, ZERO sshpass records"
else
  fail "(1b) empty pidfile still synced: sshpass=$sshpass_records"
fi

# ---------------------------------------------------------------------------
# (1c) pidfile = a LIVE BASH pid -> refuse to kill, exit 1, foreign bash left alive.
mkdir -p "$root/vm3"
bash -c 'while :; do sleep 1; done' & foreign_bash=$!
pids+=("$foreign_bash")
printf '%s\n' "$foreign_bash" > "$root/vm3/qemu.pid"
PGREP_PIDS=""
run_stop "$root/vm3"
check_rc 1 "(1c) comm-refusal exit code"
check_err_has "ERROR: pid $foreign_bash is bash, not $expected_comm; refusing to kill" \
  "(1c) pidfile naming a live bash -> refusing-to-kill on stderr"
check_out_not_has "Stopping qemu pid" "(1c) a foreign bash is never stopped"
if kill -0 "$foreign_bash" 2>/dev/null; then
  ok "(1c) the foreign bash survives the refusal (kill -0 succeeds)"
else
  fail "(1c) the refusal KILLED the foreign bash"
fi
kill -KILL "$foreign_bash" 2>/dev/null || true
wait "$foreign_bash" 2>/dev/null || true

# ---------------------------------------------------------------------------
# (1d) pidfile = a planted-then-reaped DEAD pid -> "not running; searching the
# command line instead", then command-line search finds a fake-qemu with that
# marker; no hostfwd -> no sync; "Stopped." exit 0.
mkdir -p "$root/vm4"
sleep 30 &
dead_pid=$!
kill "$dead_pid" 2>/dev/null || true
wait "$dead_pid" 2>/dev/null || true     # reap: /proc/<dead> is now absent
printf '%s\n' "$dead_pid" > "$root/vm4/qemu.pid"
fake4="$(plant_qemu "$root/vm4/qemu.pid")"
PGREP_PIDS="$fake4"
run_stop "$root/vm4"
check_rc 0 "(1d) dead-pidfile fallback exit code"
check_out_has "Pidfile pid $dead_pid is not running; searching the command line instead" \
  "(1d) dead pidfile pid falls through to the command-line search"
check_out_has "Stopping qemu pid $fake4 (found by command line: -pidfile $root/vm4/qemu.pid)" \
  "(1d) command-line search stops the fake-qemu carrying the marker"
check_out_has "Stopped." "(1d) the found fake-qemu was stopped"
if [ "$sshpass_records" -eq 0 ]; then
  ok "(1d) a marker-only fake (no hostfwd) skips the whole sync block: ZERO sshpass records"
else
  fail "(1d) no-hostfwd fake still synced: sshpass=$sshpass_records"
fi
kill -KILL "$fake4" 2>/dev/null || true
pkill -KILL -P "$fake4" 2>/dev/null || true
wait "$fake4" 2>/dev/null || true

# ---------------------------------------------------------------------------
# (2) pidfile HIT: the fake-qemu's live pid in the pidfile (comm really is
# qemu-system-x86) -> "Stopping qemu pid <p> (found in <pidfile>)".
mkdir -p "$root/vm5"
fake5="$(plant_qemu "$root/vm5/qemu.pid")"
printf '%s\n' "$fake5" > "$root/vm5/qemu.pid"
# capture the comm BEFORE the run (vm-stop TERM's the fake, /proc then disappears).
comm5="$(tr -d '\n' < "/proc/$fake5/comm" 2>/dev/null)"
PGREP_PIDS="$fake5"
run_stop "$root/vm5"
check_rc 0 "(2) pidfile-hit exit code"
check_out_not_has "No pidfile:" "(2) a present pidfile is not the no-pidfile branch"
check_out_not_has "is not running; searching" "(2) a LIVE pidfile pid is not the dead-pid fallback"
check_out_has "Stopping qemu pid $fake5 (found in $root/vm5/qemu.pid)" \
  "(2) pidfile hit -> 'Stopping qemu pid <p> (found in <pidfile>)'"
# the pidfile-hit fake must really have comm qemu-system-x86 (else (2) is vacuous).
if [ "$comm5" = "$expected_comm" ]; then
  ok "(2) the pidfile-hit fake-qemu comm is exactly '$expected_comm' (kernel 15-char truncation)"
else
  fail "(2) fake-qemu comm was '$comm5', not '$expected_comm' - the pidfile-hit comm gate was vacuous"
fi
kill -KILL "$fake5" 2>/dev/null || true
pkill -KILL -P "$fake5" 2>/dev/null || true
wait "$fake5" 2>/dev/null || true

# ---------------------------------------------------------------------------
# (3a) sync SUCCESS: hostfwd 2244 fake + stub sshpass exit 0 -> the EXACT ssh argv
# recorded, 'Guest filesystems synced (ssh port 2244)' prints, fake stopped, exit 0.
mkdir -p "$root/vm6"
fake6="$(plant_qemu "$root/vm6/qemu.pid" "hostfwd=tcp:127.0.0.1:2244-:22")"
PGREP_PIDS="$fake6"
SSHPASS_RC=0
run_stop "$root/vm6"
check_rc 0 "(3a) sync-success exit code"
check_out_has "Guest filesystems synced (ssh port 2244)" "(3a) success prints the synced line with the cmdline port"
check_out_has "Stopped." "(3a) the VM is stopped after syncing"
# the recorded sshpass argv is EXACTLY the timeout-30 ssh command the script builds.
want_sshpass="$(printf 'CALL sshpass\nA -p\nA supermox\nA ssh\nA -p\nA 2244\nA -o\nA StrictHostKeyChecking=no\nA -o\nA UserKnownHostsFile=/dev/null\nA -o\nA LogLevel=ERROR\nA -o\nA ConnectTimeout=5\nA root@127.0.0.1\nA sync\n')"
got_sshpass="$(cat "$root/sshpass.log")"
if [ "$got_sshpass" = "$want_sshpass" ]; then
  ok "(3a) sshpass recorded the EXACT 'timeout 30 sshpass -p supermox ssh -p 2244 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5 root@127.0.0.1 sync' argv"
else
  fail "(3a) sshpass argv drifted; want:[$(printf '%s' "$want_sshpass" | tr '\n' '|')] got:[$(printf '%s' "$got_sshpass" | tr '\n' '|')]"
fi
if [ "$sshpass_records" -eq 1 ]; then
  ok "(3a) exactly ONE sshpass call for the one VM"
else
  fail "(3a) expected exactly one sshpass call, got $sshpass_records"
fi
kill -KILL "$fake6" 2>/dev/null || true
pkill -KILL -P "$fake6" 2>/dev/null || true
wait "$fake6" 2>/dev/null || true

# ---------------------------------------------------------------------------
# (3b) sync FAILURE: stub ssh exit 1 -> EXACT WARN line on stderr, TERM still sent,
# the VM is stopped, exit 0.
mkdir -p "$root/vm7"
fake7="$(plant_qemu "$root/vm7/qemu.pid" "hostfwd=tcp:127.0.0.1:2244-:22")"
PGREP_PIDS="$fake7"
SSHPASS_RC=1
run_stop "$root/vm7"
check_rc 0 "(3b) sync-failure exit code"
check_err_has "WARN: could not sync the guest over ssh port 2244; stopping anyway" \
  "(3b) ssh failure prints the WARN line on stderr with the port"
check_out_not_has "Guest filesystems synced" "(3b) a failed sync never prints the success line"
check_out_has "Stopping qemu pid $fake7" "(3b) TERM is still sent after a failed sync"
check_out_has "Stopped." "(3b) the VM is still stopped despite the sync failure"
kill -KILL "$fake7" 2>/dev/null || true
pkill -KILL -P "$fake7" 2>/dev/null || true
wait "$fake7" 2>/dev/null || true

# ---------------------------------------------------------------------------
# (3c) fake WITHOUT hostfwd -> ZERO sshpass records, exit 0 (the whole sync block
# skipped). SUPERMOX_VM_SSH_PORT=9999 exported must NOT change anything (cmdline wins).
mkdir -p "$root/vm8"
fake8="$(plant_qemu "$root/vm8/qemu.pid")"   # no hostfwd argv
PGREP_PIDS="$fake8"
SSHPASS_RC=0
SUPERMOX_VM_SSH_PORT=9999 run_stop "$root/vm8"
check_rc 0 "(3c) no-hostfwd exit code"
check_out_has "Stopped." "(3c) a no-hostfwd VM is still stopped, exit 0"
if [ "$sshpass_records" -eq 0 ]; then
  ok "(3c) no hostfwd in the cmdline -> ZERO sshpass records (block skipped)"
else
  fail "(3c) a no-hostfwd VM tried to sync: sshpass=$sshpass_records"
fi
check_out_not_has "9999" "(3c) SUPERMOX_VM_SSH_PORT=9999 never appears (the cmdline wins)"
check_err_not_has "9999" "(3c) SUPERMOX_VM_SSH_PORT=9999 never appears on stderr either"
kill -KILL "$fake8" 2>/dev/null || true
pkill -KILL -P "$fake8" 2>/dev/null || true
wait "$fake8" 2>/dev/null || true

# ---------------------------------------------------------------------------
# (3d) SUPERMOX_VM_SSH_PORT=9999 exported but cmdline has 2244: the port read is
# STILL 2244 (cmdline wins). ssh exit 1 so the WARN names the port.
mkdir -p "$root/vm9"
fake9="$(plant_qemu "$root/vm9/qemu.pid" "hostfwd=tcp:127.0.0.1:2244-:22")"
PGREP_PIDS="$fake9"
SSHPASS_RC=1
SUPERMOX_VM_SSH_PORT=9999 run_stop "$root/vm9"
check_rc 0 "(3d) env-port-vs-cmdline exit code"
check_err_has "ssh port 2244" "(3d) the port read is the cmdline 2244, not the env 9999"
check_err_not_has "ssh port 9999" "(3d) the exported SUPERMOX_VM_SSH_PORT=9999 is NOT used"
check_out_not_has "9999" "(3d) the env port never reaches stdout"
kill -KILL "$fake9" 2>/dev/null || true
pkill -KILL -P "$fake9" 2>/dev/null || true
wait "$fake9" 2>/dev/null || true

# ---------------------------------------------------------------------------
# Tamper (a): DELETE the sync block from a scratch COPY -> the hostfwd-armed fake
# stops with ZERO sshpass records yet still exit 0 (the page-cache data-loss bug
# the script's comment describes). Proves the (3) sync pins are non-vacuous.
ta="$(mk_tamper_scripts a)"
# remove the ssh_port extraction + the whole guest-sync if ... fi block: drop every
# line from the ssh_port assignment up to (but NOT including) the kill -TERM line.
python3 - "$ta" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
start = next(i for i, l in enumerate(lines) if 'ssh_port="$(tr' in l)
end = next(i for i, l in enumerate(lines) if 'kill -TERM "$pid"' in l)
assert start < end, "sync block markers not in order"
open(p, "w").write("\n".join(lines[:start] + lines[end:]))
PY
if grep -qF 'hostfwd=tcp:127' "$ta" || grep -qF 'root@127.0.0.1 sync' "$ta" || grep -qF 'ssh_port' "$ta"; then
  fail "(a) tamper did not remove the whole sync block from the copy"
else
  bash -n "$ta"
  mkdir -p "$root/vmA"
  fakeA="$(plant_qemu "$root/vmA/qemu.pid" "hostfwd=tcp:127.0.0.1:2244-:22")"
  rm -f "$root/pgrep.log" "$root/sshpass.log"; : > "$root/pgrep.log"; : > "$root/sshpass.log"
  rcA=0
  outA="$(PATH="$stub:$PATH" PGREP_LOG="$root/pgrep.log" SSHPASS_LOG="$root/sshpass.log" \
          PGREP_PIDS="$fakeA" SSHPASS_RC=0 SUPERMOX_VM_DIR="$root/vmA" bash "$ta" 2> "$root/stderrA")" || rcA=$?
  recA=$(grep -c '^CALL sshpass$' "$root/sshpass.log" 2>/dev/null || true)
  if [ "$rcA" -eq 0 ] && [ "$recA" -eq 0 ] && printf '%s\n' "$outA" | grep -qF -- "Stopped."; then
    echo "TAMPER FLAGGED (a): with the sync block deleted, the hostfwd-armed fake stops with ZERO sshpass records (page-cache never synced) yet still exit 0; the (3a/3b/3c) sync pins are non-vacuous"
  else
    fail "(a) tamper NOT flagged: rc=$rcA sshpass=$recA out=[$outA]"
  fi
  kill -KILL "$fakeA" 2>/dev/null || true; pkill -KILL -P "$fakeA" 2>/dev/null || true; wait "$fakeA" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# Tamper (b): DROP the comm!=expected_comm refusal from a scratch COPY -> the
# bash-pid pidfile case KILLS the foreign bash and prints 'Stopped.' exit 0.
tb="$(mk_tamper_scripts b)"
python3 - "$tb" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
start = next(i for i, l in enumerate(lines) if '!= "$expected_comm" ]; then' in l)
# the refusal if ... fi: the matching fi is the first following line at the SAME
# indent as the if (4 spaces).
indent = len(lines[start]) - len(lines[start].lstrip())
end = next(i for i in range(start + 1, len(lines)) if lines[i] == (" " * indent) + "fi")
assert 'refusing to kill' in "\n".join(lines[start:end + 1]), "refusal not in removed range"
open(p, "w").write("\n".join(lines[:start] + lines[end + 1:]))
PY
if grep -qF 'refusing to kill' "$tb"; then
  fail "(b) tamper did not remove the comm refusal from the copy"
else
  bash -n "$tb"
  mkdir -p "$root/vmB"
  bash -c 'while :; do sleep 1; done' & fB=$!
  pids+=("$fB")
  printf '%s\n' "$fB" > "$root/vmB/qemu.pid"
  rm -f "$root/pgrep.log" "$root/sshpass.log"; : > "$root/pgrep.log"; : > "$root/sshpass.log"
  rcB=0
  outB="$(PATH="$stub:$PATH" PGREP_LOG="$root/pgrep.log" SSHPASS_LOG="$root/sshpass.log" \
          PGREP_PIDS="" SUPERMOX_VM_DIR="$root/vmB" bash "$tb" 2> "$root/stderrB")" || rcB=$?
  sleep 0.5
  if [ "$rcB" -eq 0 ] && printf '%s\n' "$outB" | grep -qF -- "Stopped." && ! kill -0 "$fB" 2>/dev/null; then
    echo "TAMPER FLAGGED (b): without the comm!=expected_comm refusal the bash-pid pidfile KILLS the foreign bash and prints 'Stopped.' exit 0 (a non-qemu process destroyed); the (1c) refusal pin is non-vacuous"
  else
    fail "(b) tamper NOT flagged: rc=$rcB bash_alive=$(kill -0 "$fB" 2>/dev/null && echo yes || echo no) out=[$outB]"
  fi
  kill -KILL "$fB" 2>/dev/null || true; wait "$fB" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# Tamper (c): sed 'seq 1 30' -> 'seq 1 1' on a scratch COPY + a live fake-qemu that
# IGNORES TERM -> the stop loop cannot wait it out: EXACT 'WARN: pid <p> still
# running after 30s' exit 1.
tc="$(mk_tamper_scripts c)"
sed -i 's/seq 1 30/seq 1 1/' "$tc"
if grep -qF 'seq 1 30' "$tc" || ! grep -qF 'seq 1 1' "$tc"; then
  fail "(c) tamper did not shorten the stop wait to 'seq 1 1'"
else
  bash -n "$tc"
  mkdir -p "$root/vmC"
  fakeC="$(plant_trapqemu "$root/vmC/qemu.pid")"
  printf '%s\n' "$fakeC" > "$root/vmC/qemu.pid"
  rm -f "$root/pgrep.log" "$root/sshpass.log"; : > "$root/pgrep.log"; : > "$root/sshpass.log"
  rcC=0
  outC="$(PATH="$stub:$PATH" PGREP_LOG="$root/pgrep.log" SSHPASS_LOG="$root/sshpass.log" \
          PGREP_PIDS="$fakeC" SUPERMOX_VM_DIR="$root/vmC" bash "$tc" 2> "$root/stderrC")" || rcC=$?
  errC="$(cat "$root/stderrC")"
  if [ "$rcC" -eq 1 ] && printf '%s\n' "$errC" | grep -qF -- "WARN: pid $fakeC still running after 30s" \
        && kill -0 "$fakeC" 2>/dev/null; then
    echo "TAMPER FLAGGED (c): a TERM-ignoring qemu-comm pid makes the shortened stop loop print 'WARN: pid <p> still running after 30s' exit 1 (the /proc wait + exhaustion WARN is non-vacuous)"
  else
    fail "(c) tamper NOT flagged: rc=$rcC alive=$(kill -0 "$fakeC" 2>/dev/null && echo yes || echo no) stderr=[$errC] stdout=[$outC]"
  fi
  kill -KILL "$fakeC" 2>/dev/null || true; pkill -KILL -P "$fakeC" 2>/dev/null || true; wait "$fakeC" 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
md5_after="$(md5sum "$SCRIPT" | awk '{print $1}')"
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-stop.sh f416 guard: no-pidfile (relative VM_DIR canonical, exit 0), empty pidfile (ERROR exit 1), live-bash comm refusal (exit 1, bash alive), dead-pidfile command-line fallback (Stopped exit 0), pidfile hit (found in), sync (exact timeout-30 ssh argv port 2244 -> synced / ssh exit 1 -> WARN stderr still stops / no hostfwd -> zero sshpass / SUPERMOX_VM_SSH_PORT=9999 never used), and tamper (a) sync-block deletion, (b) comm-refusal drop, (c) seq 1 30 -> 1 still-running WARN all flagged; script NOT edited (md5 f4bd7530a2eaf2690e40ff4cfc0b89b9 re-checked); offline via scratch VM_DIR + PATH-stub pgrep (EXACTLY '-x qemu-system-x86') + PATH-stub sshpass (records the full ssh argv), fake-qemu copies named qemu-system-x86_64 (comm truncates to qemu-system-x86) carry -pidfile/hostfwd in their real /proc/<pid>/cmdline, rhY's live VM 31401 never swept, trap-cleaned, no /tmp/sudo/VM/KVM/network, ZERO systemd"
