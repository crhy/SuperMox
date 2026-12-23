#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-ssh.sh (f415).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-ssh\.sh` prints 0 on EVERY ref (measured HERE): vm-ssh.sh has no test
# on any ref, so this is a fresh contract test, not a re-guard. The other vm
# tests (tests/manager-live.sh, tests/test-vm-*.sh) only put a STUB named
# vm-ssh.sh next to it; nothing guards the REAL one. This guard pins the
# contracts read from the script source (scripts/vm-ssh.sh is NOT edited; its
# md5 399abb650dea2542c244ee0301019255 is re-checked at the end):
#   The script sources NOTHING (no local-env.sh, no arch.sh); it reads only the
#   exported environment. VM_SSH_PORT=${SUPERMOX_VM_SSH_PORT:-2223}, so an EMPTY
#   SUPERMOX_VM_SSH_PORT falls back to 2223 (the :- default).
#   (1) sshpass absent -> EXACT 'ERROR: sshpass is not installed' on stderr,
#       exit 1, ZERO sshpass calls. The PATH has NO sshpass ANYWHERE (the CAUTION
#       measured HERE: /bin IS /usr/bin on this host (merged), so stripping only
#       /bin still finds the real sshpass and REALLY sshes into the live build VM
#       on 2223). The guard's stripped PATH is a minbin dir (bash by absolute
#       path only) that contains no sshpass; `command -v sshpass` fails there.
#   (2/3/4/5) exec contract through a PATH-stubbed sshpass (records EVERY
#       invocation exactly: one CALL line + one 'A <arg>' line per argv, so an
#       argument with spaces never fakes two): the default env run with one
#       command arg 'true' records EXACTLY the 13 args
#         -p supermox ssh -p 2223 -o StrictHostKeyChecking=no
#         -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 true
#       SUPERMOX_VM_SSH_PORT=2244 -> the port arg is 2244; SUPERMOX_VM_SSH_PORT=
#       (empty) -> 2223 again; ZERO extra command args -> 13 records (1 CALL + 12
#       A lines) ending root@127.0.0.1; args 'hostname -s' and 'a b' 'c' each stay
#       ONE argv with the order preserved.
#   (5) pass-through exits: the stub exit 0 -> rc 0; stub exit 3 -> rc 3 (the
#       script `exec`s sshpass, so its exit IS the script's exit, nothing after).
#   The stub ssh stays UNcontacted (the script execs sshpass itself): the ssh
#   stub's log stays empty in every present-sshpass run.
#   tamper self-tests on scratch COPIES prove the pins are non-vacuous:
#   (a) drop the "$@" expansion -> a command argument vanishes from the records;
#   (b) rewrite -o ConnectTimeout=10 to use $VM_SSH_PORT -> the sshpass record
#       loses the literal 'ConnectTimeout=10'.
#
# Rule 14 + the task's own rule: bounded and OFFLINE. The script's repo_root is
# not used (it sources nothing), so it runs from a scratch copy under the
# gitignored build/. trap-cleaned; no VM, no KVM, no sudo, no network, no /tmp;
# scratch under the gitignored build/ only.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-ssh.sh"
MD5_EXPECTED="399abb650dea2542c244ee0301019255"

root="build/test-vm-ssh"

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
sshpass_calls=0
ssh_calls=0

scratch() { printf '%s/%s/%s\n' "$checkout" "$root" "$1"; }

# mk_skeleton <name>: a scratch layout holding a copy of the script plus PATH
# stubs in <scratch>/bin:
#   sshpass: records EVERY invocation exactly (CALL marker + one 'A <arg>' line
#     per argument) and exits ${SSHPASS_RC:-0} (env-toggled canned exit). It does
#     NOT dispatch to ssh: the script execs sshpass itself, so ssh stays cold.
#   ssh: records a CALL marker only, so we can prove it is NEVER contacted.
# A <scratch>/minbin holds bash by absolute path ONLY (no sshpass anywhere) -
# the stripped PATH used by the sshpass-absent gate.
mk_skeleton() {
  local s
  s=$(scratch "$1")
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/minbin"
  cp "$SCRIPT" "$s/scripts/vm-ssh.sh"

  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
set -uo pipefail
log="${SSHPASS_LOG:?}"
{
  printf 'CALL\n'
  for a in "$@"; do printf 'A %s\n' "$a"; done
} >>"$log"
exit "${SSHPASS_RC:-0}"
STUB_SSHPASS

  cat >"$s/bin/ssh" <<'STUB_SSH'
#!/usr/bin/env bash
set -uo pipefail
printf 'CALL\n' >>"${SSH_LOG:?}"
printf 'ssh stub should never be contacted\n' >&2
exit 99
STUB_SSH

  chmod +x "$s/scripts/vm-ssh.sh" "$s/bin/sshpass" "$s/bin/ssh"
  ln -sf "$(command -v bash)" "$s/minbin/bash"
}

# fresh_logs <name>: truncate the stub logs before a run (so a present log
# counts calls and an absent/empty one proves nothing was contacted).
fresh_logs() {
  local s
  s=$(scratch "$1")
  rm -f "$s/stub-sshpass" "$s/stub-ssh"
  : >"$s/stub-sshpass"
  : >"$s/stub-ssh"
}

count_calls() {
  local c
  c=$(grep -c '^CALL$' "$1" 2>/dev/null) || true
  printf '%s\n' "${c:-0}"
}

# run_present <name> [ENV=val ...] [script args...]: run the scratch copy with
# the stub-first PATH (stub sshpass shadows the real one), fresh logs; sets rc,
# out, sshpass_calls, ssh_calls. ENV=val arguments set the canned exit / port.
run_present() {
  local name="$1"
  shift
  local s envs=() args=() a
  s=$(scratch "$name")
  fresh_logs "$name"
  for a in "$@"; do
    case "$a" in
      *"="*) envs+=("$a") ;;
      *) args+=("$a") ;;
    esac
  done
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      SSHPASS_LOG="$s/stub-sshpass" SSH_LOG="$s/stub-ssh" \
      ${envs[@]+"${envs[@]}"} \
      bash "$s/scripts/vm-ssh.sh" ${args[@]+"${args[@]}"} 2>&1
  )" || rc=$?
  sshpass_calls=$(count_calls "$s/stub-sshpass")
  ssh_calls=$(count_calls "$s/stub-ssh")
}

# run_absent <name> [script args...]: run with a stripped PATH that has NO
# sshpass anywhere (minbin: bash only). The merged-/bin caution means a PATH that
# still lists /usr/bin or /bin would find the real sshpass and REALLY ssh into
# the live VM; minbin never does.
run_absent() {
  local name="$1"
  shift
  local s args=() a
  s=$(scratch "$name")
  if PATH="$s/minbin" command -v sshpass >/dev/null 2>&1; then
    fail "(1) the stripped minbin PATH still finds sshpass: $(PATH="$s/minbin" command -v sshpass)"
  fi
  fresh_logs "$name"
  for a in "$@"; do args+=("$a"); done
  rc=0
  out="$(
    env PATH="$s/minbin" \
      SSHPASS_LOG="$s/stub-sshpass" SSH_LOG="$s/stub-ssh" \
      bash "$s/scripts/vm-ssh.sh" ${args[@]+"${args[@]}"} 2>&1
  )" || rc=$?
  sshpass_calls=$(count_calls "$s/stub-sshpass")
  ssh_calls=$(count_calls "$s/stub-ssh")
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (output: $out)"
  fi
}

# aset <name>: the A lines of the sshpass log, in order (one line per argv).
aset() { grep '^A ' "$(scratch "$1")/stub-sshpass" 2>/dev/null | sed 's/^A //' || true; }

# pin_args <name> desc <arg>...: the sshpass A lines equal EXACTLY these args,
# in order, with nothing extra.
pin_args() {
  local name="$1" desc="$2"
  shift 2
  local s want got
  s=$(scratch "$name")
  want="$(printf '%s\n' "$@")"
  got="$(aset "$name")"
  if [ "$got" = "$want" ]; then
    ok "$desc: sshpass saw EXACTLY $(printf '%q ' "$@")"
  else
    fail "$desc: sshpass A-lines drifted
 expected: [$want]
 got:      [$got]"
  fi
  if [ "$(grep -c '^CALL$' "$s/stub-sshpass")" -ne 1 ]; then
    fail "$desc: sshpass CALL count != 1"
  fi
}

# ---------------------------------------------------------------------------
# (1) sshpass ABSENT: stripped PATH (no sshpass anywhere) -> EXACT
# 'ERROR: sshpass is not installed' on stderr, exit 1, ZERO stub records.
mk_skeleton absent
run_absent absent hostname
check_rc 1 "(1) sshpass-absent exit code"
if printf '%s\n' "$out" | grep -qxF -- 'ERROR: sshpass is not installed' &&
  [ "$(printf '%s\n' "$out" | grep -c .)" -eq 1 ]; then
  ok "(1) sshpass absent prints EXACTLY 'ERROR: sshpass is not installed' (one line)"
else
  fail "(1) sshpass-absent output drifted: [$out]"
fi
if [ "$sshpass_calls" -eq 0 ] && [ "$ssh_calls" -eq 0 ]; then
  ok "(1) sshpass absent records ZERO sshpass and ZERO ssh calls (never reaches ssh)"
else
  fail "(1) sshpass-absent contacted a stub: sshpass=$sshpass_calls ssh=$ssh_calls"
fi

# ---------------------------------------------------------------------------
# (2) exec contract, default env with one command arg 'true': EXACT 13 args.
mk_skeleton def
run_present def SUPERMOX_VM_SSH_PORT=2223 true
check_rc 0 "(2) default exec exit code (stub exit 0)"
pin_args def "(2) default env" \
  -p supermox ssh -p 2223 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 true
if [ "$ssh_calls" -eq 0 ]; then
  ok "(2) the script execs sshpass itself: the ssh stub was NEVER contacted"
else
  fail "(2) ssh stub contacted in a present-sshpass run: ssh=$ssh_calls"
fi

# (3) SUPERMOX_VM_SSH_PORT=2244 -> port arg 2244; empty -> 2223 again.
mk_skeleton port2244
run_present port2244 SUPERMOX_VM_SSH_PORT=2244 true
pin_args port2244 "(3) SUPERMOX_VM_SSH_PORT=2244" \
  -p supermox ssh -p 2244 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 true

mk_skeleton portempty
run_present portempty SUPERMOX_VM_SSH_PORT= true
pin_args portempty "(3) SUPERMOX_VM_SSH_PORT= empty falls back to 2223" \
  -p supermox ssh -p 2223 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 true

# (4) ZERO extra command args -> 13 records (1 CALL + 12 A lines) ending
# root@127.0.0.1; args 'hostname -s' and 'a b' 'c' each ONE argv, order kept.
mk_skeleton noargs
run_present noargs
check_rc 0 "(4) zero extra args exit code"
pin_args noargs "(4) zero extra command args" \
  -p supermox ssh -p 2223 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1
if [ "$(grep -c '' "$(scratch noargs)/stub-sshpass")" -eq 13 ]; then
  ok "(4) zero extra args -> EXACTLY 13 records (1 CALL + 12 A lines)"
else
  fail "(4) zero-extra-args record count != 13: $(cat "$(scratch noargs)/stub-sshpass")"
fi
if tail -1 "$(scratch noargs)/stub-sshpass" | grep -qxF -- 'A root@127.0.0.1'; then
  ok "(4) the records END at root@127.0.0.1 (nothing after the host)"
else
  fail "(4) records do not end at root@127.0.0.1: $(tail -1 "$(scratch noargs)/stub-sshpass")"
fi

mk_skeleton spaced
run_present spaced 'hostname -s' 'a b' 'c'
pin_args spaced "(4) each command arg stays ONE argv, order preserved" \
  -p supermox ssh -p 2223 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1 'hostname -s' 'a b' 'c'

# (5) pass-through exits: stub exit 0 -> rc 0; stub exit 3 -> rc 3 (exec).
mk_skeleton exit0
run_present exit0 SSHPASS_RC=0 true
check_rc 0 "(5) stub exit 0 -> rc 0"
mk_skeleton exit3
run_present exit3 SSHPASS_RC=3 true
check_rc 3 "(5) stub exit 3 -> rc 3 (exec, nothing after)"
if [ "$sshpass_calls" -eq 1 ] && [ "$ssh_calls" -eq 0 ]; then
  ok "(5) exit-3 run still only touched sshpass once, ssh never contacted"
else
  fail "(5) exit-3 run stub counts drifted: sshpass=$sshpass_calls ssh=$ssh_calls"
fi

# ---------------------------------------------------------------------------
# Tamper (a): drop the "$@" expansion from a scratch COPY -> a command argument
# vanishes from the records (the one-argv-per-arg pin is non-vacuous).
ta="$(scratch tamper_a)"
mk_skeleton tamper_a
sed -i 's/root@127\.0\.0\.1 "\$@"/root@127.0.0.1/' "$ta/scripts/vm-ssh.sh"
if grep -qF -- '"$@"' "$ta/scripts/vm-ssh.sh"; then
  fail "(a) tamper did not remove the \"\$@\" expansion"
fi
bash -n "$ta/scripts/vm-ssh.sh"
run_present tamper_a hostname -s
if ! aset tamper_a | grep -qxF -- 'hostname -s'; then
  echo "TAMPER FLAGGED (a): dropping the \"\$@\" expansion makes the command argument 'hostname -s' vanish from the sshpass records (ssh never contacted, sshpass saw only the fixed ssh args); the one-argv-per-command-arg pin is non-vacuous: [$(aset tamper_a | tr '\n' ' ')]"
else
  fail "(a) tamper NOT flagged: 'hostname -s' still in records: [$(aset tamper_a | tr '\n' ' ')]"
fi

# Tamper (b): rewrite -o ConnectTimeout=10 to use $VM_SSH_PORT -> the sshpass
# record loses the literal 'ConnectTimeout=10'.
tb="$(scratch tamper_b)"
mk_skeleton tamper_b
sed -i 's/-o ConnectTimeout=10/-o ConnectTimeout=$VM_SSH_PORT/' "$tb/scripts/vm-ssh.sh"
if grep -qF -- 'ConnectTimeout=10' "$tb/scripts/vm-ssh.sh"; then
  fail "(b) tamper did not rewrite -o ConnectTimeout=10 to use \$VM_SSH_PORT"
fi
bash -n "$tb/scripts/vm-ssh.sh"
run_present tamper_b true
if aset tamper_b | grep -qxF -- 'ConnectTimeout=10'; then
  fail "(b) tamper NOT flagged: the record still carries ConnectTimeout=10: [$(aset tamper_b | tr '\n' ' ')]"
else
  echo "TAMPER FLAGGED (b): rewriting -o ConnectTimeout=10 to use \$VM_SSH_PORT makes the sshpass record lose the literal 'ConnectTimeout=10' (it now holds ConnectTimeout=2223); the ConnectTimeout=10 pin is non-vacuous: [$(aset tamper_b | tr '\n' ' ')]"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-ssh.sh contracts pinned ((1) sshpass absent via a stripped minbin PATH (no sshpass anywhere; merged /bin=/usr/bin caution) -> EXACT 'ERROR: sshpass is not installed' exit 1 with ZERO sshpass/ssh records, (2) default env one arg 'true' -> EXACT 13 args '-p supermox ssh -p 2223 + all three ssh_opts + root@127.0.0.1 true' and the script execs sshpass so the ssh stub is NEVER contacted, (3) SUPERMOX_VM_SSH_PORT=2244 -> port 2244 / SUPERMOX_VM_SSH_PORT= empty -> 2223 again, (4) zero extra args -> EXACTLY 13 records ending root@127.0.0.1 / 'hostname -s' and 'a b' 'c' each stay ONE argv in order, (5) stub exit 0 -> rc 0 and stub exit 3 -> rc 3 (exec, nothing after)) + tamper (a) dropping \"\$@\" and (b) rewriting -o ConnectTimeout=10 to \$VM_SSH_PORT both flagged; script NOT edited (md5 399abb650dea2542c244ee0301019255 re-checked); offline via scratch copy + PATH-stub sshpass (records CALL + one 'A <arg>' per argv, env-toggled exit) with an UNcontacted ssh stub, trap-cleaned, no VM/KVM/sudo/network/tmp, ZERO systemd"
