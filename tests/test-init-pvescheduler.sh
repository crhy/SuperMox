#!/usr/bin/env bash
set -euo pipefail

# tests/test-init-pvescheduler.sh — init.d/pvescheduler is the POSIX-sh LSB
# sysvinit init script for the PVE scheduler (the daemon that runs the periodic
# pvescheduler cron/scheduler jobs; /usr/bin/pvescheduler forks a master that
# writes the root-owned /run/pvescheduler.pid). It must:
#   (a) carry the LSB runlevel contract: Provides pvescheduler, Required-Start/Stop
#       pve-cluster (the scheduler rides the cluster stack), Should-Start/Stop
#       pve-guests, Default-Start 2 3 4 5, Default-Stop 0 1 6,
#       Short-Description "PVE scheduler";
#   (b) source /lib/lsb/init-functions and export PVE_SYSV_INIT=1 so PVE::Daemon
#       treats the run as init-started (patches/pve-common/0003) instead of
#       re-execing /etc/init.d/pvescheduler in a loop;
#   (c) pin the daemon binary and pidfile it manages: DAEMON=/usr/bin/pvescheduler,
#       PIDFILE=/run/pvescheduler.pid, NAME=pvescheduler;
#   (d) in start, launch the daemon through the FULL path
#       /usr/lib/supermox/supermox-logpipe "$NAME" "$DAEMON" start and report
#       the exit code with log_end_msg $? — like pvestatd and unlike
#       spiceproxy/rrdcached this daemon has NO supermox-reap-orphans step and
#       NO bounded pidfile-alive confirm loop (a forking one-shot scheduler
#       leaves no workers behind and SuperMox does not invent a confirm the
#       script does not do);
#   (e) stop = the daemon binary's own stop, restart = "$0" stop then "$0"
#       start, reload|force-reload = the daemon binary's restart, each reported
#       with log_end_msg $?;
#   (f) status pins start-stop-daemon --status --quiet --pidfile "$PIDFILE"
#       WITHOUT --user (the pidfile is root-owned, so no owner cross-check is
#       needed or wanted), reports "$NAME is running"/"$NAME is not running"
#       from rc and exits with rc; an unknown argument prints the usage line
#       and exits 2;
#   (g) end with exit 0 and never name systemd/systemctl/sd_notify/journalctl
#       (rule 5/10: SuperMox is sysvinit-only); the unit it was translated FROM
#       is only cited in a comment.
#
# The script is POSIX sh, so it runs under dash when dash is available (the
# target's /bin/sh) and under /bin/sh otherwise. The lifecycle runs scratch
# copies whose absolute system paths point at stub binaries under
# build/init-pvescheduler/ (trap-cleaned; init.d/pvescheduler itself is NEVER
# edited): a supermox-logpipe stub that logs and then execs the daemon
# command, a fake /usr/bin/pvescheduler binary that backgrounds and writes its
# own pid to the scratch pidfile (what the real forking master does), and a
# start-stop-daemon stub honouring --status against a live pidfile. The
# lifecycle probes (start/status/stop/reload/restart/unknown-arg) pin the
# ORDERED action log and the exact start-stop-daemon invocation. The guard
# predicates run against the real script, and every tampered scratch copy
# (step 3) must fail its matching assertion — dropping the logpipe start,
# weakening the log_end_msg plumbing, adding a bogus supermox-reap-orphans
# call, adding a bogus pidfile-alive confirm loop, dropping the pidfile from
# the status call, adding a bogus --user, flipping the running/not-running
# messages, making an unknown argument exit 0, inserting a systemctl call —
# proving the guard is not vacuous.

cd "$(dirname "$0")/.."

script="init.d/pvescheduler"
if [ ! -f "$script" ]; then
  echo "FAIL: $script missing"
  exit 1
fi

if [ ! -r /lib/lsb/init-functions ]; then
  echo "SKIP"
  exit 0
fi

if [ -x /usr/bin/dash ]; then
  sh_bin=/usr/bin/dash
else
  sh_bin=/bin/sh
fi

# --- guard predicates (run against the real script and against tampered copies)
has_lsb_header() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Default-Start:[[:space:]]+2 3 4 5$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Default-Stop:[[:space:]]+0 1 6$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Start:[[:space:]]+pve-cluster$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Stop:[[:space:]]+pve-cluster$' "$1"
}

has_provides_line() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Provides:[[:space:]]+pvescheduler$' "$1"
}

has_should_lines() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Should-Start:[[:space:]]+pve-guests$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Should-Stop:[[:space:]]+pve-guests$' "$1"
}

has_short_description() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Short-Description:[[:space:]]+PVE scheduler$' "$1"
}

sources_init_functions() {
  grep -Eq '^[[:space:]]*\. /[a-z/]*lsb/init-functions' "$1"
}

exports_sysv_init() {
  grep -Eq '^[[:space:]]*export PVE_SYSV_INIT=1$' "$1"
}

pins_daemon_binary() {
  grep -Fq 'DAEMON=/usr/bin/pvescheduler' "$1" &&
    grep -Fq 'PIDFILE=/run/pvescheduler.pid' "$1" &&
    grep -Eq '^[[:space:]]*NAME=pvescheduler$' "$1"
}

dispatches_actions() {
  grep -Eq '^[[:space:]]*start\)' "$1" &&
    grep -Eq '^[[:space:]]*stop\)' "$1" &&
    grep -Eq '^[[:space:]]*restart\)' "$1" &&
    grep -Eq '^[[:space:]]*status\)' "$1" &&
    grep -Eq 'reload\|force-reload\)' "$1"
}

# the logpipe start is spelled with its FULL absolute path (the init script
# runs from insserv with a stripped PATH, so a bare helper name would miss);
# shellcheck disable=SC2016  # the "$NAME" "$DAEMON" below is a literal
pins_logpipe_start() {
  grep -Fq '/usr/lib/supermox/supermox-logpipe "$NAME" "$DAEMON" start' "$1"
}

# like pvestatd and unlike spiceproxy/rrdcached, pvescheduler has NO
# reap-orphans step: a forking one-shot scheduler leaves no orphan workers.
pins_no_reap_helper() {
  ! grep -Fq 'supermox-reap-orphans' "$1"
}

# ... and NO bounded pidfile-alive confirm loop (the pveproxy/spiceproxy
# confirm is for a socket-activated api proxy whose master can die right after
# a successful logpipe start; a scheduler has no such race, so SuperMox does
# not invent a confirm the script does not do).
pins_no_alive_confirm_loop() {
  ! grep -Fq "tr -cd '0-9'" "$1" &&
    ! grep -Eq 'while \[ "\$i"' "$1"
}

# start/stop/reload all report the command's exit code, never a hard-coded 0.
pins_log_end_msg_plumbing() {
  [ "$(grep -cF 'log_end_msg $?' "$1")" -eq 3 ]
}

pins_msg_labels() {
  # shellcheck disable=SC2016  # "$NAME" is a literal in the init script
  grep -Fq 'log_begin_msg "Starting $NAME"' "$1" &&
    grep -Fq 'log_begin_msg "Stopping $NAME"' "$1" &&
    grep -Fq 'log_begin_msg "Reloading $NAME"' "$1"
}

# the pidfile is root-owned: status needs NO --user owner cross-check (unlike
# pveproxy/spiceproxy's www-data pidfile) and must not add one.
# shellcheck disable=SC2016  # "$PIDFILE" is a literal in the init script
pins_plain_status() {
  grep -Fq 'start-stop-daemon --status --quiet --pidfile "$PIDFILE"' "$1" &&
    ! grep -Fq -- '--user' "$1"
}

# shellcheck disable=SC2016  # "$NAME" "$rc" are literals in the init script
pins_status_messages() {
  grep -Fq 'log_success_msg "$NAME is running"' "$1" &&
    grep -Fq 'log_failure_msg "$NAME is not running"' "$1" &&
    grep -Fq 'exit "$rc"' "$1"
}

has_usage_line_and_exit_2() {
  grep -Fq '{start|stop|restart|reload|force-reload|status}' "$1" &&
    grep -Eq '^[[:space:]]*exit 2$' "$1"
}

ends_with_exit_0() {
  tail -n 1 "$1" | grep -qx 'exit 0'
}

names_no_systemd() {
  ! grep -Eqi 'systemctl|systemd|sd_notify|journalctl' "$1"
}

cites_unit_in_comment() {
  grep -Eq 'pvescheduler\.service' "$1"
}

fail=0
LAST_RC=0

assert() { # assert <desc> <predicate...>
  local desc="$1"
  shift
  if ! "$@"; then
    echo "FAIL: $script: $desc"
    fail=1
  fi
}

order_check() { # order_check <first pattern> <second pattern> <desc>
  local a b
  a=$(grep -nF -- "$1" "$SMX_LOG" | head -1 | cut -d: -f1)
  b=$(grep -nF -- "$2" "$SMX_LOG" | head -1 | cut -d: -f1)
  if [ -z "$a" ] || [ -z "$b" ] || [ "$a" -ge "$b" ]; then
    echo "FAIL: $script: $3"
    printf '    log : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
    return 1
  fi
  return 0
}

pidfile_alive() {
  [ -s "$root/pidfile" ] && kill -0 "$(cat "$root/pidfile")" 2>/dev/null
}

# --- syntax check ------------------------------------------------------------
if ! "$sh_bin" -n "$script"; then
  echo "FAIL: $script does not parse under $sh_bin"
  fail=1
fi

# --- the contract the real script must keep ---------------------------------
assert "LSB header missing runlevel contract (2 3 4 5 / 0 1 6 / pve-cluster)" \
  has_lsb_header "$script"
assert "LSB header does not Provide pvescheduler" has_provides_line "$script"
assert "LSB header does not Should-Start/Stop pve-guests" has_should_lines "$script"
assert "LSB header does not Short-Description PVE scheduler" has_short_description "$script"
assert "does not source /lib/lsb/init-functions" sources_init_functions "$script"
assert "does not export PVE_SYSV_INIT=1" exports_sysv_init "$script"
assert "does not pin DAEMON=/usr/bin/pvescheduler, PIDFILE=/run/pvescheduler.pid, NAME=pvescheduler" \
  pins_daemon_binary "$script"
assert "does not dispatch start/stop/restart/reload|force-reload/status cases" \
  dispatches_actions "$script"
assert "does not launch the daemon through the full-path /usr/lib/supermox/supermox-logpipe at start" \
  pins_logpipe_start "$script"
assert "calls supermox-reap-orphans (this daemon must not)" pins_no_reap_helper "$script"
assert "has a bounded pidfile-alive confirm loop (this daemon must not)" \
  pins_no_alive_confirm_loop "$script"
assert "does not report the start/stop/reload exit codes with log_end_msg \$?" \
  pins_log_end_msg_plumbing "$script"
assert "does not label the actions Starting/Stopping/Reloading \$NAME" \
  pins_msg_labels "$script"
assert "status does not use the plain --status --quiet --pidfile call WITHOUT --user" \
  pins_plain_status "$script"
assert "status does not report running/not-running and exit \"\$rc\"" \
  pins_status_messages "$script"
assert "unknown argument does not print the usage line and exit 2" \
  has_usage_line_and_exit_2 "$script"
assert "script does not end with exit 0" ends_with_exit_0 "$script"
assert "names systemd or systemctl" names_no_systemd "$script"
assert "does not cite the unit it was translated from in a comment" \
  cites_unit_in_comment "$script"

# --- stub scratch tree -------------------------------------------------------
root="$(pwd)/build/init-pvescheduler"
rm -rf "$root"
mkdir -p "$root/bin"
cleanup() {
  if [ -e "$root/pidfile" ]; then
    kill "$(cat "$root/pidfile")" 2>/dev/null || true
  fi
  rm -rf "$root"
}
trap cleanup EXIT

SMX_LOG="$root/smx.log"
OUT="$root/out"
export SMX_LOG
export FAKE_PIDFILE="$root/pidfile"

# supermox-logpipe stub: logs, then execs TAG CMD ARGS like the real helper.
cat >"$root/bin/supermox-logpipe" <<'EOF'
#!/bin/sh
printf 'logpipe %s\n' "$*" >>"$SMX_LOG"
# TAG CMD ARGS...: like the real helper, drop the tag then run CMD ARGS.
shift
exec "$@"
EOF
# start-stop-daemon stub: logs the full invocation, honours --status against a
# live pidfile. It never sees --user here (the root-owned pvescheduler pidfile
# needs no owner cross-check), but parses it so a tampered copy is visible.
cat >"$root/bin/start-stop-daemon" <<'EOF'
#!/bin/sh
printf 'ssd %s\n' "$*" >>"$SMX_LOG"
mode=""
pidfile=""
while [ $# -gt 0 ]; do
  case "$1" in
    --status) mode=status; shift ;;
    --quiet) shift ;;
    --pidfile) pidfile=${2:-}; shift 2 ;;
    --user) shift 2 ;;
    *) shift ;;
  esac
done
if [ "$mode" = status ]; then
  if [ -n "$pidfile" ] && [ -s "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
    exit 0
  fi
  exit 1
fi
exit 0
EOF
# fake /usr/bin/pvescheduler: the forking master's offline stand-in. start
# backgrounds and writes its own pid to the pidfile (what the real master
# does); stop signals it down and removes the pidfile; restart is logged.
cat >"$root/daemon" <<'EOF'
#!/bin/sh
printf 'daemon %s\n' "$*" >>"$SMX_LOG"
action=${1:-}
pidfile=${FAKE_PIDFILE:-}
case "$action" in
  start)
    ( while :; do sleep 1; done ) &
    printf '%s\n' "$!" >"$pidfile"
    ;;
  stop)
    if [ -n "$pidfile" ] && [ -s "$pidfile" ]; then
      pid=$(cat "$pidfile")
      kill "$pid" 2>/dev/null || true
      i=0
      while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 50 ]; do
        sleep 0.1
        i=$((i + 1))
      done
      rm -f "$pidfile"
    fi
    ;;
  restart) : ;;
esac
exit 0
EOF
chmod 0755 "$root/bin/supermox-logpipe" "$root/bin/start-stop-daemon" "$root/daemon"

PATH="$root/bin:$PATH"
export PATH

make_copy() { # make_copy <from-script> <to-copy>: absolute paths -> stubs
  sed -e "s#^DAEMON=.*#DAEMON=\"$root/daemon\"#" \
    -e "s#^PIDFILE=.*#PIDFILE=\"$root/pidfile\"#" \
    -e "s#/usr/lib/supermox/supermox-logpipe#\"$root/bin/supermox-logpipe\"#g" \
    "$1" >"$2"
  # the restart case re-dispatches "$0", so the copy must be executable.
  chmod 0755 "$2"
}

copy="$root/init-copy"
make_copy "$script" "$copy"

run_copy() { # run_copy <copy> <args...>
  local copy="$1"
  shift
  local rc=0
  : >"$SMX_LOG"
  "$sh_bin" "$copy" "$@" >"$OUT" 2>&1 || rc=$?
  LAST_RC=$rc
}

teardown_daemon() { # kill a leftover stub daemon from a tamper start
  if [ -e "$root/pidfile" ]; then
    kill "$(cat "$root/pidfile")" 2>/dev/null || true
    rm -f "$root/pidfile"
  fi
}

# --- start: the daemon launched through supermox-logpipe, no reaping ---------
run_copy "$copy" start
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script start exits $LAST_RC"
  fail=1
fi
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: $script start of a live daemon reports failure"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
if ! grep -qF 'logpipe pvescheduler' "$SMX_LOG"; then
  echo "FAIL: $script start does not launch the daemon through supermox-logpipe"
  printf '    log : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi
if grep -qF 'reap' "$SMX_LOG"; then
  echo "FAIL: $script start calls supermox-reap-orphans (this daemon must not)"
  printf '    log : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi
if ! pidfile_alive; then
  echo "FAIL: $script start did not leave a live master pid in the pidfile"
  fail=1
fi

# --- status: live daemon exits 0 with the PLAIN pidfile-only call ------------
want_ssd="ssd --status --quiet --pidfile $root/pidfile"
run_copy "$copy" status
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script status of a running daemon exits $LAST_RC"
  fail=1
fi
if ! grep -Fxq -e "$want_ssd" "$SMX_LOG"; then
  echo "FAIL: $script status does not use the plain pidfile-only status call"
  printf '    want: %s\n' "$want_ssd"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi
if ! grep -qF 'pvescheduler is running' "$OUT"; then
  echo "FAIL: $script status of a live daemon does not report it running"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# --- stop: the daemon's own stop ---------------------------------------------
run_copy "$copy" stop
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script stop exits $LAST_RC"
  fail=1
fi
if ! grep -Fxq 'daemon stop' "$SMX_LOG"; then
  echo "FAIL: $script stop does not go through the daemon binary's stop"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi
if [ -e "$root/pidfile" ]; then
  echo "FAIL: $script stop left the pidfile behind"
  fail=1
fi

# --- status of a stopped daemon exits non-zero --------------------------------
run_copy "$copy" status
if [ "$LAST_RC" -eq 0 ]; then
  echo "FAIL: $script status of a stopped daemon exits 0"
  fail=1
fi
if ! grep -qF 'pvescheduler is not running' "$OUT"; then
  echo "FAIL: $script status of a stopped daemon does not report it stopped"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# --- reload|force-reload: the daemon binary's own restart ---------------------
run_copy "$copy" reload
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script reload exits $LAST_RC"
  fail=1
fi
if ! grep -Fxq 'daemon restart' "$SMX_LOG"; then
  echo "FAIL: $script reload does not go through the daemon binary's restart"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi

# --- restart: stop through start ----------------------------------------------
run_copy "$copy" restart
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script restart exits $LAST_RC"
  fail=1
fi
order_check 'daemon stop' 'logpipe pvescheduler' \
  "restart does not stop through the daemon before re-launching it" || fail=1
if ! pidfile_alive; then
  echo "FAIL: $script restart did not leave a live master pid in the pidfile"
  fail=1
fi
run_copy "$copy" stop

# --- an unknown argument prints the usage line and exits 2 --------------------
usage_arg_rc=0
usage_out="$("$sh_bin" "$copy" bogus-arg 2>&1)" || usage_arg_rc=$?
if [ "$usage_arg_rc" -ne 2 ]; then
  echo "FAIL: $script exits $usage_arg_rc (not 2) on an unknown argument"
  fail=1
fi
if ! printf '%s\n' "$usage_out" |
  grep -qF '{start|stop|restart|reload|force-reload|status}'; then
  echo "FAIL: $script does not print its usage line for an unknown argument"
  fail=1
fi

# --- tamper self-tests: each tampered copy must fail one guard (not vacuous) --
# drop the logpipe start from the start case: the daemon never comes up, yet
# the action still reports done.
sed '/supermox-logpipe/d' "$script" >"$root/tamper-src-no-logpipe"
if pins_logpipe_start "$root/tamper-src-no-logpipe"; then
  echo "FAIL: tamper: dropping the logpipe start still passes the start-pin guard"
  fail=1
fi
make_copy "$root/tamper-src-no-logpipe" "$root/tamper-no-logpipe"
run_copy "$root/tamper-no-logpipe" start
teardown_daemon
if grep -qF 'logpipe pvescheduler' "$SMX_LOG"; then
  echo "FAIL: tamper: a start without the logpipe launch still logs one"
  fail=1
fi

# weaken the log_end_msg plumbing: hard-code 0 instead of the command's rc and
# a failed logpipe start would be reported as done.
sed 's/log_end_msg \$/log_end_msg 0/' "$script" >"$root/tamper-src-logend-hard"
if pins_log_end_msg_plumbing "$root/tamper-src-logend-hard"; then
  echo "FAIL: tamper: hard-coding log_end_msg 0 still passes the exit-code plumbing guard"
  fail=1
fi

# add a bogus supermox-reap-orphans call: this forking one-shot scheduler
# leaves no orphan workers, so the reap step the guarded rrdcached/spiceproxy/
# pveproxy scripts run must not appear here.
cp "$script" "$root/tamper-src-add-reap"
printf '%s\n' '    supermox-reap-orphans "$NAME" "$PIDFILE"' \
  >>"$root/tamper-src-add-reap"
if pins_no_reap_helper "$root/tamper-src-add-reap"; then
  echo "FAIL: tamper: adding a supermox-reap-orphans call still passes the no-reap guard"
  fail=1
fi

# add a bogus bounded pidfile-alive confirm loop: a scheduler master has no
# socket-activation race, so the confirm must never be invented here.
cp "$script" "$root/tamper-src-add-alive-loop"
printf '%s\n' 'i=0' \
  'while [ "$i" -lt 100 ]; do' \
  "  tr -cd '0-9' < \"\$PIDFILE\" | grep -q . && kill -0 \"\$(cat \"\$PIDFILE\")\" && break" \
  '  sleep 0.1' \
  '  i=$((i + 1))' \
  'done' \
  >>"$root/tamper-src-add-alive-loop"
if pins_no_alive_confirm_loop "$root/tamper-src-add-alive-loop"; then
  echo "FAIL: tamper: adding a pidfile-alive confirm loop still passes the no-loop guard"
  fail=1
fi

# drop the pidfile from the status call: status would check an arbitrary
# process instead of the master in the pidfile.
sed 's/--status --quiet --pidfile "\$PIDFILE"/--status --quiet/' "$script" >"$root/tamper-src-status-nopidfile"
if pins_plain_status "$root/tamper-src-status-nopidfile"; then
  echo "FAIL: tamper: dropping the pidfile from the status call still passes the status guard"
  fail=1
fi

# add a bogus --user owner cross-check: the pidfile is root-owned, so the
# cross-check is wrong here (and start-stop-daemon would then check the wrong
# process owner).
sed 's/--status --quiet --pidfile "\$PIDFILE"/--status --quiet --pidfile "$PIDFILE" --user www-data/' \
  "$script" >"$root/tamper-src-status-user"
if pins_plain_status "$root/tamper-src-status-user"; then
  echo "FAIL: tamper: adding a bogus --user to the status call still passes the status guard"
  fail=1
fi

# flip the running message: a live daemon would report "stopped".
sed 's/log_success_msg "\$NAME is running"/log_success_msg "$NAME is stopped"/' \
  "$script" >"$root/tamper-src-msg-flip"
if pins_status_messages "$root/tamper-src-msg-flip"; then
  echo "FAIL: tamper: flipping the running message still passes the status-message guard"
  fail=1
fi
make_copy "$root/tamper-src-msg-flip" "$root/tamper-msg-flip"
run_copy "$root/tamper-msg-flip" start
run_copy "$root/tamper-msg-flip" status
teardown_daemon
if grep -qF 'pvescheduler is running' "$OUT"; then
  echo "FAIL: tamper: a flipped running message still reports running like the real script"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# an unknown argument exiting 0 instead of 2 hides an insserv/rc typo.
sed 's/^    exit 2$/    exit 0/' "$script" >"$root/tamper-src-usage-exit0"
make_copy "$root/tamper-src-usage-exit0" "$root/tamper-usage-exit0"
usage_arg_rc=0
usage_out="$("$sh_bin" "$root/tamper-usage-exit0" bogus-arg 2>&1)" || usage_arg_rc=$?
if [ "$usage_arg_rc" -eq 2 ]; then
  echo "FAIL: tamper: an unknown argument still exits 2 after the usage guard was moved to exit 0"
  fail=1
fi

# a systemctl call anywhere fails the no-systemd guard (rule 5/10).
tam="$root/tamper-systemctl"
cp "$script" "$tam"
printf 'systemctl restart pvescheduler\n' >>"$tam"
if names_no_systemd "$tam"; then
  echo "FAIL: tamper: inserting a systemctl call still passes the no-systemd guard"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/pvescheduler is a sysvinit LSB init script: runlevel and Provides contract, Should-Start/Stop pve-guests, Short-Description PVE scheduler, init-functions + PVE_SYSV_INIT, daemon binary and pidfile pinned, full-path logpipe-only start with no reap-orphans and no pidfile-alive confirm loop, log_end_msg \$? plumbing, restart=stop+start, reload=daemon restart, plain root-owned-pidfile status without --user, usage exit 2, trailing exit 0, no systemd"
