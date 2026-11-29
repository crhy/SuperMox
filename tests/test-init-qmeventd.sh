#!/usr/bin/env bash
# Behavioural test for init.d/qmeventd (task f361).
#
# init.d/qmeventd is a 59-line POSIX-sh sysvinit LSB init script with NO own
# test -- it is linted only by the generic tests/test-init-scripts.sh family
# guard. This is the offline LSB-contract guard for it.
#
# What this pins (the DISTINCT contract of qmeventd, unlike its siblings):
#   * LSB header: Provides qmeventd; Required-Start / Required-Stop "$local_fs";
#     Default-Start "2 3 4 5"; Default-Stop "0 1 6";
#   * sources /lib/lsb/init-functions;
#   * DAEMON=/usr/sbin/qmeventd, PIDFILE=/run/qmeventd.pid, NAME=qmeventd,
#     SOCKET=/var/run/qmeventd.sock;
#   * start is WRAPPED in the logpipe and qmeventd forks unless given
#     -f <socket>, so start MUST carry --background --make-pidfile and pass
#     "-f /var/run/qmeventd.sock" after -- (the daemon actually receives it);
#   * stop carries --remove-pidfile: the pidfile is --make-pidfile-generated,
#     so stop must remove it;
#   * qmeventd has NO reap-orphans call and NO bounded pidfile-alive confirm
#     loop (unlike other siblings) -- their ABSENCE is pinned too;
#   * reload|force-reload is "$0" restart; restart re-dispatches "$0" stop then
#     "$0" start; status uses start-stop-daemon --status --quiet --pidfile with
#     NO --user (its pidfile is root-owned), prints running/not and exits rc;
#   * an unknown argument prints the usage line and exits 2; the script ends
#     with a trailing `exit 0`; and nothing but the comment names the
#     qmeventd.service unit it was translated FROM (ZERO systemd is a hard
#     requirement, AGENTS.md / rule 5/10).
#
# The contract is checked twice: statically against the shipped file, and live
# by running the script offline against a scratch stub tree (supermox-logpipe,
# a start-stop-daemon that logs its exact arguments including
# --background/--make-pidfile/--remove-pidfile and then runs the --exec daemon
# with the arguments after --, and a fake /usr/sbin/qmeventd daemon) so the
# start/stop lifecycle and the socket/background/pidfile wiring are pinned.
# Finally, tamper self-tests drop --background --make-pidfile from start, drop
# --remove-pidfile from stop, insert a reap-orphans call plus an alive loop,
# insert systemctl, and turn the unknown-arg exit 2 into exit 0 -- each
# tampered copy MUST fail its matching assertion, proving this guard is not
# vacuous.
#
# start-stop-daemon is not installed on this machine, and the daemon/logpipe
# paths are absolute, so the lifecycle run uses a scratch copy of the script
# with those two absolute paths swapped for stubs. No root, no real /usr, no
# real qmeventd, no real unix socket.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/qmeventd"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-qmeventd.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin"

export ORDER_LOG="$tmp/order.log"
export STUB="$tmp/bin"

# --- stub tree: each one records what it was asked into the ordered log -------
# supermox-logpipe: drop the tag, then run the rest (start-stop-daemon).
cat > "$tmp/bin/supermox-logpipe" <<'EOF'
#!/bin/sh
printf 'logpipe-start\n' >> "${ORDER_LOG:?}"
shift
exec "$@"
EOF

# start-stop-daemon: log the EXACT arguments (--background/--make-pidfile/
# --remove-pidfile included), then on --start run the --exec program with the
# arguments after --, which is how -f <socket> reaches the daemon.
cat > "$tmp/bin/start-stop-daemon" <<'EOF'
#!/bin/sh
printf 'ssd:%s\n' "$*" >> "${ORDER_LOG:?}"
mode=""
exec_path=""
dashdash=0
daemon_args=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --start | --stop | --status) mode="${1#--}"; shift ;;
    --exec) exec_path="$2"; shift 2 ;;
    --) dashdash=1; shift ;;
    *)
      if [ "$dashdash" -eq 1 ]; then daemon_args="$daemon_args $1"; fi
      shift
      ;;
  esac
done
if [ "$mode" = start ] && [ -n "$exec_path" ]; then
  # shellcheck disable=SC2086
  "$exec_path" $daemon_args
fi
exit 0
EOF

# the fake qmeventd daemon (the script's $DAEMON): logs what it was invoked with.
cat > "$tmp/bin/qmeventd" <<'EOF'
#!/bin/sh
printf 'daemon:%s\n' "$*" >> "${ORDER_LOG:?}"
exit 0
EOF

chmod +x "$tmp/bin/supermox-logpipe" "$tmp/bin/start-stop-daemon" "$tmp/bin/qmeventd"

fail=0

# ===========================================================================
# contract predicates: return 0 when the file holds the contract, 1 when not.
# Each is run against the shipped file (must pass) and against a deliberately
# tampered copy (must fail), so the guard cannot be vacuous.
# ===========================================================================

chk_lsb_header() {
  f="$1"
  grep -qE '^# Provides:[[:space:]]+qmeventd$' "$f" || return 1
  grep -qE '^# Required-Start:[[:space:]]+\$local_fs$' "$f" || return 1
  grep -qE '^# Required-Stop:[[:space:]]+\$local_fs$' "$f" || return 1
  grep -qE '^# Default-Start:[[:space:]]+2 3 4 5$' "$f" || return 1
  grep -qE '^# Default-Stop:[[:space:]]+0 1 6$' "$f" || return 1
  return 0
}

chk_init_functions() {
  grep -qE '^[[:space:]]*\. +/lib/lsb/init-functions' "$1"
}

chk_daemon_pidfile_name_socket() {
  f="$1"
  grep -qE '^DAEMON=/usr/sbin/qmeventd$' "$f" || return 1
  grep -qE '^PIDFILE=/run/qmeventd\.pid$' "$f" || return 1
  grep -qE '^NAME=qmeventd$' "$f" || return 1
  grep -qE '^SOCKET=/var/run/qmeventd\.sock$' "$f" || return 1
  return 0
}

# start is logpipe-wrapped and MUST carry --background --make-pidfile (qmeventd
# forks unless given -f) and pass -f "$SOCKET" to the daemon after --.
chk_start_background_pidfile() {
  f="$1"
  grep -qE 'supermox-logpipe "\$NAME" start-stop-daemon --start --quiet --background --make-pidfile' "$f" || return 1
  grep -qE -- '--exec "\$DAEMON" -- -f "\$SOCKET"' "$f" || return 1
  grep -qE -- '--pidfile "\$PIDFILE"' "$f"
}

# stop MUST remove the --make-pidfile-generated pidfile.
chk_stop_remove_pidfile() {
  grep -qE -- '--stop --quiet --pidfile "\$PIDFILE" --remove-pidfile' "$1"
}

# qmeventd must NOT reap orphans (sibling daemons do; this one must not).
chk_no_reap() {
  ! grep -q 'reap-orphans' "$1"
}

# qmeventd must NOT carry the bounded pidfile-alive confirm loop other
# siblings use (tr-digits + kill -0 + bounded while on $i). Unlike
# spiceproxy/pvedaemon there is no such loop here -- pin its absence.
chk_no_alive_loop() {
  ! grep -qE "kill -0|tr -cd '0-9'|while \[ \"\\\$i\" -lt" "$1"
}

# reload|force-reload -> "$0" restart; restart -> "$0" stop then "$0" start.
chk_redispatch() {
  f="$1"
  grep -qE '^[[:space:]]*"\$0" restart$' "$f" || return 1
  grep -qE '^[[:space:]]*"\$0" stop$' "$f" || return 1
  grep -qE '^[[:space:]]*"\$0" start$' "$f" || return 1
}

# status cross-checks the root-owned pidfile WITHOUT an owner (--user) guard.
chk_status_no_user() {
  f="$1"
  grep -qE -- '--status[^-]*--quiet[^-]*--pidfile' "$f" || return 1
  ! grep -qE -- '--status.*--user' "$f"
}

chk_usage_line() {
  grep -qE 'Usage: \$0 \{start\|stop\|restart\|reload\|force-reload\|status\}' "$1"
}

chk_trailing_exit0() {
  [ "$(tail -n 1 "$1" | tr -d '[:space:]')" = "exit0" ]
}

# ZERO systemd: no systemctl/systemd/sd_notify/journalctl outside our own
# systemd-tmpfiles naming (same rule tests/test-init-scripts.sh enforces).
# The .service qmeventd was translated FROM is cited only in a comment.
chk_no_systemd() {
  ! sed 's/systemd-tmpfiles/SMXTMP/g' "$1" | grep -qE 'systemctl|systemd|sd_notify|journalctl'
}

# ===========================================================================
# offline lifecycle run: swap the two absolute paths for stubs, run an action,
# return its exit code; the ordered log shows exactly what it called.
# ===========================================================================
make_runnable() {
  cp "$1" "$tmp/qm.sh"
  sed -i -e "s#/usr/lib/supermox/supermox-logpipe#$STUB/supermox-logpipe#g" \
         -e "s#/usr/sbin/qmeventd#$STUB/qmeventd#g" "$tmp/qm.sh"
  # the repo ships init scripts non-executable (dh_installinit chmods at install),
  # but the restart branch re-dispatches through "$0", so the copy needs +x.
  chmod +x "$tmp/qm.sh"
}

run_action() {
  rm -f "$ORDER_LOG"
  local rc=0
  PATH="$STUB:$PATH" sh "$tmp/qm.sh" "$1" >"$tmp/out.log" 2>&1 || rc=$?
  return "$rc"
}

# Behavioural check for the unknown-argument contract: exit code must be 2.
usage_exits_2() {
  make_runnable "$1"
  rc=0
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

assert_ok "LSB header"                 chk_lsb_header               "$src"
assert_ok "init-functions source"      chk_init_functions           "$src"
assert_ok "DAEMON/PIDFILE/NAME/SOCKET" chk_daemon_pidfile_name_socket "$src"
assert_ok "start --background --make-pidfile + -f SOCKET" chk_start_background_pidfile "$src"
assert_ok "stop --remove-pidfile"      chk_stop_remove_pidfile      "$src"
assert_ok "no reap-orphans"            chk_no_reap                  "$src"
assert_ok "no alive loop"              chk_no_alive_loop            "$src"
assert_ok "reload/restart redispatch"  chk_redispatch               "$src"
assert_ok "status has no --user"       chk_status_no_user           "$src"
assert_ok "usage line"                 chk_usage_line               "$src"
assert_ok "trailing exit 0"            chk_trailing_exit0           "$src"
assert_ok "no systemd"                 chk_no_systemd               "$src"
make_runnable "$src"
if ! usage_exits_2 "$src"; then
  echo "FAIL: $src unknown argument did not exit 2"
  fail=1
fi

# ===========================================================================
# 2) offline lifecycle: start goes through the logpipe into start-stop-daemon
#    with --background --make-pidfile and the daemon actually receives
#    -f /var/run/qmeventd.sock; stop removes the pidfile. The ordered log
#    pins the exact arguments. This is what the stub tree pins.
# ===========================================================================
expect_order() { # $1 = action, $2 = expected log
  local rc=0
  run_action "$1" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: $1 exited $rc, expected 0"
    fail=1
  fi
  if ! cmp -s "$ORDER_LOG" "$2"; then
    echo "FAIL: $1 call order wrong: got ['$(tr '\n' '|' < "$ORDER_LOG")'], expected ['$(tr '\n' '|' < "$2")']"
    fail=1
  fi
}

start_line="ssd:--start --quiet --background --make-pidfile --pidfile /run/qmeventd.pid --exec $STUB/qmeventd -- -f /var/run/qmeventd.sock"
stop_line="ssd:--stop --quiet --pidfile /run/qmeventd.pid --remove-pidfile"
daemon_line="daemon:-f /var/run/qmeventd.sock"

{
  printf 'logpipe-start\n%s\n%s\n' "$start_line" "$daemon_line"
} > "$tmp/exp-start"
printf '%s\n' "$stop_line" > "$tmp/exp-stop"
{
  printf '%s\nlogpipe-start\n%s\n%s\n' "$stop_line" "$start_line" "$daemon_line"
} > "$tmp/exp-restart"
cp "$tmp/exp-restart" "$tmp/exp-reload"

expect_order start   "$tmp/exp-start"
expect_order stop    "$tmp/exp-stop"
expect_order reload  "$tmp/exp-reload"
expect_order restart "$tmp/exp-restart"

# status must reach start-stop-daemon with --status --quiet --pidfile and no --user
run_action status
if ! grep -qE "^ssd:--status --quiet --pidfile /run/qmeventd\.pid$" "$ORDER_LOG"; then
  echo "FAIL: status did not call start-stop-daemon --status --quiet --pidfile (got: $(grep '^ssd:' "$ORDER_LOG" || echo none))"
  fail=1
fi
if grep -q -- '--user' "$ORDER_LOG"; then
  echo "FAIL: qmeventd status cross-checks owner (--user); its pidfile is root-owned"
  fail=1
fi

# ===========================================================================
# 3) tamper self-tests: every tampered copy MUST break its matching predicate,
#    proving the guard above is not vacuous.
# ===========================================================================
assert_tamper() { # $1 = name, $2 = predicate fn, $3 = tampered file
  if "$2" "$3"; then
    echo "FAIL: guard for $1 is vacuous -- the tampered copy still passed"
    fail=1
  fi
}

# drop --background --make-pidfile from start (qmeventd would fork then)
sed 's/ --background --make-pidfile//' "$src" > "$tmp/tamper-nobg.sh"
assert_tamper "start --background --make-pidfile" chk_start_background_pidfile "$tmp/tamper-nobg.sh"

# drop --remove-pidfile from stop (a stale pidfile would linger in /run)
sed 's/ --remove-pidfile//' "$src" > "$tmp/tamper-noremove.sh"
assert_tamper "stop --remove-pidfile" chk_stop_remove_pidfile "$tmp/tamper-noremove.sh"

# insert a reap-orphans call and a bounded pidfile-alive confirm loop
# (sibling behaviour this script must NOT have)
awk '/supermox-logpipe/ && !d {
  print "    /usr/lib/supermox/supermox-reap-orphans \"$NAME\" \"$PIDFILE\""
  print "    i=0; while [ \"$i\" -lt 10 ]; do kill -0 $(cat \"$PIDFILE\") || break; i=$((i + 1)); done"
  d=1
} { print }' "$src" > "$tmp/tamper-reap.sh"
assert_tamper "no reap-orphans" chk_no_reap      "$tmp/tamper-reap.sh"
assert_tamper "no alive loop"   chk_no_alive_loop "$tmp/tamper-reap.sh"

# insert a systemctl call (systemd would appear)
awk '/^SOCKET=/ && !d { print; print "systemctl is-active qmeventd"; d=1; next } { print }' \
  "$src" > "$tmp/tamper-sysd.sh"
assert_tamper "no systemd" chk_no_systemd "$tmp/tamper-sysd.sh"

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
echo "OK: init.d/qmeventd keeps its LSB contract, starts qmeventd in the background with -f /var/run/qmeventd.sock under --make-pidfile, removes the pidfile on stop, never reaps or confirms liveness, reloads/restarts/status correctly, exits 2 on a bad argument, and stays systemd-free"
