#!/usr/bin/env bash
# Behavioural test for init.d/supermox-tmpfiles (task f371).
#
# init.d/supermox-tmpfiles is a 50-line POSIX-sh sysvinit LSB init script with
# NO guard of its own: tests/test-supermox-tmpfiles.sh exercises the
# replacement BINARY packaging/supermox-tmpfiles/usr/bin/systemd-tmpfiles
# (d/f/L/z/r, --boot), never the init script; the script itself is only linted
# by the generic tests/test-init-scripts.sh family guard. This is the offline
# LSB-contract guard for the INIT SCRIPT.
#
# The contract differs from the pve-* guards (f369): this is a oneshot-ish
# runner of our tmpfiles.d processor, not a daemon and not a PVE_SYSV_INIT
# caller. What this pins:
#   * LSB header: Provides supermox-tmpfiles; Required-Start
#     "mountkernfs $local_fs"; EMPTY Required-Stop; Default-Start "S" (the
#     single S, not 2 3 4 5); Default-Stop "0 6"; Short-Description "Create
#     runtime directories from tmpfiles.d";
#   * sources /lib/lsb/init-functions but does NOT export PVE_SYSV_INIT=1
#     (only the pve-* scripts set it -- the absence is pinned);
#     NAME=supermox-tmpfiles; TMPFILES=/usr/bin/systemd-tmpfiles (the binary
#     keeps that name only because debhelper callers expect it);
#   * start: log_begin_msg "Creating tmpfiles.d entries", then
#     "$TMPFILES" --boot --create (BOTH flags together), log_end_msg $?;
#     stop: log_begin_msg "Removing tmpfiles.d entries", then
#     "$TMPFILES" --remove, log_end_msg $?;
#   * restart: "$0" stop then "$0" start (stop-then-start order);
#   * status: installed -> log_success_msg "$NAME is installed" and exit 0;
#     NOT installed -> log_failure_msg "$NAME is not installed" and exit 4
#     (a non-zero LSB status code, not a bare failure message);
#   * an unknown argument prints the usage line and exits 2; the script ends
#     with a trailing `exit 0`;
#   * NO DAEMON/PIDFILE variables, no supermox-logpipe, no start-stop-daemon
#     anywhere (oneshot-ish runner, never a daemon), and nothing but the
#     allowed systemd-tmpfiles binary name (strip it before the systemd
#     check, exactly as test-init-scripts.sh does).
#
# The contract is checked twice: statically against the shipped file, and live
# by running the script offline against a scratch stub tree (a fake
# systemd-tmpfiles recording the EXACT flags it was handed into an ordered
# log, and a stub init-functions recording the messages) so the lifecycle is
# pinned: start = --boot --create, stop = --remove, restart = stop-then-
# start, status installed exits 0 and not-installed exits 4. Finally, tamper
# self-tests add a PVE_SYSV_INIT export, drop mountkernfs from Required-Start,
# change the start flags to --create, turn the not-installed exit 4 into
# exit 0, and turn the unknown-arg exit 2 into exit 0 -- each tampered copy
# MUST fail its matching assertion, proving this guard is not vacuous.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-tmpfiles"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-supermox-tmpfiles.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin"

export ORDER_LOG="$tmp/order.log"
export STUB="$tmp/bin"

# --- stub tree ---------------------------------------------------------------
# the fake tmpfiles processor: logs the EXACT flags it was handed (the point
# of the pin), exits per TMPFILES_RC so log_end_msg $? has something to catch.
cat > "$tmp/bin/systemd-tmpfiles" <<'EOF'
#!/bin/sh
printf 'tmpfiles %s\n' "$*" >> "${ORDER_LOG:?}"
exit "${TMPFILES_RC:-0}"
EOF

# stub LSB init-functions (sourced, not exec'd): records what each log_*_msg
# was handed, and log_end_msg returns the status it was handed.
cat > "$tmp/bin/lsb-init-functions" <<'EOF'
log_begin_msg() {
  printf 'begin %s\n' "$*" >> "${ORDER_LOG:?}"
}
log_end_msg() {
  printf 'end %s\n' "${1:-0}" >> "${ORDER_LOG:?}"
  return "${1:-0}"
}
log_success_msg() {
  printf 'success %s\n' "$*" >> "${ORDER_LOG:?}"
}
log_failure_msg() {
  printf 'failure %s\n' "$*" >> "${ORDER_LOG:?}"
}
EOF

chmod +x "$tmp/bin/systemd-tmpfiles"

fail=0

# ===========================================================================
# contract predicates: return 0 when the file holds the contract, 1 when not.
# Each is run against the shipped file (must pass) and against a deliberately
# tampered copy (must fail), so the guard cannot be vacuous.
# ===========================================================================

chk_lsb_header() {
  f="$1"
  grep -qE '^#[[:space:]]*Provides:[[:space:]]+supermox-tmpfiles$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Start:[[:space:]]+mountkernfs \$local_fs$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Stop:[[:space:]]*$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Start:[[:space:]]+S$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Stop:[[:space:]]+0 6$' "$f" || return 1
  grep -qE '^#[[:space:]]*Short-Description:[[:space:]]+Create runtime directories from tmpfiles\.d$' "$f" || return 1
  return 0
}

chk_init_functions() {
  grep -qE '^[[:space:]]*\. +/lib/lsb/init-functions' "$1"
}

# THE POINT (part 1): only the pve-* scripts export PVE_SYSV_INIT=1; this
# tmpfiles runner must NOT. The predicate holds only while the export is gone.
chk_no_pve_sysv_init() {
  ! grep -qE '^[[:space:]]*export PVE_SYSV_INIT=1' "$1"
}

chk_name() {
  grep -qE '^NAME=supermox-tmpfiles$' "$1"
}

# the binary keeps the systemd-tmpfiles name only for debhelper callers.
chk_tmpfiles_var() {
  grep -qE '^TMPFILES=/usr/bin/systemd-tmpfiles$' "$1"
}

# start runs BOTH flags together; stop runs --remove.
chk_start_flags() {
  grep -qE '"\$TMPFILES" --boot --create$' "$1"
}

chk_stop_flag() {
  grep -qE '"\$TMPFILES" --remove$' "$1"
}

chk_log_brackets() {
  f="$1"
  grep -qE 'log_begin_msg "Creating tmpfiles\.d entries"' "$f" || return 1
  grep -qE 'log_begin_msg "Removing tmpfiles\.d entries"' "$f" || return 1
  [ "$(grep -cE 'log_end_msg \$\?' "$f")" -eq 2 ]
}

# restart -> "$0" stop then "$0" start, in THAT order.
chk_redispatch() {
  f="$1"
  stop_line=$(grep -nE '^[[:space:]]*"\$0" stop$' "$f" | cut -d: -f1)
  start_line=$(grep -nE '^[[:space:]]*"\$0" start$' "$f" | cut -d: -f1)
  [ -n "$stop_line" ] && [ -n "$start_line" ] && [ "$stop_line" -lt "$start_line" ]
}

# status: installed -> success msg then exit 0; not-installed -> failure msg
# then exit 4 (a non-zero LSB status code).
chk_status_installed_guard() {
  grep -qE 'if \[ -x "\$TMPFILES" \]; then' "$1"
}

chk_status_installed_exit0() {
  grep -A1 'log_success_msg "\$NAME is installed"' "$1" |
    grep -qE '^[[:space:]]*exit 0$'
}

chk_status_not_installed_exit4() {
  grep -A1 'log_failure_msg "\$NAME is not installed"' "$1" |
    grep -qE '^[[:space:]]*exit 4$'
}

# THE POINT (part 2): a oneshot-ish runner, never a daemon -- no daemon
# plumbing of any shape appears.
chk_no_daemon_plumbing() {
  f="$1"
  ! grep -qE '(DAEMON|PIDFILE)=' "$f" || return 1
  ! grep -qE 'supermox-logpipe|--pidfile|--make-pidfile' "$f" || return 1
  return 0
}

chk_no_start_stop_daemon() {
  ! grep -q 'start-stop-daemon' "$1"
}

chk_usage_line() {
  grep -qE 'Usage: \$0 \{start\|stop\|restart\|status\}' "$1"
}

chk_trailing_exit0() {
  [ "$(tail -n 1 "$1" | tr -d '[:space:]')" = "exit0" ]
}

# ZERO systemd: the systemd-tmpfiles BINARY name is the allowed replacement;
# strip it before flagging bare systemd references, exactly like
# tests/test-init-scripts.sh does.
chk_no_systemd() {
  ! sed 's/systemd-tmpfiles/SMXTMP/g' "$1" | grep -qE 'systemctl|systemd|sd_notify|journalctl'
}

# ===========================================================================
# offline lifecycle run: swap the absolute binary path and the init-functions
# source for stubs, run an action, return its exit code; the ordered log
# shows exactly what it called and with which flags.
# ===========================================================================
make_runnable() {
  cp "$1" "$tmp/g.sh"
  sed -i -e "s#/usr/bin/systemd-tmpfiles#$STUB/systemd-tmpfiles#g" \
         -e "s#/lib/lsb/init-functions#$STUB/lsb-init-functions#g" "$tmp/g.sh"
  # the repo ships init scripts non-executable (dh_installinit chmods at
  # install), but the restart branch re-dispatches through "$0", so the copy
  # needs +x.
  chmod +x "$tmp/g.sh"
}

run_action() { # $1 = action, $2 = TMPFILES_RC
  : > "$ORDER_LOG"
  local rc=0
  TMPFILES_RC="${2:-0}" sh "$tmp/g.sh" "$1" >"$tmp/out.log" 2>&1 || rc=$?
  return "$rc"
}

# Behavioural check for the unknown-argument contract: exit code must be 2.
usage_exits_2() {
  make_runnable "$1"
  local rc=0
  run_action bogus || rc=$?
  [ "$rc" -eq 2 ]
}

# status with the binary PRESENT: success msg + exit 0.
status_installed_exit0() { # $1 = source file
  make_runnable "$1"
  local rc=0
  run_action status || rc=$?
  [ "$rc" -eq 0 ] && cmp -s "$ORDER_LOG" "$tmp/exp-status"
}

# status with the binary ABSENT: failure msg + exit 4.
status_absent_exit4() { # $1 = source file
  make_runnable "$1"
  mv "$STUB/systemd-tmpfiles" "$STUB/systemd-tmpfiles.disabled"
  local rc=0
  run_action status || rc=$?
  mv "$STUB/systemd-tmpfiles.disabled" "$STUB/systemd-tmpfiles"
  [ "$rc" -eq 4 ] && cmp -s "$ORDER_LOG" "$tmp/exp-status-absent"
}

# ===========================================================================
# 1) the shipped script must hold every contract predicate
# ===========================================================================
assert_ok() { # $1 = name, $2 = predicate fn, $3 = file
  if ! "$2" "$3"; then
    echo "FAIL: $src breaks $1"
    fail=1
  fi
}

assert_ok "LSB header"              chk_lsb_header              "$src"
assert_ok "init-functions source"   chk_init_functions          "$src"
assert_ok "no PVE_SYSV_INIT export" chk_no_pve_sysv_init        "$src"
assert_ok "NAME=supermox-tmpfiles"  chk_name                    "$src"
assert_ok "TMPFILES binary path"    chk_tmpfiles_var            "$src"
assert_ok "start --boot --create"   chk_start_flags             "$src"
assert_ok "stop --remove"           chk_stop_flag               "$src"
assert_ok "log_begin/end brackets"  chk_log_brackets            "$src"
assert_ok "restart redispatch"      chk_redispatch              "$src"
assert_ok "status installed guard"  chk_status_installed_guard  "$src"
assert_ok "status installed exit0"  chk_status_installed_exit0  "$src"
assert_ok "status absent exit4"     chk_status_not_installed_exit4 "$src"
assert_ok "no daemon plumbing"      chk_no_daemon_plumbing      "$src"
assert_ok "no start-stop-daemon"    chk_no_start_stop_daemon    "$src"
assert_ok "usage line"              chk_usage_line              "$src"
assert_ok "trailing exit 0"         chk_trailing_exit0          "$src"
assert_ok "no systemd"              chk_no_systemd              "$src"

# ===========================================================================
# 2) offline lifecycle ORDER: start hands the binary --boot --create, stop
#    hands --remove, restart dispatches stop-then-start, status installed
#    logs the success message and exits 0, status with the binary gone logs
#    the failure message and exits 4. A FAILING binary reaches log_end_msg
#    with its status ("end 1") -- the script does not mask it, it just keeps
#    its trailing exit 0. This is what the stub tree pins.
# ===========================================================================
printf 'begin Creating tmpfiles.d entries\ntmpfiles --boot --create\nend 0\n' > "$tmp/exp-start"
printf 'begin Removing tmpfiles.d entries\ntmpfiles --remove\nend 0\n' > "$tmp/exp-stop"
cat "$tmp/exp-stop" "$tmp/exp-start" > "$tmp/exp-restart"
printf 'success supermox-tmpfiles is installed\n' > "$tmp/exp-status"
printf 'failure supermox-tmpfiles is not installed\n' > "$tmp/exp-status-absent"

expect_order() { # $1 = action, $2 = expected log, $3 = TMPFILES_RC
  local rc=0
  run_action "$1" "${3:-0}" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: $1 exited $rc, expected 0"
    fail=1
  fi
  if ! cmp -s "$ORDER_LOG" "$2"; then
    echo "FAIL: $1 call order wrong: got ['$(tr '\n' '|' < "$ORDER_LOG")'], expected ['$(tr '\n' '|' < "$2")']"
    fail=1
  fi
}

make_runnable "$src"
expect_order start   "$tmp/exp-start"
expect_order stop    "$tmp/exp-stop"
expect_order restart "$tmp/exp-restart"
# the binary's status is what log_end_msg catches: a failing tmpfiles run
# lands in the log as "end 1" (not masked away), even though the script's
# trailing exit 0 keeps the action itself at 0.
sed -e 's/end 0/end 1/' "$tmp/exp-start" > "$tmp/exp-start-fail"
expect_order start "$tmp/exp-start-fail" 1

if ! status_installed_exit0 "$src"; then
  echo "FAIL: status with $STUB/systemd-tmpfiles present did not log '$(tr '\n' '|' < "$tmp/exp-status")' and exit 0"
  fail=1
fi
if ! status_absent_exit4 "$src"; then
  echo "FAIL: status with $STUB/systemd-tmpfiles absent did not log '$(tr '\n' '|' < "$tmp/exp-status-absent")' and exit 4"
  fail=1
fi
if ! usage_exits_2 "$src"; then
  echo "FAIL: $src unknown argument did not exit 2"
  fail=1
fi

# ===========================================================================
# 3) tamper self-tests: every tampered copy MUST break its matching
#    assertion, proving the guard above is not vacuous.
# ===========================================================================
assert_tamper() { # $1 = name, $2 = predicate fn, $3 = tampered file
  if "$2" "$3"; then
    echo "FAIL: guard for $1 is vacuous -- the tampered copy still passed"
    fail=1
  fi
}

# add an "export PVE_SYSV_INIT=1" (only the pve-* scripts set it)
awk '/^\. \/lib\/lsb\/init-functions/ { print; print "export PVE_SYSV_INIT=1"; next }
     { print }' "$src" > "$tmp/tamper-sysvinit.sh"
assert_tamper "no PVE_SYSV_INIT export" chk_no_pve_sysv_init "$tmp/tamper-sysvinit.sh"

# drop mountkernfs from Required-Start (insserv would run tmpfiles before the
# kernel filesystems are mounted -- /run may not even exist yet)
sed -e '/# Required-Start:/ s/mountkernfs //' "$src" > "$tmp/tamper-nomountkernfs.sh"
assert_tamper "Required-Start mountkernfs" chk_lsb_header "$tmp/tamper-nomountkernfs.sh"

# change start's flags to --create (drop --boot: tmpfiles.d entries would be
# processed without the boot-time semantics)
sed -e 's/--boot --create/--create/' "$src" > "$tmp/tamper-startflags.sh"
assert_tamper "start --boot --create" chk_start_flags "$tmp/tamper-startflags.sh"
make_runnable "$tmp/tamper-startflags.sh"
run_action start
if cmp -s "$ORDER_LOG" "$tmp/exp-start"; then
  echo "FAIL: guard for --boot --create is vacuous -- copy with --create alone still ordered right"
  fail=1
fi

# turn the status not-installed path into exit 0 (LSB status must report
# exit 4, not claim "running")
sed -e 's/^    exit 4$/    exit 0/' "$src" > "$tmp/tamper-statusexit.sh"
assert_tamper "status absent exit4" chk_status_not_installed_exit4 "$tmp/tamper-statusexit.sh"
if status_absent_exit4 "$tmp/tamper-statusexit.sh"; then
  echo "FAIL: guard for status-exits-4 is vacuous -- tampered copy exited 4 anyway"
  fail=1
fi

# turn the unknown-argument exit 2 into exit 0
sed 's/^    exit 2$/    exit 0/' "$src" > "$tmp/tamper-usage.sh"
if usage_exits_2 "$tmp/tamper-usage.sh"; then
  echo "FAIL: guard for usage-exits-2 is vacuous -- tampered copy exited 2 anyway"
  fail=1
fi

rm -rf "$tmp"

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/supermox-tmpfiles keeps its LSB contract (mountkernfs \$local_fs up, empty Required-Stop, runlevel S down 0 6), exports no PVE_SYSV_INIT, starts the tmpfiles binary with --boot --create, stops it with --remove, restarts stop-then-start, reports status with exit 0 when installed and exit 4 when not, exits 2 on a bad argument, carries no daemon plumbing at all, and stays systemd-free"
