#!/usr/bin/env bash
set -euo pipefail

# tests/test-init-watchdog-mux.sh — init.d/watchdog-mux is a POSIX-sh LSB
# sysvinit init script for the PVE watchdog multiplexer. It must:
#   (a) carry the LSB runlevel contract: Default-Start 2 3 4 5, Default-Stop
#       0 1 6, Required-Start/Stop $local_fs;
#   (b) source /lib/lsb/init-functions and dispatch start/stop/restart/
#       reload/status through start-stop-daemon;
#   (c) print its usage line and exit non-zero for an unknown argument;
#   (d) drive the right start-stop-daemon flags on a stubbed start/status/stop
#       cycle (watchdog-mux does not fork itself, so start runs it with
#       --background --make-pidfile, stop with --stop --remove-pidfile);
#   (3) never name systemd/systemctl (rule 5/10: SuperMox is sysvinit-only).
#
# The script is POSIX sh, so it runs under dash when dash is available (the
# target's /bin/sh) and under /bin/sh otherwise. The cycle runs a scratch copy
# whose absolute system paths point at stub binaries under build/, because
# /usr/sbin and /run are root-owned and cannot be created offline. The guard
# predicates (a)/(b)/(3) are run against the real script, and again against
# tampered scratch copies that must each fail one (step 4), proving the guard is
# not vacuous.

cd "$(dirname "$0")/.."

script="init.d/watchdog-mux"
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

sources_init_functions() {
  grep -Eq '^[[:space:]]*\. /[a-z/]*lsb/init-functions' "$1"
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
  ! grep -Eqi 'systemd|systemctl' "$1"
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
assert "does not source /lib/lsb/init-functions" sources_init_functions "$script"
assert "does not dispatch start/stop/restart/reload/status via start-stop-daemon" \
  dispatches_actions "$script"
assert "names systemd or systemctl" names_no_systemd "$script"

# --- an unknown argument prints the usage line and exits non-zero -----------
usage_arg_rc=0
usage_out="$("$sh_bin" "$script" bogus-arg 2>&1)" || usage_arg_rc=$?
if [ "$usage_arg_rc" -eq 0 ]; then
  echo "FAIL: $script exits 0 on an unknown argument"
  fail=1
fi
if ! printf '%s\n' "$usage_out" |
  grep -qF '{start|stop|restart|reload|force-reload|status}'; then
  echo "FAIL: $script does not print its usage line for an unknown argument"
  fail=1
fi

# --- stubbed start/status/stop cycle drives the right start-stop-daemon flags -
root="$(pwd)/build/test-init-watchdog-mux"
rm -rf "$root"
mkdir -p "$root/bin"
trap 'rm -rf "$root"' EXIT

cat >"$root/bin/start-stop-daemon" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$SSD_LOG"
exit 0
EOF
cat >"$root/daemon" <<'EOF'
#!/bin/sh
printf 'ran %s\n' "$*" >> "$DAEMON_LOG"
EOF
chmod 0755 "$root/bin/start-stop-daemon" "$root/daemon"

SSD_LOG="$root/ssd.log"
DAEMON_LOG="$root/daemon.log"
export SSD_LOG DAEMON_LOG
PATH="$root/bin:$PATH"
export PATH

copy="$root/init-copy"
sed -e "s#^DAEMON=.*#DAEMON=\"$root/daemon\"#" \
  -e "s#^PIDFILE=.*#PIDFILE=\"$root/pidfile\"#" \
  "$script" >"$copy"

run_copy() {
  local rc=0
  : >"$SSD_LOG"
  : >"$DAEMON_LOG"
  "$sh_bin" "$copy" "$@" || rc=$?
  LAST_RC=$rc
}

# watchdog-mux does not fork itself: start runs it under start-stop-daemon
# --background --make-pidfile, pinning the exec target and the pidfile.
run_copy start
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script start exits $LAST_RC"
  fail=1
fi
want_start="--start --quiet --background --make-pidfile --pidfile $root/pidfile --exec $root/daemon"
if ! grep -Fxq -e "$want_start" "$SSD_LOG"; then
  echo "FAIL: $script start does not drive the right start-stop-daemon flags"
  printf '    want: %s\n' "$want_start"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SSD_LOG")"
  fail=1
fi

run_copy status
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script status of a running daemon exits $LAST_RC"
  fail=1
fi
want_status="--status --quiet --pidfile $root/pidfile"
if ! grep -Fxq -e "$want_status" "$SSD_LOG"; then
  echo "FAIL: $script status does not drive the right start-stop-daemon flags"
  printf '    want: %s\n' "$want_status"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SSD_LOG")"
  fail=1
fi

run_copy stop
if [ "$LAST_RC" -ne 0 ]; then
  echo "FAIL: $script stop exits $LAST_RC"
  fail=1
fi
want_stop="--stop --quiet --pidfile $root/pidfile --remove-pidfile"
if ! grep -Fxq -e "$want_stop" "$SSD_LOG"; then
  echo "FAIL: $script stop does not drive the right start-stop-daemon flags"
  printf '    want: %s\n' "$want_stop"
  printf '    got : %s\n' "$(tr '\n' '|' <"$SSD_LOG")"
  fail=1
fi

# --- tamper self-tests: each tampered copy must fail one guard (not vacuous) --
tam="$root/tamper-default-start"
sed -E 's/(Default-Start:[[:space:]]*)2 3 4 5/\12 3 4 6/' "$script" >"$tam"
if has_lsb_header "$tam"; then
  echo "FAIL: tamper: a changed Default-Start runlevel still passes the LSB guard"
  fail=1
fi

tam="$root/tamper-no-source"
sed '/^\. \/lib\/lsb\/init-functions/d' "$script" >"$tam"
if sources_init_functions "$tam"; then
  echo "FAIL: tamper: removing the init-functions source still passes the source guard"
  fail=1
fi

tam="$root/tamper-systemctl"
cp "$script" "$tam"
printf 'systemctl restart watchdog-mux\n' >>"$tam"
if names_no_systemd "$tam"; then
  echo "FAIL: tamper: inserting a systemctl call still passes the no-systemd guard"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/watchdog-mux is a sysvinit LSB init script: runlevels, init-functions, start-stop-daemon cycle, usage, no systemd"
