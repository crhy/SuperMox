#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-start.sh (f417).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-start\.sh` prints 0 on EVERY ref (measured HERE): vm-start.sh has no
# test on any ref, so this is a fresh contract test, not a re-guard. tests/
# test-vm-scripts.sh runs the REAL script only for --dry-run (greps exactly four
# patterns: '-cpu host', '-kernel', 'hostfwd=tcp:127.0.0.1:2223-:22', the
# VM_FWD append) plus the second-instance refusal; it NEVER executes the live
# path, the input-file gate, the unknown-arg gate, the arch branches or the exec
# argv. This guard owns the rest and does NOT re-pin what test-vm-scripts.sh
# owns: the four dry-run pattern greps and the start-refusal SCENARIO stay owned
# by that file and must still pass on the unedited script.
#
# Pinned contracts (read from scripts/vm-start.sh, which is NOT edited; its md5
# 15e3fdfe2fadea41e6f9ebf9a83ecd44 is re-checked at the end):
#   (a) the argument loop runs BEFORE anything: unknown arg -> EXACTLY
#       'ERROR: unknown argument: --bogus' exit 2 (also when --dry-run is present
#       in either order) with ZERO qemu records;
#   (b) the VM_FWD entry gate: SUPERMOX_VM_FWD=...tcp:10.0.0.1:18006-:8006 ->
#       EXACTLY 'ERROR: invalid SUPERMOX_VM_FWD entry: <entry> (want
#       tcp:127.0.0.1:HOSTPORT-:GUESTPORT)' exit 2 (validation runs before the
#       dry-run print and before exec) with ZERO qemu records;
#   (c) the full argv contract, dry-run stdout AND live-path stub records, both
#       arches: amd64 on THIS host (/dev/kvm exists) -> no NOTE, qemu-system-x86_
#       _64, EXACTLY the measured 20-argv list (-enable-kvm -cpu host ...);
#       SUPERMOX_ARCH=arm64 -> EXACT 'NOTE: no native KVM for arch arm64 on this
#       amd64 host: using -cpu max (QEMU TCG emulation, slow).' on stderr,
#       qemu-system-aarch64, '-M' and 'virt' as TWO separate argv (the file's
#       comment warns a line-based mapfile of supermox_machine_opts passes '-M
#       virt' as ONE entry and QEMU rejects it) + -cpu max + console=ttyAMA0;
#       SUPERMOX_VM_RAM=2048 SUPERMOX_VM_CPUS=2 override -m/-smp; two valid
#       VM_FWD entries append ',hostfwd=<entry>' to the SAME -nic record;
#       --background swaps the foreground tail (-nographic -serial mon:stdio) for
#       -display none -serial file:<canon>/serial.log -daemonize -pidfile <canon>/qemu.pid;
#   (d) the live-path gates: stub pgrep printing a fake-qemu pid carrying
#       '-pidfile <canon>/qemu.pid' -> EXACTLY the already-running line + EXACTLY
#       'Stop it first: bash scripts/vm-stop.sh (with the same SUPERMOX_VM_DIR).'
#       exit 1 with ZERO qemu records; planted files + stub qemu exit 0 -> rc 0,
#       exit 3 -> rc 3 (exec propagates the stub's exit); an empty scratch dir
#       with no running pid -> the THREE 'ERROR: missing input file:' lines in the
#       order vmlinuz, initrd.img, rootfs.img then exit 1;
#   (e) two tamper self-tests on scratch COPIES flag non-vacuity: (a) replace the
#       supermox_machine_opts_words mapfile with the documented line-based
#       `mapfile -t mach_opts < <(supermox_machine_opts)` -> the arm64 stub
#       records '-M virt' as ONE argv (the bug the comment describes); (b) delete
#       the VM_FWD regex gate -> the non-localhost entry tcp:10.0.0.1:18006-:8006
#       is accepted into the -nic record.
#
# OFFLINE + bounded (rule 14): the script is run directly (never edited) through
# `bash scripts/vm-start.sh`. It sources the UNEDITED arch.sh / local-env.sh /
# vm-pid.sh via `$(dirname "$0")`, so the REAL script runs against a scratch
# VM_DIR under the gitignored build/ with PATH-stub qemu-system-x86_64 /
# qemu-system-aarch64 (record EVERY argv as one 'A <arg>' line + a 'BIN <name>'
# line, canned exit QEMU_RC) and PATH-stub pgrep (records args, prints env-toggled
# PGREP_PIDS). NEVER run the real qemu: the PATH resolves qemu-system-* ONLY to
# the recording stub, so no VM/KVM is ever started. The second-instance check uses
# planted fake-qemu = copies of bash NAMED qemu-system-x86_64 whose real
# /proc/<pid>/cmdline literally carries the -pidfile marker; rhY's live build VM
# (pgrep -x qemu-system-x86 -> pid 31401 in a different VM_DIR) is NEVER listed by
# the stub pgrep, never seen or touched. trap-cleaned; no /tmp, sudo, VM, KVM or
# network. Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-start.sh"
MD5_EXPECTED="15e3fdfe2fadea41e6f9ebf9a83ecd44"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before="$(md5sum "$SCRIPT" | awk '{print $1}')"
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi

# The dry-run defaults are about the SCRIPT, not the caller's machine: clear any
# inherited SUPERMOX_* the way tests/test-vm-scripts.sh does since r01 (a hostile
# export like SUPERMOX_VM_SSH_PORT=2224 would make the dry-run print that port and
# every port 2223 assertion below would be about the caller's machine, not the
# script). Deleting the loop makes the test non-deterministic.
export SUPERMOX_VM_SSH_PORT=2224
export SUPERMOX_VM_DIR="$checkout/build/test-vm-start-must-not-use-this"
while IFS= read -r _smx_var; do
  unset "$_smx_var"
done < <(compgen -e | grep -E '^SUPERMOX_[A-Za-z_][A-Za-z0-9_]*$')
unset _smx_var
for v in SUPERMOX_VM_SSH_PORT SUPERMOX_VM_DIR; do
  if [ -n "${!v:-}" ]; then
    echo "FAIL: $v still exported after the unset loop"
    exit 1
  fi
done

# amd64 expected comm = ${bin:0:15} = 'qemu-system-x86' (supermox_qemu_comm).
expected_comm="qemu-system-x86"

root="$checkout/build/test-vm-start"
stub="$root/bin"
fake_bin="$root/qemu-system-x86_64"

rm -rf "$root"
mkdir -p "$root" "$stub"

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok()   { echo "OK: $1"; }

# planted pids of fake-qemu processes (the ONLY pids the stub pgrep ever prints,
# so rhY's live VM 31401 is never in the sweep).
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

# fake-qemu: a copy of bash NAMED qemu-system-x86_64, so its /proc/<pid>/comm is
# the 15-char truncation 'qemu-system-x86' (== supermox_qemu_comm for amd64). It
# blocks (sleep loop) so the pid stays alive; its argv literally carries
# -pidfile <pidfile>, which supermox_find_qemu_pid reads from the REAL /proc.
cp /bin/bash "$fake_bin"

# plant_qemu <pidfile>: start a fake qemu whose cmdline carries the bounded
# -pidfile <pidfile> marker. Echoes its pid (added to the kill list).
plant_qemu() {
  local pf="$1"
  "$fake_bin" -c 'while :; do sleep 1; done' myname -pidfile "$pf" >/dev/null 2>&1 &
  local p=$!
  pids+=("$p")
  printf '%s\n' "$p"
}

# PATH-stub qemu-system-x86_64 / qemu-system-aarch64: records the binary name and
# EVERY argv token (one 'A <arg>' line) to QEMU_LOG, then exits QEMU_RC. It NEVER
# execs a real qemu (no VM/KVM/network); the script reaches it via exec "${cmd[@]}"
# because this stub, not a real qemu, is the only qemu-system-* on PATH.
cat > "$stub/qemu-system-x86_64" <<'STUB_QEMU'
#!/usr/bin/env bash
{
  printf 'BIN %s\n' "$(basename "$0")"
  for a in "$@"; do printf 'A %s\n' "$a"; done
} >> "$QEMU_LOG"
exit "${QEMU_RC:-0}"
STUB_QEMU
cp "$stub/qemu-system-x86_64" "$stub/qemu-system-aarch64"

# PATH-stub pgrep: records every call's args, prints PGREP_PIDS (space separated;
# empty -> nothing). The REAL pgrep is never used, so rhY's live VM is never swept.
cat > "$stub/pgrep" <<'STUB_PGREP'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PGREP_LOG"
if [ -n "${PGREP_PIDS:-}" ]; then
  printf '%s\n' $PGREP_PIDS
fi
exit 0
STUB_PGREP

chmod +x "$stub/pgrep" "$stub/qemu-system-x86_64" "$stub/qemu-system-aarch64"

# mk_tamper_script <letter>: a scratch repo layout holding the UNEDITED arch.sh /
# local-env.sh / vm-pid.sh beside a COPY of vm-start.sh (so its `$(dirname $0)`
# sourcing finds them). Prints the path to the copy, which the caller tampers
# (never the real script).
mk_tamper_script() {
  local d="$root/tamper-$1"
  rm -rf "$d"
  mkdir -p "$d/scripts"
  cp scripts/arch.sh scripts/local-env.sh scripts/vm-pid.sh "$d/scripts/"
  cp "$SCRIPT" "$d/scripts/vm-start.sh"
  printf '%s\n' "$d/scripts/vm-start.sh"
}

# Per-run env the caller sets before run_start (empty = use the script default).
PGREP_PIDS=""
QEMU_RC=""
RUN_ARCH=""
RUN_RAM=""
RUN_CPUS=""
RUN_FWD=""
RUN_SSH=""

# run_start <vm-dir> [script args...]: run the REAL scripts/vm-start.sh against a
# scratch VM_DIR with the stub PATH. PGREP_PIDS / QEMU_RC / RUN_* come from the
# caller. Sets rc, out (stdout), err (stderr), qemu_records (count of 'A ' lines),
# qemu_bin_used (BIN line), pgrep_args (stub pgrep args joined).
rc=0; out=""; err=""; qemu_records=0; qemu_bin_used=""; pgrep_args=""
run_start() {
  local vmdir="$1"; shift
  rm -f "$root/qemu.log" "$root/pgrep.log"
  : > "$root/qemu.log"; : > "$root/pgrep.log"
  local env_args=(
    PATH="$stub:$PATH"
    QEMU_LOG="$root/qemu.log" PGREP_LOG="$root/pgrep.log"
    PGREP_PIDS="$PGREP_PIDS" QEMU_RC="$QEMU_RC"
    SUPERMOX_VM_DIR="$vmdir"
  )
  # Exported ONLY when set: an empty SUPERMOX_ARCH would survive local-env.sh's
  # level-1 restore and defeat arch.sh's `:-` default, wrongly forcing amd64 down
  # the NOTE/-cpu max branch.
  [ -n "$RUN_ARCH" ] && env_args+=(SUPERMOX_ARCH="$RUN_ARCH")
  [ -n "$RUN_RAM" ]  && env_args+=(SUPERMOX_VM_RAM="$RUN_RAM")
  [ -n "$RUN_CPUS" ] && env_args+=(SUPERMOX_VM_CPUS="$RUN_CPUS")
  [ -n "$RUN_FWD" ]  && env_args+=(SUPERMOX_VM_FWD="$RUN_FWD")
  [ -n "$RUN_SSH" ]  && env_args+=(SUPERMOX_VM_SSH_PORT="$RUN_SSH")
  rc=0
  out="$(env "${env_args[@]}" bash "$SCRIPT" "$@" 2> "$root/stderr")" || rc=$?
  err="$(cat "$root/stderr")"
  qemu_records="$(grep -c '^A ' "$root/qemu.log" 2>/dev/null || true)"
  qemu_bin_used="$(sed -n 's/^BIN //p' "$root/qemu.log" | head -n1)"
  pgrep_args="$(tr '\n' '|' < "$root/pgrep.log" 2>/dev/null)"
  PGREP_PIDS=""; QEMU_RC=""; RUN_ARCH=""; RUN_RAM=""; RUN_CPUS=""; RUN_FWD=""; RUN_SSH=""
}

# run_start_copy <copy> <vm-dir> [args...]: same, but against a tampered COPY.
run_start_copy() {
  local copy="$1" vmdir="$2"; shift 2
  rm -f "$root/qemu.log" "$root/pgrep.log"
  : > "$root/qemu.log"; : > "$root/pgrep.log"
  local env_args=(
    PATH="$stub:$PATH"
    QEMU_LOG="$root/qemu.log" PGREP_LOG="$root/pgrep.log"
    PGREP_PIDS="$PGREP_PIDS" QEMU_RC="$QEMU_RC"
    SUPERMOX_VM_DIR="$vmdir"
  )
  [ -n "$RUN_ARCH" ] && env_args+=(SUPERMOX_ARCH="$RUN_ARCH")
  [ -n "$RUN_FWD" ]  && env_args+=(SUPERMOX_VM_FWD="$RUN_FWD")
  rc=0
  out="$(env "${env_args[@]}" bash "$copy" "$@" 2> "$root/stderr")" || rc=$?
  err="$(cat "$root/stderr")"
  qemu_records="$(grep -c '^A ' "$root/qemu.log" 2>/dev/null || true)"
  PGREP_PIDS=""; QEMU_RC=""; RUN_ARCH=""; RUN_FWD=""
}

# plant_files <vm-dir>: create the three input files the live path requires.
plant_files() {
  mkdir -p "$1"
  : > "$1/vmlinuz"; : > "$1/initrd.img"; : > "$1/rootfs.img"
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (stdout: [$out] stderr: [$err])"
  fi
}
check_err_exact() {
  if [ "$err" != "$1" ]; then
    fail "$2: stderr [$err] != expected [$1]"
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
# check_qemu_args: assert the recorded A-argv list equals the expected list.
check_qemu_args() {
  local want got
  want="$(printf '%s\n' "$@")"
  got="$(sed 's/^A //' "$root/qemu.log" | grep '^' | grep -v '^BIN ' || true)"
  if [ "$got" != "$want" ]; then
    fail "recorded qemu argv drifted:\nwant: [$(printf '%s' "$want" | tr '\n' '|')]\ngot:  [$(printf '%s' "$got" | tr '\n' '|')]"
  fi
}

# ---------------------------------------------------------------------------
# (a1) unknown argument -> EXACT 'ERROR: unknown argument: --bogus' exit 2,
# ZERO qemu records. Runs before dry-run/print (the argument loop is first).
run_start "$root/vm1" --bogus
check_rc 2 "(a1) --bogus exit code"
check_err_exact "ERROR: unknown argument: --bogus" "(a1) --bogus -> exact unknown-argument line"
if [ "$qemu_records" -eq 0 ]; then
  ok "(a1) unknown argument: exit 2, exact ERROR line, ZERO qemu records"
else
  fail "(a1) unknown argument still started qemu: records=$qemu_records"
fi

# (a2) --bogus with --dry-run present, EITHER order, still exit 2 before the
# dry-run print (the loop rejects the unknown arg regardless of position).
run_start "$root/vm1" --bogus --dry-run
check_rc 2 "(a2) --bogus before --dry-run exit code"
check_err_exact "ERROR: unknown argument: --bogus" "(a2) --bogus --dry-run -> exact unknown-argument line"
run_start "$root/vm1" --dry-run --bogus
check_rc 2 "(a3) --dry-run before --bogus exit code"
check_err_exact "ERROR: unknown argument: --bogus" "(a3) --dry-run --bogus -> exact unknown-argument line"
if [ "$qemu_records" -eq 0 ] && [ -z "$out" ]; then
  ok "(a2/a3) --dry-run present still rejects the unknown arg (exit 2, no print, no qemu)"
else
  fail "(a2/a3) unknown arg with --dry-run leaked out=[$out] records=$qemu_records"
fi

# ---------------------------------------------------------------------------
# (b) invalid VM_FWD entry -> EXACT invalid-entry line exit 2, ZERO qemu records.
# The gate runs before the dry-run print AND before exec, so both --dry-run and a
# live path refuse with zero qemu records.
RUN_FWD='tcp:10.0.0.1:18006-:8006'
run_start "$root/vm2" --dry-run
check_rc 2 "(b1) invalid VM_FWD --dry-run exit code"
check_err_exact "ERROR: invalid SUPERMOX_VM_FWD entry: tcp:10.0.0.1:18006-:8006 (want tcp:127.0.0.1:HOSTPORT-:GUESTPORT)" \
  "(b1) non-localhost VM_FWD -> exact invalid-entry line"
if [ "$qemu_records" -eq 0 ]; then
  ok "(b1) invalid VM_FWD: exit 2 before the dry-run print, ZERO qemu records"
else
  fail "(b1) invalid VM_FWD still started qemu: records=$qemu_records"
fi

plant_files "$root/vm2b"
RUN_FWD='tcp:10.0.0.1:18006-:8006'
run_start "$root/vm2b"
check_rc 2 "(b2) invalid VM_FWD live-path exit code"
check_err_exact "ERROR: invalid SUPERMOX_VM_FWD entry: tcp:10.0.0.1:18006-:8006 (want tcp:127.0.0.1:HOSTPORT-:GUESTPORT)" \
  "(b2) non-localhost VM_FWD on the live path -> exact invalid-entry line"
if [ "$qemu_records" -eq 0 ]; then
  ok "(b2) invalid VM_FWD refuses before exec, ZERO qemu records even with input files planted"
else
  fail "(b2) invalid VM_FWD live path started qemu: records=$qemu_records"
fi

# ---------------------------------------------------------------------------
# (c1) amd64 dry-run stdout: no NOTE, -enable-kvm -cpu host, the -append quoted
# form, the 2223 hostfwd. (The four dry-run greps stay owned by
# tests/test-vm-scripts.sh; here we pin the NOTE absence + the quoted -append.)
run_start "$root/vm3" --dry-run
check_rc 0 "(c1) amd64 dry-run exit code"
check_err_not_has "NOTE:" "(c1) amd64 on this host (/dev/kvm present) prints NO NOTE"
check_out_has '-enable-kvm -cpu host' "(c1) amd64 dry-run uses native KVM (-enable-kvm -cpu host)"
check_out_has '-append "root=/dev/vda rw console=ttyS0 net.ifnames=0"' \
  "(c1) print_cmd quotes the space-bearing -append argument (amd64 console=ttyS0)"
check_out_has 'hostfwd=tcp:127.0.0.1:2223-:22' "(c1) default ssh port 2223 in the -nic"
if [ "$qemu_records" -eq 0 ]; then
  ok "(c1) amd64 --dry-run prints the command and starts ZERO qemu"
else
  fail "(c1) --dry-run started qemu: records=$qemu_records"
fi

# ---------------------------------------------------------------------------
# (c2) amd64 LIVE foreground: EXACTLY the measured 20-argv list, no NOTE, the
# stub binary really ran, relative VM_DIR -> canonical absolute paths recorded.
plant_files "build/test-vm-start/vm4"
run_start "build/test-vm-start/vm4"
canon4="$root/vm4"
check_rc 0 "(c2) amd64 foreground exit code (stub exit 0)"
check_err_not_has "NOTE:" "(c2) amd64 foreground prints NO NOTE"
if [ "$qemu_bin_used" = "qemu-system-x86_64" ]; then
  ok "(c2) exec resolved to the stub qemu-system-x86_64 (never a real qemu)"
else
  fail "(c2) wrong qemu binary recorded: [$qemu_bin_used]"
fi
if [ "$qemu_records" -eq 20 ]; then
  ok "(c2) amd64 foreground exec'd EXACTLY 20 argv records"
else
  fail "(c2) expected 20 qemu argv records, got $qemu_records"
fi
if [ "$pgrep_args" = "-x $expected_comm|" ]; then
  ok "(c2) the second-instance check called the stub pgrep EXACTLY '-x $expected_comm' (the comm gate), never the real pgrep"
else
  fail "(c2) stub pgrep args drifted: [$pgrep_args]"
fi
check_qemu_args \
  -enable-kvm \
  -cpu \
  host \
  -m \
  4096 \
  -smp \
  4 \
  -kernel \
  "$canon4/vmlinuz" \
  -initrd \
  "$canon4/initrd.img" \
  -append \
  'root=/dev/vda rw console=ttyS0 net.ifnames=0' \
  -drive \
  "file=$canon4/rootfs.img,format=raw,if=virtio" \
  -nic \
  'user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2223-:22' \
  -nographic \
  -serial \
  'mon:stdio'
# a relative SUPERMOX_VM_DIR must record canonical/absolute paths (never the
# relative form): assert the recorded -kernel path is the absolute canonical one.
if grep -qF -- "A $canon4/vmlinuz" "$root/qemu.log" && ! grep -qF -- "A build/" "$root/qemu.log"; then
  ok "(c2) relative SUPERMOX_VM_DIR recorded canonical absolute paths (no 'build/' leaked)"
else
  fail "(c2) relative VM_DIR did not canonicalise every recorded path: [$(tr '\n' '|' < "$root/qemu.log")]"
fi

# ---------------------------------------------------------------------------
# (c3) arm64: EXACT NOTE on stderr + qemu-system-aarch64 + '-M' and 'virt' as TWO
# separate argv + -cpu max + console=ttyAMA0 (no -enable-kvm).
plant_files "$root/vm5"
RUN_ARCH=arm64
run_start "$root/vm5"
check_rc 0 "(c3) arm64 foreground exit code"
check_err_exact "NOTE: no native KVM for arch arm64 on this amd64 host: using -cpu max (QEMU TCG emulation, slow)." \
  "(c3) arm64 prints the EXACT NOTE line on stderr"
if [ "$qemu_bin_used" = "qemu-system-aarch64" ]; then
  ok "(c3) exec resolved to the stub qemu-system-aarch64"
else
  fail "(c3) wrong arm64 qemu binary recorded: [$qemu_bin_used]"
fi
if grep -qF -- "A -enable-kvm" "$root/qemu.log"; then
  fail "(c3) arm64 must NOT use -enable-kvm (TCG emulation)"
fi
# '-M' and 'virt' as TWO separate consecutive argv records (the file's comment
# warns a line-based mapfile of supermox_machine_opts passes '-M virt' as ONE).
if grep -qF -- "A -M" "$root/qemu.log" && grep -qF -- "A virt" "$root/qemu.log" \
   && ! grep -qF -- "A -M virt" "$root/qemu.log"; then
  ok "(c3) arm64 records '-M' and 'virt' as TWO separate argv (supermox_machine_opts_words), never '-M virt' as one"
else
  fail "(c3) arm64 machine-options argv drifted: [$(tr '\n' '|' < "$root/qemu.log")]"
fi
if grep -qF -- "A -cpu" "$root/qemu.log" && grep -qF -- "A max" "$root/qemu.log"; then
  ok "(c3) arm64 uses -cpu max (TCG)"
else
  fail "(c3) arm64 did not record -cpu max: [$(tr '\n' '|' < "$root/qemu.log")]"
fi
if grep -qF -- "A root=/dev/vda rw console=ttyAMA0 net.ifnames=0" "$root/qemu.log"; then
  ok "(c3) arm64 -append uses console=ttyAMA0"
else
  fail "(c3) arm64 console wrong: [$(tr '\n' '|' < "$root/qemu.log")]"
fi

# ---------------------------------------------------------------------------
# (c4) SUPERMOX_VM_RAM=2048 SUPERMOX_VM_CPUS=2 override -m/-smp.
plant_files "$root/vm6"
RUN_RAM=2048
RUN_CPUS=2
run_start "$root/vm6"
check_rc 0 "(c4) -m/-smp override exit code"
if grep -qF -- "A -m" "$root/qemu.log" && grep -qF -- "A 2048" "$root/qemu.log" \
   && grep -qF -- "A -smp" "$root/qemu.log" && grep -qF -- "A 2" "$root/qemu.log" \
   && ! grep -qF -- "A 4096" "$root/qemu.log"; then
  ok "(c4) SUPERMOX_VM_RAM=2048 SUPERMOX_VM_CPUS=2 override -m 4096 -smp 4 (now -m 2048 -smp 2)"
else
  fail "(c4) -m/-smp override not applied: [$(tr '\n' '|' < "$root/qemu.log")]"
fi

# ---------------------------------------------------------------------------
# (c5) two valid VM_FWD entries append ',hostfwd=<entry>' to the SAME -nic record
# (still exactly 20 argv records: the two appends are inside the one -nic arg).
plant_files "$root/vm7"
RUN_FWD='tcp:127.0.0.1:18006-:8006,tcp:127.0.0.1:18443-:443'
run_start "$root/vm7"
check_rc 0 "(c5) valid VM_FWD append exit code"
want_nic='A user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2223-:22,hostfwd=tcp:127.0.0.1:18006-:8006,hostfwd=tcp:127.0.0.1:18443-:443'
if grep -qF -- "$want_nic" "$root/qemu.log"; then
  ok "(c5) two valid VM_FWD entries appended to the SAME -nic record (one argv)"
else
  fail "(c5) VM_FWD append drifted: [$(tr '\n' '|' < "$root/qemu.log")]"
fi
if [ "$qemu_records" -eq 20 ]; then
  ok "(c5) the two hostfwd appends do NOT add argv records (still 20)"
else
  fail "(c5) expected 20 records with the appended -nic, got $qemu_records"
fi

# ---------------------------------------------------------------------------
# (c6) --background swaps the foreground tail for the detached tail.
plant_files "$root/vm8"
run_start "$root/vm8" --background
canon8="$root/vm8"
check_rc 0 "(c6) --background exit code"
check_qemu_args \
  -enable-kvm \
  -cpu \
  host \
  -m \
  4096 \
  -smp \
  4 \
  -kernel \
  "$canon8/vmlinuz" \
  -initrd \
  "$canon8/initrd.img" \
  -append \
  'root=/dev/vda rw console=ttyS0 net.ifnames=0' \
  -drive \
  "file=$canon8/rootfs.img,format=raw,if=virtio" \
  -nic \
  'user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2223-:22' \
  -display \
  none \
  -serial \
  "file:$canon8/serial.log" \
  -daemonize \
  -pidfile \
  "$canon8/qemu.pid"
if grep -qF -- "A -nographic" "$root/qemu.log" || grep -qF -- "A mon:stdio" "$root/qemu.log"; then
  fail "(c6) --background still kept the foreground tail (-nographic / mon:stdio)"
else
  ok "(c6) --background dropped the foreground tail"
fi
if [ "$qemu_records" -eq 24 ]; then
  ok "(c6) --background recorded the detached tail (24 argv records)"
else
  fail "(c6) expected 24 records for --background, got $qemu_records"
fi

# ---------------------------------------------------------------------------
# (d1) second-instance refusal: stub pgrep prints a fake-qemu pid carrying
# '-pidfile <canon>/qemu.pid' -> EXACT already-running line + EXACT 'Stop it
# first: ...' exit 1 with ZERO qemu records (input files planted, refusal first).
mkdir -p "$root/vm9"
plant_files "$root/vm9"
fake9="$(plant_qemu "$root/vm9/qemu.pid")"
PGREP_PIDS="$fake9"
run_start "$root/vm9"
check_rc 1 "(d1) second-instance refusal exit code"
check_err_has "ERROR: a qemu process for VM_DIR $root/vm9 is already running (pid $fake9); refusing to start a second instance." \
  "(d1) already-running VM_DIR -> exact refusal line with the pid"
check_err_has "Stop it first: bash scripts/vm-stop.sh (with the same SUPERMOX_VM_DIR)." \
  "(d1) refusal names scripts/vm-stop.sh with the same SUPERMOX_VM_DIR"
if [ "$qemu_records" -eq 0 ]; then
  ok "(d1) second instance refused: exit 1, ZERO qemu records, input files never exec'd"
else
  fail "(d1) refusal still started qemu: records=$qemu_records"
fi
kill -KILL "$fake9" 2>/dev/null || true
pkill -KILL -P "$fake9" 2>/dev/null || true
wait "$fake9" 2>/dev/null || true
pids=()

# (d2) exec propagates the stub's exit code: QEMU_RC=3 -> rc 3 (exec, nothing after).
plant_files "$root/vm10"
QEMU_RC=3
run_start "$root/vm10"
check_rc 3 "(d2) stub qemu exit 3 -> script exec's it, exit 3"
if [ "$qemu_records" -eq 20 ]; then
  ok "(d2) exec ran the stub (20 argv records) and propagated exit 3"
else
  fail "(d2) expected 20 records before the exit, got $qemu_records"
fi

# (d3) empty scratch dir + no running pid -> the THREE 'ERROR: missing input
# file:' lines in order vmlinuz, initrd.img, rootfs.img, then exit 1.
mkdir -p "$root/vm11"
PGREP_PIDS=""
run_start "$root/vm11"
check_rc 1 "(d3) missing input files exit code"
check_err_exact "$(printf 'ERROR: missing input file: %s/vmlinuz\nERROR: missing input file: %s/initrd.img\nERROR: missing input file: %s/rootfs.img' "$root/vm11" "$root/vm11" "$root/vm11")" \
  "(d3) empty scratch dir -> the three missing-input-file lines in order vmlinuz, initrd.img, rootfs.img"
if [ "$qemu_records" -eq 0 ]; then
  ok "(d3) missing input files: exit 1 before exec, ZERO qemu records"
else
  fail "(d3) missing-input-file path started qemu: records=$qemu_records"
fi

# ---------------------------------------------------------------------------
# Tamper (a): replace the supermox_machine_opts_words mapfile with the documented
# line-based `mapfile -t mach_opts < <(supermox_machine_opts)` -> the arm64 run
# records '-M virt' as ONE argv (the bug the script's comment describes).
ta="$(mk_tamper_script a)"
python3 - "$ta" <<'PY'
import sys
p = sys.argv[1]
src = open(p).read()
old = "mapfile -t mach_opts < <(supermox_machine_opts_words)"
new = "mapfile -t mach_opts < <(supermox_machine_opts)"
assert old in src, "mapfile line not found in the copy"
open(p, "w").write(src.replace(old, new))
PY
if ! grep -qF 'supermox_machine_opts_words' "$ta"; then
  bash -n "$ta"
  plant_files "$root/vmA"
  RUN_ARCH=arm64
  run_start_copy "$ta" "$root/vmA"
  if grep -qF -- "A -M virt" "$root/qemu.log" && ! grep -qF -- "A virt" "$root/qemu.log"; then
    echo "TAMPER FLAGGED (a): the line-based mapfile of supermox_machine_opts passes '-M virt' as ONE argv (QEMU rejects it); the (c3) two-word machine-options pin is non-vacuous"
  else
    fail "(a) tamper NOT flagged: expected '-M virt' as ONE argv; got [$(tr '\n' '|' < "$root/qemu.log")]"
  fi
else
  fail "(a) tamper did not replace the mapfile on the copy"
fi

# ---------------------------------------------------------------------------
# Tamper (b): delete the VM_FWD regex gate -> the non-localhost entry
# tcp:10.0.0.1:18006-:8006 is accepted into the -nic record.
tb="$(mk_tamper_script b)"
python3 - "$tb" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
# drop the `if [[ ! "$entry" =~ ... ]]` guard and its invalid-entry printf + exit 2.
start = next(i for i, l in enumerate(lines) if '=~ ^tcp:127' in l)
end = next(i for i in range(start, len(lines)) if lines[i].strip() == 'fi')
assert 'invalid SUPERMOX_VM_FWD' in "\n".join(lines[start:end + 1]), "guard not in range"
open(p, "w").write("\n".join(lines[:start] + lines[end + 1:]))
PY
if grep -qF 'invalid SUPERMOX_VM_FWD' "$tb"; then
  fail "(b) tamper did not remove the VM_FWD regex gate from the copy"
else
  bash -n "$tb"
  plant_files "$root/vmB"
  RUN_FWD='tcp:10.0.0.1:18006-:8006'
  run_start_copy "$tb" "$root/vmB"
  if grep -qF -- "A user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2223-:22,hostfwd=tcp:10.0.0.1:18006-:8006" "$root/qemu.log"; then
    echo "TAMPER FLAGGED (b): with the VM_FWD regex gate deleted the non-localhost entry tcp:10.0.0.1:18006-:8006 is accepted into the -nic record; the (b) refusal pin is non-vacuous"
  else
    fail "(b) tamper NOT flagged: non-localhost entry not accepted; rc=$rc got [$(tr '\n' '|' < "$root/qemu.log")]"
  fi
fi

# ---------------------------------------------------------------------------
md5_after="$(md5sum "$SCRIPT" | awk '{print $1}')"
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-start.sh f417 guard: unknown argument (exact line exit 2, also with --dry-run either order, zero qemu), invalid VM_FWD entry (exact line exit 2 before print/exec, zero qemu), full argv contract both arches (amd64 no NOTE + 20-argv list + relative VM_DIR canonicalised; arm64 EXACT NOTE + qemu-system-aarch64 + '-M'/'virt' as TWO argv + -cpu max + console=ttyAMA0), SUPERMOX_VM_RAM/CPUS override, two VM_FWD entries on the SAME -nic, --background detached tail, second-instance refusal (exact already-running + 'Stop it first: bash scripts/vm-stop.sh' exit 1 zero qemu), exec propagates the stub exit (0/3), empty scratch dir -> three missing-input-file lines then exit 1; tamper (a) line-based mapfile records '-M virt' as ONE argv and (b) deleted VM_FWD gate accepts tcp:10.0.0.1:18006-:8006 into -nic both flagged; script NOT edited (md5 15e3fdfe2fadea41e6f9ebf9a83ecd44 re-checked); offline via scratch VM_DIR + PATH-stub qemu-system-x86_64/aarch64 (records every argv, canned exit; never a real qemu) + PATH-stub pgrep (env-toggled pid lists), fake-qemu copies named qemu-system-x86_64 carry -pidfile in their real /proc/<pid>/cmdline, rhY's live VM 31401 never swept, trap-cleaned, no /tmp/sudo/VM/KVM/network, ZERO systemd"
