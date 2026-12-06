#!/usr/bin/env bash
set -euo pipefail

# tests/test-init-rrdcached.sh — init.d/rrdcached is a POSIX-sh LSB sysvinit
# init script for the rrdtool data-caching daemon PVE's graphs talk to through
# unix:/var/run/rrdcached.sock. It must:
#   (a) carry the LSB runlevel contract: Provides rrdcached, Default-Start
#       2 3 4 5, Default-Stop 0 1 6, Required-Start/Stop $local_fs;
#   (b) source /lib/lsb/init-functions, guard the daemon binary with
#       [ -x "$DAEMON" ] || exit 0 and dispatch start/stop/restart/reload/
#       status through start-stop-daemon;
#   (c) run the daemon with -B -b $BASE_PATH -j $JOURNAL_PATH -m 0660
#       -l $SOCKET -p $PIDFILE — -l is the key pin PVE::RRD needs (sysvinit
#       has no socket activation), -B because there is no service manager
#       tracking a foreground -g process, and $BASE_PATH/$JOURNAL_PATH fall
#       back to the Debian defaults and are re-sourced from
#       /etc/default/rrdcached when readable; mkdir -p $BASE_PATH must run
#       BEFORE the daemon starts (rrdcached refuses a missing base dir);
#   (d) stop with --retry=TERM/3/KILL/3 and remove a stale $SOCKET only when
#       the socket exists and the pidfile does not; status exits 0 with a live
#       pidfile and non-zero without one; an unknown argument prints the usage
#       line and exits 2;
#   (3) never name systemd/systemctl/sd_notify/journalctl (rule 5/10: SuperMox
#       is sysvinit-only); the unit it was translated FROM is only cited in a
#       comment.
#
# The script is POSIX sh, so it runs under dash when dash is available (the
# target's /bin/sh) and under /bin/sh otherwise. The start/status/stop cycle
# runs a scratch copy whose absolute system paths point at stub binaries under
# build/, because /usr/bin, /run, /var/lib and /etc/default are root-owned and
# cannot be written offline: a stub $DAEMON that backgrounds and writes its own
# pid to the pidfile and touches the socket (what real rrdcached -B -p -l do),
# a start-stop-daemon stub that honours --start/--stop/--status against a live
# pidfile, and a fake /etc/default/rrdcached overriding BASE_PATH. The guard
# predicates (a)/(b)/(3) are run against the real script, and every tampered
# scratch copy (step 4) must fail its matching assertion, proving the guard is
# not vacuous.

cd "$(dirname "$0")/.."

script="init.d/rrdcached"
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
# shellcheck disable=SC2016  # the \$local_fs in these patterns is a literal
has_lsb_header() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Default-Start:[[:space:]]+2 3 4 5$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Default-Stop:[[:space:]]+0 1 6$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Start:[[:space:]]+\$local_fs' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Stop:[[:space:]]+\$local_fs' "$1"
}

has_provides_line() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Provides:[[:space:]]+rrdcached$' "$1"
}

sources_init_functions() {
  grep -Eq '^[[:space:]]*\. /[a-z/]*lsb/init-functions' "$1"
}

guards_daemon_binary() {
  grep -Fq '[ -x "$DAEMON" ] || exit 0' "$1"
}

dispatches_actions() {
  grep -Eq '^[[:space:]]*start\)' "$1" &&
    grep -Eq '^[[:space:]]*stop\)' "$1" &&
    grep -Eq '^[[:space:]]*restart\)' "$1" &&
    grep -Eq '^[[:space:]]*status\)' "$1" &&
    grep -Eq 'reload\|force-reload\)' "$1" &&
    grep -q 'start-stop-daemon' "$1"
}

names_no_systemd() {
  ! grep -Eqi 'systemctl|systemd|sd_notify|journalctl' "$1"
}

cites_unit_in_comment() {
  grep -Eq '^[[:space:]]*#.*unit' "$1"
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

# --- syntax check ------------------------------------------------------------
if ! "$sh_bin" -n "$script"; then
  echo "FAIL: $script does not parse under $sh_bin"
  fail=1
fi

# --- the contract the real script must keep ---------------------------------
assert "LSB header missing runlevel contract (2 3 4 5 / 0 1 6 / \$local_fs)" \
  has_lsb_header "$script"
assert "LSB header does not Provide rrdcached" has_provides_line "$script"
assert "does not source /lib/lsb/init-functions" sources_init_functions "$script"
assert "does not guard the daemon binary with [ -x \"\$DAEMON\" ] || exit 0" \
  guards_daemon_binary "$script"
assert "does not dispatch start/stop/restart/reload/status via start-stop-daemon" \
  dispatches_actions "$script"
assert "names systemd or systemctl" names_no_systemd "$script"
assert "does not cite the unit it was translated from in a comment" \
  cites_unit_in_comment "$script"

# --- stub scratch tree --------------------------------------------------------
root="$(pwd)/build/test-init-rrdcached"
rm -rf "$root"
mkdir -p "$root/bin"
cleanup() {
  if [ -e "$root/pidfile" ]; then
    kill "$(cat "$root/pidfile")" 2>/dev/null || true
  fi
  rm -rf "$root"
}
trap cleanup EXIT

# start-stop-daemon stub: logs the full invocation into one ordered log (so the
# mkdir-before-start order is visible), then honours it: --start runs the
# command after --, --status is only true for a live pid, --stop TERM/KILLs it.
cat >"$root/bin/start-stop-daemon" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$SSD_LOG"
mode=""
pidfile=""
cmd=""
args=""
while [ $# -gt 0 ]; do
  case "$1" in
    --start|--stop|--status) mode=${1#--}; shift ;;
    --quiet) shift ;;
    --pidfile) pidfile=${2:-}; shift 2 ;;
    --retry=*) shift ;;
    --exec) shift 2 ;;
    --) shift; cmd=${1:-}; shift; args=$* ;;
    *) shift ;;
  esac
done
case "$mode" in
  start)
    if [ -n "$cmd" ]; then "$cmd" $args; fi
    exit 0
    ;;
  status)
    if [ -n "$pidfile" ] && [ -e "$pidfile" ]; then
      if kill -0 "$(cat "$pidfile")" 2>/dev/null; then exit 0; fi
    fi
    exit 1
    ;;
  stop)
    if [ -n "$pidfile" ] && [ -e "$pidfile" ]; then
      pid=$(cat "$pidfile")
      if kill "$pid" 2>/dev/null; then
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 100 ]; do
          sleep 0.1
          i=$((i + 1))
        done
        kill -9 "$pid" 2>/dev/null || true
      fi
      rm -f "$pidfile"
    fi
    exit 0
    ;;
esac
exit 0
EOF
# mkdir stub: logs into the same ordered log, then runs the real mkdir.
cat >"$root/bin/mkdir" <<'EOF'
#!/bin/sh
printf 'mkdir %s\n' "$*" >> "$SSD_LOG"
exec /bin/mkdir "$@"
EOF
# rrdcached stub: -B -p $PIDFILE -l $SOCKET semantics: it forks a background
# child that writes its own pid to the pidfile and creates the socket.
cat >"$root/daemon" <<'EOF'
#!/bin/sh
pidfile=""
socket=""
while [ $# -gt 0 ]; do
  case "$1" in
    -p) pidfile=${2:-}; shift 2 ;;
    -l) socket=${2:-}; shift 2 ;;
    *) shift ;;
  esac
done
if [ -z "$pidfile" ]; then exit 1; fi
(
  if [ -n "$socket" ]; then : >"$socket"; fi
  while :; do sleep 1; done
) &
printf '%s\n' "$!" >"$pidfile"
exit 0
EOF
chmod 0755 "$root/bin/start-stop-daemon" "$root/bin/mkdir" "$root/daemon"

# fake /etc/default/rrdcached: overrides BASE_PATH only, so the Debian
# JOURNAL_PATH fallback stays pinned.
printf 'BASE_PATH="%s/fake-db"\n' "$root" >"$root/default"

SSD_LOG="$root/ssd.log"
export SSD_LOG
PATH="$root/bin:$PATH"
export PATH

make_copy() { # make_copy <from-script> <to-copy>: absolute paths -> stubs
  sed -e "s#^DAEMON=.*#DAEMON=\"$root/daemon\"#" \
    -e "s#^PIDFILE=.*#PIDFILE=\"$root/pidfile\"#" \
    -e "s#^SOCKET=.*#SOCKET=\"$root/rrdcached.sock\"#" \
    -e "s#/etc/default/rrdcached#\"$root/default\"#g" \
    "$1" >"$2"
}

copy="$root/init-copy"
make_copy "$script" "$copy"

run_copy() { # run_copy <copy> <args...>
  local copy="$1"
  shift
  local rc=0
  : >"$SSD_LOG"
  "$sh_bin" "$copy" "$@" || rc=$?
  LAST_RC=$rc
}

teardown_daemon() { # kill a leftover stub daemon from a tamper start
  if [ -e "$root/pidfile" ]; then
    kill "$(cat "$root/pidfile")" 2>/dev/null || true
    rm -f "$root/pidfile"
  fi
}

# --- start/status/stop cycle: the pinned daemon command line ------------------
want_start="--start --quiet --pidfile $root/pidfile --exec $root/daemon -- $root/daemon -B -b $root/fake-db -j /var/lib/rrdcached/journal -m 0660 -l $root/rrdcached.sock -p $root/pidfile"
want_status="--status --quiet --pidfile $root/pidfile"
want_stop="--stop --quiet --retry=TERM/3/KILL/3 --pidfile $root/pidfile"

run_copy "$copy" start
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script start exits $LAST_RC"
  fail=1
fi
# -B (no service manager to track a foreground -g), the BASE_PATH overridden by
# the fake default file, the Debian JOURNAL_PATH fallback, the socket mode, and
# above all -l: PVE::RRD talks to that socket and sysvinit gives it no
# socket-activated alternative.
if ! grep -Fxq -e "$want_start" "$SSD_LOG"; then
  echo "FAIL: $script start does not drive the right start-stop-daemon flags"
  printf '    want: %s\n' "$want_start"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SSD_LOG")"
  fail=1
fi
# rrdcached refuses a base dir that does not exist: mkdir -p runs first.
if [ ! -d "$root/fake-db" ]; then
  echo "FAIL: $script start did not mkdir -p \$BASE_PATH"
  fail=1
fi
mkdir_line="$(grep -nF -- "mkdir -p $root/fake-db" "$SSD_LOG" | head -1 | cut -d: -f1)"
start_line="$(grep -nFx -e "$want_start" "$SSD_LOG" | head -1 | cut -d: -f1)"
if [ -z "$mkdir_line" ] || [ -z "$start_line" ] || [ "$mkdir_line" -ge "$start_line" ]; then
  echo "FAIL: $script start did not mkdir -p \$BASE_PATH before starting the daemon"
  fail=1
fi
if [ ! -e "$root/rrdcached.sock" ] || [ ! -e "$root/pidfile" ]; then
  echo "FAIL: $script start did not create the socket/pidfile the pinned flags ask for"
  fail=1
fi

run_copy "$copy" status
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script status of a running daemon exits $LAST_RC"
  fail=1
fi
if ! grep -Fxq -e "$want_status" "$SSD_LOG"; then
  echo "FAIL: $script status does not drive the right start-stop-daemon flags"
  printf '    want: %s\n' "$want_status"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SSD_LOG")"
  fail=1
fi

run_copy "$copy" stop
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script stop exits $LAST_RC"
  fail=1
fi
if ! grep -Fxq -e "$want_stop" "$SSD_LOG"; then
  echo "FAIL: $script stop does not drive the right start-stop-daemon flags"
  printf '    want: %s\n' "$want_stop"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SSD_LOG")"
  fail=1
fi
# a socket left behind by a dead daemon (pidfile gone) is removed.
if [ -e "$root/rrdcached.sock" ]; then
  echo "FAIL: $script stop did not remove the stale socket"
  fail=1
fi
if [ -e "$root/pidfile" ]; then
  echo "FAIL: $script stop left the pidfile behind"
  fail=1
fi

# status with no pidfile at all, and with a stale one, exits non-zero.
run_copy "$copy" status
if [ "$LAST_RC" -eq 0 ]; then
  echo "FAIL: $script status without a pidfile exits 0"
  fail=1
fi
sleep 5 &
dead_pid=$!
kill "$dead_pid" 2>/dev/null
wait "$dead_pid" 2>/dev/null || true
printf '%s\n' "$dead_pid" >"$root/pidfile"
run_copy "$copy" status
if [ "$LAST_RC" -eq 0 ]; then
  echo "FAIL: $script status with a stale pidfile exits 0"
  fail=1
fi
rm -f "$root/pidfile"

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
# drop the -l "$SOCKET" token: the socket pin vanishes from the start line.
sed 's/-l "\$SOCKET" //' "$script" >"$root/tamper-src-drop-socket"
make_copy "$root/tamper-src-drop-socket" "$root/tamper-drop-socket"
run_copy "$root/tamper-drop-socket" start
teardown_daemon
if grep -Fxq -e "$want_start" "$SSD_LOG"; then
  echo "FAIL: tamper: a start without the -l socket pin still matches the pinned command line"
  fail=1
fi

# flip -B to -g: a foreground daemon would hang a sysvinit boot.
sed 's/ -B -b/ -g -b/' "$script" >"$root/tamper-src-foreground"
make_copy "$root/tamper-src-foreground" "$root/tamper-foreground"
run_copy "$root/tamper-foreground" start
teardown_daemon
if grep -Fxq -e "$want_start" "$SSD_LOG"; then
  echo "FAIL: tamper: a foreground -g start still matches the pinned command line"
  fail=1
fi

# delete the [ -x "$DAEMON" ] guard: a missing daemon would no longer exit 0.
grep -vF '[ -x "$DAEMON" ] || exit 0' "$script" >"$root/tamper-no-guard"
if guards_daemon_binary "$root/tamper-no-guard"; then
  echo "FAIL: tamper: removing the [ -x \"\$DAEMON\" ] guard still passes the guard check"
  fail=1
fi

# swap Default-Start 2 3 4 5 -> 2 3 4.
sed -E 's/(Default-Start:[[:space:]]*)2 3 4 5/\12 3 4/' "$script" >"$root/tamper-default-start"
if has_lsb_header "$root/tamper-default-start"; then
  echo "FAIL: tamper: a changed Default-Start runlevel still passes the LSB guard"
  fail=1
fi

# remove the stop case's --retry: an unresponsive daemon would be left running.
sed 's/--retry=TERM\/3\/KILL\/3 //' "$script" >"$root/tamper-src-no-retry"
make_copy "$root/tamper-src-no-retry" "$root/tamper-no-retry"
run_copy "$root/tamper-no-retry" stop
if grep -Fxq -e "$want_stop" "$SSD_LOG"; then
  echo "FAIL: tamper: a stop without --retry still matches the pinned stop line"
  fail=1
fi

# a systemctl call anywhere fails the no-systemd guard (rule 5/10).
tam="$root/tamper-systemctl"
cp "$script" "$tam"
printf 'systemctl restart rrdcached\n' >>"$tam"
if names_no_systemd "$tam"; then
  echo "FAIL: tamper: inserting a systemctl call still passes the no-systemd guard"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/rrdcached is a sysvinit LSB init script: runlevel and Provides contract, init-functions, daemon-binary guard, start line pinned to -B/-b/-j/-m 0660/-l socket/-p pidfile with mkdir first, status/stop cycle, usage exit 2, no systemd"
