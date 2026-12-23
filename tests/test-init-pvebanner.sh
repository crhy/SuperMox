#!/usr/bin/env bash
set -euo pipefail

# tests/test-init-pvebanner.sh — init.d/pvebanner is the POSIX-sh LSB sysvinit
# init script for the PVE login banner. It is the simplest of the pve services:
# a Type=oneshot task (RemainAfterExit=yes, no ExecStop) that runs
# /usr/bin/pvebanner once, so its script must stay tiny and must NOT invent
# daemon machinery. It must:
#   (a) carry the LSB runlevel contract: Provides pvebanner, Required-Start/Stop
#       $local_fs (After=local-fs.target translated), Default-Start 2 3 4 5,
#       Default-Stop 0 1 6, Short-Description "PVE Login Banner";
#   (b) source /lib/lsb/init-functions and export PVE_SYSV_INIT=1 (sysvinit-only
#       lane), and name no systemd/systemctl/sd_notify/journalctl (rule 5/10);
#       the unit it was translated FROM is only cited in a comment;
#   (c) pin NAME=pvebanner;
#   (d) start: log_begin_msg "Starting $NAME", then the /usr/bin/pvebanner call,
#       then log_end_msg $? — the banner's exit code is reported, never a
#       hard-coded 0;
#   (e) stop: a oneshot has nothing to stop — the stop case is ONLY
#       log_begin_msg "Stopping $NAME" plus log_end_msg 0, and the script uses
#       no start-stop-daemon, no pidfile and no reload|force-reload case
#       anywhere (no daemon machinery may be invented for a oneshot);
#   (f) restart: re-runs the oneshot task as "$0" start, it must NOT become
#       stop+start;
#   (g) status: the exact oneshot message log_success_msg "$NAME is a oneshot
#       task (no daemon)" plus exit 0 — not a daemon-status check; an unknown
#       argument prints the usage line to stderr and exits 2;
#   (h) end with exit 0.
#
# The script is POSIX sh, so it runs under dash when dash is available (the
# target's /bin/sh) and under /bin/sh otherwise. The lifecycle runs scratch
# copies under build/init-pvebanner/ whose /usr/bin/pvebanner call points at a
# stub banner that logs its invocation and exits with BANNER_RC (trap-cleaned;
# init.d/pvebanner itself is NEVER edited). The probes pin: start runs the
# banner once and reports its failure through log_end_msg $?, stop runs nothing
# and succeeds, restart re-runs the banner exactly once (oneshot, not
# stop+start), status prints the oneshot message and exits 0, an unknown
# argument prints the usage line on an EMPTY stdout and exits 2. The guard
# predicates run against the real script, and every tampered scratch copy
# (changing Provides, dropping $local_fs, removing PVE_SYSV_INIT, removing the
# banner call, replacing log_end_msg $? with log_end_msg 0, turning stop into a
# daemon stop, turning restart into stop+start, turning status into a
# daemon-status check, making usage exit 0, inserting systemctl) must fail its
# matching guard — proving the guard is not vacuous.

cd "$(dirname "$0")/.."

script="init.d/pvebanner"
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
has_lsb_facility() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Default-Start:[[:space:]]+2 3 4 5$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Default-Stop:[[:space:]]+0 1 6$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Start:[[:space:]]+\$local_fs$' "$1" &&
    grep -Eq '^[[:space:]]*#[[:space:]]*Required-Stop:[[:space:]]+\$local_fs$' "$1"
}

has_provides_line() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Provides:[[:space:]]+pvebanner$' "$1"
}

has_short_description() {
  grep -Eq '^[[:space:]]*#[[:space:]]*Short-Description:[[:space:]]+PVE Login Banner$' "$1"
}

sources_init_functions() {
  grep -Eq '^[[:space:]]*\. /[a-z/]*lsb/init-functions' "$1"
}

exports_sysv_init() {
  grep -Eq '^[[:space:]]*export PVE_SYSV_INIT=1$' "$1"
}

pins_name() {
  grep -Eq '^[[:space:]]*NAME=pvebanner$' "$1"
}

dispatches_actions() {
  grep -Eq '^[[:space:]]*start\)' "$1" &&
    grep -Eq '^[[:space:]]*stop\)' "$1" &&
    grep -Eq '^[[:space:]]*restart\)' "$1" &&
    grep -Eq '^[[:space:]]*status\)' "$1" &&
    grep -Eq '^[[:space:]]*\*\)' "$1"
}

# a oneshot has no daemon: no start-stop-daemon, no pidfile, and no
# reload|force-reload case may ever appear.
pins_no_daemon_machinery() {
  ! grep -Fq 'start-stop-daemon' "$1" &&
    ! grep -Fq 'pidfile' "$1" &&
    ! grep -Eq 'reload' "$1"
}

# the four action cases are pinned to their EXACT block contents; every tamper
# below breaks one of these four blocks.
case_block() { # case_block <file> <start|stop|restart|status>
  awk -v label="$2" '$0 ~ "^  " label "\\)" {f=1} f {print} f && /^    ;;/ {exit}' "$1"
}

pins_start_block() {
  [ "$(case_block "$1" start)" = "$(printf '%s\n' \
    '  start)' \
    '    log_begin_msg "Starting $NAME"' \
    '    /usr/bin/pvebanner' \
    '    log_end_msg $?' \
    '    ;;')" ]
}

# the banner's exit code is reported, never a hard-coded 0.
pins_log_end_msg_plumbing() {
  [ "$(grep -cF 'log_end_msg $?' "$1")" -eq 1 ]
}

# a oneshot stop is a no-op: the two log lines and nothing else.
pins_stop_block() {
  [ "$(case_block "$1" stop)" = "$(printf '%s\n' \
    '  stop)' \
    '    log_begin_msg "Stopping $NAME"' \
    '    log_end_msg 0' \
    '    ;;')" ]
}

# restart re-runs the oneshot task; it must NOT become stop+start.
pins_restart_block() {
  [ "$(case_block "$1" restart)" = "$(printf '%s\n' \
    '  restart)' \
    '    "$0" start' \
    '    ;;')" ]
}

# status states the oneshot truth; it is not a daemon-status check.
pins_status_block() {
  [ "$(case_block "$1" status)" = "$(printf '%s\n' \
    '  status)' \
    '    log_success_msg "$NAME is a oneshot task (no daemon)"' \
    '    exit 0' \
    '    ;;')" ]
}

has_usage_line_and_exit_2() {
  grep -Fq 'echo "Usage: $0 {start|stop|restart|status}" >&2' "$1" &&
    grep -Eq '^[[:space:]]*exit 2$' "$1"
}

ends_with_exit_0() {
  tail -n 1 "$1" | grep -qx 'exit 0'
}

names_no_systemd() {
  ! grep -Eqi 'systemctl|systemd|sd_notify|journalctl' "$1"
}

cites_unit_in_comment() {
  grep -Eq 'pvebanner\.service' "$1"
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
  has_lsb_facility "$script"
assert "LSB header does not Provide pvebanner" has_provides_line "$script"
assert "LSB header does not Short-Description PVE Login Banner" has_short_description "$script"
assert "does not source /lib/lsb/init-functions" sources_init_functions "$script"
assert "does not export PVE_SYSV_INIT=1" exports_sysv_init "$script"
assert "does not pin NAME=pvebanner" pins_name "$script"
assert "does not dispatch start/stop/restart/status plus a * usage case" \
  dispatches_actions "$script"
assert "carries daemon machinery (start-stop-daemon, pidfile or reload) for a oneshot" \
  pins_no_daemon_machinery "$script"
assert "start block is not exactly Starting msg, /usr/bin/pvebanner, log_end_msg \$?" \
  pins_start_block "$script"
assert "does not report the banner's exit code with log_end_msg \$?" \
  pins_log_end_msg_plumbing "$script"
assert "stop block is not the oneshot no-op (Stopping msg plus log_end_msg 0 only)" \
  pins_stop_block "$script"
assert "restart block is not the oneshot re-run \"\$0\" start" \
  pins_restart_block "$script"
assert "status block is not the exact oneshot message plus exit 0" \
  pins_status_block "$script"
assert "unknown argument does not print the usage line to stderr and exit 2" \
  has_usage_line_and_exit_2 "$script"
assert "script does not end with exit 0" ends_with_exit_0 "$script"
assert "names systemd or systemctl" names_no_systemd "$script"
assert "does not cite the unit it was translated from in a comment" \
  cites_unit_in_comment "$script"

# --- stub scratch tree -------------------------------------------------------
root="$(pwd)/build/init-pvebanner"
rm -rf "$root"
mkdir -p "$root"
cleanup() {
  rm -rf "$root"
}
trap cleanup EXIT

BANNER_LOG="$root/banner.log"
OUT="$root/out"
export BANNER_LOG OUT

# stub /usr/bin/pvebanner: logs one line per run and exits BANNER_RC (0 unless
# a failing-banner probe exports it).
cat >"$root/banner" <<'EOF'
#!/bin/sh
printf 'banner\n' >>"$BANNER_LOG"
exit "${BANNER_RC:-0}"
EOF
chmod 0755 "$root/banner"

make_copy() { # make_copy <from-script> <to-copy>: the banner call -> stub
  sed "s#^    /usr/bin/pvebanner\$#    \"$root/banner\"#" "$1" >"$2"
  # the restart case re-dispatches "$0", so the copy must be executable.
  chmod 0755 "$2"
}

copy="$root/init-copy"
make_copy "$script" "$copy"

run_copy() { # run_copy <copy> <args...>
  local copy="$1"
  shift
  local rc=0
  : >"$BANNER_LOG"
  : >"$OUT"
  "$sh_bin" "$copy" "$@" >>"$OUT" 2>&1 || rc=$?
  LAST_RC=$rc
}

banner_runs() { # banner_runs <n>: the stub ran exactly <n> times
  [ "$(wc -l <"$BANNER_LOG")" -eq "$1" ]
}

# --- start: the banner runs once and reports done ----------------------------
run_copy "$copy" start
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script start exits $LAST_RC"
  fail=1
fi
if ! banner_runs 1; then
  echo "FAIL: $script start does not run /usr/bin/pvebanner exactly once"
  printf '    banner runs: %s\n' "$(wc -l <"$BANNER_LOG")"
  fail=1
fi
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: $script start of a succeeding banner reports failure"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# --- start with a FAILING banner: log_end_msg $? must report the failure -----
export BANNER_RC=3
run_copy "$copy" start
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script start with a failing banner exits $LAST_RC (trailing exit 0)"
  fail=1
fi
if ! banner_runs 1; then
  echo "FAIL: $script start with a failing banner does not run it exactly once"
  fail=1
fi
if ! grep -qF 'failed' "$OUT"; then
  echo "FAIL: $script start of a failing banner (rc 3) does not report failure (log_end_msg \$?)"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
BANNER_RC=0

# --- stop: the oneshot no-op runs nothing and succeeds ------------------------
run_copy "$copy" stop
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script stop exits $LAST_RC"
  fail=1
fi
if ! banner_runs 0; then
  echo "FAIL: $script stop runs the banner (a oneshot has nothing to stop)"
  fail=1
fi
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: $script stop reports failure (log_end_msg 0)"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi

# --- restart: re-runs the oneshot task exactly once, not stop+start ----------
run_copy "$copy" restart
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script restart exits $LAST_RC"
  fail=1
fi
if ! banner_runs 1; then
  echo "FAIL: $script restart does not re-run the banner exactly once (oneshot, not stop+start)"
  printf '    banner runs: %s\n' "$(wc -l <"$BANNER_LOG")"
  fail=1
fi

# --- status: the oneshot statement, exit 0, no daemon check ------------------
run_copy "$copy" status
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script status exits $LAST_RC"
  fail=1
fi
if ! grep -qF 'pvebanner is a oneshot task (no daemon)' "$OUT"; then
  echo "FAIL: $script status does not print the exact oneshot message"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
if ! banner_runs 0; then
  echo "FAIL: $script status runs the banner (status must not re-run the task)"
  fail=1
fi

# --- an unknown argument: usage on stderr, stdout empty, exit 2 ---------------
usage_arg_rc=0
"$sh_bin" "$copy" bogus-arg >"$root/usage-out" 2>"$root/usage-err" ||
  usage_arg_rc=$?
if [ "$usage_arg_rc" -ne 2 ]; then
  echo "FAIL: $script exits $usage_arg_rc (not 2) on an unknown argument"
  fail=1
fi
if ! grep -qF '{start|stop|restart|status}' "$root/usage-err"; then
  echo "FAIL: $script does not print its usage line on stderr for an unknown argument"
  printf '    err : %s\n' "$(tr '\n' '|' <"$root/usage-err")"
  fail=1
fi
if [ -s "$root/usage-out" ]; then
  echo "FAIL: $script prints the usage line on stdout too (it belongs on stderr)"
  fail=1
fi

# --- tamper self-tests: each tampered copy must fail one guard (not vacuous) --
# change Provides: insserv would install the wrong service name.
sed 's/Provides:          pvebanner$/Provides:          pvebanner-bogus/' \
  "$script" >"$root/tamper-provides"
if has_provides_line "$root/tamper-provides"; then
  echo "FAIL: tamper: a changed Provides value still passes the Provides guard"
  fail=1
fi

# drop $local_fs: the banner writes /etc/motd, so the local filesystem must be
# mounted first; without the requirement insserv orders the boot wrong.
sed -e 's/Required-Start:    \$local_fs/Required-Start:    $remote_fs/' \
  -e 's/Required-Stop:     \$local_fs/Required-Stop:     $remote_fs/' \
  "$script" >"$root/tamper-drop-localfs"
if has_lsb_facility "$root/tamper-drop-localfs"; then
  echo "FAIL: tamper: dropping \$local_fs still passes the LSB facility guard"
  fail=1
fi

# remove PVE_SYSV_INIT: no PVE::Daemon re-exec guard, sysvinit lane lost.
sed '/^export PVE_SYSV_INIT=1$/d' "$script" >"$root/tamper-no-sysv-init"
if exports_sysv_init "$root/tamper-no-sysv-init"; then
  echo "FAIL: tamper: removing PVE_SYSV_INIT still passes the sysvinit guard"
  fail=1
fi

# remove the /usr/bin/pvebanner call: start would report done while never
# writing the banner.
sed '/^    \/usr\/bin\/pvebanner$/d' "$script" >"$root/tamper-no-banner"
if pins_start_block "$root/tamper-no-banner"; then
  echo "FAIL: tamper: removing the banner call still passes the start-block guard"
  fail=1
fi
make_copy "$root/tamper-no-banner" "$root/tamper-no-banner-copy"
run_copy "$root/tamper-no-banner-copy" start
if banner_runs 1; then
  echo "FAIL: tamper: a start without the banner call still ran the banner once"
  fail=1
fi

# replace log_end_msg $? with log_end_msg 0: a failing banner would be reported
# as done.
sed 's/log_end_msg \$?/log_end_msg 0/' "$script" >"$root/tamper-logend-0"
if pins_log_end_msg_plumbing "$root/tamper-logend-0"; then
  echo "FAIL: tamper: replacing log_end_msg \$? with log_end_msg 0 still passes the exit-code plumbing guard"
  fail=1
fi
BANNER_RC=3
make_copy "$root/tamper-logend-0" "$root/tamper-logend-0-copy"
run_copy "$root/tamper-logend-0-copy" start
if grep -qF 'failed' "$OUT"; then
  echo "FAIL: tamper: log_end_msg 0 still reported a failing banner as failed"
  printf '    out : %s\n' "$(tr '\n' '|' <"$OUT")"
  fail=1
fi
BANNER_RC=0

# turn stop into a daemon stop: a oneshot has no daemon to signal down.
awk '/^  stop\)/{print; print "    start-stop-daemon --stop --quiet --retry TERM/5/KILL/5 --pidfile /run/pvebanner.pid"; next} {print}' \
  "$script" >"$root/tamper-stop-daemon"
if pins_stop_block "$root/tamper-stop-daemon"; then
  echo "FAIL: tamper: turning stop into a daemon stop still passes the no-op stop guard"
  fail=1
fi
if pins_no_daemon_machinery "$root/tamper-stop-daemon"; then
  echo "FAIL: tamper: a daemon stop still passes the no-daemon-machinery guard"
  fail=1
fi

# turn restart into stop+start: the oneshot must be re-run, never torn down.
awk '/^  restart\)/{print; print "    \"$0\" stop"; next} {print}' \
  "$script" >"$root/tamper-restart-stopstart"
if pins_restart_block "$root/tamper-restart-stopstart"; then
  echo "FAIL: tamper: turning restart into stop+start still passes the restart guard"
  fail=1
fi

# make status a daemon-status check: there is no daemon to look for.
awk '/^  status\)/{print; print "    start-stop-daemon --status --quiet --pidfile /run/pvebanner.pid"; print "    rc=$?"; next} {print}' \
  "$script" >"$root/tamper-status-daemon"
if pins_status_block "$root/tamper-status-daemon"; then
  echo "FAIL: tamper: making status a daemon-status check still passes the status guard"
  fail=1
fi
if pins_no_daemon_machinery "$root/tamper-status-daemon"; then
  echo "FAIL: tamper: a daemon-status check still passes the no-daemon-machinery guard"
  fail=1
fi

# an unknown argument exiting 0 instead of 2 hides an insserv/rc typo.
sed 's/^    exit 2$/    exit 0/' "$script" >"$root/tamper-usage-exit0"
if has_usage_line_and_exit_2 "$root/tamper-usage-exit0"; then
  echo "FAIL: tamper: moving the usage exit to 0 still passes the usage guard"
  fail=1
fi
make_copy "$root/tamper-usage-exit0" "$root/tamper-usage-exit0-copy"
usage_arg_rc=0
"$sh_bin" "$root/tamper-usage-exit0-copy" bogus-arg >/dev/null 2>&1 ||
  usage_arg_rc=$?
if [ "$usage_arg_rc" -eq 2 ]; then
  echo "FAIL: tamper: an unknown argument still exits 2 after the usage guard was moved to exit 0"
  fail=1
fi

# a systemctl call anywhere fails the no-systemd guard (rule 5/10).
tam="$root/tamper-systemctl"
cp "$script" "$tam"
printf 'systemctl restart pvebanner\n' >>"$tam"
if names_no_systemd "$tam"; then
  echo "FAIL: tamper: inserting a systemctl call still passes the no-systemd guard"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/pvebanner is a sysvinit LSB oneshot init script: runlevel and Provides contract, \$local_fs requirement, Short-Description PVE Login Banner, init-functions + PVE_SYSV_INIT, NAME pinned, banner run once and its rc reported via log_end_msg \$?, no-op stop, restart re-runs the oneshot, oneshot status message with exit 0, no daemon machinery, usage exit 2, trailing exit 0, no systemd"
