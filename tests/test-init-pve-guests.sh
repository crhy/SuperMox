#!/usr/bin/env bash
# Behavioural test for init.d/pve-guests (task f369).
#
# init.d/pve-guests is a 55-line POSIX-sh sysvinit LSB init script with NO own
# test -- it is linted only by the generic tests/test-init-scripts.sh family
# guard. This is the offline LSB-contract guard for it.
#
# This is the FIRST guard of the oneshot-task shape: every prior init guard
# pins a DAEMON script (DAEMON/PIDFILE/logpipe/start-stop-daemon); this one
# pins the ABSENCE of all of that -- pve-guests is a oneshot task, not a
# daemon. What this pins (the DISTINCT contract of pve-guests):
#   * LSB header: Provides pve-guests; Required-Start / Required-Stop
#     "pveproxy pvestatd spiceproxy pve-firewall pve-ha-crm pve-ha-lrm
#     $remote_fs"; Should-Start / Should-Stop "lxc"; Default-Start "2 3 4 5";
#     Default-Stop "0 1 6"; Short-Description "PVE guests";
#   * sources /lib/lsb/init-functions and exports PVE_SYSV_INIT=1; NAME is
#     pve-guests;
#   * start brackets /usr/share/pve-manager/helpers/pve-startall-delay with
#     log_begin_msg/log_end_msg and runs it "2>/dev/null || true" BEFORE
#     /usr/bin/pvesh --nooutput create /nodes/localhost/startall; stop does
#     the same with /usr/bin/vzdump -stop before create .../stopall -- the
#     helper/vzdump failures can never fail the action (both "|| true");
#   * restart re-dispatches "$0" stop then "$0" start;
#   * status prints "$NAME is a oneshot task (no daemon)" and exits 0,
#     calling NOTHING: no DAEMON/PIDFILE variables, no supermox-logpipe, no
#     start-stop-daemon anywhere -- pinning that absence is the point;
#   * an unknown argument prints the usage line and exits 2; the script ends
#     with a trailing `exit 0`; and nothing but the comment names the
#     pve-guests.service unit it was translated FROM (ZERO systemd is a hard
#     requirement, AGENTS.md / rule 5/10).
#
# The contract is checked twice: statically against the shipped file, and
# live by running the script offline against a scratch stub tree (fake pvesh
# recording its create-arg, fake vzdump, fake delay helper, and a stub
# init-functions that records the status log_end_msg is handed) so the
# lifecycle ORDER and the "|| true" masking are pinned: start is
# delay-helper-then-startall, stop is vzdump-then-stopall, a failing helper
# still ends "end 0" and still reaches pvesh. Finally, tamper self-tests
# drop $remote_fs from Required-Start, remove the delay helper's "|| true",
# swap the startall/stopall targets, insert a start-stop-daemon status
# block, and turn the unknown-arg exit 2 into exit 0 -- each tampered copy
# MUST fail its matching assertion, proving this guard is not vacuous.
#
# The helper/pvesh/vzdump paths are absolute, so the lifecycle run uses a
# scratch copy of the script with those paths swapped for stubs. No root, no
# real /usr, no real pvesh/vzdump.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/pve-guests"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-pve-guests.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin"

export ORDER_LOG="$tmp/order.log"
export STUB="$tmp/bin"

# --- stub tree: each one records what it was asked into the ordered log -------
# the optional start delay helper: logs the call, exits per DELAY_RC.
cat > "$tmp/bin/pve-startall-delay" <<'EOF'
#!/bin/sh
printf 'delay\n' >> "${ORDER_LOG:?}"
exit "${DELAY_RC:-0}"
EOF

# the optional vzdump stop wrapper: logs its args, exits per VZDUMP_RC.
cat > "$tmp/bin/vzdump" <<'EOF'
#!/bin/sh
printf 'vzdump %s\n' "$*" >> "${ORDER_LOG:?}"
exit "${VZDUMP_RC:-0}"
EOF

# pvesh: logs the exact command line (the create-arg is the point).
cat > "$tmp/bin/pvesh" <<'EOF'
#!/bin/sh
printf 'pvesh %s\n' "$*" >> "${ORDER_LOG:?}"
exit 0
EOF

# stub LSB init-functions (sourced, not exec'd): records what each log_*_msg
# was handed, and log_end_msg returns the status it was handed, so the
# "2>/dev/null || true" masking shows up as "end 0" vs "end 1" in the log.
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
EOF

chmod +x "$tmp/bin/pve-startall-delay" "$tmp/bin/vzdump" "$tmp/bin/pvesh"

fail=0

# ===========================================================================
# contract predicates: return 0 when the file holds the contract, 1 when not.
# Each is run against the shipped file (must pass) and against a deliberately
# tampered copy (must fail), so the guard cannot be vacuous.
# ===========================================================================

chk_lsb_header() {
  f="$1"
  grep -qE '^#[[:space:]]*Provides:[[:space:]]+pve-guests$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Start:[[:space:]]+pveproxy pvestatd spiceproxy pve-firewall pve-ha-crm pve-ha-lrm \$remote_fs$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Stop:[[:space:]]+pveproxy pvestatd spiceproxy pve-firewall pve-ha-crm pve-ha-lrm \$remote_fs$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Start:[[:space:]]+2 3 4 5$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Stop:[[:space:]]+0 1 6$' "$f" || return 1
  grep -qE '^#[[:space:]]*Short-Description:[[:space:]]+PVE guests$' "$f" || return 1
  return 0
}

# pve-guests' own LSB ordering: it only SOFT-depends on lxc.
chk_should_lxc() {
  f="$1"
  grep -qE '^#[[:space:]]*Should-Start:[[:space:]]+lxc$' "$f" || return 1
  grep -qE '^#[[:space:]]*Should-Stop:[[:space:]]+lxc$' "$f" || return 1
  return 0
}

chk_init_functions() {
  grep -qE '^[[:space:]]*\. +/lib/lsb/init-functions' "$1"
}

chk_pve_sysv_init() {
  grep -qE '^[[:space:]]*export PVE_SYSV_INIT=1' "$1"
}

chk_name() {
  grep -qE '^NAME=pve-guests$' "$1"
}

# the two real payloads: pvesh startall on start, stopall on stop.
chk_pvesh_startall() {
  grep -qE '/usr/bin/pvesh --nooutput create /nodes/localhost/startall$' "$1"
}

chk_pvesh_stopall() {
  grep -qE '/usr/bin/pvesh --nooutput create /nodes/localhost/stopall$' "$1"
}

# both optional helpers must be "2>/dev/null || true": their failure can
# never fail the action.
chk_delay_helper_optional() {
  grep -qE '/usr/share/pve-manager/helpers/pve-startall-delay 2>/dev/null \|\| true$' "$1"
}

chk_vzdump_optional() {
  grep -qE '/usr/bin/vzdump -stop 2>/dev/null \|\| true$' "$1"
}

chk_log_brackets() {
  f="$1"
  grep -qE 'log_begin_msg "Starting \$NAME"' "$f" || return 1
  grep -qE 'log_begin_msg "Stopping \$NAME"' "$f" || return 1
  [ "$(grep -cE 'log_end_msg \$\?' "$f")" -eq 2 ]
}

# restart -> "$0" stop then "$0" start.
chk_redispatch() {
  f="$1"
  grep -qE '^[[:space:]]*"\$0" stop$' "$f" || return 1
  grep -qE '^[[:space:]]*"\$0" start$' "$f" || return 1
}

# status prints the oneshot message and exits 0 right there.
chk_status_oneshot_msg() {
  grep -qF '"$NAME is a oneshot task (no daemon)"' "$1"
}

chk_status_exit0() {
  grep -A1 'log_success_msg "\$NAME is a oneshot task (no daemon)"' "$1" |
    grep -qE '^[[:space:]]*exit 0$'
}

# THE POINT: pve-guests is a oneshot task, not a daemon. No daemon plumbing
# of any shape appears -- no DAEMON/PIDFILE variables, no logpipe wrapper,
# no start-stop-daemon, no pidfile options.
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

# ZERO systemd: the pve-guests.service unit it was translated FROM is cited
# only in a comment (same rule tests/test-init-scripts.sh enforces).
chk_no_systemd() {
  ! sed 's/systemd-tmpfiles/SMXTMP/g' "$1" | grep -qE 'systemctl|systemd|sd_notify|journalctl'
}

# ===========================================================================
# offline lifecycle run: swap the absolute paths for stubs, run an action,
# return its exit code; the ordered log shows exactly what it called.
# ===========================================================================
make_runnable() {
  cp "$1" "$tmp/g.sh"
  sed -i -e "s#/usr/share/pve-manager/helpers/pve-startall-delay#$STUB/pve-startall-delay#g" \
         -e "s#/usr/bin/pvesh#$STUB/pvesh#g" \
         -e "s#/usr/bin/vzdump#$STUB/vzdump#g" \
         -e "s#/lib/lsb/init-functions#$STUB/lsb-init-functions#g" "$tmp/g.sh"
  # the repo ships init scripts non-executable (dh_installinit chmods at
  # install), but the restart branch re-dispatches through "$0", so the copy
  # needs +x.
  chmod +x "$tmp/g.sh"
}

run_action() { # $1 = action, $2 = DELAY_RC, $3 = VZDUMP_RC
  : > "$ORDER_LOG"
  local rc=0
  PATH="$STUB:$PATH" DELAY_RC="${2:-0}" VZDUMP_RC="${3:-0}" \
    sh "$tmp/g.sh" "$1" >"$tmp/out.log" 2>&1 || rc=$?
  return "$rc"
}

# Behavioural check for the unknown-argument contract: exit code must be 2.
usage_exits_2() {
  make_runnable "$1"
  local rc=0
  run_action bogus || rc=$?
  [ "$rc" -eq 2 ]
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

assert_ok "LSB header"            chk_lsb_header          "$src"
assert_ok "Should-Start/Stop lxc" chk_should_lxc          "$src"
assert_ok "init-functions source" chk_init_functions      "$src"
assert_ok "PVE_SYSV_INIT=1"       chk_pve_sysv_init       "$src"
assert_ok "NAME=pve-guests"       chk_name                "$src"
assert_ok "pvesh startall"        chk_pvesh_startall      "$src"
assert_ok "pvesh stopall"         chk_pvesh_stopall       "$src"
assert_ok "delay helper optional" chk_delay_helper_optional "$src"
assert_ok "vzdump optional"       chk_vzdump_optional     "$src"
assert_ok "log_begin/end brackets" chk_log_brackets       "$src"
assert_ok "restart redispatch"    chk_redispatch          "$src"
assert_ok "status oneshot msg"    chk_status_oneshot_msg  "$src"
assert_ok "status exits 0"        chk_status_exit0        "$src"
assert_ok "no daemon plumbing"    chk_no_daemon_plumbing  "$src"
assert_ok "no start-stop-daemon"  chk_no_start_stop_daemon "$src"
assert_ok "usage line"            chk_usage_line          "$src"
assert_ok "trailing exit 0"       chk_trailing_exit0      "$src"
assert_ok "no systemd"            chk_no_systemd          "$src"
if ! usage_exits_2 "$src"; then
  echo "FAIL: $src unknown argument did not exit 2"
  fail=1
fi

# ===========================================================================
# 2) offline lifecycle ORDER: start is delay-helper-then-startall, stop is
#    vzdump-then-stopall, restart dispatches stop-then-start, status calls
#    NOTHING but the oneshot message. A FAILING delay helper/vzdump still
#    ends "end 0" and still reaches pvesh: both are "|| true", so their
#    failure can never fail the action. This is what the stub tree pins.
# ===========================================================================
printf 'begin Starting pve-guests\ndelay\npvesh --nooutput create /nodes/localhost/startall\nend 0\n' > "$tmp/exp-start"
printf 'begin Stopping pve-guests\nvzdump -stop\npvesh --nooutput create /nodes/localhost/stopall\nend 0\n' > "$tmp/exp-stop"
cat "$tmp/exp-stop" "$tmp/exp-start" > "$tmp/exp-restart"
printf 'success pve-guests is a oneshot task (no daemon)\n' > "$tmp/exp-status"

expect_order() { # $1 = action, $2 = expected log, $3 = DELAY_RC, $4 = VZDUMP_RC
  local rc=0
  run_action "$1" "${3:-0}" "${4:-0}" || rc=$?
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
expect_order start      "$tmp/exp-start"
expect_order stop       "$tmp/exp-stop"
expect_order restart    "$tmp/exp-restart"
expect_order start      "$tmp/exp-start" 1 0
expect_order stop       "$tmp/exp-stop"  0 1

rc=0
run_action status || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: status exited $rc, expected 0"
  fail=1
fi
if ! cmp -s "$ORDER_LOG" "$tmp/exp-status"; then
  echo "FAIL: status call order wrong: got ['$(tr '\n' '|' < "$ORDER_LOG")'], expected ['$(tr '\n' '|' < "$tmp/exp-status")']"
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

# drop $remote_fs from Required-Start (insserv would order the guest task
# before the filesystems guests live on are up)
sed -e '/# Required-Start:/ s/ \$remote_fs//' "$src" > "$tmp/tamper-remote.sh"
assert_tamper "Required-Start \$remote_fs" chk_lsb_header "$tmp/tamper-remote.sh"

# remove the delay helper's "|| true" -- the optional-helper predicate that
# pins the masking must notice and fail on this copy. (Behaviourally the
# script has no set -e, so the static "2>/dev/null || true" pin is the one
# that catches this tamper; the live run above already pins that a failing
# helper cannot fail the action.)
sed -e 's#pve-startall-delay 2>/dev/null || true#pve-startall-delay#' \
  "$src" > "$tmp/tamper-nomask.sh"
assert_tamper "delay helper optional" chk_delay_helper_optional "$tmp/tamper-nomask.sh"

# swap the pvesh startall/stopall targets (start would stop all guests)
awk '/\/nodes\/localhost\/startall/ { gsub(/startall/, "stopall"); print; next }
     /\/nodes\/localhost\/stopall/ { gsub(/stopall/, "startall"); print; next }
     { print }' "$src" > "$tmp/tamper-swap.sh"
make_runnable "$tmp/tamper-swap.sh"
run_action start
if cmp -s "$ORDER_LOG" "$tmp/exp-start"; then
  echo "FAIL: guard for startall/stopall targets is vacuous -- swapped copy still ordered right"
  fail=1
fi
run_action stop
if cmp -s "$ORDER_LOG" "$tmp/exp-stop"; then
  echo "FAIL: guard for startall/stopall targets is vacuous -- swapped copy stop still ordered right"
  fail=1
fi

# insert a start-stop-daemon status block (daemon plumbing in a oneshot task)
awk '/^  status\)/ { print
  print "    start-stop-daemon --status --quiet --pidfile /run/pve-guests.pid"; next }
     { print }' "$src" > "$tmp/tamper-ssd.sh"
assert_tamper "no start-stop-daemon" chk_no_start_stop_daemon "$tmp/tamper-ssd.sh"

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
echo "OK: init.d/pve-guests keeps its LSB oneshot contract, starts helper-then-startall and stops vzdump-then-stopall, never lets the optional helpers fail the action, reports itself as a oneshot task, calls no daemon plumbing at all, exits 2 on a bad argument, and stays systemd-free"
