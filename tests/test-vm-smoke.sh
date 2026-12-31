#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-smoke.sh (f407).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-smoke` prints 0 on EVERY ref: this script has no test on any ref, so
# this is a fresh contract test, not a re-guard. It pins the contracts read
# from the script source (scripts/vm-smoke.sh is NOT edited; its md5
# 8732a12c436d603f49a8a36246c9a173 is re-checked at the end):
#   (A) missing sshpass -> "ERROR: sshpass is not installed" exit 1 BEFORE the
#       wait loop (zero ssh calls recorded);
#   (B) the wait loop (lines 22-30): budget -ge 180 + sleep 5 pinned on the
#       real script; a sed -ge 1 scratch copy with a never-reachable VM prints
#       EXACTLY "FAIL: ssh not reachable within 180s" exit 1 before any probe
#       command is recorded (one measured 5 s sleep);
#   (C) the PID-1 probe (lines 34-42): accepted exe /sbin/init AND /usr/sbin/
#       init (merged-/usr comment pinned on the real script) each with a
#       sysvinit-core dpkg line -> "PASS: PID 1 is sysvinit-core (<exe>)";
#   (D) the scp+run block (lines 44-56): the scp carries the SHIPPED
#       scripts/check-no-systemd.sh byte-identically to
#       root@127.0.0.1:/root/check-no-systemd.sh, then the remote command is
#       EXACTLY bash '/root/check-no-systemd.sh' --image / ->
#       "PASS: check-no-systemd.sh --image /";
#   (E) the kvm block (lines 58-63): remote test -e /dev/kvm ->
#       "PASS: /dev/kvm present (nested KVM)", then the fail aggregate: all
#       good -> banner "All VM smoke checks passed." exit 0; the recorded ssh
#       options are EXACTLY -o StrictHostKeyChecking=no -o
#       UserKnownHostsFile=/dev/null -o ConnectTimeout=10 with port 2223
#       default and SUPERMOX_VM_SSH_PORT=2224 honored (ssh -p / scp -P);
#       commands run in contract order (wait, exe, dpkg, scp, check, kvm).
#   (F) flip ONE canned answer at a time -> the matching FAIL line + exit 1:
#       exe=/lib/systemd/systemd or a dpkg line without sysvinit-core ->
#       "FAIL: PID 1 not sysvinit-core (exe=<exe> dpkg=<line>)"; the scp fails
#       -> "FAIL: could not copy check-no-systemd.sh to VM" (no check
#       invocation); the check run fails -> "FAIL: check-no-systemd.sh --image
#       /"; the kvm probe fails -> "FAIL: /dev/kvm missing (no nested KVM)";
#       one double-fail case keeps exit 1 with BOTH FAIL lines.
#
# Rule 14: bounded and OFFLINE: the script talks to the VM DIRECTLY through
# sshpass/ssh/scp (no scripts/vm-ssh.sh here, unlike f403-f406), so it runs
# from a scratch repo layout under the gitignored build/ with PATH stubs for
# sshpass, ssh and scp placed FIRST: they RECORD every invocation and answer
# canned text chosen by env toggles (ssh: true -> reachable/never; readlink ->
# controllable exe path; dpkg -S -> controllable line; the check run -> 0/1;
# test -e /dev/kvm -> 0/1; scp -> 0/1 recording the source bytes). A
# coreutils-only PATH without the sshpass stub toggles the early gate.
# trap-cleaned; no VM, no KVM, no sudo, no network, no /tmp.
#
# Rule 5/10: sysvinit only - the guard only replays the probes the script
# already runs; it never installs or names systemd for anything.
#
# Tamper self-tests prove non-vacuity and are reported; both run on scratch
# COPIES (scripts/vm-smoke.sh is never edited, md5 re-checked):
# (a) dropping the fail=1 in the kvm else makes a missing /dev/kvm print its
#     FAIL line but still exit 0 with the success banner;
# (b) dropping the --image / argument lets the check run PASS while the
#     recorded remote command no longer carries --image /.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-smoke.sh"
CHECKSCRIPT="scripts/check-no-systemd.sh"
MD5_EXPECTED="00065620ca7eabae5d56c8b520b8523f"

root="build/test-vm-smoke"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED"
  exit 1
fi
if [ ! -f "$CHECKSCRIPT" ]; then
  echo "FAIL: the shipped $CHECKSCRIPT is not on HEAD (the scp payload has no source)"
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

# mk_skeleton <name>: a scratch repo layout holding a copy of the script and a
# copy of the shipped check-no-systemd.sh (so repo_root resolves to the
# scratch dir and the scp has a local source), plus PATH stubs in <scratch>/
# bin/ for sshpass, ssh and scp: sshpass dispatches to the stub ssh/scp, and
# those RECORD every invocation in $STUB_LOG and answer canned results chosen
# by env toggles.
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin"
  cp "$SCRIPT" "$s/scripts/vm-smoke.sh"
  cp "$CHECKSCRIPT" "$s/scripts/check-no-systemd.sh"

  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
set -euo pipefail
# vm-smoke always calls sshpass -p supermox <ssh|scp> ...; record the wrapper
# and dispatch to the stub ssh/scp on PATH.
i=1
while [ "$i" -le "$#" ]; do
  eval "a=\${$i}"
  case "$a" in
    ssh|scp)
      shift "$i"
      exec "$a" "$@"
      ;;
  esac
  i=$((i + 1))
done
printf 'stub sshpass: no ssh/scp in argv\n' >&2
exit 127
STUB_SSHPASS

  cat >"$s/bin/ssh" <<'STUB_SSH'
#!/usr/bin/env bash
set -euo pipefail
# Records the full invocation; the remote command is the last argument.
{
  printf 'ssh'
  for a in "$@"; do printf ' %s' "$a"; done
  printf '\n'
} >>"$STUB_LOG"
cmd="${@: -1}"
case "$cmd" in
  true)
    # wait-loop reachability: reachable by default, never reachable if
    # STUB_TRUE_RC is set non-zero.
    exit "${STUB_TRUE_RC:-0}"
    ;;
  "readlink -f /proc/1/exe")
    printf '%s\n' "${STUB_INIT_PATH:-/sbin/init}"
    exit 0
    ;;
  "dpkg -S "*)
    printf '%s\n' "${STUB_DPKG_LINE:-sysvinit-core: /sbin/init}"
    exit 0
    ;;
  "bash '/root/check-no-systemd.sh' --image /")
    exit "${STUB_CHECK_RC:-0}"
    ;;
  "test -e /dev/kvm")
    exit "${STUB_KVM_RC:-0}"
    ;;
  *)
    exit 0
    ;;
esac
STUB_SSH

  cat >"$s/bin/scp" <<'STUB_SCP'
#!/usr/bin/env bash
set -euo pipefail
# Records the invocation and the bytes of the local source (the shipped
# check-no-systemd.sh); the target is the last argument.
{
  printf 'scp'
  for a in "$@"; do printf ' %s' "$a"; done
  printf '\n'
} >>"$STUB_LOG"
args=("$@")
src="${args[-2]}"
dst="${args[-1]}"
printf '%s\n' "$src" >"$STUB_DIR/scp-src"
printf '%s\n' "$dst" >"$STUB_DIR/scp-dst"
if [ -f "$src" ]; then
  cp -- "$src" "$STUB_DIR/scp-payload"
fi
exit "${STUB_SCP_RC:-0}"
STUB_SCP

  chmod +x "$s/bin/sshpass" "$s/bin/ssh" "$s/bin/scp"
}

# run_case <name> [ENV=val ...]: run the scratch copy with the stub-first
# PATH; sets rc and out.
run_case() {
  local s="$checkout/$root/$1"
  shift
  rm -rf "$s/stub"
  mkdir -p "$s/stub"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      STUB_DIR="$s/stub" \
      STUB_LOG="$s/stub/remote.log" \
      "$@" \
      bash "$s/scripts/vm-smoke.sh" 2>&1
  )" || rc=$?
}

# line_of <file> <fixed string>: line number of the first match (empty if none).
line_of() {
  grep -n -F -m1 -- "$2" "$1" 2>/dev/null | cut -d: -f1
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

# ---------------------------------------------------------------------------
# (A) missing sshpass -> ERROR exit 1 BEFORE the wait loop, zero ssh calls.
mk_skeleton a
mkdir -p "$checkout/$root/a/nobin"
ln -sf /usr/bin/dirname "$checkout/$root/a/nobin/dirname"
ln -sf /usr/bin/pwd "$checkout/$root/a/nobin/pwd"
rc=0
out="$(
  env PATH="$checkout/$root/a/nobin" \
    STUB_DIR="$checkout/$root/a/stub" \
    STUB_LOG="$checkout/$root/a/stub/remote.log" \
    /bin/bash "$checkout/$root/a/scripts/vm-smoke.sh" 2>&1
)" || rc=$?
check_rc 1 "(A) missing sshpass exit code"
check_has "ERROR: sshpass is not installed" "(A) missing sshpass reported"
if [ ! -e "$checkout/$root/a/stub/remote.log" ]; then
  ok "(A) missing sshpass exits before the wait loop (zero ssh calls recorded)"
else
  fail "(A) missing sshpass still reached the VM stub: $(cat "$checkout/$root/a/stub/remote.log")"
fi

# ---------------------------------------------------------------------------
# (B1) the budget is 180, the sleep step is 5 and the merged-/usr comment is
# in the real (unedited) script.
if grep -qF -- '-ge 180' "$SCRIPT" && grep -qF -- 'FAIL: ssh not reachable within 180s' "$SCRIPT"; then
  ok "(B1) real script budgets the ssh wait at 180s"
else
  fail "(B1) real script does not budget the ssh wait at 180s"
fi
if grep -qF -- 'sleep 5' "$SCRIPT"; then
  ok "(B1) real script sleeps 5s between ssh attempts"
else
  fail "(B1) real script does not sleep a 5s step between ssh attempts"
fi
if grep -qF -- '/sbin is a symlink to /usr/sbin on merged-/usr systems, so PID 1 may show as /usr/sbin/init.' "$SCRIPT"; then
  ok "(B1) real script carries the merged-/usr PID-1 comment"
else
  fail "(B1) real script lost the merged-/usr PID-1 comment"
fi

# (B2) never-reachable VM, budget reduced to -ge 1 for a deterministic
# (one-sleep) run: exact FAIL + exit 1 BEFORE any probe command is recorded.
mk_skeleton b
sed -i 's#-ge 180#-ge 1#' "$checkout/$root/b/scripts/vm-smoke.sh"
if grep -qF -- '-ge 180' "$checkout/$root/b/scripts/vm-smoke.sh" ||
  [ "$(grep -cF -- '-ge 1' "$checkout/$root/b/scripts/vm-smoke.sh")" -ne 1 ]; then
  fail "(B2) tamper did not reduce exactly the wait-loop budget to -ge 1"
fi
bash -n "$checkout/$root/b/scripts/vm-smoke.sh"
t0=$SECONDS
run_case b "STUB_TRUE_RC=1"
sleep_s=$((SECONDS - t0))
check_rc 1 "(B2) never-reachable exit code"
check_has "FAIL: ssh not reachable within 180s" "(B2) wait-loop FAIL line"
check_not_has "PASS: PID 1 is sysvinit-core" "(B2) never-reachable prints no PID-1 PASS"
check_not_has "All VM smoke checks passed." "(B2) never-reachable prints no success banner"
logb="$checkout/$root/b/stub/remote.log"
if [ -f "$logb" ] &&
  [ "$(grep -c '^ssh -p 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 true$' "$logb")" -ge 1 ] &&
  ! grep -qE '^(ssh .*(readlink|dpkg|check-no-systemd|/dev/kvm)|scp )' "$logb"; then
  ok "(B2) never-reachable aborts before any probe (stub log holds only wait attempts)"
else
  fail "(B2) never-reachable reached a probe: $(cat "$logb" 2>/dev/null)"
fi
if [ "$sleep_s" -ge 4 ]; then
  ok "(B2) the wait loop slept a real 5s step (measured ${sleep_s}s before giving up)"
else
  fail "(B2) the wait loop did not sleep a 5s step (measured ${sleep_s}s)"
fi

# ---------------------------------------------------------------------------
# (C) the full PASS path, exe=/sbin/init: PID PASS + scp byte-cmp + exact
# remote invocation + check PASS + kvm PASS + banner + exit 0, with the exact
# ssh option triple, port 2223 and the contract order pinned.
mk_skeleton c
run_case c
check_rc 0 "(C) all-good exit code"
check_has "PASS: PID 1 is sysvinit-core (/sbin/init)" "(C) PID-1 PASS line"
check_has "PASS: check-no-systemd.sh --image /" "(C) check PASS line"
check_has "PASS: /dev/kvm present (nested KVM)" "(C) kvm PASS line"
check_has "All VM smoke checks passed." "(C) success banner"
check_not_has "FAIL:" "(C) all-good prints no FAIL"

stubc="$checkout/$root/c/stub"
if cmp -s "$stubc/scp-payload" "$CHECKSCRIPT"; then
  ok "(C) the scp carried the shipped check-no-systemd.sh byte-identically"
else
  fail "(C) scp payload drifted from $CHECKSCRIPT"
fi
if [ "$(cat "$stubc/scp-dst")" = "root@127.0.0.1:/root/check-no-systemd.sh" ]; then
  ok "(C) scp target is root@127.0.0.1:/root/check-no-systemd.sh"
else
  fail "(C) scp target drifted: $(cat "$stubc/scp-dst" 2>/dev/null)"
fi
logc="$stubc/remote.log"
if grep -qF -- " -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1" "$logc"; then
  ok "(C) remote() records the exact ssh option triple + root@127.0.0.1"
else
  fail "(C) ssh option triple not recorded verbatim: $(cat "$logc")"
fi
if grep -qF -- 'ssh -p 2223 ' "$logc" && grep -qF -- 'scp -P 2223 ' "$logc"; then
  ok "(C) port defaults to 2223 (ssh -p, scp -P)"
else
  fail "(C) default port 2223 not recorded: $(cat "$logc")"
fi
if grep -qF -- "bash '/root/check-no-systemd.sh' --image /" "$logc"; then
  ok "(C) remote check invocation recorded EXACTLY bash '/root/check-no-systemd.sh' --image /"
else
  fail "(C) remote check invocation not recorded exactly: $(cat "$logc")"
fi
n_true=$(line_of "$logc" "root@127.0.0.1 true")
n_exe=$(line_of "$logc" "readlink -f /proc/1/exe")
n_dpkg=$(line_of "$logc" "dpkg -S /sbin/init")
n_scp=$(line_of "$logc" "scp -P 2223")
n_check=$(line_of "$logc" "bash '/root/check-no-systemd.sh' --image /")
n_kvm=$(line_of "$logc" "test -e /dev/kvm")
if [ -n "$n_true" ] && [ "$n_true" -eq 1 ] &&
  [ -n "$n_exe" ] && [ -n "$n_dpkg" ] && [ -n "$n_scp" ] &&
  [ -n "$n_check" ] && [ -n "$n_kvm" ] &&
  [ "$n_true" -lt "$n_exe" ] && [ "$n_exe" -lt "$n_dpkg" ] &&
  [ "$n_dpkg" -lt "$n_scp" ] && [ "$n_scp" -lt "$n_check" ] &&
  [ "$n_check" -lt "$n_kvm" ]; then
  ok "(C) commands run in contract order (wait, exe, dpkg, scp, check, kvm)"
else
  fail "(C) command order wrong: $logc"
fi

# ---------------------------------------------------------------------------
# (D) the merged-/usr variant: exe=/usr/sbin/init also PASSes.
mk_skeleton d
run_case d "STUB_INIT_PATH=/usr/sbin/init" "STUB_DPKG_LINE=sysvinit-core: /usr/sbin/init"
check_rc 0 "(D) merged-/usr exe exit code"
check_has "PASS: PID 1 is sysvinit-core (/usr/sbin/init)" "(D) /usr/sbin/init PID-1 PASS line"
check_has "All VM smoke checks passed." "(D) merged-/usr run reaches the banner"

# ---------------------------------------------------------------------------
# (E) SUPERMOX_VM_SSH_PORT=2224 override recorded by the stubs.
mk_skeleton e
run_case e "SUPERMOX_VM_SSH_PORT=2224"
check_rc 0 "(E) port override exit code"
loge="$checkout/$root/e/stub/remote.log"
if grep -qF -- 'ssh -p 2224 ' "$loge" && grep -qF -- 'scp -P 2224 ' "$loge" &&
  ! grep -qE '(ssh -p|scp -P) 2223' "$loge"; then
  ok "(E) SUPERMOX_VM_SSH_PORT=2224 recorded on every ssh -p / scp -P"
else
  fail "(E) port override not recorded: $(cat "$loge" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (F1) exe=/lib/systemd/systemd -> PID-1 FAIL + exit 1.
mk_skeleton f1
run_case f1 "STUB_INIT_PATH=/lib/systemd/systemd"
check_rc 1 "(F1) systemd exe exit code"
check_has "FAIL: PID 1 not sysvinit-core (exe=/lib/systemd/systemd dpkg=sysvinit-core: /sbin/init)" "(F1) PID-1 FAIL line"
check_not_has "PASS: PID 1 is sysvinit-core" "(F1) no PID-1 PASS line"
check_has "PASS: check-no-systemd.sh --image /" "(F1) check PASS survives"
check_has "PASS: /dev/kvm present (nested KVM)" "(F1) kvm PASS survives"
check_not_has "All VM smoke checks passed." "(F1) aggregate FAIL prints no banner"

# (F2) dpkg line without sysvinit-core -> PID-1 FAIL + exit 1.
mk_skeleton f2
run_case f2 "STUB_DPKG_LINE=systemd: /sbin/init"
check_rc 1 "(F2) dpkg line without sysvinit-core exit code"
check_has "FAIL: PID 1 not sysvinit-core (exe=/sbin/init dpkg=systemd: /sbin/init)" "(F2) PID-1 FAIL line"
check_not_has "PASS: PID 1 is sysvinit-core" "(F2) no PID-1 PASS line"
check_has "PASS: /dev/kvm present (nested KVM)" "(F2) kvm PASS survives"

# (F3) the scp fails -> copy FAIL + exit 1, the check never invoked.
mk_skeleton f3
run_case f3 "STUB_SCP_RC=1"
check_rc 1 "(F3) failing scp exit code"
check_has "FAIL: could not copy check-no-systemd.sh to VM" "(F3) copy FAIL line"
check_not_has "check-no-systemd.sh --image /" "(F3) failing scp skips the remote check invocation"
check_has "PASS: PID 1 is sysvinit-core (/sbin/init)" "(F3) PID-1 PASS survives"
check_has "PASS: /dev/kvm present (nested KVM)" "(F3) kvm PASS survives"

# (F4) the check run fails -> check FAIL + exit 1.
mk_skeleton f4
run_case f4 "STUB_CHECK_RC=1"
check_rc 1 "(F4) failing check run exit code"
check_has "FAIL: check-no-systemd.sh --image /" "(F4) check FAIL line"
check_not_has "PASS: check-no-systemd.sh --image /" "(F4) no check PASS line"
check_has "PASS: PID 1 is sysvinit-core (/sbin/init)" "(F4) PID-1 PASS survives"
check_has "PASS: /dev/kvm present (nested KVM)" "(F4) kvm PASS survives"

# (F5) the kvm probe fails -> kvm FAIL + exit 1.
mk_skeleton f5
run_case f5 "STUB_KVM_RC=1"
check_rc 1 "(F5) failing kvm probe exit code"
check_has "FAIL: /dev/kvm missing (no nested KVM)" "(F5) kvm FAIL line"
check_not_has "PASS: /dev/kvm present (nested KVM)" "(F5) no kvm PASS line"
check_has "PASS: PID 1 is sysvinit-core (/sbin/init)" "(F5) PID-1 PASS survives"
check_has "PASS: check-no-systemd.sh --image /" "(F5) check PASS survives"

# (F6) double-fail: exe systemd AND missing /dev/kvm -> BOTH FAIL lines, exit 1.
mk_skeleton f6
run_case f6 "STUB_INIT_PATH=/lib/systemd/systemd" "STUB_KVM_RC=1"
check_rc 1 "(F6) double-fail exit code"
check_has "FAIL: PID 1 not sysvinit-core (exe=/lib/systemd/systemd dpkg=sysvinit-core: /sbin/init)" "(F6) PID-1 FAIL line present"
check_has "FAIL: /dev/kvm missing (no nested KVM)" "(F6) kvm FAIL line present"
check_not_has "All VM smoke checks passed." "(F6) double-fail prints no banner"

# ---------------------------------------------------------------------------
# (G) emulated-arch guest: SUPERMOX_ARCH=arm64 on an amd64 host with a missing
# /dev/kvm -> NOTE (not FAIL), exit 0, banner. The kvm requirement only binds
# when the guest arch equals the host arch.
mk_skeleton g
run_case g "SUPERMOX_ARCH=arm64" "STUB_KVM_RC=1"
check_rc 0 "(G) emulated-arch missing-kvm exit code"
check_has "NOTE: /dev/kvm absent on arm64 guest under amd64 host emulation (TCG, expected)" "(G) emulated-arch NOTE line"
check_not_has "FAIL: /dev/kvm missing (no nested KVM)" "(G) emulated-arch prints no kvm FAIL"
check_has "All VM smoke checks passed." "(G) emulated-arch reaches the banner"

# ---------------------------------------------------------------------------
# Tamper (a): drop the fail=1 in the kvm else -> a missing /dev/kvm prints
# its FAIL line but exits 0 with the banner.
ta="$checkout/$root/tamper_a"
mk_skeleton tamper_a
sed -i "/printf 'FAIL: \/dev\/kvm missing (no nested KVM)/{n;s/^  fail=1$/  true/}" "$ta/scripts/vm-smoke.sh"
if grep -A1 -F -- "FAIL: /dev/kvm missing" "$ta/scripts/vm-smoke.sh" | grep -qF -- "fail=1" ||
  [ "$(grep -cF -- 'fail=1' "$ta/scripts/vm-smoke.sh")" -ne 3 ]; then
  fail "(a) tamper did not drop exactly the kvm else's fail=1"
fi
bash -n "$ta/scripts/vm-smoke.sh"
run_case tamper_a "STUB_KVM_RC=1"
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qF -- "FAIL: /dev/kvm missing (no nested KVM)" &&
  printf '%s\n' "$out" | grep -qF -- "All VM smoke checks passed."; then
  echo "TAMPER FLAGGED (a): without the kvm else's fail=1 a missing /dev/kvm prints its FAIL line but the run exits 0 with the success banner"
else
  fail "(a) tamper NOT flagged: rc=$rc; output: $out"
fi

# Tamper (b): drop the --image / argument -> the check still PASSes while the
# recorded remote command no longer carries it.
tb="$checkout/$root/tamper_b"
mk_skeleton tamper_b
sed -i "s#bash '\\\$dst' --image /#bash '\\\$dst'#" "$tb/scripts/vm-smoke.sh"
if grep -qF -- "bash '\$dst' --image /" "$tb/scripts/vm-smoke.sh" ||
  [ "$(grep -cF -- '--image /' "$tb/scripts/vm-smoke.sh")" -ne 2 ]; then
  fail "(b) tamper did not drop exactly the --image / argument from the remote invocation"
fi
bash -n "$tb/scripts/vm-smoke.sh"
run_case tamper_b
logtb="$tb/stub/remote.log"
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qF -- "PASS: check-no-systemd.sh --image /" &&
  ! grep -qF -- '--image /' "$logtb"; then
  echo "TAMPER FLAGGED (b): without the --image / argument the check PASS line still prints while the recorded remote command no longer carries --image /"
else
  fail "(b) tamper NOT flagged: rc=$rc; output: $out"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-smoke.sh contracts pinned (A missing-sshpass ERROR exit before the wait with zero ssh calls, B wait budget 180 + sleep 5 + never-reachable FAIL exit 1 before any probe, C PID-1 PASS /sbin/init + shipped check-no-systemd.sh scp byte-cmp + exact bash '/root/check-no-systemd.sh' --image / invocation + check/kvm PASS + banner + exact ssh option triple + port 2223 + contract order, D merged-/usr /usr/sbin/init PASS, E SUPERMOX_VM_SSH_PORT=2224 override recorded, F one-flip-at-a-time FAIL + exit 1 (systemd exe, dpkg without sysvinit-core, failing scp, failing check, failing kvm) + double-fail still exit 1) + tamper (a)/(b) flagged; offline via scratch layout + PATH-stub sshpass/ssh/scp recording every invocation with canned answers, trap-cleaned, no VM/KVM/sudo/network/tmp"
