#!/usr/bin/env bash
set -euo pipefail

# tests/test-init-pveproxy.sh — init.d/pveproxy is the POSIX-sh LSB sysvinit
# init script for the PVE API Proxy Server (the https daemon on *:8006;
# /usr/bin/pveproxy setuid's its master to www-data and writes
# /run/pveproxy/pveproxy.pid under the www-data-owned /run/pveproxy dir). It must:
#   (a) carry the LSB runlevel contract: Provides pveproxy, Required-Start/Stop
#       pve-cluster pvedaemon ssh (the proxy needs the cluster store, the
#       pvedaemon it proxies and the ssh it is usually reached through),
#       Default-Start 2 3 4 5, Default-Stop 0 1 6,
#       Short-Description "PVE API Proxy Server";
#   (b) source /lib/lsb/init-functions and export PVE_SYSV_INIT=1 so PVE::Daemon
#       treats the run as init-started (patches/pve-common/0003) instead of
#       re-execing /etc/init.d/pveproxy in a loop;
#   (c) pin the daemon binary and pidfile it manages: DAEMON=/usr/bin/pveproxy,
#       PIDFILE=/run/pveproxy/pveproxy.pid, NAME=pveproxy;
#   (d) in start, reap the orphans a crashed master leaves holding *:8006
#       BEFORE the launch, run the pvecm updatecerts pre-start (the unit's
#       ExecStartPre) so the TLS cert exists before the master binds, then
#       launch through the FULL path /usr/lib/supermox/supermox-logpipe
#       "$NAME" "$DAEMON" start; in stop reap the workers the master's own stop
#       did not reach AFTER that stop (both halves of the reap);
#   (e) confirm the pidfile pid is alive in a bounded loop (100 iterations at
#       0.1s, `tr -cd '0-9' < "$PIDFILE"` + kill -0) and set rc=1 when the
#       logpipe start returned 0 yet no live master ever appeared;
#   (f) restart re-dispatches stop then start, reload|force-reload goes through
#       the daemon binary's own restart; status cross-checks the process owner
#       (`start-stop-daemon --status ... --user www-data` — the pidfile is
#       www-data-owned and start-stop-daemon refuses to trust a non-root pidfile
#       without it, exactly the cross-check the spiceproxy guard cites); an
#       unknown argument prints the usage line and exits 2;
#   (g) end with exit 0 and never name systemd/systemctl/sd_notify/journalctl
#       (rule 5/10: SuperMox is sysvinit-only); the unit it was translated FROM
#       is only cited in a comment.
#
# The script is POSIX sh, so it runs under dash when dash is available (the
# target's /bin/sh) and under /bin/sh otherwise. The lifecycle runs scratch
# copies whose absolute system paths point at stub binaries under
# build/init-pveproxy/ (trap-cleaned; init.d/pveproxy itself is NEVER
# edited): a supermox-reap-orphans stub that logs its invocation without
# killing anything, a supermox-logpipe stub that logs and then execs the
# daemon command, a fake /usr/bin/pveproxy binary that backgrounds and writes
# its own pid to the scratch pidfile (what the real forking master does), and a
# start-stop-daemon stub honouring --status against a live pidfile. The pvecm
# updatecerts and pveupdate calls stay at their absolute system paths and fall
# through to the script's own `|| true`. The lifecycle probes
# (start/status/stop/reload/restart/unknown-arg, plus a start that never brings
# up a master) pin the ORDERED action log. The guard predicates run against the
# real script, and every tampered scratch copy (step 4) must fail its matching
# assertion — dropping the reap-orphans-before-launch, dropping the pidfile-alive
# confirmation loop, dropping the pvecm updatecerts pre-start, weakening the
# status --user cross-check, flipping the running/not-running messages, making
# an unknown argument exit 0, inserting a systemctl call — proving the guard is
# not vacuous.

cd "$(dirname "$0")/.."

script="init.d/pveproxy"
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
# shellcheck disable=SC2016  # the \$PIDFILE in the patterns below is a literal
has_lsb_header() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Default-Start:[[:space:]]+2 3 4 5$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Default-Stop:[[:space:]]+0 1 6$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Start:[[:space:]]+pve-cluster pvedaemon ssh$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Stop:[[:space:]]+pve-cluster pvedaemon ssh$' "$1"
}

has_provides_line() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Provides:[[:space:]]+pveproxy$' "$1"
}

has_short_description() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Short-Description:[[:space:]]+PVE API Proxy Server$' "$1"
}

sources_init_functions() {
  grep -Eq '^[[:space:]]*\. /[a-z/]*lsb/init-functions' "$1"
}

exports_sysv_init() {
  grep -Eq '^[[:space:]]*export PVE_SYSV_INIT=1$' "$1"
}

pins_daemon_binary() {
  grep -Fq 'DAEMON=/usr/bin/pveproxy' "$1" &&
    grep -Fq 'PIDFILE=/run/pveproxy/pveproxy.pid' "$1" &&
    grep -Eq '^[[:space:]]*NAME=pveproxy$' "$1"
}

dispatches_actions() {
  grep -Eq '^[[:space:]]*start\)' "$1" &&
    grep -Eq '^[[:space:]]*stop\)' "$1" &&
    grep -Eq '^[[:space:]]*restart\)' "$1" &&
    grep -Eq '^[[:space:]]*status\)' "$1" &&
    grep -Eq 'reload\|force-reload\)' "$1"
}

# both halves of the reap: once in start BEFORE the launch (a crashed master
# leaves `pveproxy worker` orphans holding *:8006) and once in stop AFTER the
# daemon's own stop (a worker the master's stop did not reach).
pins_reap_helper_both() {
  [ "$(grep -cF 'supermox-reap-orphans "$NAME" "$PIDFILE"' "$1")" -eq 2 ]
}

pins_pvecm_prestart() {
  grep -Fq '/usr/bin/pvecm updatecerts --silent || true' "$1"
}

pins_logpipe_start() {
  grep -Fq '/usr/lib/supermox/supermox-logpipe "$NAME" "$DAEMON" start' "$1"
}

pins_alive_confirm_loop() {
  grep -Fq 'while [ "$i" -lt 100 ]' "$1" &&
    grep -Fq 'sleep 0.1' "$1" &&
    grep -Fq "tr -cd '0-9' < \"\$PIDFILE\"" "$1" &&
    grep -Fq 'kill -0' "$1" &&
    grep -Eq '(^|[^[:alnum:]_])rc=1([[:space:];]|$)' "$1"
}

has_status_owner_crosscheck() {
  grep -Fq 'start-stop-daemon --status --quiet --pidfile "$PIDFILE" --user www-data' "$1"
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
  grep -Eq 'pveproxy\.service' "$1"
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
assert "LSB header missing runlevel contract (2 3 4 5 / 0 1 6 / pve-cluster pvedaemon ssh)" \
  has_lsb_header "$script"
assert "LSB header does not Provide pveproxy" has_provides_line "$script"
assert "LSB header does not Short-Description PVE API Proxy Server" has_short_description "$script"
assert "does not source /lib/lsb/init-functions" sources_init_functions "$script"
assert "does not export PVE_SYSV_INIT=1" exports_sysv_init "$script"
assert "does not pin DAEMON=/usr/bin/pveproxy, PIDFILE=/run/pveproxy/pveproxy.pid, NAME=pveproxy" \
  pins_daemon_binary "$script"
assert "does not dispatch start/stop/restart/reload|force-reload/status cases" \
  dispatches_actions "$script"
assert "does not call supermox-reap-orphans with the service NAME and pidfile in BOTH start and stop" \
  pins_reap_helper_both "$script"
assert "does not run /usr/bin/pvecm updatecerts --silent || true before the launch" \
  pins_pvecm_prestart "$script"
assert "does not launch the daemon through the full-path /usr/lib/supermox/supermox-logpipe at start" \
  pins_logpipe_start "$script"
assert "does not confirm the pidfile pid in a bounded 100x0.1s alive loop setting rc=1" \
  pins_alive_confirm_loop "$script"
assert "status does not cross-check the process owner (start-stop-daemon --status ... --user www-data)" \
  has_status_owner_crosscheck "$script"
assert "status does not report running/not-running and exit \"\$rc\"" \
  pins_status_messages "$script"
assert "unknown argument does not print the usage line and exit 2" \
  has_usage_line_and_exit_2 "$script"
assert "script does not end with exit 0" ends_with_exit_0 "$script"
assert "names systemd or systemctl" names_no_systemd "$script"
assert "does not cite the unit it was translated from in a comment" \
  cites_unit_in_comment "$script"

# --- stub scratch tree -------------------------------------------------------
root="$(pwd)/build/init-pveproxy"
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

# supermox-reap-orphans stub: logs the invocation into the ordered action log
# and never kills anything (the real helper only acts when the master is dead).
cat >"$root/bin/supermox-reap-orphans" <<'EOF'
#!/bin/sh
printf 'reap %s\n' "$*" >>"$SMX_LOG"
exit 0
EOF
# supermox-logpipe stub: logs, then execs TAG CMD ARGS like the real helper.
cat >"$root/bin/supermox-logpipe" <<'EOF'
#!/bin/sh
printf 'logpipe %s\n' "$*" >>"$SMX_LOG"
# TAG CMD ARGS...: like the real helper, drop the tag then run CMD ARGS.
shift
exec "$@"
EOF
# start-stop-daemon stub: logs the full invocation, honours --status against a
# live pidfile (what the real one does only after the --user cross-check).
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
# fake /usr/bin/pveproxy: the forking master's offline stand-in. start
# backgrounds and writes its own pid to the pidfile (what the real master
# does); stop signals it down and removes the pidfile; restart is logged, the
# running master is left alone; DAEMON_NO_MASTER=1 models a start that
# returns 0 yet never brings up a live master (the socket still bound).
cat >"$root/daemon" <<'EOF'
#!/bin/sh
printf 'daemon %s\n' "$*" >>"$SMX_LOG"
action=${1:-}
pidfile=${FAKE_PIDFILE:-}
case "$action" in
  start)
    if [ "${DAEMON_NO_MASTER:-0}" = 1 ]; then exit 0; fi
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
chmod 0755 "$root/bin/supermox-reap-orphans" "$root/bin/supermox-logpipe" \
  "$root/bin/start-stop-daemon" "$root/daemon"

PATH="$root/bin:$PATH"
export PATH

make_copy() { # make_copy <from-script> <to-copy>: absolute paths -> stubs
  sed -e "s#^DAEMON=.*#DAEMON=\"$root/daemon\"#" \
    -e "s#^PIDFILE=.*#PIDFILE=\"$root/pidfile\"#" \
    -e "s#^NAME=.*#NAME=pveproxy#" \
    -e "s#/usr/lib/supermox/supermox-reap-orphans#\"$root/bin/supermox-reap-orphans\"#g" \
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

run_copy_no_master() { # run_copy_no_master <copy>: start with no live master
  local copy="$1"
  local rc=0
  : >"$SMX_LOG"
  DAEMON_NO_MASTER=1 "$sh_bin" "$copy" start >"$OUT" 2>&1 || rc=$?
  LAST_RC=$rc
}

teardown_daemon() { # kill a leftover stub daemon from a tamper start
  if [ -e "$root/pidfile" ]; then
    kill "$(cat "$root/pidfile")" 2>/dev/null || true
    rm -f "$root/pidfile"
  fi
}

# --- start: reap-orphans, pvecm updatecerts, THEN the logpipe launch ---------
run_copy "$copy" start
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script start exits $LAST_RC"
  fail=1
fi
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: $script start of a live master reports failure"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
order_check 'reap pveproxy' 'logpipe pveproxy' \
  "start does not reap orphans BEFORE launching the master through supermox-logpipe" || fail=1
if ! pidfile_alive; then
  echo "FAIL: $script start did not leave a live master pid in the pidfile"
  fail=1
fi

# --- status: live daemon exits 0 with the owner cross-check -------------------
want_ssd="ssd --status --quiet --pidfile $root/pidfile --user www-data"
run_copy "$copy" status
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script status of a running daemon exits $LAST_RC"
  fail=1
fi
if ! grep -Fxq -e "$want_ssd" "$SMX_LOG"; then
  echo "FAIL: $script status does not cross-check the owner (--user www-data)"
  printf '    want: %s\n' "$want_ssd"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi
if ! grep -qF 'pveproxy is running' "$OUT"; then
  echo "FAIL: $script status of a live daemon does not report it running"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# --- stop: the daemon's own stop, THEN reap the workers it missed -------------
run_copy "$copy" stop
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script stop exits $LAST_RC"
  fail=1
fi
order_check 'daemon stop' 'reap pveproxy' \
  "stop does not reap orphans AFTER the daemon's own stop" || fail=1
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
if ! grep -qF 'pveproxy is not running' "$OUT"; then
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

# --- restart: stop through start, each with its reap-orphans ------------------
run_copy "$copy" restart
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script restart exits $LAST_RC"
  fail=1
fi
order_check 'daemon stop' 'reap pveproxy' \
  "restart does not stop through reap-orphans first" || fail=1
order_check 'daemon stop' 'logpipe pveproxy' \
  "restart does not re-launch the master after stopping" || fail=1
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

# --- a logpipe start that returns 0 yet never brings up a master fails --------
# The bounded confirm loop runs its 100 sleeps of 0.1s (~10s), so this probe
# takes about ten seconds. It must not run unbounded: the static guard pins the
# 100-iteration / 0.1s sleep / rc=1 shape, and the failure must be REPORTED, not
# just exit 0 like the script's trailing exit 0 would hand a silent caller.
run_copy_no_master "$copy"
if ! grep -qF 'failed' "$OUT"; then
  echo "FAIL: $script start of a daemon that never comes up does not report failure"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
if [ -s "$root/pidfile" ]; then
  echo "FAIL: $script start of a dead master left a pidfile behind"
  fail=1
fi

# --- tamper self-tests: each tampered copy must fail one guard (not vacuous) --
# drop the reap-orphans call in the start case (the first of the two identical
# lines): a crashed master's workers would keep holding the *:8006 socket.
sed '0,/^.*supermox-reap-orphans "\$NAME" "\$PIDFILE"$/d' "$script" >"$root/tamper-src-no-reap-start"
if pins_reap_helper_both "$root/tamper-src-no-reap-start"; then
  echo "FAIL: tamper: dropping the reap-orphans call in start still passes the both-halves guard"
  fail=1
fi
make_copy "$root/tamper-src-no-reap-start" "$root/tamper-no-reap-start"
run_copy "$root/tamper-no-reap-start" start
teardown_daemon
if grep -qF 'reap pveproxy' "$SMX_LOG" &&
  order_check 'reap pveproxy' 'logpipe pveproxy' probe-ok 2>/dev/null; then
  echo "FAIL: tamper: a start without reap-orphans-before-launch still passes the order guard"
  fail=1
fi

# drop the bounded pidfile-alive confirmation block: a logpipe start that
# returns 0 with no live master would be reported as a success.
awk '/pveproxy.s own start can return/ {skip=1}
     skip && /^[[:space:]]*fi[[:space:]]*$/ {skip=0; next}
     skip {next}
     {print}' "$script" >"$root/tamper-src-no-alive-loop"
if pins_alive_confirm_loop "$root/tamper-src-no-alive-loop"; then
  echo "FAIL: tamper: dropping the pidfile-alive confirm loop still passes the loop guard"
  fail=1
fi
make_copy "$root/tamper-src-no-alive-loop" "$root/tamper-no-alive-loop"
run_copy_no_master "$root/tamper-no-alive-loop"
teardown_daemon
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: tamper: a start without the pidfile-alive confirm loop still reports failure like the real script"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# drop the pvecm updatecerts pre-start: the master would bind *:8006 before its
# TLS cert exists (the unit's ExecStartPre).
sed '/pvecm updatecerts/d' "$script" >"$root/tamper-src-no-pvecm"
if pins_pvecm_prestart "$root/tamper-src-no-pvecm"; then
  echo "FAIL: tamper: dropping the pvecm updatecerts pre-start still passes the pre-start guard"
  fail=1
fi
make_copy "$root/tamper-src-no-pvecm" "$root/tamper-no-pvecm"
run_copy "$root/tamper-no-pvecm" start
teardown_daemon
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: tamper: a start without the pvecm pre-start failed the lifecycle probe for the wrong reason"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
if ! grep -qF 'logpipe pveproxy' "$SMX_LOG"; then
  echo "FAIL: tamper: a start without the pvecm pre-start never reached the logpipe launch"
  printf '    log : %s\n' "$(tr '\n' '|' <"$SMX_LOG")"
  fail=1
fi

# weaken the status owner cross-check: start-stop-daemon --status refuses to
# trust the www-data-owned pidfile without --user, so status would report
# "not running" while the daemon is up.
sed 's/ --user www-data//' "$script" >"$root/tamper-src-no-user"
if has_status_owner_crosscheck "$root/tamper-src-no-user"; then
  echo "FAIL: tamper: dropping the status --user www-data cross-check still passes the guard"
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
if grep -qF 'pveproxy is running' "$OUT"; then
  echo "FAIL: tamper: a flipped running message still reports running like the real script"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# an unknown argument exiting 0 instead of 2 hides an insserv/rc typo.
sed 's/^    exit 2$/    exit 0/' "$script" >"$root/tamper-src-usage-exit0"
if has_usage_line_and_exit_2 "$root/tamper-src-usage-exit0"; then
  echo "FAIL: tamper: moving the usage exit 2 to exit 0 still passes the usage guard"
  fail=1
fi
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
printf 'systemctl restart pveproxy\n' >>"$tam"
if names_no_systemd "$tam"; then
  echo "FAIL: tamper: inserting a systemctl call still passes the no-systemd guard"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/pveproxy is a sysvinit LSB init script: runlevel and Provides contract (pve-cluster pvedaemon ssh), Short-Description PVE API Proxy Server, init-functions + PVE_SYSV_INIT, daemon binary and pidfile pinned, reap-orphans in both halves (before the logpipe start and after the stop), pvecm updatecerts pre-start, full-path logpipe start with a bounded 100x0.1s pidfile-alive confirm setting rc=1, restart=stop+start, reload=daemon restart, status --user www-data cross-check with running/not-running messages, usage exit 2, trailing exit 0, no systemd"
