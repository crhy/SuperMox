#!/usr/bin/env bash
# Behavioural test for init.d/pvenetcommit (task f370).
#
# init.d/pvenetcommit is a 49-line POSIX-sh sysvinit LSB oneshot init script
# with NO test of any shape -- it is linted only by the generic
# tests/test-init-scripts.sh family guard. This is the offline LSB-contract
# guard for it (the f-plan notes deferred it with pve-ha-crm/pve-guests, now
# shipped f367/f369).
#
# This is the oneshot-task shape (like f369's pve-guests), NOT a daemon -- do
# NOT copy the DAEMON/PIDFILE/logpipe/start-stop-daemon pins. What this pins
# (the DISTINCT contract of pvenetcommit):
#   * LSB header: Provides pvenetcommit; Required-Start / Required-Stop
#     "$local_fs" ONLY (NOT $remote_fs -- the commit task touches local files
#     only); Default-Start "2 3 4 5"; Default-Stop "0 1 6"; Short-Description
#     "Commit PVE network changes";
#   * sources /lib/lsb/init-functions and exports PVE_SYSV_INIT=1; NAME is
#     pvenetcommit; FN is /etc/network/interfaces;
#   * start brackets /bin/rm -f /etc/openvswitch/conf.db with
#     log_begin_msg/log_end_msg and runs it "2>/dev/null || true" (the rm
#     failure can never fail the action) BEFORE the staged interfaces commit:
#     if [ -f "${FN}.new" ]; then mv "${FN}.new" "${FN}"; fi;
#   * stop is a pure no-op besides the bracket: log_begin_msg then
#     log_end_msg 0 -- there is nothing to undo on a oneshot commit task, so
#     stop calls NO payload command at all;
#   * restart re-dispatches "$0" start ONLY -- NOT stop-then-start like the
#     pve-guests/pve-ha-* twins; pinning the ABSENCE of a "$0" stop line in
#     the restart branch is what distinguishes this script;
#   * status prints "$NAME is a oneshot task (no daemon)" and exits 0,
#     calling NOTHING: no DAEMON/PIDFILE variables, no supermox-logpipe, no
#     start-stop-daemon anywhere -- pinning that absence is the point;
#   * an unknown argument prints the usage line and exits 2; the script ends
#     with a trailing `exit 0`; and nothing but the comment names the
#     pvenetcommit.service unit it was translated FROM (oneshot,
#     RemainAfterExit, ExecStartPre rm conf.db, mv interfaces.new) -- ZERO
#     systemd is a hard requirement, AGENTS.md / rule 5/10.
#
# The contract is checked twice: statically against the shipped file, and
# live by running the script offline against a scratch stub tree (fake /bin/rm
# recording its args, fake mv recording its args, and a stub init-functions
# that records the log messages) so the lifecycle ORDER and the "|| true"
# masking are pinned: start is rm-conf.db-then-mv-interfaces.new, a FAILING
# rm still ends "end 0" and still reaches the mv, stop calls no payload
# command, and restart runs the start payload exactly once. Finally, tamper
# self-tests drop $local_fs from Required-Start, remove the rm's "|| true",
# turn restart into stop-then-start, insert a start-stop-daemon status block,
# and turn the unknown-arg exit 2 into exit 0 -- each tampered copy MUST fail
# its matching assertion, proving this guard is not vacuous.
#
# /bin/rm is absolute and FN is a real absolute path, so the lifecycle run
# uses a scratch copy of the script with those paths swapped for stubs. No
# root, no real /etc, no real conf.db or interfaces.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/pvenetcommit"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-pvenetcommit.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin" "$tmp/rt"

export ORDER_LOG="$tmp/order.log"
export STUB="$tmp/bin"
export RT="$tmp/rt"

# --- stub tree: each one records what it was asked into the ordered log -------
# the conf.db removal: logs its args, exits per RM_RC.
cat > "$tmp/bin/rm" <<'EOF'
#!/bin/sh
printf 'rm %s\n' "$*" >> "${ORDER_LOG:?}"
exit "${RM_RC:-0}"
EOF

# the interfaces commit: logs its args and succeeds; it does NOT actually
# move, so the scratch interfaces.new stays in place for repeated runs.
cat > "$tmp/bin/mv" <<'EOF'
#!/bin/sh
printf 'mv %s\n' "$*" >> "${ORDER_LOG:?}"
exit 0
EOF

# stub LSB init-functions (sourced, not exec'd): records what each log_*_msg
# was handed, and log_end_msg returns the status it was handed, so the
# "2>/dev/null || true" masking shows up as "end 0" in the log.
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

chmod +x "$tmp/bin/rm" "$tmp/bin/mv"

fail=0

# ===========================================================================
# contract predicates: return 0 when the file holds the contract, 1 when not.
# Each is run against the shipped file (must pass) and against a deliberately
# tampered copy (must fail), so the guard cannot be vacuous.
# ===========================================================================

chk_lsb_header() {
  f="$1"
  grep -qE '^#[[:space:]]*Provides:[[:space:]]+pvenetcommit$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Start:[[:space:]]+\$local_fs$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Stop:[[:space:]]+\$local_fs$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Start:[[:space:]]+2 3 4 5$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Stop:[[:space:]]+0 1 6$' "$f" || return 1
  grep -qE '^#[[:space:]]*Short-Description:[[:space:]]+Commit PVE network changes$' "$f" || return 1
  return 0
}

# The commit task touches LOCAL files only (/etc/openvswitch/conf.db,
# /etc/network/interfaces): Required lists are $local_fs ONLY, never
# $remote_fs -- the anchored header regex above pins that.

chk_init_functions() {
  grep -qE '^[[:space:]]*\. +/lib/lsb/init-functions' "$1"
}

chk_pve_sysv_init() {
  grep -qE '^[[:space:]]*export PVE_SYSV_INIT=1' "$1"
}

chk_name() {
  grep -qE '^NAME=pvenetcommit$' "$1"
}

# the staged interfaces file the commit mv runs on.
chk_fn() {
  grep -qE '^FN=/etc/network/interfaces$' "$1"
}

# conf.db removal must be "2>/dev/null || true": its failure can never fail
# the action.
chk_rm_optional() {
  grep -qE '/bin/rm -f /etc/openvswitch/conf\.db 2>/dev/null \|\| true$' "$1"
}

# the commit itself: move a staged interfaces.new onto the real file.
chk_interfaces_move() {
  grep -qF 'if [ -f "${FN}.new" ]; then mv "${FN}.new" "${FN}"; fi' "$1"
}

chk_log_brackets() {
  f="$1"
  grep -qE 'log_begin_msg "Starting \$NAME"' "$f" || return 1
  grep -qE 'log_begin_msg "Stopping \$NAME"' "$f" || return 1
  [ "$(grep -cE 'log_end_msg \$\?' "$f")" -eq 1 ] || return 1
  [ "$(grep -cE '^[[:space:]]*log_end_msg 0$' "$f")" -eq 1 ] || return 1
  return 0
}

# stop is a pure no-op besides the bracket: no payload command between
# "stop)" and ";;" -- there is nothing to undo on a oneshot commit task.
chk_stop_noop() {
  branch="$(awk '/^[[:space:]]*stop\)/{flag=1; next} flag && /^[[:space:]]*;;/{exit} flag' "$1")"
  printf '%s\n' "$branch" | grep -qE 'log_begin_msg "Stopping \$NAME"' || return 1
  printf '%s\n' "$branch" | grep -qE 'log_end_msg 0' || return 1
  ! printf '%s\n' "$branch" | grep -qE 'rm|mv|conf\.db|interfaces|start-stop-daemon'
}

# restart -> "$0" start ONLY. This script's restart is start-only, NOT
# stop-then-start; pinning the ABSENCE of a "$0" stop line distinguishes it
# from the pve-guests/pve-ha-* twins.
chk_restart_start_only() {
  f="$1"
  grep -qE '^[[:space:]]*"\$0" start$' "$f" || return 1
  ! grep -qE '^[[:space:]]*"\$0" stop$' "$f"
}

# status prints the oneshot message and exits 0 right there.
chk_status_oneshot_msg() {
  grep -qF '"$NAME is a oneshot task (no daemon)"' "$1"
}

chk_status_exit0() {
  grep -A1 'log_success_msg "\$NAME is a oneshot task (no daemon)"' "$1" |
    grep -qE '^[[:space:]]*exit 0$'
}

# THE POINT: pvenetcommit is a oneshot task, not a daemon. No daemon plumbing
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

# ZERO systemd: the pvenetcommit.service unit it was translated FROM is cited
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
  sed -i -e "s#/bin/rm#$STUB/rm#g" \
         -e "s#/etc/network/interfaces#$RT/interfaces#g" \
         -e "s#/lib/lsb/init-functions#$STUB/lsb-init-functions#g" "$tmp/g.sh"
  # the repo ships init scripts non-executable (dh_installinit chmods at
  # install), but the restart branch re-dispatches through "$0", so the copy
  # needs +x.
  chmod +x "$tmp/g.sh"
  # the commit mv only runs when a staged interfaces.new exists -- provide it
  # in the scratch tree (the fake mv never moves it, so runs can repeat).
  : > "$RT/interfaces.new"
}

run_action() { # $1 = action, $2 = RM_RC
  : > "$ORDER_LOG"
  local rc=0
  PATH="$STUB:$PATH" RM_RC="${2:-0}" \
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

assert_ok "LSB header"              chk_lsb_header           "$src"
assert_ok "init-functions source"   chk_init_functions       "$src"
assert_ok "PVE_SYSV_INIT=1"         chk_pve_sysv_init        "$src"
assert_ok "NAME=pvenetcommit"       chk_name                 "$src"
assert_ok "FN=/etc/network/interfaces" chk_fn                "$src"
assert_ok "conf.db rm optional"     chk_rm_optional          "$src"
assert_ok "interfaces.new mv"       chk_interfaces_move      "$src"
assert_ok "log_begin/end brackets"  chk_log_brackets         "$src"
assert_ok "stop is a no-op"         chk_stop_noop            "$src"
assert_ok "restart start-only"      chk_restart_start_only   "$src"
assert_ok "status oneshot msg"      chk_status_oneshot_msg   "$src"
assert_ok "status exits 0"          chk_status_exit0         "$src"
assert_ok "no daemon plumbing"      chk_no_daemon_plumbing   "$src"
assert_ok "no start-stop-daemon"    chk_no_start_stop_daemon "$src"
assert_ok "usage line"              chk_usage_line           "$src"
assert_ok "trailing exit 0"         chk_trailing_exit0       "$src"
assert_ok "no systemd"              chk_no_systemd           "$src"
if ! usage_exits_2 "$src"; then
  echo "FAIL: $src unknown argument did not exit 2"
  fail=1
fi

# ===========================================================================
# 2) offline lifecycle ORDER: start is rm-conf.db-then-mv-interfaces.new,
#    stop calls NO payload command at all, restart runs the start payload
#    exactly once (start-only -- no stop pass), status calls NOTHING but the
#    oneshot message. A FAILING rm still ends "end 0" and still reaches the
#    mv: it is "|| true", so its failure can never fail the action. This is
#    what the stub tree pins.
# ===========================================================================
printf 'begin Starting pvenetcommit\nrm -f /etc/openvswitch/conf.db\nmv %s/interfaces.new %s/interfaces\nend 0\n' "$RT" "$RT" > "$tmp/exp-start"
printf 'begin Stopping pvenetcommit\nend 0\n' > "$tmp/exp-stop"
cp "$tmp/exp-start" "$tmp/exp-restart"
printf 'success pvenetcommit is a oneshot task (no daemon)\n' > "$tmp/exp-status"

expect_order() { # $1 = action, $2 = expected log, $3 = RM_RC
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
expect_order start   "$tmp/exp-start" 1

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

# drop $local_fs from Required-Start (insserv would order the commit task
# before the local filesystems it edits files on are up)
sed -e '/# Required-Start:/ s/ \$local_fs//' "$src" > "$tmp/tamper-localfs.sh"
assert_tamper "Required-Start \$local_fs" chk_lsb_header "$tmp/tamper-localfs.sh"

# remove the conf.db rm's "|| true" -- the optional-payload predicate that
# pins the masking must notice and fail on this copy. (Behaviourally the
# script has no set -e, so the static "2>/dev/null || true" pin is the one
# that catches this tamper; the live run above already pins that a failing
# rm cannot fail the action.)
sed -e 's# 2>/dev/null || true##' "$src" > "$tmp/tamper-nomask.sh"
assert_tamper "conf.db rm optional" chk_rm_optional "$tmp/tamper-nomask.sh"

# turn restart into stop-then-start (the pve-guests/pve-ha-* twin shape) --
# must break the start-only pin both statically and behaviourally.
awk '/^  restart\)/ { print
  print "    \"$0\" stop"; next }
     { print }' "$src" > "$tmp/tamper-restart.sh"
assert_tamper "restart start-only" chk_restart_start_only "$tmp/tamper-restart.sh"
make_runnable "$tmp/tamper-restart.sh"
run_action restart
if cmp -s "$ORDER_LOG" "$tmp/exp-restart"; then
  echo "FAIL: guard for restart-start-only is vacuous -- stop-then-start copy still ordered right"
  fail=1
fi

# insert a start-stop-daemon status block (daemon plumbing in a oneshot task)
awk '/^  status\)/ { print
  print "    start-stop-daemon --status --quiet --pidfile /run/pvenetcommit.pid"; next }
     { print }' "$src" > "$tmp/tamper-ssd.sh"
assert_tamper "no start-stop-daemon" chk_no_start_stop_daemon "$tmp/tamper-ssd.sh"
assert_tamper "no daemon plumbing"   chk_no_daemon_plumbing   "$tmp/tamper-ssd.sh"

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
echo "OK: init.d/pvenetcommit keeps its LSB oneshot contract, starts rm-conf.db-then-mv-interfaces.new and stops as a pure no-op, restarts start-only, never lets the conf.db removal fail the action, reports itself as a oneshot task, calls no daemon plumbing at all, exits 2 on a bad argument, and stays systemd-free"
