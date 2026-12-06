#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/lan-pair-check.sh (f414).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-lan-pair-check\.sh` prints 0 on EVERY ref (measured HERE): the script has
# no test on any ref, so this is a fresh contract test, not a re-guard. The only
# existing coverage, tests/test-vm-lan-pair.sh lines 216-229, only GREPS the
# script's TEXT (SUPERMOX_LAN_* vars, the defaults, 'ip -br a', ping.*IP_B /
# ping.*IP_A) and never runs it - this guard EXECUTES a scratch copy. The script
# is NOT edited; md5 617a1646a3a72cb3fb735483bd00399a re-checked at the end.
# Pinned contracts:
#   (A) sshpass stripped from PATH -> EXACTLY "ERROR: sshpass is not installed"
#       exit 1, ZERO stub records; the gate runs before the pair-state check.
#   (B) pair dir removed -> EXACT "ERROR: no pair state in <scratch>/lan-pair;
#       run scripts/vm-lan-pair.sh start first." exit 1, ZERO stub records.
#   (C) lan line EXACTLY the measured defaults (mcast=230.0.0.1:12345
#       net=192.168.77.0/24 A 192.168.77.10 B 192.168.77.11); default ports
#       2231/2232 seen in the per-port ssh records; env overrides
#       (SSH_A=2241 SSH_B=2242 IP_A=192.168.77.20 IP_B=192.168.77.21
#       MCAST=230.0.0.9:23456) appear in the lan line and the ssh calls.
#   (D) the subnet gate is the REAL membership test (python3 ipaddress):
#       IP_A=192.168.99.10 -> EXACT "ERROR: 192.168.99.10 is outside the LAN net
#       192.168.77.0/24" exit 1, ZERO ssh records; under a /28 LAN_NET override
#       the in-subnet 192.168.77.15 is ACCEPTED while 192.168.77.16 - which
#       MATCHES the "192.168.77.*" prefix but is outside the /28 - is REJECTED:
#       ipaddress membership, not a string prefix.
#   (E) interfaces headers " -- smx-a (ssh port 2231, eth1 192.168.77.10)" /
#       "-- smx-b (ssh port 2232, eth1 192.168.77.11)"; the interfaces command
#       carries the hostname printf, ip -br a and the eth1 link/ether grep; A's
#       port failing ssh -> EXACT "ERROR: smx-a (port 2231) is not reachable
#       over ssh" exit 1 and B's port is never contacted.
#   (F) BOTH directions are mandatory and the recorded reach command carries
#       BOTH remote branches - "ping -n -c 4 -W 2 -t 15 <peer>" AND the python3
#       fallback (create_connection to port 22, "tcp/22"); SUPERMOX_LAN_PING_
#       COUNT=6 PING_TIMEOUT=30 are visible in the ping branch; A -> B exit 0 +
#       B -> A exit 1 -> "A -> B: OK" + "B -> A: FAILED" + EXACT "LAN pair NOT
#       OK: see the FAILED lines above." exit 1.
#   (G) names: canned "192.168.77.10 smx-a" present but "192.168.77.11 smx-b"
#       absent -> EXACT "smx-b: FAILED (192.168.77.11 smx-b is not in that
#       node's /etc/hosts)" exit 1; the present name is printed by the second
#       grep; everything OK -> EXACT "LAN pair OK: smx-a (192.168.77.10) and
#       smx-b (192.168.77.11) ping each other over eth1." exit 0 with EXACTLY
#       8 ssh / 8 sshpass records (interfaces x2, reach x2, names grep x4).
#   tamper self-tests on scratch COPIES prove the pins are non-vacuous:
#   (a) drop the names-failure branch's rc=1 -> the FAILED name line prints but
#       the copy exits 0 WITH THE OK BANNER;
#   (b) replace the python3 ipaddress check with the legacy
#       'case "$ip" in "${LAN_NET%%/*}".*' pattern (the script's own comment: it
#       matched only the network address .0 and rejected every node) -> the
#       IN-net 192.168.77.10 is now wrongly REJECTED, exit 1.
#
# Rule 14 + the task's rule: bounded and OFFLINE. The script sources
# $(dirname $0)/local-env.sh, so it is copied to build/test-lan-pair-check/<name>/
# scripts/ WITH THE REAL scripts/local-env.sh beside it; SUPERMOX_TEST_DIR is
# exported to the scratch and <scratch>/test-data/lan-pair is the planted pair
# state dir. PATH stubs: sshpass (records EVERY invocation exactly and
# dispatches to the stub ssh) and ssh (records CALL/PORT/args "-p <port> ...
# root@127.0.0.1 <cmd>"; per-port env-toggled canned stdout/exit). The
# ping-vs-python3 decision runs on the REMOTE side, so the guard pins the
# recorded command STRING, both branches present. trap-cleaned; no /tmp, sudo,
# VM, KVM, network; scratch under the gitignored build/ only.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/lan-pair-check.sh"
MD5_EXPECTED="617a1646a3a72cb3fb735483bd00399a"

root="build/test-lan-pair-check"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi
if ! command -v sshpass >/dev/null 2>&1; then
  echo "FAIL: sshpass is not installed on this machine; the (A) PATH-strip pin is meaningless without it"
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo "FAIL: python3 is not installed on this machine; the subnet gate cannot run"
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

# scratch <name>: the absolute scratch dir of a skeleton.
scratch() { printf '%s/%s/%s\n' "$checkout" "$root" "$1"; }

# mk_skeleton <name>: a scratch repo layout holding a copy of the script with
# the REAL scripts/local-env.sh beside it, the planted pair state dir
# <scratch>/test-data/lan-pair, and PATH stubs in <scratch>/bin:
#   sshpass: records EVERY invocation (CALL marker + one 'A <arg>' line per
#     argument, so the reach command's embedded newlines never fake a call) and
#     dispatches to the stub ssh.
#   ssh: records CALL + PORT=<-p value> + one 'A <arg>' line per argument
#     (root@127.0.0.1 and the command string are kept in the record); then
#     per-port env-toggled canned answers keyed by the ssh port:
#       interfaces call  -> stdout $SMX_IF_OUT_<port>, exit $SMX_IF_RC_<port>
#       reach call       -> stdout $SMX_REACH_OUT_<port>, exit $SMX_REACH_RC_<port>
#       names grep -qF   -> exit 0 iff the canned $SMX_HOSTS_<port> holds the line
#       names grep -F    -> print the matching canned lines
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/test-data/lan-pair"
  cp "$SCRIPT" "$s/scripts/lan-pair-check.sh"
  cp scripts/local-env.sh "$s/scripts/local-env.sh"

  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
set -uo pipefail
log="${SSHPASS_LOG:?}"
{
  printf 'CALL\n'
  for a in "$@"; do printf 'A %s\n' "$a"; done
} >>"$log"
i=1
while [ "$i" -le "$#" ]; do
  eval "a=\${$i}"
  case "$a" in
    ssh)
      shift "$i"
      exec ssh "$@"
      ;;
  esac
  i=$((i + 1))
done
printf 'stub sshpass: no ssh in argv\n' >&2
exit 127
STUB_SSHPASS

  cat >"$s/bin/ssh" <<'STUB_SSH'
#!/usr/bin/env bash
set -uo pipefail
log="${SSH_LOG:?}"
{
  printf 'CALL\n'
  for a in "$@"; do printf 'A %s\n' "$a"; done
} >>"$log"
port=""
cmd=""
pnext=0
seen_host=0
for a in "$@"; do
  if [ "$seen_host" -eq 1 ]; then cmd="$a"; seen_host=0; continue; fi
  if [ "$a" = "root@127.0.0.1" ]; then seen_host=1; continue; fi
  if [ "$a" = "-p" ]; then pnext=1; continue; fi
  if [ "$pnext" -eq 1 ]; then port="$a"; pnext=0; fi
done
printf 'PORT=%s\n' "$port" >>"$log"
v="SMX_IF_RC_$port"; ifrc="${!v:-0}"
v="SMX_IF_OUT_$port"; ifout="${!v:-}"
v="SMX_REACH_RC_$port"; reachrc="${!v:-0}"
v="SMX_REACH_OUT_$port"; reachout="${!v:-}"
v="SMX_HOSTS_$port"; hosts="${!v:-}"
qmarker="grep -qF '"
fmarker="grep -F '"
q="'"
case "$cmd" in
  *'command -v ping'*) # reach: ping when the node has it, else python3 tcp/22
    if [ -n "$reachout" ]; then printf '%s\n' "$reachout"; fi
    exit "$reachrc"
    ;;
  *"$qmarker"*) # names check 1: is "<ip> <hn>" in the canned /etc/hosts?
    needle="${cmd#*"$qmarker"}"
    needle="${needle%%$q*}"
    if printf '%s\n' "$hosts" | grep -qF -- "$needle"; then
      exit 0
    fi
    exit 1
    ;;
  *"$fmarker"*) # names check 2: print the canned hosts line
    needle="${cmd#*"$fmarker"}"
    needle="${needle%%$q*}"
    printf '%s\n' "$hosts" | grep -F -- "$needle"
    ;;
  *) # interfaces: hostname printf + ip -br a + eth1 link/ether grep
    if [ -n "$ifout" ]; then printf '%s\n' "$ifout"; fi
    exit "$ifrc"
    ;;
esac
STUB_SSH

  chmod +x "$s/bin/sshpass" "$s/bin/ssh"
}

# run_scratch <name> [ENV=val ...]: run the scratch copy with the stub-first
# PATH and SUPERMOX_TEST_DIR exported to the scratch value; sets rc and out
# (stdout+stderr). The canned per-port answers are the default scenario (all
# OK, names present); ENV=val arguments override them per skeleton. Stub logs
# are REMOVED before the run: a stub only creates its file when called, so
# "absent" means "never called".
run_scratch() {
  local s envs=() a
  s=$(scratch "$1")
  shift
  for a in "$@"; do
    case "$a" in
      [A-Za-z_]*=*) envs+=("$a") ;;
      *) echo "FAIL: run_scratch takes only ENV=val arguments, got: $a"; exit 1 ;;
    esac
  done
  rm -f "$s/stub-sshpass" "$s/stub-ssh"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      SUPERMOX_TEST_DIR="$s/test-data" \
      SSHPASS_LOG="$s/stub-sshpass" \
      SSH_LOG="$s/stub-ssh" \
      SMX_IF_OUT_2231='hostname: smx-a' \
      SMX_IF_OUT_2232='hostname: smx-b' \
      SMX_REACH_OUT_2231='REACH-A-OK' \
      SMX_REACH_OUT_2232='REACH-B-OK' \
      SMX_HOSTS_2231='192.168.77.10 smx-a' \
      SMX_HOSTS_2232='192.168.77.11 smx-b' \
      "${envs[@]}" \
      /bin/bash "$s/scripts/lan-pair-check.sh" 2>&1
  )" || rc=$?
}

# run_stripped <name>: run the scratch copy with sshpass STRIPPED from PATH (a
# minbin with only the path tools local-env.sh needs: dirname, pwd, grep); sets
# rc and out.
run_stripped() {
  local s
  s=$(scratch "$1")
  mkdir -p "$s/nobin"
  ln -sf /usr/bin/dirname "$s/nobin/dirname"
  ln -sf /usr/bin/pwd "$s/nobin/pwd"
  ln -sf /usr/bin/grep "$s/nobin/grep"
  rm -f "$s/stub-sshpass" "$s/stub-ssh"
  rc=0
  out="$(
    env PATH="$s/nobin" \
      SUPERMOX_TEST_DIR="$s/test-data" \
      SSHPASS_LOG="$s/stub-sshpass" \
      SSH_LOG="$s/stub-ssh" \
      /bin/bash "$s/scripts/lan-pair-check.sh" 2>&1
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

# check_out_x <line> <label>: the output holds this EXACT line.
check_out_x() {
  if ! printf '%s\n' "$out" | grep -qxF -- "$1"; then
    fail "$2: output does not hold EXACT line '$1' (output: $out)"
  fi
}

# no_stub_calls <name> <label>: neither stub recorded ANYTHING.
no_stub_calls() {
  local s missing="" f
  s=$(scratch "$1")
  for f in stub-sshpass stub-ssh; do
    if [ -e "$s/$f" ]; then
      missing="$missing $f"
    fi
  done
  if [ -n "$missing" ]; then
    fail "$2: early gate reached stubs:$missing"
  fi
}

# ssh_calls <name> / sshpass_calls <name>: ssh stub CALL markers recorded.
ssh_calls() {
  local c
  c=$(grep -c '^CALL$' "$(scratch "$1")/stub-ssh" 2>/dev/null) || true
  printf '%s\n' "${c:-0}"
}
sshpass_calls() {
  local c
  c=$(grep -c '^CALL$' "$(scratch "$1")/stub-sshpass" 2>/dev/null) || true
  printf '%s\n' "${c:-0}"
}

# ssh_lines <name> <file> <fixed line>: count of EXACT record lines in the stub log.
ssh_lines() {
  local c
  c=$(grep -cxF -- "$3" "$(scratch "$1")/$2" 2>/dev/null) || true
  printf '%s\n' "${c:-0}"
}

# ssh_has <name> <file> <substring>: the stub log holds this substring.
ssh_has() {
  grep -qF -- "$3" "$(scratch "$1")/$2" 2>/dev/null
}

# ---------------------------------------------------------------------------
# (A) sshpass stripped from PATH -> EXACTLY "ERROR: sshpass is not installed"
# exit 1 with ZERO stub records; the gate runs BEFORE the pair-state check (the
# pair dir IS planted here, yet the sshpass error wins).
mk_skeleton stripped
run_stripped stripped
check_rc 1 "(A) sshpass-stripped exit code"
check_out_x "ERROR: sshpass is not installed" "(A) EXACT sshpass error line"
check_not_has "no pair state in" "(A) the sshpass gate runs before the pair-state check"
no_stub_calls stripped "(A) sshpass-stripped run"
ok "(A) sshpass stripped -> EXACT 'ERROR: sshpass is not installed' exit 1, ZERO stub records, before the pair-state check"

# ---------------------------------------------------------------------------
# (B) pair dir removed -> EXACT no-pair-state line naming <scratch>/lan-pair
# exit 1, ZERO stub records.
mk_skeleton nopair
rmdir "$(scratch nopair)/test-data/lan-pair"
run_scratch nopair
check_rc 1 "(B) no-pair-state exit code"
check_out_x "ERROR: no pair state in $(scratch nopair)/test-data/lan-pair; run scripts/vm-lan-pair.sh start first." "(B) EXACT no-pair-state line naming the scratch lan-pair dir"
check_not_has "== lan ==" "(B) no-pair-state never prints the lan line"
no_stub_calls nopair "(B) no-pair-state run"
ok "(B) pair dir removed -> EXACT no-pair-state line naming $(scratch nopair)/test-data/lan-pair exit 1, ZERO stub records"

# ---------------------------------------------------------------------------
# (C) defaults: lan line EXACTLY the measured defaults; EVERY ssh call wrapped
# by sshpass -p supermox ssh -p <port> + the three ssh_opts; ports 2231/2232;
# EXACTLY 8 ssh + 8 sshpass records.
mk_skeleton defaults
run_scratch defaults
check_rc 0 "(C) defaults exit code"
check_out_x "== lan ==" "(C) lan section header"
check_out_x "shared user-LAN: mcast=230.0.0.1:12345 net=192.168.77.0/24 (A 192.168.77.10, B 192.168.77.11)" "(C) lan line EXACTLY the measured defaults"
check_out_x "LAN pair OK: smx-a (192.168.77.10) and smx-b (192.168.77.11) ping each other over eth1." "(C) EXACT OK banner on the defaults"
if [ "$(ssh_calls defaults)" -eq 8 ] && [ "$(sshpass_calls defaults)" -eq 8 ] &&
  [ "$(ssh_lines defaults stub-ssh 'A 2231')" -eq 4 ] &&
  [ "$(ssh_lines defaults stub-ssh 'A 2232')" -eq 4 ] &&
  [ "$(ssh_lines defaults stub-ssh 'A root@127.0.0.1')" -eq 8 ] &&
  [ "$(ssh_lines defaults stub-sshpass 'A -p')" -eq 16 ] &&
  [ "$(ssh_lines defaults stub-sshpass 'A supermox')" -eq 8 ] &&
  [ "$(ssh_lines defaults stub-sshpass 'A ssh')" -eq 8 ] &&
  [ "$(ssh_lines defaults stub-sshpass 'A StrictHostKeyChecking=no')" -eq 8 ] &&
  [ "$(ssh_lines defaults stub-sshpass 'A UserKnownHostsFile=/dev/null')" -eq 8 ] &&
  [ "$(ssh_lines defaults stub-sshpass 'A ConnectTimeout=10')" -eq 8 ]; then
  ok "(C) EXACTLY 8 ssh + 8 sshpass records (interfaces x2, reach x2, names grep x4): every ssh wrapped by 'sshpass -p supermox ssh -p <port> + all three ssh_opts + root@127.0.0.1', ports 2231/2232 4x each"
else
  fail "(C) records drifted: ssh calls $(ssh_calls defaults), sshpass calls $(sshpass_calls defaults); stub-ssh: $(cat "$(scratch defaults)/stub-ssh" 2>/dev/null)"
fi

# (C2) env overrides appear in the lan line, the interfaces headers and the
# per-port ssh calls.
mk_skeleton envover
run_scratch envover \
  SUPERMOX_LAN_SSH_A=2241 SUPERMOX_LAN_SSH_B=2242 \
  SUPERMOX_LAN_IP_A=192.168.77.20 SUPERMOX_LAN_IP_B=192.168.77.21 \
  SUPERMOX_LAN_MCAST=230.0.0.9:23456 \
  SMX_IF_OUT_2241='hostname: smx-a' SMX_IF_OUT_2242='hostname: smx-b' \
  SMX_REACH_OUT_2241='REACH-A-OK' SMX_REACH_OUT_2242='REACH-B-OK' \
  SMX_HOSTS_2241='192.168.77.20 smx-a' SMX_HOSTS_2242='192.168.77.21 smx-b'
check_rc 0 "(C2) env overrides exit code"
check_out_x "shared user-LAN: mcast=230.0.0.9:23456 net=192.168.77.0/24 (A 192.168.77.20, B 192.168.77.21)" "(C2) overrides appear in the lan line"
check_out_x "-- smx-a (ssh port 2241, eth1 192.168.77.20)" "(C2) overridden A port/IP in the interfaces header"
check_out_x "-- smx-b (ssh port 2242, eth1 192.168.77.21)" "(C2) overridden B port/IP in the interfaces header"
check_out_x "LAN pair OK: smx-a (192.168.77.20) and smx-b (192.168.77.21) ping each other over eth1." "(C2) OK banner uses the overridden IPs"
if [ "$(ssh_lines envover stub-ssh 'A 2241')" -eq 4 ] &&
  [ "$(ssh_lines envover stub-ssh 'A 2242')" -eq 4 ] &&
  [ "$(ssh_lines envover stub-ssh 'A 2231')" -eq 0 ] &&
  [ "$(ssh_lines envover stub-ssh 'A 2232')" -eq 0 ] &&
  ssh_has envover stub-ssh "grep -qF '192.168.77.20 smx-a' /etc/hosts" &&
  ssh_has envover stub-ssh "grep -qF '192.168.77.21 smx-b' /etc/hosts"; then
  ok "(C2) the ssh calls use the overridden ports 2241/2242 (4x each) and the overridden names needles"
else
  fail "(C2) overridden records drifted: stub-ssh: $(cat "$(scratch envover)/stub-ssh" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (D) subnet gate: IP_A=192.168.99.10 -> EXACT ERROR exit 1 with ZERO ssh records.
mk_skeleton subnet_out
run_scratch subnet_out SUPERMOX_LAN_IP_A=192.168.99.10
check_rc 1 "(D) out-of-net exit code"
check_out_x "ERROR: 192.168.99.10 is outside the LAN net 192.168.77.0/24" "(D) EXACT out-of-net ERROR line"
check_has "shared user-LAN: mcast=230.0.0.1:12345 net=192.168.77.0/24 (A 192.168.99.10, B 192.168.77.11)" "(D) the lan line still printed the override"
check_not_has "== interfaces ==" "(D) out-of-net never reaches interfaces"
if [ "$(ssh_calls subnet_out)" -eq 0 ]; then
  ok "(D) out-of-net ERROR exit 1 with ZERO ssh records"
else
  fail "(D) out-of-net recorded ssh calls: $(cat "$(scratch subnet_out)/stub-ssh" 2>/dev/null)"
fi

# (D2) a /28 LAN_NET override: the in-subnet 192.168.77.15 is ACCEPTED...
mk_skeleton subnet28_ok
run_scratch subnet28_ok SUPERMOX_LAN_NET=192.168.77.0/28 SUPERMOX_LAN_IP_B=192.168.77.15 \
  SMX_HOSTS_2232='192.168.77.15 smx-b'
check_rc 0 "(D2a) /28 in-subnet exit code"
check_not_has "is outside the LAN net" "(D2a) python3 ipaddress accepts the /28 member 192.168.77.15"
check_out_x "LAN pair OK: smx-a (192.168.77.10) and smx-b (192.168.77.15) ping each other over eth1." "(D2a) accepted /28 member reaches the OK banner"

# (D2b) while 192.168.77.16 MATCHES the "192.168.77.*" prefix but is outside
# the /28 -> REJECTED. This is the python3 ipaddress membership test, not a
# string prefix.
mk_skeleton subnet28_out
run_scratch subnet28_out SUPERMOX_LAN_NET=192.168.77.0/28 SUPERMOX_LAN_IP_B=192.168.77.16
check_rc 1 "(D2b) /28 out-of-subnet exit code"
check_out_x "ERROR: 192.168.77.16 is outside the LAN net 192.168.77.0/28" "(D2b) prefix-matching but /28-outside IP REJECTED"
if [ "$(ssh_calls subnet28_out)" -eq 0 ]; then
  ok "(D2b) the subnet gate is real membership (ipaddress), not a string prefix: 192.168.77.16 rejected, ZERO ssh records"
else
  fail "(D2b) /28-out run recorded ssh calls: $(cat "$(scratch subnet28_out)/stub-ssh" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (E) interfaces: A's port failing ssh -> EXACT not-reachable ERROR exit 1;
# B's port is never contacted; the command string carries the three parts.
mk_skeleton iface
run_scratch iface SMX_IF_RC_2231=1
check_rc 1 "(E) A-interfaces-fail exit code"
check_out_x "-- smx-a (ssh port 2231, eth1 192.168.77.10)" "(E) A interfaces header printed before the ssh call"
check_out_x "ERROR: smx-a (port 2231) is not reachable over ssh" "(E) EXACT not-reachable ERROR line"
check_not_has "-- smx-b (ssh port 2232" "(E) B's interfaces never printed after A failed"
if grep -qxF -- 'PORT=2231' "$(scratch iface)/stub-ssh" &&
  ! grep -qxF -- 'PORT=2232' "$(scratch iface)/stub-ssh"; then
  ok "(E) only A's interfaces port 2231 was contacted"
else
  fail "(E) interfaces ports drifted: $(cat "$(scratch iface)/stub-ssh" 2>/dev/null)"
fi
if ssh_has defaults stub-ssh "printf 'hostname: %s" &&
  ssh_has defaults stub-ssh 'ip -br a' &&
  ssh_has defaults stub-ssh "ip link show eth1 | grep -i 'link/ether'"; then
  ok "(E) the interfaces command carries the hostname printf, ip -br a and the eth1 link/ether grep"
else
  fail "(E) interfaces command string drifted: $(cat "$(scratch defaults)/stub-ssh" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (F) BOTH directions mandatory: A -> B stub exit 0, B -> A stub exit 1 ->
# OK + FAILED + EXACT NOT OK banner, exit 1; the names checks still run.
mk_skeleton oneway
run_scratch oneway SMX_REACH_RC_2232=1
check_rc 1 "(F) B->A-fails exit code"
check_out_x "== A -> B: ping 192.168.77.11 from smx-a ==" "(F) A -> B direction header"
check_out_x "== B -> A: ping 192.168.77.10 from smx-b ==" "(F) B -> A direction header"
check_out_x "A -> B: OK" "(F) A -> B OK line"
check_out_x "B -> A: FAILED" "(F) B -> A FAILED line"
check_out_x "LAN pair NOT OK: see the FAILED lines above." "(F) EXACT NOT OK banner"
check_not_has "LAN pair OK:" "(F) a half-alive LAN never prints the OK banner"
check_has "-- smx-b (192.168.77.11)" "(F) the names section still runs after a direction FAILED"
if [ "$(ssh_calls oneway)" -eq 8 ]; then
  ok "(F) a FAILED direction still runs the names checks (8 ssh records: interfaces x2, reach x2, names x4)"
else
  fail "(F) FAILED-direction ssh records $(ssh_calls oneway), expected 8"
fi

# The recorded reach command carries BOTH remote branches: the ping string AND
# the python3 fallback (create_connection to port 22 of the peer, tcp/22 ms).
if ssh_has defaults stub-ssh 'ping -n -c 4 -W 2 -t 15 192.168.77.11' &&
  ssh_has defaults stub-ssh 'ping -n -c 4 -W 2 -t 15 192.168.77.10' &&
  ssh_has defaults stub-ssh 'create_connection' &&
  ssh_has defaults stub-ssh 'tcp/22'; then
  ok "(F) recorded reach commands carry BOTH branches: ping -c 4 -W 2 -t 15 <peer> AND the python3 create_connection port-22 fallback"
else
  fail "(F) reach command strings lost a branch: $(cat "$(scratch defaults)/stub-ssh" 2>/dev/null)"
fi

# (F2) PING_COUNT=6 PING_TIMEOUT=30 env override visible in the ping branch.
mk_skeleton pingenv
run_scratch pingenv SUPERMOX_LAN_PING_COUNT=6 SUPERMOX_LAN_PING_TIMEOUT=30
check_rc 0 "(F2) ping env override exit code"
if ssh_has pingenv stub-ssh 'ping -n -c 6 -W 2 -t 30 192.168.77.11' &&
  ssh_has pingenv stub-ssh 'ping -n -c 6 -W 2 -t 30 192.168.77.10'; then
  ok "(F2) SUPERMOX_LAN_PING_COUNT=6 SUPERMOX_LAN_PING_TIMEOUT=30 visible in the recorded ping branch"
else
  fail "(F2) ping override not recorded: $(cat "$(scratch pingenv)/stub-ssh" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# (G) names: canned smx-a hosts line present, smx-b's absent -> EXACT FAILED
# name line, exit 1, NOT OK banner; the present name is printed.
mk_skeleton names
run_scratch names SMX_HOSTS_2232='127.0.0.1 localhost'
check_rc 1 "(G) names-missing exit code"
check_out_x "-- smx-a (192.168.77.10)" "(G) names header A"
check_out_x "-- smx-b (192.168.77.11)" "(G) names header B"
check_out_x "smx-b: FAILED (192.168.77.11 smx-b is not in that node's /etc/hosts)" "(G) EXACT FAILED name line"
check_out_x "192.168.77.10 smx-a" "(G) the present name is printed by the second grep"
if printf '%s\n' "$out" | grep -qxF -- "192.168.77.11 smx-b"; then
  fail "(G) the absent hosts line was printed as present"
else
  ok "(G) the absent hosts line was never printed (only the FAILED line names it)"
fi
check_out_x "LAN pair NOT OK: see the FAILED lines above." "(G) names failure sets rc=1"
check_not_has "LAN pair OK:" "(G) a LAN that cannot name its peer is NOT OK"
if ssh_has names stub-ssh "grep -qF '192.168.77.11 smx-b' /etc/hosts" &&
  [ "$(ssh_lines names stub-ssh "A grep -F '192.168.77.10 smx-a' /etc/hosts")" -eq 1 ] &&
  [ "$(ssh_lines names stub-ssh "A grep -F '192.168.77.11 smx-b' /etc/hosts")" -eq 0 ]; then
  ok "(G) grep -qF ran for BOTH names; grep -F ran for ONLY the present one"
else
  fail "(G) names grep commands drifted: $(cat "$(scratch names)/stub-ssh" 2>/dev/null)"
fi

# ---------------------------------------------------------------------------
# Tamper (a): drop the names-failure branch's rc=1 -> the FAILED name line
# prints but the copy exits 0 WITH THE OK BANNER.
ta="$(scratch tamper_a)"
mk_skeleton tamper_a
sed -i "/is not in that node/{n;s/^    rc=1$//;}" "$ta/scripts/lan-pair-check.sh"
if [ "$(grep -cF 'rc=1' "$ta/scripts/lan-pair-check.sh")" -ne 2 ] ||
  [ "$(grep -cF 'rc=1' "$SCRIPT")" -ne 3 ]; then
  fail "(a) tamper did not drop exactly the names branch's rc=1 (copy holds $(grep -cF 'rc=1' "$ta/scripts/lan-pair-check.sh") of the 3)"
fi
bash -n "$ta/scripts/lan-pair-check.sh"
run_scratch tamper_a SMX_HOSTS_2232='127.0.0.1 localhost'
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qxF "smx-b: FAILED (192.168.77.11 smx-b is not in that node's /etc/hosts)" &&
  printf '%s\n' "$out" | grep -qxF "LAN pair OK: smx-a (192.168.77.10) and smx-b (192.168.77.11) ping each other over eth1."; then
  echo "TAMPER FLAGGED (a): without the names branch's rc=1 the FAILED name line prints but the copy EXITS 0 with the OK banner (rc=$rc); the names rc=1 pin is non-vacuous"
else
  fail "(a) tamper NOT flagged: rc=$rc; output: $out"
fi

# Tamper (b): replace the python3 ipaddress check with the legacy
# 'case "$ip" in "${LAN_NET%%/*}".*' pattern -> the IN-net 192.168.77.10 is
# wrongly REJECTED (the bug the script's comment describes).
tb="$(scratch tamper_b)"
mk_skeleton tamper_b
sed -i 's|^  if ! python3 -c .*; then$|  if ! case "$ip" in "${LAN_NET%%/*}".*) : ;; *) false ;; esac; then|' "$tb/scripts/lan-pair-check.sh"
if grep -qF 'if ! python3 -c' "$tb/scripts/lan-pair-check.sh" ||
  ! grep -qF '"${LAN_NET%%/*}".*) : ;; *) false ;; esac; then' "$tb/scripts/lan-pair-check.sh"; then
  fail "(b) tamper did not replace the python3 ipaddress check with the legacy pattern"
fi
bash -n "$tb/scripts/lan-pair-check.sh"
run_scratch tamper_b
if [ "$rc" -eq 1 ] &&
  printf '%s\n' "$out" | grep -qxF "ERROR: 192.168.77.10 is outside the LAN net 192.168.77.0/24"; then
  echo "TAMPER FLAGGED (b): the legacy \"\${LAN_NET%%/*}\".* pattern WRONGLY REJECTS the IN-net 192.168.77.10 (exit $rc); the python3 ipaddress subnet test is non-vacuous"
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
echo "OK: scripts/lan-pair-check.sh contracts pinned ((A) sshpass stripped -> EXACT 'ERROR: sshpass is not installed' exit 1 before the pair-state check, ZERO stub records, (B) pair dir removed -> EXACT no-pair-state line naming <scratch>/lan-pair exit 1, (C) lan line EXACTLY the measured defaults (mcast=230.0.0.1:12345 net=192.168.77.0/24 A 192.168.77.10 B 192.168.77.11) with every ssh wrapped by 'sshpass -p supermox ssh -p <port> + all three ssh_opts + root@127.0.0.1' on 2231/2232, (C2) SUPERMOX_LAN_* overrides (2241/2242, 192.168.77.20/.21, mcast, count/timeout) in the lan line and the per-port ssh calls, (D) IP_A=192.168.99.10 -> EXACT 'ERROR: 192.168.99.10 is outside the LAN net 192.168.77.0/24' exit 1 ZERO ssh records and the /28 override accepting 192.168.77.15 but REJECTING prefix-matching 192.168.77.16 (python3 ipaddress, not a string prefix), (E) interfaces headers + hostname printf / ip -br a / eth1 link/ether grep and 'ERROR: smx-a (port 2231) is not reachable over ssh' exit 1 with B never contacted, (F) both directions mandatory: '== A -> B: ping 192.168.77.11 from smx-a ==' recorded command carries 'ping -n -c 4 -W 2 -t 15 <peer>' AND the create_connection port-22 fallback with PING_COUNT=6 PING_TIMEOUT=30 visible, A->B OK + B->A FAILED -> EXACT 'LAN pair NOT OK: see the FAILED lines above.' exit 1, (G) canned name present is printed, absent -> EXACT \"smx-b: FAILED (192.168.77.11 smx-b is not in that node's /etc/hosts)\" exit 1, everything OK -> EXACT 'LAN pair OK: smx-a (192.168.77.10) and smx-b (192.168.77.11) ping each other over eth1.' exit 0 with EXACTLY 8 ssh / 8 sshpass records) + tamper (a) the names rc=1 and (b) the python3 ipaddress check both flagged; script NOT edited (md5 617a1646a3a72cb3fb735483bd00399a re-checked); offline via scratch layout + PATH-stub sshpass (records EVERY invocation, dispatches to stub ssh) + PATH-stub ssh (records -p <port> ... root@127.0.0.1 <cmd>, per-port env-toggled canned stdout/exit), trap-cleaned, no /tmp/sudo/VM/KVM/network"
