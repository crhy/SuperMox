#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-status.sh (f411).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-status\.sh` prints 0 on EVERY ref (measured HERE): vm-status.sh has no
# test on any ref, so this is a fresh contract test, not a re-guard. It pins the
# contracts read from the script source (scripts/vm-status.sh is NOT edited; its
# md5 a5cb2491b8ecf48412eec95321b12ffc is re-checked at the end). The CASE ORDER
# is the whole point (the header comments in the script say why), so the guard
# pins it end to end:
#   (3) no qemu pid at all -> exactly "no SuperMox VM running", exit 0, ZERO
#       vm-ssh calls and ZERO timeout calls recorded.
#   (4) the *iso-boot* branch matched FIRST (else the ISO guest holding RAM is
#       invisible): with a QMP socket it prints "iso VM running (pid <p>, QMP
#       <dir>/qmp.sock): serial log <bytes> bytes" (bytes from wc -c of a planted
#       serial.log); with the socket removed it prints "iso VM running (pid <p>):
#       QMP socket <path> missing"; in BOTH cases it `continue`s: no ssh probe, no
#       port, and no other line is printed (the only SuperMox line is the iso one).
#   (5) the ordered classification: *lan-pair/qemu-a.pid* -> "lan-pair A" port
#       ${SUPERMOX_LAN_SSH_A:-2231} (2241 honoured), *lan-pair/qemu-b.pid* ->
#       "lan-pair B" 2232 - matched BEFORE the test VM (a pair cmdline that also
#       names supermox-test is reported as the pair, not "test"); *arm64* ->
#       arm64 2225 BEFORE build (a cmdline carrying both supermox-vm and arm64
#       reports arm64, not build 2223); *supermox-test*|*test-data* -> test 2224
#       BEFORE build (a cmdline with both supermox-vm and supermox-test reports
#       test); *supermox-vm*|*vm-data* -> build 2223; an unmarked decoy is
#       continue(d) (no line for its pid).
#   (6) the ssh probe is EXACTLY `SUPERMOX_VM_SSH_PORT=$port timeout 10 bash
#       "$repo_root/scripts/vm-ssh.sh" true`: stub vm-ssh exit 0 -> "ssh OK",
#       exit 1 -> "ssh NOT answering"; the PATH-stub timeout logged arg1 EXACTLY
#       `10` around `bash <scratch>/scripts/vm-ssh.sh true` for every probed VM,
#       and the stub vm-ssh recorded SUPERMOX_VM_SSH_PORT equal to the port the
#       script printed.
#   tamper self-tests on scratch COPIES prove the pins are non-vacuous:
#   (a) delete the iso branch's `continue` -> the iso run no longer skips the ssh
#       probe: `port` is unset under set -u, the ssh-only assertions fail;
#   (b) move the *arm64* case AFTER *supermox-vm* -> the arm64 VM is reported as
#       "build" with the wrong port 2223.
#
# Rule 14 + the task's own rule: bounded and OFFLINE. The script computes
# repo_root from `dirname $0/..`, so it is copied to build/test-vm-status/<name>/
# scripts/ where it finds a STUB scripts/vm-ssh.sh. A PATH-stub `pgrep` supplies
# planted pids (and records its exact `-x qemu-system-x86` / `-x qemu-system-aar`
# calls) and a PATH-stub `timeout` records arg1 then execs /usr/bin/timeout. The
# script reads /proc/<pid>/cmdline for REAL, so the pids the stub pgrep prints
# point at planted blocking scratch processes whose argv literally carries each
# case marker - rhY's live build VM (pgrep -x qemu-system-x86 -> pid 31401) is
# NEVER listed by the stub pgrep, so it is never seen or touched, and the report
# is deterministic. trap-cleaned; no VM, no KVM, no sudo, no network, no /tmp;
# scratch under the gitignored build/ only.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-status.sh"
MD5_EXPECTED="a5cb2491b8ecf48412eec95321b12ffc"

root="build/test-vm-status"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""
vmssh_calls=0
timeout_calls=0

# planted: pids of the blocking scratch processes (the only pids the stub pgrep
# ever prints, so rhY's live VM is never in the sweep).
planted=()

# fake_qemu: a blocking scratch script; its argv carries each case marker, so
# /proc/<pid>/cmdline literally holds it (the script reads /proc for real).
fake_qemu="$root/fake-qemu"
cat >"$fake_qemu" <<'FAKE'
#!/usr/bin/env bash
# f411 scratch: blocks so the planted pid stays alive; argv is untouched.
while :; do sleep 60; done
FAKE

cleanup() {
  local p
  for p in ${planted[@]+"${planted[@]}"}; do
    kill -KILL "$p" 2>/dev/null || true
    pkill -KILL -P "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
  rm -rf "$root"
}
trap cleanup EXIT

# plant <args...>: start a blocking fake process carrying the args as argv,
# record its pid (PLANT_PID) and add it to the kill list.
plant() {
  bash "$fake_qemu" "$@" >/dev/null 2>&1 &
  PLANT_PID=$!
  planted=("${planted[@]}" "$PLANT_PID")
}

# kill_planted: tear down the pids planted for one scenario (so the next
# scenario sees exactly its own sweep).
kill_planted() {
  local p
  for p in ${planted[@]+"${planted[@]}"}; do
    kill -KILL "$p" 2>/dev/null || true
    pkill -KILL -P "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
  planted=()
}

# mk_skeleton <name>: a scratch repo layout under $root holding a copy of the
# script, a STUB scripts/vm-ssh.sh (records its invocation and the port from
# SUPERMOX_VM_SSH_PORT, then exits VM_SSH_RC), and PATH stubs in <scratch>/bin:
# `pgrep` (records its exact args, prints the planted PGREP_PIDS ONLY for
# -x qemu-system-x86 so each pid is swept exactly once) and `timeout` (logs its
# full arguments, execs /usr/bin/timeout).
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin"
  cp "$SCRIPT" "$s/scripts/vm-status.sh"

  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
set -euo pipefail
log="${VM_SSH_LOG:?}"
{
  printf 'call port=%s' "${SUPERMOX_VM_SSH_PORT:-UNSET}"
  for a in "$@"; do printf ' arg=%s' "$a"; done
  printf '\n'
} >>"$log"
exit "${VM_SSH_RC:-0}"
STUB_VMSSH

  cat >"$s/bin/pgrep" <<'STUB_PGREP'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"$PGREP_LOG"
# The script lists `pgrep -x qemu-system-x86` then `pgrep -x qemu-system-aar`;
# emit the planted pids only for the first so a pid is never swept twice.
comm=""
if [ "${1:-}" = "-x" ]; then comm="${2:-}"; fi
if [ "$comm" = "qemu-system-x86" ] && [ -n "${PGREP_PIDS:-}" ]; then
  read -r -a arr <<<"$PGREP_PIDS"
  printf '%s\n' "${arr[@]}"
fi
exit 0
STUB_PGREP

  cat >"$s/bin/timeout" <<'STUB_TIMEOUT'
#!/usr/bin/env bash
if [ -n "${TIMEOUT_LOG:-}" ]; then printf '%s\n' "$*" >>"$TIMEOUT_LOG"; fi
exec /usr/bin/timeout "$@"
STUB_TIMEOUT

  chmod +x "$s/scripts/vm-ssh.sh" "$s/bin/pgrep" "$s/bin/timeout"
}

# run_status <name> <pgrep-pids-space-list> [ENV=val ...]: run the scratch copy
# with the stub-first PATH; sets rc, out, vmssh_calls, timeout_calls.
run_status() {
  local s="$checkout/$root/$1"
  local plist="$2"
  shift 2
  rm -f "$s/stub-vmssh" "$s/stub-timeout" "$s/stub-pgrep"
  : >"$s/stub-vmssh"
  : >"$s/stub-timeout"
  : >"$s/stub-pgrep"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      PGREP_LOG="$s/stub-pgrep" \
      VM_SSH_LOG="$s/stub-vmssh" \
      TIMEOUT_LOG="$s/stub-timeout" \
      PGREP_PIDS="$plist" \
      "$@" \
      bash "$s/scripts/vm-status.sh" 2>&1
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
# (3) empty case: stub pgrep prints nothing -> exactly "no SuperMox VM running",
# exit 0, ZERO vm-ssh and ZERO timeout calls recorded.
mk_skeleton empty
run_status empty ""
check_rc 0 "(3) no-qemu exit code"
if printf '%s\n' "$out" | grep -qxF -- "no SuperMox VM running" &&
  [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ]; then
  ok "(3) empty sweep prints EXACTLY 'no SuperMox VM running' (one line)"
else
  fail "(3) empty sweep output drifted: $out"
fi
check_calls 0 "(3) empty sweep probes nothing"
if grep -qxF -- "-x qemu-system-x86" "$checkout/$root/empty/stub-pgrep" &&
  grep -qxF -- "-x qemu-system-aar" "$checkout/$root/empty/stub-pgrep"; then
  ok "(3) both pgrep calls recorded EXACTLY '-x qemu-system-x86' / '-x qemu-system-aar'"
else
  fail "(3) pgrep calls not recorded verbatim: $(cat "$checkout/$root/empty/stub-pgrep" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (4) iso branch, socket PRESENT: known-bytes serial.log -> the iso line with
# pid, QMP socket path and byte count; no ssh probe (the continue), no port.
mk_skeleton iso_sock
plant "$checkout/$root/iso_sock/iso-boot" -pidfile "$checkout/$root/iso_sock/iso-boot/qemu.pid"
iso_pid=$PLANT_PID
iso_dir="$checkout/$root/iso_sock/iso-boot"
mkdir -p "$iso_dir"
printf 'ISO-SERIAL-LOG-1234' >"$iso_dir/serial.log"
iso_bytes=$(wc -c <"$iso_dir/serial.log")
python3 - "$iso_dir/qmp.sock" <<'PY'
import os, socket, sys
p = sys.argv[1]
try:
    os.unlink(p)
except FileNotFoundError:
    pass
s = socket.socket(socket.AF_UNIX)
s.bind(p)
s.close()
PY
sleep 0.5
run_status iso_sock "$iso_pid"
check_rc 0 "(4a) iso socket-present exit code"
check_has "iso VM running (pid $iso_pid, QMP $iso_dir/qmp.sock): serial log $iso_bytes bytes" "(4a) iso line with pid + QMP path + byte count"
check_has "serial log $iso_bytes bytes" "(4a) serial.log byte count matches wc -c"
check_not_has "no SuperMox VM running" "(4a) an iso VM is a found VM"
check_not_has "ssh port" "(4a) the iso branch prints NO ssh port"
check_not_has "ssh OK" "(4a) the iso branch makes NO ssh probe"
check_not_has "ssh NOT answering" "(4a) the iso branch makes NO ssh probe"
check_calls 0 "(4a) iso continue records zero vm-ssh / zero timeout calls"
if ! printf '%s\n' "$out" | grep -qxF "iso VM running (pid $iso_pid, QMP $iso_dir/qmp.sock): serial log $iso_bytes bytes" ||
  [ "$(printf '%s\n' "$out" | grep -c .)" -ne 1 ]; then
  fail "(4a) iso present printed an extra line: $out"
else
  ok "(4a) iso present is the ONLY line printed (continue: no other VM reported)"
fi
kill_planted

# (4b) iso branch, socket MISSING -> "iso VM running (pid <p>): QMP socket <p>
# missing"; again no ssh probe (continue), no other line.
mk_skeleton iso_nosock
plant "$checkout/$root/iso_nosock/iso-boot" -pidfile "$checkout/$root/iso_nosock/iso-boot/qemu.pid"
iso_pid2=$PLANT_PID
mkdir -p "$checkout/$root/iso_nosock/iso-boot"
printf 'ignored' >"$checkout/$root/iso_nosock/iso-boot/serial.log"
sleep 0.5
run_status iso_nosock "$iso_pid2"
check_rc 0 "(4b) iso socket-missing exit code"
check_has "iso VM running (pid $iso_pid2): QMP socket $checkout/$root/iso_nosock/iso-boot/qmp.sock missing" "(4b) iso 'QMP socket ... missing' line"
check_not_has "ssh port" "(4b) the missing-socket iso branch prints NO ssh port"
check_not_has "serial log" "(4b) the missing-socket iso branch reads no serial log"
check_calls 0 "(4b) missing-socket iso continue records zero vm-ssh / zero timeout calls"
if [ "$(printf '%s\n' "$out" | grep -c .)" -ne 1 ]; then
  fail "(4b) missing-socket iso printed an extra line: $out"
else
  ok "(4b) missing-socket iso is the ONLY line printed (continue honoured)"
fi
kill_planted

# ---------------------------------------------------------------------------
# (5/6) ordered classification + the ssh probe, ssh OK (stub vm-ssh exit 0).
mk_skeleton class
plant "$checkout/$root/class/lan-pair/qemu-a.pid"
pLA=$PLANT_PID
plant "$checkout/$root/lan-pair/qemu-b.pid"
pLB=$PLANT_PID
# pair+test: a pair node whose cmdline ALSO names the test dir -> pair, not test.
plant "$checkout/$root/lan-pair/qemu-a.pid" "$checkout/$root/class/supermox-test"
pLT=$PLANT_PID
# arm64-before-build: a cmdline carrying BOTH supermox-vm and arm64 -> arm64.
plant "$checkout/$root/class/supermox-vm-arm64"
pAR=$PLANT_PID
# test-before-build: a cmdline carrying BOTH supermox-vm and supermox-test -> test.
plant "$checkout/$root/class/supermox-vm" "$checkout/$root/class/supermox-test"
pTE=$PLANT_PID
# build: a plain supermox-vm -> build 2223.
plant "$checkout/$root/class/supermox-vm"
pBU=$PLANT_PID
# decoy: no marker at all -> continue (no line for its pid).
plant "$checkout/$root/class/plain-thing"
pDE=$PLANT_PID
sleep 0.5
plist="$pLA $pLB $pLT $pAR $pTE $pBU $pDE"
run_status class "$plist"
check_rc 0 "(5) classification exit code"

# every classified VM got an ssh OK line at its own port...
check_has "lan-pair A VM running (pid $pLA, ssh port 2231): ssh OK" "(5) lan-pair A default port 2231"
check_has "lan-pair B VM running (pid $pLB, ssh port 2232): ssh OK" "(5) lan-pair B default port 2232"
check_has "lan-pair A VM running (pid $pLT, ssh port 2231): ssh OK" "(5) a pair node is reported as the pair, not test"
check_has "arm64 VM running (pid $pAR, ssh port 2225): ssh OK" "(5) arm64 reported with port 2225 before build"
check_has "test VM running (pid $pTE, ssh port 2224): ssh OK" "(5) test reported with port 2224 before build"
check_has "build VM running (pid $pBU, ssh port 2223): ssh OK" "(5) build reported with port 2223"
# ...and the ordering holds: the pair is NOT test, arm64/test are NOT build,
# and the unmarked decoy prints nothing.
check_not_has "test VM running (pid $pLT," "(5) pair+test must NOT be reported as test (pair matched first)"
check_not_has "build VM running (pid $pAR," "(5) arm64+supermox-vm must NOT be reported as build (arm64 matched first)"
check_not_has "build VM running (pid $pTE," "(5) test+supermox-vm must NOT be reported as build (test matched first)"
check_not_has "pid $pDE" "(5) the unmarked decoy is continued, never reported"
check_calls 6 "(6) six classified VMs -> six ssh probes (decoy skipped)"

# the timeout wrapper: arg1 EXACTLY 10 around `bash <scratch>/scripts/vm-ssh.sh
# true`, once per probed VM (nothing else logged).
tl="$checkout/$root/class/stub-timeout"
want_line="10 bash $checkout/$root/class/scripts/vm-ssh.sh true"
if [ "$timeout_calls" -eq 6 ] && ! grep -vxF -- "$want_line" "$tl" | grep -q . &&
  grep -qxF -- "$want_line" "$tl"; then
  ok "(6) timeout logged arg1 EXACTLY 10 around 'bash <scratch>/scripts/vm-ssh.sh true' for every probe"
else
  fail "(6) timeout wrapper not exactly '10 bash <scratch>/scripts/vm-ssh.sh true': $(cat "$tl")"
fi
# the vm-ssh stub recorded SUPERMOX_VM_SSH_PORT equal to the printed port.
vl="$checkout/$root/class/stub-vmssh"
if grep -qF -- "port=2231" "$vl" && grep -qF -- "port=2232" "$vl" &&
  grep -qF -- "port=2225" "$vl" && grep -qF -- "port=2224" "$vl" &&
  grep -qF -- "port=2223" "$vl" && ! grep -qF -- "port=UNSET" "$vl" &&
  grep -qF -- "arg=true" "$vl" && ! grep -vqF -- "arg=true" "$vl"; then
  ok "(6) vm-ssh recorded SUPERMOX_VM_SSH_PORT = the printed port and command 'true'"
else
  fail "(6) vm-ssh port/command recording drifted: $(cat "$vl")"
fi
kill_planted

# (5b) SUPERMOX_LAN_SSH_A=2241 honoured on the A node (B still 2232).
mk_skeleton lanenv
plant "$checkout/$root/lanenv/lan-pair/qemu-a.pid"
eLA=$PLANT_PID
plant "$checkout/$root/lanenv/lan-pair/qemu-b.pid"
eLB=$PLANT_PID
sleep 0.5
run_status lanenv "$eLA $eLB" "SUPERMOX_LAN_SSH_A=2241"
check_rc 0 "(5b) env-overridden lan-pair A exit code"
check_has "lan-pair A VM running (pid $eLA, ssh port 2241): ssh OK" "(5b) SUPERMOX_LAN_SSH_A=2241 honoured"
check_has "lan-pair B VM running (pid $eLB, ssh port 2232): ssh OK" "(5b) lan-pair B stays 2232"
check_not_has "ssh port 2231" "(5b) the A node's default 2231 is replaced by 2241"
kill_planted

# (6b) stub vm-ssh exit 1 -> the matching "ssh NOT answering" lines, no ssh OK.
mk_skeleton noans
plant "$checkout/$root/noans/supermox-vm"
nBU=$PLANT_PID
sleep 0.5
run_status noans "$nBU" "VM_SSH_RC=1"
check_rc 0 "(6b) ssh-not-answering exit code"
check_has "build VM running (pid $nBU, ssh port 2223): ssh NOT answering" "(6b) ssh NOT answering line at the VM's port"
check_not_has "ssh OK" "(6b) an unanswerable VM never prints ssh OK"
check_calls 1 "(6b) one classified VM -> one probe even when it fails"
kill_planted

# ---------------------------------------------------------------------------
# Tamper (a): delete the iso branch's `continue` -> the iso run no longer skips
# the ssh probe; `port` is unset under set -u, so the ssh-only assertions fail.
ta="$checkout/$root/tamper_a"
mk_skeleton tamper_a
sed -i 's/^      continue ;;$/      ;;/' "$ta/scripts/vm-status.sh"
if grep -qF -- '      continue ;;' "$ta/scripts/vm-status.sh" ||
  [ "$(grep -cF -- 'continue' "$ta/scripts/vm-status.sh")" -ne 1 ]; then
  fail "(a) tamper did not remove exactly the iso branch's continue"
fi
bash -n "$ta/scripts/vm-status.sh"
plant "$ta/iso-boot" -pidfile "$ta/iso-boot/qemu.pid"
ta_iso=$PLANT_PID
mkdir -p "$ta/iso-boot"
printf 'x' >"$ta/iso-boot/serial.log"
python3 - "$ta/iso-boot/qmp.sock" <<'PY'
import os, socket, sys
p = sys.argv[1]
try:
    os.unlink(p)
except FileNotFoundError:
    pass
s = socket.socket(socket.AF_UNIX)
s.bind(p)
s.close()
PY
sleep 0.5
run_status tamper_a "$ta_iso"
if { [ "$rc" -ne 0 ] || printf '%s\n' "$out" | grep -qiF -- 'unbound variable'; } ||
  [ "$timeout_calls" -gt 0 ] || [ "$vmssh_calls" -gt 0 ]; then
  echo "TAMPER FLAGGED (a): without the iso branch's continue the iso run reaches the ssh probe with 'port' unset (set -u) -> exit $rc, $timeout_calls timeout / $vmssh_calls vm-ssh calls instead of zero; the no-ssh-pin is non-vacuous"
else
  fail "(a) tamper NOT flagged: rc=$rc; timeout=$timeout_calls vmssh=$vmssh_calls; output: $out"
fi
kill_planted

# Tamper (b): move the *arm64* case AFTER *supermox-vm* -> the arm64 VM is
# reported as "build" with the wrong port 2223.
tb="$checkout/$root/tamper_b"
mk_skeleton tamper_b
sed -i '/name="arm64"/d' "$tb/scripts/vm-status.sh"
sed -i '/name="build"/a\    *arm64*) name="arm64"; port=${SUPERMOX_ARM64_SSH_PORT:-2225} ;;' "$tb/scripts/vm-status.sh"
if grep -qF -- 'name="arm64"' "$tb/scripts/vm-status.sh" &&
  [ "$(grep -nF -- 'name="arm64"' "$tb/scripts/vm-status.sh" | cut -d: -f1)" -lt "$(grep -nF -- 'name="build"' "$tb/scripts/vm-status.sh" | cut -d: -f1)" ]; then
  fail "(b) tamper did not move the arm64 case after build"
fi
bash -n "$tb/scripts/vm-status.sh"
plant "$tb/supermox-vm-arm64"
tb_ar=$PLANT_PID
sleep 0.5
run_status tamper_b "$tb_ar"
if printf '%s\n' "$out" | grep -qF -- "build VM running (pid $tb_ar, ssh port 2223)" &&
  ! printf '%s\n' "$out" | grep -qF -- "arm64 VM running (pid $tb_ar"; then
  echo "TAMPER FLAGGED (b): with the *arm64* case after *supermox-vm* the arm64 VM is misreported as 'build' with port 2223 (not arm64/2225); the arm64-before-build order is non-vacuous"
else
  fail "(b) tamper NOT flagged: output: $out"
fi
kill_planted

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-status.sh contracts pinned ((3) empty sweep -> exactly 'no SuperMox VM running' exit 0 with zero vm-ssh/timeout calls, (4) iso matched first: QMP-socket-present serial-log byte line and socket-missing line, both continue-d with no ssh probe and no other line, (5) ordered classification lan-pair A/B (2231/2232, SUPERMOX_LAN_SSH_A honoured) before test, arm64-before-build and test-before-build, unmarked decoy skipped, (6) ssh probe 'SUPERMOX_VM_SSH_PORT=\$port timeout 10 bash <scratch>/scripts/vm-ssh.sh true' -> ssh OK / ssh NOT answering, timeout arg1 EXACTLY 10 and vm-ssh port == printed port) + tamper (a) iso continue and (b) arm64-before-build both flagged; script NOT edited (md5 re-checked); offline via scratch layout + PATH-stub pgrep (records -x qemu-system-x86 / -x qemu-system-aar) + PATH-stub timeout + stub vm-ssh, planted REAL blocking processes carry each marker in /proc/<pid>/cmdline, rhY's live VM never swept, trap-cleaned, no VM/KVM/sudo/network/tmp"
