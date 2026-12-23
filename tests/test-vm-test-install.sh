#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-test-install.sh (f413).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-test-install\.sh` printed 0 on EVERY ref (measured in this checkout):
# vm-test-install.sh has NO test on any ref - tests/test-vm-lan-pair.sh only
# quotes the STRING 'vm-test-install.sh --rebuild' in its refusal assertion and
# never executes the script - so this is a fresh contract test, not a re-guard.
# It pins the contracts read from the script source (scripts/vm-test-install.sh
# is NOT edited; its md5 3543455f4827eef82a84168e6129aca7 is re-checked at the
# end):
#   (A) sshpass PATH-stripped (sshpass IS installed here, /usr/bin/sshpass) ->
#       EXACTLY "ERROR: sshpass is not installed" exit 1 with ZERO stub calls;
#   (B) "--bogus" -> EXACTLY "ERROR: unknown argument: --bogus" exit 2, zero
#       stub calls; --bogus with sshpass stripped is STILL the argument error
#       -> the argument loop runs BEFORE the sshpass gate; --rebuild is the
#       only other accepted flag;
#   (C) a run that never reaches vm-start records ZERO "Stopping test VM"
#       lines and ZERO vm-stop calls (the trap's test_vm_running guard):
#       both a run that exits BEFORE "trap cleanup EXIT" is installed (the
#       sshpass gate, line 33 vs the trap at line 55 - measured) and a run
#       that aborts AFTER the trap (stub build-rootfs fails, ROOTFS_RC=1);
#   (D) the happy path pins the full helper CALL ORDER through one shared
#       event log: build-rootfs (no --force) BEFORE vm-start --background,
#       then the wait probe remote true, mkdir /root/localrepo, the scp of
#       every $DEBS_DIR/*.deb into /root/localrepo/ carrying -P <port>, the
#       three ssh_opts and -o ConnectTimeout=10 and the exact sources, the
#       index command with the EXACT printf "deb [trusted=yes]
#       file:/root/localrepo ./" source line, the curl provision, the
#       vm-setup-proxmox-repos.sh stub call, the hosts heredoc through
#       remote bash -s, the apt-get install -y --no-install-recommends
#       supermox-ve remote, the copy_in of the SHIPPED
#       scripts/check-no-systemd.sh byte-identically to
#       root@127.0.0.1:/root/check-no-systemd.sh (the stub scp verifies the
#       source bytes against the repo copy), the CHECK heredoc through
#       remote bash -s -> "ALL CHECKS PASSED on the clean test VM." exit 0;
#       cleanup printed "Stopping test VM (dir <TEST_DIR>)" and ran the
#       vm-stop stub EXACTLY once; every stub recorded SUPERMOX_VM_DIR=
#       <scratch TEST_DIR> and SUPERMOX_VM_SSH_PORT=2224 (the script's
#       exports point every helper at the TEST VM), SUPERMOX_TEST_SSH_PORT=
#       2244 overrides both, --rebuild adds --force to build-rootfs; the
#       recorded stdin of the hosts and CHECK heredocs is pinned byte-exact
#       (diff + grep -xF): init case */init, bash /root/check-no-systemd.sh
#       --image /, the five services IN ORDER pve-cluster pvedaemon pveproxy
#       pvestatd pvescheduler via /etc/init.d/<svc> status, ss -ltn |
#       grep -q ':8006', pvesh get /version --output-format json, curl -sk
#       https://127.0.0.1:8006/ piped to grep -qiE 'proxmox|<title', the
#       syslog tail -n 20 only when fail != 0, and exit "$fail";
#   (E) the wait loop: vm-ssh stub fails k=1 time then succeeds ->
#       "PASS: ssh reachable after 5s" with EXACTLY two "remote true" calls;
#       exhaustion runs on a scratch COPY sed'd from -ge 180 to -ge 10 (two
#       measured 5 s sleeps) and still prints the real line
#       "FAIL: ssh not reachable within 180s" exit 1 - and cleanup DID stop
#       the VM (the vm-stop stub recorded it);
#   (F) check_rc propagation: stub vm-ssh exit 0 on the CHECK call ->
#       "ALL CHECKS PASSED on the clean test VM." exit 0 (in (D)); stub exit
#       1 -> "SOME CHECKS FAILED (see above; reported, not fixed)." exit 1;
#   tamper self-tests on scratch COPIES prove the pins are non-vacuous:
#   (a) drop the trap's test_vm_running -eq 1 guard -> the ROOTFS_RC=1 abort
#       after the trap, before vm-start, now WRONGLY calls the vm-stop stub
#       (measured: the sshpass gate exits before the trap is installed, so
#       the gate run itself stops nothing, guarded or not);
#   (b) change exit "$check_rc" to exit 0 -> a failing CHECK stub prints
#       SOME CHECKS FAILED but the copy exits 0.
#
# Rule 14 + the bounded OFFLINE rule: the whole-suite 180 s wait is NEVER run -
# success paths use an always/sometimes-OK stub (only one 5 s sleep in real
# time) and the exhaustion path runs on the sed'd (-ge 10) scratch COPY with
# two 5 s sleeps. The script computes repo_root from `dirname $0/..`, so it is
# copied to build/test-vm-test-install/<name>/scripts/ where it finds STUB
# scripts/build-rootfs.sh, vm-start.sh, vm-ssh.sh (records args + full stdin;
# env-toggled exit and per-call answers), vm-stop.sh and
# vm-setup-proxmox-repos.sh (each records its name+args+env) next to the REAL
# scripts/local-env.sh, plus PATH stubs for sshpass (records args, dispatches
# to the stub scp) and scp (records args; keeps the check-no-systemd.sh
# payload and the planted debs' existence). SUPERMOX_TEST_DIR/SUPERMOX_DEBS_DIR
# are exported to scratch values. trap-cleaned; no VM, no KVM, no sudo, no
# network, no /tmp.
#
# Rule 5/10: sysvinit only - the script's own job IS proving no-systemd; this
# guard replays its probes and never adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-test-install.sh"
CHECKSCRIPT="scripts/check-no-systemd.sh"
MD5_EXPECTED="3543455f4827eef82a84168e6129aca7"

root="build/test-vm-test-install"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi
if [ ! -f "$CHECKSCRIPT" ]; then
  echo "FAIL: the shipped $CHECKSCRIPT is not on HEAD (the copy_in payload has no source)"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""

# mk_skeleton <name>: a scratch repo layout under $root holding a copy of the
# script (so repo_root = that scratch), the REAL scripts/local-env.sh, a copy
# of the shipped scripts/check-no-systemd.sh (the copy_in payload source), two
# planted .deb files under scratch debs/, STUB helper scripts in scratch
# scripts/ and PATH stubs sshpass+scp in scratch bin/. Every stub records its
# name+args and the SUPERMOX_VM_DIR/SUPERMOX_VM_SSH_PORT it saw, into files
# named by the environment the runner passes.
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/debs"
  cp "$SCRIPT" "$s/scripts/vm-test-install.sh"
  cp scripts/local-env.sh "$s/scripts/local-env.sh"
  cp "$CHECKSCRIPT" "$s/scripts/check-no-systemd.sh"
  printf 'deb-a\n' >"$s/debs/supermox-tmpfiles_1.0.deb"
  printf 'deb-b\n' >"$s/debs/supermox-ve_1.0.deb"

  cat >"$s/scripts/build-rootfs.sh" <<'STUB_BUILD'
#!/usr/bin/env bash
set -uo pipefail
log="${ROOTFS_LOG:?}"
event="${EVENT_LOG:?}"
printf 'VMDIR=%s SSHPORT=%s\n' "${SUPERMOX_VM_DIR:-UNSET}" "${SUPERMOX_VM_SSH_PORT:-UNSET}" >>"$log"
{ printf 'build-rootfs'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$log"
{ printf 'build-rootfs'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$event"
exit "${ROOTFS_RC:-0}"
STUB_BUILD

  cat >"$s/scripts/vm-start.sh" <<'STUB_START'
#!/usr/bin/env bash
set -uo pipefail
log="${VMSTART_LOG:?}"
event="${EVENT_LOG:?}"
printf 'VMDIR=%s SSHPORT=%s\n' "${SUPERMOX_VM_DIR:-UNSET}" "${SUPERMOX_VM_SSH_PORT:-UNSET}" >>"$log"
{ printf 'vm-start'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$log"
{ printf 'vm-start'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$event"
exit "${VMSTART_RC:-0}"
STUB_START

  cat >"$s/scripts/vm-stop.sh" <<'STUB_STOP'
#!/usr/bin/env bash
set -uo pipefail
log="${VMSTOP_LOG:?}"
event="${EVENT_LOG:?}"
printf 'VMDIR=%s SSHPORT=%s\n' "${SUPERMOX_VM_DIR:-UNSET}" "${SUPERMOX_VM_SSH_PORT:-UNSET}" >>"$log"
{ printf 'vm-stop'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$log"
{ printf 'vm-stop'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$event"
exit "${VMSTOP_RC:-0}"
STUB_STOP

  cat >"$s/scripts/vm-setup-proxmox-repos.sh" <<'STUB_SETUP'
#!/usr/bin/env bash
set -uo pipefail
log="${SETUP_LOG:?}"
event="${EVENT_LOG:?}"
printf 'VMDIR=%s SSHPORT=%s\n' "${SUPERMOX_VM_DIR:-UNSET}" "${SUPERMOX_VM_SSH_PORT:-UNSET}" >>"$log"
{ printf 'vm-setup-proxmox-repos'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$log"
{ printf 'vm-setup-proxmox-repos'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$event"
exit "${SETUP_RC:-0}"
STUB_SETUP

  # The remote() target: records EVERY call (env + args + verbatim arg lines)
  # so the exports and the command stream are pinned; holds the full stdin of
  # the two bash -s calls (hosts vs CHECK picked by content); answers are
  # env-toggled, and the wait probe also per-call (VM_SSH_TRUE_FAILS=n: fail
  # the first n "true" calls before succeeding).
  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
set -uo pipefail
log="${VM_SSH_LOG:?}"
argslog="${VM_SSH_ARGS:?}"
event="${EVENT_LOG:?}"
{
  printf 'call VMDIR=%s SSHPORT=%s' "${SUPERMOX_VM_DIR:-UNSET}" "${SUPERMOX_VM_SSH_PORT:-UNSET}"
  for a in "$@"; do printf ' ARG=%s' "$a"; done
  printf '\n'
} >>"$log"
for a in "$@"; do printf '%s\n' "$a" >>"$argslog"; done
{ printf 'vm-ssh'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$event"
if [ "$#" -eq 1 ] && [ "$1" = "bash -s" ]; then
  stdin="$(cat)"
  if printf '%s\n' "$stdin" | grep -qF -- 'getent hosts'; then
    printf '%s\n' "$stdin" >"${VM_SSH_HOSTS_STDIN:?}"
    exit "${VM_SSH_HOSTS_RC:-0}"
  fi
  printf '%s\n' "$stdin" >"${VM_SSH_CHECK_STDIN:?}"
  exit "${VM_SSH_CHECK_RC:-0}"
fi
if [ "$#" -eq 1 ] && [ "$1" = true ]; then
  seen=0
  if [ -f "${VM_SSH_TRUE_SEEN:?}" ]; then seen=$(cat "$VM_SSH_TRUE_SEEN"); fi
  seen=$((seen + 1))
  printf '%s' "$seen" >"$VM_SSH_TRUE_SEEN"
  if [ "$seen" -le "${VM_SSH_TRUE_FAILS:-0}" ]; then exit 1; fi
  exit "${VM_SSH_TRUE_RC:-0}"
fi
exit "${VM_SSH_RC:-0}"
STUB_VMSSH

  # sshpass always wraps scp here (-p supermox scp ...); record the wrapper,
  # then exec the stub scp with the arguments that follow it.
  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
set -uo pipefail
log="${SSHPASS_LOG:?}"
{ printf 'sshpass'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$log"
i=1
while [ "$i" -le "$#" ]; do
  eval "a=\${$i}"
  case "$a" in
    scp)
      shift "$i"
      exec scp "$@"
      ;;
  esac
  i=$((i + 1))
done
printf 'stub sshpass: no scp in argv\n' >&2
exit 127
STUB_SSHPASS

  # scp stub: records the full invocation; consumes -P/-o pairs; everything
  # left: all but the last argument are sources, the last is the target. It
  # keeps the check-no-systemd.sh payload and VERIFIES its bytes against the
  # repo copy (REPO_CHECKSCRIPT); the debs copy marks each source found.
  cat >"$s/bin/scp" <<'STUB_SCP'
#!/usr/bin/env bash
set -uo pipefail
log="${SCP_LOG:?}"
stub_dir="${STUB_DIR:?}"
event="${EVENT_LOG:?}"
{ printf 'scp'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$log"
{ printf 'scp'; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; } >>"$event"
rest=()
i=1
while [ "$i" -le "$#" ]; do
  eval "a=\${$i}"
  case "$a" in
    -P | -o) i=$((i + 2)); continue ;;
  esac
  rest+=("$a")
  i=$((i + 1))
done
n=${#rest[@]}
dst="${rest[n-1]}"
k=0
while [ "$k" -lt "$((n - 1))" ]; do
  src="${rest[k]}"
  case "$dst" in
    */root/localrepo/)
      if [ -f "$src" ]; then
        printf '%s ok\n' "$src" >>"$stub_dir/scp-debs-ok"
      else
        printf '%s MISSING\n' "$src" >>"$stub_dir/scp-debs-ok"
      fi
      ;;
    */root/check-no-systemd.sh)
      if [ -f "$src" ]; then
        cp -- "$src" "$stub_dir/scp-check-payload"
        printf '%s\n' "$src" >"$stub_dir/scp-check-src"
        if cmp -s "$src" "${REPO_CHECKSCRIPT:?}"; then
          printf 'payload OK\n' >>"$stub_dir/scp-check-cmp"
        else
          printf 'payload MISMATCH\n' >>"$stub_dir/scp-check-cmp"
        fi
      fi
      ;;
  esac
  k=$((k + 1))
done
exit "${SCP_RC:-0}"
STUB_SCP

  chmod +x "$s/scripts/build-rootfs.sh" "$s/scripts/vm-start.sh" "$s/scripts/vm-stop.sh" \
    "$s/scripts/vm-setup-proxmox-repos.sh" "$s/scripts/vm-ssh.sh" "$s/bin/sshpass" "$s/bin/scp"
}

# scratch <name>: the absolute scratch dir of a skeleton.
scratch() { printf '%s/%s/%s\n' "$checkout" "$root" "$1"; }

# run_scratch <name> [ENV=val ...]: run the scratch copy with the stub-first
# PATH and SUPERMOX_TEST_DIR/SUPERMOX_DEBS_DIR exported to scratch values;
# sets rc and out (stdout+stderr). Stub logs are REMOVED before the run: a
# stub only creates its file when called, so "absent" means "never called".
run_scratch() {
  local s envs=() args=() a
  s=$(scratch "$1")
  shift
  for a in "$@"; do
    case "$a" in
      --*) args+=("$a") ;;
      [A-Za-z_]*=*) envs+=("$a") ;;
      *) args+=("$a") ;;
    esac
  done
  rm -f "$s/event-log" "$s/stub-rootfs" "$s/stub-vmstart" "$s/stub-vmstop" \
    "$s/stub-setup" "$s/stub-vmssh" "$s/stub-vmssh-args" "$s/stub-hosts-stdin" \
    "$s/stub-check-stdin" "$s/stub-true-seen" "$s/stub-sshpass" "$s/stub-scp"
  rm -rf "$s/stub"
  mkdir -p "$s/stub"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      SUPERMOX_TEST_DIR="$s/test-data" \
      SUPERMOX_DEBS_DIR="$s/debs" \
      EVENT_LOG="$s/event-log" \
      ROOTFS_LOG="$s/stub-rootfs" \
      VMSTART_LOG="$s/stub-vmstart" \
      VMSTOP_LOG="$s/stub-vmstop" \
      SETUP_LOG="$s/stub-setup" \
      VM_SSH_LOG="$s/stub-vmssh" \
      VM_SSH_ARGS="$s/stub-vmssh-args" \
      VM_SSH_HOSTS_STDIN="$s/stub-hosts-stdin" \
      VM_SSH_CHECK_STDIN="$s/stub-check-stdin" \
      VM_SSH_TRUE_SEEN="$s/stub-true-seen" \
      SSHPASS_LOG="$s/stub-sshpass" \
      SCP_LOG="$s/stub-scp" \
      STUB_DIR="$s/stub" \
      REPO_CHECKSCRIPT="$checkout/$CHECKSCRIPT" \
      "${envs[@]}" \
      /bin/bash "$s/scripts/vm-test-install.sh" "${args[@]}" 2>&1
  )" || rc=$?
}

# run_stripped <name> [args...]: run the scratch copy with sshpass STRIPPED
# from PATH (a minbin with only the path tools local-env.sh needs: dirname,
# pwd, grep); sets rc and out.
run_stripped() {
  local s
  s=$(scratch "$1")
  shift
  mkdir -p "$s/nobin"
  ln -sf /usr/bin/dirname "$s/nobin/dirname"
  ln -sf /usr/bin/pwd "$s/nobin/pwd"
  ln -sf /usr/bin/grep "$s/nobin/grep"
  rm -f "$s/event-log" "$s/stub-rootfs" "$s/stub-vmstart" "$s/stub-vmstop" \
    "$s/stub-setup" "$s/stub-vmssh" "$s/stub-vmssh-args" "$s/stub-hosts-stdin" \
    "$s/stub-check-stdin" "$s/stub-true-seen" "$s/stub-sshpass" "$s/stub-scp"
  rc=0
  out="$(
    env PATH="$s/nobin" \
      SUPERMOX_TEST_DIR="$s/test-data" \
      SUPERMOX_DEBS_DIR="$s/debs" \
      EVENT_LOG="$s/event-log" \
      ROOTFS_LOG="$s/stub-rootfs" \
      VMSTART_LOG="$s/stub-vmstart" \
      VMSTOP_LOG="$s/stub-vmstop" \
      SETUP_LOG="$s/stub-setup" \
      VM_SSH_LOG="$s/stub-vmssh" \
      VM_SSH_ARGS="$s/stub-vmssh-args" \
      VM_SSH_HOSTS_STDIN="$s/stub-hosts-stdin" \
      VM_SSH_CHECK_STDIN="$s/stub-check-stdin" \
      VM_SSH_TRUE_SEEN="$s/stub-true-seen" \
      SSHPASS_LOG="$s/stub-sshpass" \
      SCP_LOG="$s/stub-scp" \
      STUB_DIR="$s/stub" \
      REPO_CHECKSCRIPT="$checkout/$CHECKSCRIPT" \
      /bin/bash "$s/scripts/vm-test-install.sh" "$@" 2>&1
  )" || rc=$?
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

# check_out_x <line> <name>: the output holds this EXACT line.
check_out_x() {
  if ! printf '%s\n' "$out" | grep -qxF -- "$1"; then
    fail "$2: output does not hold EXACT line '$1' (output: $out)"
  fi
}

# line_of <file> <fixed string>: line number of the first match (empty if none).
line_of() {
  grep -n -F -m1 -- "$2" "$1" 2>/dev/null | cut -d: -f1
}

# no_stub_calls <name> <label>: the early gate must have reached NO helper.
no_stub_calls() {
  local s missing="" f
  s=$(scratch "$1")
  for f in event-log stub-rootfs stub-vmstart stub-vmstop stub-setup stub-vmssh \
    stub-vmssh-args stub-sshpass stub-scp; do
    if [ -e "$s/$f" ]; then
      missing="$missing $f"
    fi
  done
  if [ -n "$missing" ]; then
    fail "$2: stubs recorded calls despite the early gate:$missing (event log: $(cat "$s/event-log" 2>/dev/null))"
  fi
}

# The exact remote command strings the script sends through remote() (pinned
# verbatim; single-quoted: they hold double quotes but no single quotes).
IDX_ARG='export DEBIAN_FRONTEND=noninteractive; { command -v dpkg-scanpackages >/dev/null || { apt-get update -qq && apt-get install -y -qq --no-install-recommends dpkg-dev >/dev/null; }; } && cd /root/localrepo && dpkg-scanpackages . /dev/null > Packages 2> scan.log; printf "deb [trusted=yes] file:/root/localrepo ./\n" > /etc/apt/sources.list.d/supermox-local.list; printf "indexed %s packages\n" "$(grep -c "^Package:" Packages)"'
CURL_ARG='command -v curl >/dev/null 2>&1 || { export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get -qq -y install curl; }'
APT_ARG='export DEBIAN_FRONTEND=noninteractive; apt-get install -y --no-install-recommends supermox-ve'
SSHOPTS='-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10'

# ---------------------------------------------------------------------------
# (A) sshpass PATH-stripped -> EXACTLY "ERROR: sshpass is not installed" exit 1
# with ZERO stub calls; and (C) a run that never reaches vm-start records ZERO
# "Stopping test VM" lines (the trap's test_vm_running guard).
mk_skeleton a
run_stripped a
check_rc 1 "(A) missing sshpass exit code"
if printf '%s\n' "$out" | grep -qxF -- 'ERROR: sshpass is not installed' &&
  [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ]; then
  ok "(A) sshpass stripped prints EXACTLY 'ERROR: sshpass is not installed' (one line, exit 1)"
else
  fail "(A) sshpass-stripped output drifted: $out"
fi
no_stub_calls a "(A) sshpass stripped"
if printf '%s\n' "$out" | grep -qF -- 'Stopping test VM'; then
  fail "(C) a run that never reached vm-start printed a 'Stopping test VM' line: $out"
else
  ok "(C) no vm-start reached -> ZERO 'Stopping test VM' lines, ZERO vm-stop calls"
fi

# ---------------------------------------------------------------------------
# (B1) --bogus under the stub PATH -> EXACTLY "ERROR: unknown argument:
# --bogus" exit 2, zero stub calls.
mk_skeleton b
run_scratch b --bogus
check_rc 2 "(B1) --bogus exit code"
if printf '%s\n' "$out" | grep -qxF -- 'ERROR: unknown argument: --bogus' &&
  [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ]; then
  ok "(B1) --bogus prints EXACTLY 'ERROR: unknown argument: --bogus' (one line, exit 2)"
else
  fail "(B1) --bogus output drifted: $out"
fi
no_stub_calls b "(B1) --bogus"

# (B2) --bogus with sshpass stripped is STILL the argument error (measured
# live: the argument loop runs BEFORE the sshpass gate).
run_stripped b --bogus
check_rc 2 "(B2) --bogus + sshpass stripped: argument error first"
check_has "ERROR: unknown argument: --bogus" "(B2) --bogus with sshpass stripped keeps the ARGUMENT error"
check_not_has "ERROR: sshpass is not installed" "(B2) the gate never speaks before the argument loop exits"
no_stub_calls b "(B2) --bogus + sshpass stripped"

# ---------------------------------------------------------------------------
# (D) the full happy path: vm-ssh stub always exit 0. Pins the exports, the
# helper ORDER, the scp contract, the index command, both heredoc stdins and
# the cleanup, then the success line exit 0.
mk_skeleton d
s=$(scratch d)
run_scratch d
check_rc 0 "(D) happy-path exit code"
check_out_x "ALL CHECKS PASSED on the clean test VM." "(D) success line"
check_out_x "PASS: ssh reachable after 0s" "(D) wait PASS line (always-OK stub -> 0s)"
check_out_x "== building test rootfs in $s/test-data ==" "(D) rootfs banner carries the scratch TEST_DIR"
check_out_x "== starting test VM (ssh port 2224) ==" "(D) start banner carries the default ssh port 2224"
check_out_x "== configuring Proxmox repos on the test VM ==" "(D) proxmox-repos banner"
check_out_x "== apt-get install -y --no-install-recommends supermox-ve ==" "(D) install banner"
check_out_x "== checks ==" "(D) checks banner"
check_out_x "Stopping test VM (dir $s/test-data)" "(D) cleanup line 'Stopping test VM (dir <TEST_DIR>)'"
check_not_has "SOME CHECKS FAILED" "(D) the happy path prints no failure line"

# The full helper CALL ORDER + exact args in one shared event log, compared
# EXACTLY (build-rootfs BEFORE vm-start --background; --rebuild absent).
{
  printf 'build-rootfs\n'
  printf 'vm-start --background\n'
  printf 'vm-ssh true\n'
  printf 'vm-ssh mkdir -p /root/localrepo\n'
  printf 'scp -P 2224 %s %s/debs/supermox-tmpfiles_1.0.deb %s/debs/supermox-ve_1.0.deb root@127.0.0.1:/root/localrepo/\n' "$SSHOPTS" "$s" "$s"
  printf 'vm-ssh %s\n' "$IDX_ARG"
  printf 'vm-ssh %s\n' "$CURL_ARG"
  printf 'vm-setup-proxmox-repos\n'
  printf 'vm-ssh bash -s\n'
  printf 'vm-ssh %s\n' "$APT_ARG"
  printf 'scp -P 2224 %s %s/scripts/check-no-systemd.sh root@127.0.0.1:/root/check-no-systemd.sh\n' "$SSHOPTS" "$s"
  printf 'vm-ssh bash -s\n'
  printf 'vm-stop\n'
} >"$s/expected-events"
if diff -u "$s/expected-events" "$s/event-log" >"$s/event-diff" 2>&1; then
  ok "(D) EXACT helper order: build-rootfs (no --force) before vm-start --background, remote true, mkdir, scp debs (-P 2224 + ssh_opts + exact scratch sources -> /root/localrepo/), index (trusted=yes source line), curl provision, vm-setup-proxmox-repos, hosts bash -s, supermox-ve install, scp check-no-systemd.sh, CHECK bash -s, then vm-stop ONCE"
else
  fail "(D) event order/args drifted: $(cat "$s/event-diff")"
fi

# Exports pinned on EVERY stub call: SUPERMOX_VM_DIR=<scratch TEST_DIR> and
# SUPERMOX_VM_SSH_PORT=2224 (7 vm-ssh calls + all four helper stubs).
vl="$s/stub-vmssh"
if [ "$(wc -l <"$vl")" -eq 7 ] &&
  [ "$(grep -cF -- "call VMDIR=$s/test-data SSHPORT=2224" "$vl")" -eq 7 ]; then
  ok "(D) every vm-ssh call recorded SUPERMOX_VM_DIR=<scratch TEST_DIR> + SUPERMOX_VM_SSH_PORT=2224"
else
  fail "(D) vm-ssh env recording drifted: $(cat "$vl" 2>/dev/null)"
fi
if grep -qxF -- "VMDIR=$s/test-data SSHPORT=2224" "$s/stub-rootfs" &&
  grep -qxF -- "VMDIR=$s/test-data SSHPORT=2224" "$s/stub-vmstart" &&
  grep -qxF -- "VMDIR=$s/test-data SSHPORT=2224" "$s/stub-setup" &&
  grep -qxF -- "VMDIR=$s/test-data SSHPORT=2224" "$s/stub-vmstop"; then
  ok "(D) build-rootfs/vm-start/vm-setup/vm-stop stubs all saw both exports"
else
  fail "(D) helper stub env drifted: rootfs=$(cat "$s/stub-rootfs" 2>/dev/null) start=$(cat "$s/stub-vmstart" 2>/dev/null) setup=$(cat "$s/stub-setup" 2>/dev/null) stop=$(cat "$s/stub-vmstop" 2>/dev/null)"
fi
if grep -qxF -- 'build-rootfs' "$s/stub-rootfs" &&
  grep -qxF -- 'vm-start --background' "$s/stub-vmstart" &&
  ! grep -qF -- '--force' "$s/stub-rootfs"; then
  ok "(D) build-rootfs ran WITHOUT --force, vm-start EXACTLY --background"
else
  fail "(D) build-rootfs/vm-start args drifted: $(cat "$s/stub-rootfs" "$s/stub-vmstart" 2>/dev/null)"
fi
if [ "$(grep -cxF -- 'vm-stop' "$s/event-log")" -eq 1 ] &&
  [ "$(grep -c . "$s/stub-vmstop")" -eq 2 ]; then
  ok "(D) cleanup ran the vm-stop stub EXACTLY once"
else
  fail "(D) vm-stop stub calls != 1: $(cat "$s/event-log" "$s/stub-vmstop" 2>/dev/null)"
fi

# The sshpass wrapper itself: '-p supermox' recorded on both copies.
if [ "$(grep -cxF -- "sshpass -p supermox scp -P 2224 $SSHOPTS $s/debs/supermox-tmpfiles_1.0.deb $s/debs/supermox-ve_1.0.deb root@127.0.0.1:/root/localrepo/" "$s/stub-sshpass")" -eq 1 ] &&
  [ "$(grep -cxF -- "sshpass -p supermox scp -P 2224 $SSHOPTS $s/scripts/check-no-systemd.sh root@127.0.0.1:/root/check-no-systemd.sh" "$s/stub-sshpass")" -eq 1 ]; then
  ok "(D) sshpass stub recorded '-p supermox scp' + the full scp argv twice"
else
  fail "(D) sshpass wrapper args drifted: $(cat "$s/stub-sshpass" 2>/dev/null)"
fi

# The debs copy: every planted .deb present and found by the scp stub.
if [ -f "$s/stub/scp-debs-ok" ] &&
  grep -qxF -- "$s/debs/supermox-tmpfiles_1.0.deb ok" "$s/stub/scp-debs-ok" &&
  grep -qxF -- "$s/debs/supermox-ve_1.0.deb ok" "$s/stub/scp-debs-ok" &&
  [ "$(grep -c . "$s/stub/scp-debs-ok")" -eq 2 ]; then
  ok "(D) the scp carried the exact scratch DEBS_DIR glob sources -> /root/localrepo/"
else
  fail "(D) deb copy sources drifted: $(cat "$s/stub/scp-debs-ok" 2>/dev/null)"
fi

# The shipped check-no-systemd.sh reaches the VM byte-identically (stub cmp
# against the repo copy + the test's own cmp).
if [ "$(cat "$s/stub/scp-check-cmp" 2>/dev/null)" = "payload OK" ] &&
  cmp -s "$s/stub/scp-check-payload" "$CHECKSCRIPT" &&
  [ "$(cat "$s/stub/scp-check-src")" = "$s/scripts/check-no-systemd.sh" ]; then
  ok "(D) the scp carried the shipped check-no-systemd.sh byte-identically to root@127.0.0.1:/root/check-no-systemd.sh"
else
  fail "(D) check-no-systemd.sh payload drifted (src: $(cat "$s/stub/scp-check-src" 2>/dev/null) cmp: $(cat "$s/stub/scp-check-cmp" 2>/dev/null))"
fi

# The index/curl/install commands and the trusted=yes source line, verbatim.
grep -qxF -- "mkdir -p /root/localrepo" "$s/stub-vmssh-args" ||
  fail "(D) the mkdir command was not recorded verbatim"
grep -qxF -- "$IDX_ARG" "$s/stub-vmssh-args" ||
  fail "(D) the index command was not recorded verbatim"
grep -qxF -- "$CURL_ARG" "$s/stub-vmssh-args" ||
  fail "(D) the curl provision was not recorded verbatim"
grep -qxF -- "$APT_ARG" "$s/stub-vmssh-args" ||
  fail "(D) the supermox-ve install was not recorded verbatim"
if grep -qF -- 'printf "deb [trusted=yes] file:/root/localrepo ./\n" > /etc/apt/sources.list.d/supermox-local.list' "$s/stub-vmssh-args"; then
  ok "(D) the index command carries the EXACT printf \"deb [trusted=yes] file:/root/localrepo ./\" source line"
else
  fail "(D) trusted=yes source line not recorded: $(cat "$s/stub-vmssh-args")"
fi

# The hosts heredoc stdin: every contract line, byte-exact (diff), plus the
# grep -xF pins of the eth0 awk, /etc/hosts.new rewrite and getent lines.
cat >"$s/expected-hosts" <<'EXPECTED_HOSTS'
set -e
ip="$(ip -4 -o addr show eth0 | awk '{sub(/\/.*/, "", $4); print $4}')"
[ -n "$ip" ] || { echo "no IPv4 address on eth0" >&2; exit 1; }
touch /etc/hosts
hn="$(hostname)"
grep -v "[[:space:]]${hn}\$" /etc/hosts > /etc/hosts.new || true
printf '%s %s\n' "$ip" "$hn" >> /etc/hosts.new
mv /etc/hosts.new /etc/hosts
printf 'hosts:\n'; cat /etc/hosts
printf 'resolves: '; getent hosts "$hn" || true
EXPECTED_HOSTS
if diff -u "$s/expected-hosts" "$s/stub-hosts-stdin" >"$s/hosts-diff" 2>&1; then
  ok "(D) the hosts heredoc reached remote bash -s byte-exactly"
else
  fail "(D) hosts heredoc stdin drifted: $(cat "$s/hosts-diff")"
fi
grep -qxF -- 'ip="$(ip -4 -o addr show eth0 | awk '"'"'{sub(/\/.*/, "", $4); print $4}'"'"')"' "$s/stub-hosts-stdin" ||
  fail "(D) the eth0 awk line was not recorded"
grep -qxF -- 'grep -v "[[:space:]]${hn}\$" /etc/hosts > /etc/hosts.new || true' "$s/stub-hosts-stdin" ||
  fail "(D) the /etc/hosts.new rewrite was not recorded"
grep -qxF -- 'printf '"'"'resolves: '"'"'; getent hosts "$hn" || true' "$s/stub-hosts-stdin" ||
  fail "(D) the getent line was not recorded"

# The CHECK heredoc stdin: every contract line, byte-exact (diff) + grep -xF.
cat >"$s/expected-check" <<'EXPECTED_CHECK'
fail=0

init="$(readlink /proc/1/exe 2>/dev/null || true)"
case "$init" in
  */init) printf 'PASS: /proc/1/exe is sysvinit init (%s)\n' "$init" ;;
  *) printf 'FAIL: /proc/1/exe is not init (%s)\n' "$init"; fail=1 ;;
esac

if bash /root/check-no-systemd.sh --image /; then
  printf 'PASS: check-no-systemd.sh --image /\n'
else
  printf 'FAIL: check-no-systemd.sh --image /\n'; fail=1
fi

for svc in pve-cluster pvedaemon pveproxy pvestatd pvescheduler; do
  out="$(/etc/init.d/"$svc" status 2>&1)"; rc=$?
  if [ "$rc" -eq 0 ]; then
    printf 'PASS: %s status running\n' "$svc"
  else
    printf 'FAIL: %s status (rc=%s): %s\n' "$svc" "$rc" "$out"
    if [ -f "/var/log/$svc.log" ]; then
      printf '--- /var/log/%s.log (last 20) ---\n' "$svc"; tail -n 20 "/var/log/$svc.log"
    fi
    fail=1
  fi
done

if ss -ltn 2>/dev/null | grep -q ':8006'; then
  printf 'PASS: ss -ltn shows port 8006\n'
else
  printf 'FAIL: ss -ltn does not show port 8006\n'; fail=1
fi

ver="$(pvesh get /version --output-format json 2>&1)"; vrc=$?
if [ "$vrc" -eq 0 ] && [ -n "$ver" ]; then
  printf 'PASS: pvesh get /version: %s\n' "$ver"
else
  printf 'FAIL: pvesh get /version (rc=%s): %s\n' "$vrc" "$ver"; fail=1
fi

body="$(curl -sk https://127.0.0.1:8006/ 2>/dev/null)"
if printf '%s' "$body" | grep -qiE 'proxmox|<title'; then
  printf 'PASS: web UI on 8006 answers\n'
else
  printf 'FAIL: web UI on 8006 did not answer\n'; fail=1
fi

if [ "$fail" -ne 0 ]; then
  printf '--- /var/log/syslog (last 20) ---\n'
  tail -n 20 /var/log/syslog 2>/dev/null || true
fi
exit "$fail"
EXPECTED_CHECK
if diff -u "$s/expected-check" "$s/stub-check-stdin" >"$s/check-diff" 2>&1; then
  ok "(D) the CHECK heredoc reached remote bash -s byte-exactly (the human-readable contract)"
else
  fail "(D) CHECK heredoc stdin drifted: $(cat "$s/check-diff")"
fi
for want in \
  'init="$(readlink /proc/1/exe 2>/dev/null || true)"' \
  '  */init) printf '"'"'PASS: /proc/1/exe is sysvinit init (%s)\n'"'"' "$init" ;;' \
  'if bash /root/check-no-systemd.sh --image /; then' \
  'for svc in pve-cluster pvedaemon pveproxy pvestatd pvescheduler; do' \
  '  out="$(/etc/init.d/"$svc" status 2>&1)"; rc=$?' \
  'if ss -ltn 2>/dev/null | grep -q '"'"':8006'"'"'; then' \
  'ver="$(pvesh get /version --output-format json 2>&1)"; vrc=$?' \
  'body="$(curl -sk https://127.0.0.1:8006/ 2>/dev/null)"' \
  'if printf '"'"'%s'"'"' "$body" | grep -qiE '"'"'proxmox|<title'"'"'; then' \
  'if [ "$fail" -ne 0 ]; then' \
  '  tail -n 20 /var/log/syslog 2>/dev/null || true' \
  'exit "$fail"'; do
  grep -qxF -- "$want" "$s/stub-check-stdin" ||
    fail "(D) CHECK stdin missing EXACT line: $want"
done
n_init=$(line_of "$s/stub-check-stdin" 'init="$(readlink /proc/1/exe')
n_cns=$(line_of "$s/stub-check-stdin" 'if bash /root/check-no-systemd.sh --image /')
n_svc=$(line_of "$s/stub-check-stdin" 'for svc in pve-cluster pvedaemon pveproxy pvestatd pvescheduler; do')
n_ss=$(line_of "$s/stub-check-stdin" 'if ss -ltn 2>/dev/null | grep -q')
n_pvesh=$(line_of "$s/stub-check-stdin" 'ver="$(pvesh get /version')
n_curl=$(line_of "$s/stub-check-stdin" 'body="$(curl -sk https://127.0.0.1:8006/')
n_syslog=$(line_of "$s/stub-check-stdin" 'if [ "$fail" -ne 0 ]; then')
n_exit=$(line_of "$s/stub-check-stdin" 'exit "$fail"')
if [ -n "$n_init" ] && [ -n "$n_cns" ] && [ -n "$n_svc" ] && [ -n "$n_ss" ] &&
  [ -n "$n_pvesh" ] && [ -n "$n_curl" ] && [ -n "$n_syslog" ] && [ -n "$n_exit" ] &&
  [ "$n_init" -lt "$n_cns" ] && [ "$n_cns" -lt "$n_svc" ] && [ "$n_svc" -lt "$n_ss" ] &&
  [ "$n_ss" -lt "$n_pvesh" ] && [ "$n_pvesh" -lt "$n_curl" ] && [ "$n_curl" -lt "$n_syslog" ] &&
  [ "$n_syslog" -lt "$n_exit" ]; then
  ok "(D) CHECK order pinned: init exe, check-no-systemd --image /, services (5, in order), ss :8006, pvesh /version, curl 8006, syslog tail only when fail != 0, exit \"\$fail\""
else
  fail "(D) CHECK block order wrong in the recorded stdin"
fi

# ---------------------------------------------------------------------------
# (E1) SUPERMOX_TEST_SSH_PORT=2244 override: the exports AND the scp port
# follow the TEST port, and 2224 appears nowhere.
mk_skeleton port
s=$(scratch port)
run_scratch port "SUPERMOX_TEST_SSH_PORT=2244"
check_rc 0 "(E1) port override exit code"
check_out_x "== starting test VM (ssh port 2244) ==" "(E1) the start banner carries 2244"
check_out_x "ALL CHECKS PASSED on the clean test VM." "(E1) the override run still succeeds"
if [ "$(grep -cF -- "call VMDIR=$s/test-data SSHPORT=2244" "$s/stub-vmssh")" -eq 7 ] &&
  ! grep -qF -- '2224' "$s/stub-vmssh" &&
  grep -qxF -- "scp -P 2244 $SSHOPTS $s/debs/supermox-tmpfiles_1.0.deb $s/debs/supermox-ve_1.0.deb root@127.0.0.1:/root/localrepo/" "$s/stub-scp" &&
  ! grep -qF -- '2224' "$s/stub-scp"; then
  ok "(E1) SUPERMOX_TEST_SSH_PORT=2244: vm-ssh env SSHPORT=2244 on all 7 calls + scp -P 2244, 2224 never recorded"
else
  fail "(E1) port override not recorded: $(cat "$s/stub-vmssh" "$s/stub-scp" 2>/dev/null)"
fi

# (E2) --rebuild adds --force to build-rootfs (and is the ONLY extra).
mk_skeleton rebuild
s=$(scratch rebuild)
run_scratch rebuild --rebuild
check_rc 0 "(E2) --rebuild exit code"
check_out_x "ALL CHECKS PASSED on the clean test VM." "(E2) --rebuild run reaches the end"
if grep -qxF -- 'build-rootfs --force' "$s/stub-rootfs" &&
  [ "$(grep -c . "$s/stub-rootfs")" -eq 2 ] &&
  grep -qxF -- 'build-rootfs --force' "$s/event-log"; then
  ok "(E2) --rebuild adds EXACTLY --force to build-rootfs (before vm-start)"
else
  fail "(E2) --rebuild did not add --force: $(cat "$s/stub-rootfs" "$s/event-log" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (F) the wait loop, sometimes-OK stub: vm-ssh fails k=1 time then succeeds ->
# "PASS: ssh reachable after 5s" with EXACTLY two "remote true" calls (one
# measured 5 s sleep).
mk_skeleton wait1
s=$(scratch wait1)
t0=$SECONDS
run_scratch wait1 "VM_SSH_TRUE_FAILS=1"
elapsed=$((SECONDS - t0))
check_rc 0 "(F) sometimes-OK wait exit code"
check_out_x "PASS: ssh reachable after 5s" "(F) waited = 5 x 1 failed attempt"
check_not_has "PASS: ssh reachable after 0s" "(F) the first attempt really failed"
check_not_has "FAIL: ssh not reachable" "(F) a reachable VM never prints the exhaustion FAIL"
if [ "$(grep -cxF -- 'vm-ssh true' "$s/event-log")" -eq 2 ] &&
  [ "$(cat "$s/stub-true-seen")" -eq 2 ]; then
  ok "(F) EXACTLY two 'remote true' calls recorded"
else
  fail "(F) wait probe count drifted: $(cat "$s/event-log" 2>/dev/null)"
fi
if [ "$elapsed" -ge 4 ] && [ "$elapsed" -lt 20 ]; then
  ok "(F) the wait loop slept one real 5 s step (measured ${elapsed}s)"
else
  fail "(F) wait-loop sleep not measured 5 s: ${elapsed}s"
fi

# ---------------------------------------------------------------------------
# (G) exhaustion on a scratch COPY sed'd from -ge 180 to -ge 10 (rule 14: the
# real 180 s budget is never run offline): always-failing stub -> exactly two
# 5 s sleeps, the EXACT real FAIL line, exit 1 - and cleanup DID stop the VM.
mk_skeleton ex
s=$(scratch ex)
if [ "$(grep -cF -- '-ge 180' "$s/scripts/vm-test-install.sh")" -ne 1 ]; then
  fail "(G) the scratch copy does not hold exactly one '-ge 180' to sed"
fi
sed -i 's#-ge 180#-ge 10#' "$s/scripts/vm-test-install.sh"
if grep -qF -- '-ge 180' "$s/scripts/vm-test-install.sh" ||
  [ "$(grep -cF -- '-ge 10' "$s/scripts/vm-test-install.sh")" -ne 1 ]; then
  fail "(G) sed did not reduce exactly the wait-loop budget to -ge 10"
fi
bash -n "$s/scripts/vm-test-install.sh"
t0=$SECONDS
run_scratch ex "VM_SSH_TRUE_RC=1"
elapsed=$((SECONDS - t0))
check_rc 1 "(G) exhaustion exit code"
check_out_x "FAIL: ssh not reachable within 180s" "(G) exhaustion prints the EXACT real line (180s)"
check_not_has "PASS: ssh reachable" "(G) exhaustion prints no wait PASS"
check_not_has "ALL CHECKS PASSED" "(G) exhaustion reaches no checks"
if [ "$elapsed" -ge 10 ] && [ "$elapsed" -lt 30 ]; then
  ok "(G) exhaustion slept exactly two real 5 s steps (measured ${elapsed}s)"
else
  fail "(G) exhaustion sleeps not measured 2x5 s: ${elapsed}s"
fi
{
  printf 'build-rootfs\n'
  printf 'vm-start --background\n'
  printf 'vm-ssh true\n'
  printf 'vm-ssh true\n'
  printf 'vm-ssh true\n'
  printf 'vm-stop\n'
} >"$s/expected-events"
if diff -u "$s/expected-events" "$s/event-log" >"$s/event-diff" 2>&1; then
  ok "(G) exhaustion aborts after three probes: no mkdir/scp/index/check recorded, cleanup DID stop the VM (vm-stop recorded once)"
else
  fail "(G) exhaustion event stream drifted: $(cat "$s/event-diff")"
fi
check_out_x "Stopping test VM (dir $s/test-data)" "(G) exhaustion cleanup printed 'Stopping test VM (dir <TEST_DIR>)'"

# ---------------------------------------------------------------------------
# (H) check_rc propagation: the vm-ssh stub exits 1 on the CHECK call ->
# "SOME CHECKS FAILED (see above; reported, not fixed)." and exit "$check_rc"
# = 1 (one measured wall-bounded run: no waits, no sleeps).
mk_skeleton checkfail
s=$(scratch checkfail)
t0=$SECONDS
run_scratch checkfail "VM_SSH_CHECK_RC=1"
elapsed=$((SECONDS - t0))
check_rc 1 "(H) failing CHECK exit code (script exits \$check_rc)"
check_out_x "SOME CHECKS FAILED (see above; reported, not fixed)." "(H) failure line"
check_not_has "ALL CHECKS PASSED" "(H) a failing CHECK never prints the success line"
if [ "$(grep -cxF -- 'vm-ssh bash -s' "$s/event-log")" -eq 2 ] &&
  [ "$(grep -cxF -- 'vm-stop' "$s/event-log")" -eq 1 ]; then
  ok "(H) the CHECK call ran and cleanup still stopped the VM once"
else
  fail "(H) CHECK call / vm-stop count drifted: $(cat "$s/event-log" 2>/dev/null)"
fi
if [ "$elapsed" -lt 10 ]; then
  ok "(H) the failing-CHECK run is wall-bounded (no sleeps; measured ${elapsed}s)"
else
  fail "(H) failing-CHECK run slept unexpectedly: ${elapsed}s"
fi

# ---------------------------------------------------------------------------
# (C2) an abort AFTER the trap is installed but BEFORE vm-start: stub
# build-rootfs fails (ROOTFS_RC=1) -> set -e exits, the EXIT trap runs, and
# the test_vm_running guard keeps vm-stop and "Stopping test VM" at ZERO.
mk_skeleton noguard
s=$(scratch noguard)
run_scratch noguard "ROOTFS_RC=1"
check_rc 1 "(C2) build-rootfs abort exit code"
check_not_has "Stopping test VM" "(C2) the abort before vm-start prints no 'Stopping test VM' line"
if ! grep -qxF -- 'vm-stop' "$s/event-log" &&
  [ ! -f "$s/stub-vmstop" ]; then
  ok "(C2) the abort before vm-start records ZERO vm-stop calls (trap installed, guard holds)"
else
  fail "(C2) the guard let cleanup stop a never-started VM: $(cat "$s/event-log" 2>/dev/null)"
fi
if grep -qxF -- 'build-rootfs' "$s/event-log" &&
  [ "$(grep -cxF -- 'vm-start --background' "$s/event-log")" -eq 0 ]; then
  ok "(C2) abort happens after build-rootfs, before vm-start"
else
  fail "(C2) abort position drifted: $(cat "$s/event-log" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# Tamper (a) on a scratch COPY: drop the trap's test_vm_running -eq 1 guard.
# MEASURED FACT (kept honest): the sshpass gate exits BEFORE "trap cleanup
# EXIT" is installed (line 55), so the gate run itself never runs cleanup,
# guarded or not - what the guard really protects is any abort after the trap
# and before vm-start (the (C2) run above: ZERO vm-stop calls). With the
# guard dropped that same ROOTFS_RC=1 abort now WRONGLY stops the VM.
ta=$(scratch tamper_a)
mk_skeleton tamper_a
if [ "$(grep -cF -- 'if [ "$test_vm_running" -eq 1 ]; then' "$ta/scripts/vm-test-install.sh")" -ne 1 ]; then
  fail "(a) tamper cannot find exactly one test_vm_running -eq 1 guard"
fi
sed -i 's/if \[ "\$test_vm_running" -eq 1 \]; then/if true; then/' "$ta/scripts/vm-test-install.sh"
if grep -qF -- 'test_vm_running" -eq 1' "$ta/scripts/vm-test-install.sh" ||
  [ "$(grep -cF -- 'if true; then' "$ta/scripts/vm-test-install.sh")" -ne 1 ]; then
  fail "(a) tamper did not drop exactly the trap's test_vm_running guard"
fi
bash -n "$ta/scripts/vm-test-install.sh"
run_scratch tamper_a "ROOTFS_RC=1"
if [ "$rc" -eq 1 ] &&
  printf '%s\n' "$out" | grep -qF -- "Stopping test VM (dir $(scratch tamper_a)/test-data)" &&
  [ -f "$ta/stub-vmstop" ] &&
  grep -qxF -- 'vm-stop' "$ta/event-log"; then
  echo "TAMPER FLAGGED (a): without the trap's test_vm_running -eq 1 guard the ROOTFS_RC=1 abort (after the trap, before vm-start) wrongly calls the vm-stop stub and prints 'Stopping test VM'; the guard is non-vacuous"
else
  fail "(a) tamper NOT flagged: rc=$rc; output: $out"
fi
# And measured: the gate run on the SAME tampered copy still stops nothing -
# cleanup is not yet installed at the sshpass gate (trap comes later).
run_stripped tamper_a
if [ "$rc" -eq 1 ] &&
  ! printf '%s\n' "$out" | grep -qF -- 'Stopping test VM' &&
  ! grep -qxF -- 'vm-stop' "$ta/event-log" 2>/dev/null; then
  ok "(a) measured: on the tampered copy the sshpass-gate run still records ZERO vm-stop (the gate exits before 'trap cleanup EXIT' is installed)"
else
  fail "(a) unexpected gate-run behaviour on the tampered copy: rc=$rc; output: $out"
fi

# Tamper (b) on a scratch COPY: exit "$check_rc" -> exit 0 -> a failing CHECK
# stub prints SOME CHECKS FAILED but the copy exits 0.
tb=$(scratch tamper_b)
mk_skeleton tamper_b
if [ "$(grep -cF -- 'exit "$check_rc"' "$tb/scripts/vm-test-install.sh")" -ne 1 ]; then
  fail "(b) tamper cannot find exactly one exit \"\$check_rc\""
fi
sed -i 's/^exit "\$check_rc"$/exit 0/' "$tb/scripts/vm-test-install.sh"
if grep -qF -- 'exit "$check_rc"' "$tb/scripts/vm-test-install.sh" ||
  [ "$(grep -cxF -- 'exit 0' "$tb/scripts/vm-test-install.sh")" -ne 1 ]; then
  fail "(b) tamper did not replace exactly the final exit \"\$check_rc\""
fi
bash -n "$tb/scripts/vm-test-install.sh"
run_scratch tamper_b "VM_SSH_CHECK_RC=1"
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qF -- "SOME CHECKS FAILED (see above; reported, not fixed)."; then
  echo "TAMPER FLAGGED (b): with the final exit \"\$check_rc\" replaced by exit 0 a failing CHECK prints SOME CHECKS FAILED but the run exits 0"
else
  fail "(b) tamper NOT flagged: rc=$rc; output: $out"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi
ok "md5 $md5_after: $SCRIPT NOT edited"

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-test-install.sh contracts pinned ((A) sshpass stripped -> EXACT 'ERROR: sshpass is not installed' exit 1 with ZERO stub calls, (B) --bogus -> EXACT 'ERROR: unknown argument: --bogus' exit 2 zero stub calls, --bogus with sshpass stripped is STILL the argument error (loop before gate), (C) no vm-start reached -> ZERO 'Stopping test VM' lines, (C2) ROOTFS_RC=1 abort after the trap -> ZERO vm-stop calls and no 'Stopping test VM' line, (D) happy path: build-rootfs (no --force) BEFORE vm-start --background then wait probe, mkdir, scp debs (-P 2224 + three ssh_opts + ConnectTimeout=10 + exact scratch sources -> /root/localrepo/), index with the exact 'deb [trusted=yes] file:/root/localrepo ./' source line, curl provision, vm-setup-proxmox-repos, hosts bash -s, supermox-ve install, scp of the shipped check-no-systemd.sh byte-identically, CHECK bash -s -> 'ALL CHECKS PASSED on the clean test VM.' exit 0, every stub saw SUPERMOX_VM_DIR=<scratch TEST_DIR> + SUPERMOX_VM_SSH_PORT=2224 (SUPERMOX_TEST_SSH_PORT=2244 override -> 2244 everywhere), --rebuild adds EXACTLY --force, hosts + CHECK heredoc stdins byte-exact (init */init, check-no-systemd.sh --image /, services IN ORDER pve-cluster pvedaemon pveproxy pvestatd pvescheduler via /etc/init.d/<svc> status, ss -ltn :8006, pvesh get /version --output-format json, curl -sk https://127.0.0.1:8006/ | grep -qiE 'proxmox|<title', syslog tail -n 20 only when fail != 0, exit \"\$fail\"), cleanup printed 'Stopping test VM (dir <TEST_DIR>)' + vm-stop EXACTLY once, (F) wait loop fails k=1 -> 'PASS: ssh reachable after 5s' + exactly two probes + one measured 5 s sleep, (G) exhaustion on a sed'd (-ge 10) scratch COPY -> two measured 5 s sleeps + EXACT 'FAIL: ssh not reachable within 180s' exit 1 + cleanup DID stop the VM, (H) CHECK stub exit 1 -> 'SOME CHECKS FAILED (see above; reported, not fixed).' exit 1 bounded) + tamper (a) trap guard and (b) exit \"\$check_rc\" both flagged; script NOT edited (md5 re-checked); offline via scratch layout + the REAL scripts/local-env.sh + stub build-rootfs/vm-start/vm-ssh/vm-stop/vm-setup-proxmox-repos (args+env+stdin recorded) + PATH-stub sshpass/scp (check-no-systemd.sh source bytes verified vs the repo copy), SUPERMOX_TEST_DIR/SUPERMOX_DEBS_DIR exported to scratch values, trap-cleaned, no VM/KVM/sudo/network/tmp"
