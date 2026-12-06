#!/usr/bin/env bash
# Behavioural test for init.d/pve-firewall (task f360).
#
# init.d/pve-firewall is a 74-line POSIX-sh sysvinit LSB init script that had NO
# own test -- it was linted only by the generic tests/test-init-scripts.sh family
# guard. This is the offline LSB-contract guard for it.
#
# What this pins (the DISTINCT contract of pve-firewall, unlike its siblings):
#   * LSB header: Provides pve-firewall; Required-Start / Required-Stop
#     "pvefw-logger pve-cluster $network kmod"; Default-Start "2 3 4 5";
#     Default-Stop "0 1 6";
#   * sources /lib/lsb/init-functions and exports PVE_SYSV_INIT=1;
#   * DAEMON=/usr/sbin/pve-firewall, PIDFILE=/run/pve-firewall.pid,
#     NAME=pve-firewall;
#   * start releases upstream's legacy ebtables/iptables/ip6tables pin with three
#     `update-alternatives --auto ... 2>/dev/null || true` lines, and those three
#     releases happen BEFORE supermox-logpipe starts the daemon (offline order);
#   * pve-firewall has NO reap-orphans call and NO bounded pidfile-alive confirm
#     loop -- that is the whole point of this guard (unlike spiceproxy/pvedaemon,
#     which both reap and confirm liveness). stop is `"$DAEMON" stop` only;
#     reload|force-reload is `"$DAEMON" restart`; restart re-dispatches stop then
#     start; status uses `start-stop-daemon --status --quiet --pidfile` with NO
#     --user (its pidfile is root-owned, so no owner cross-check is needed);
#   * an unknown argument prints the usage line and exits 2; the script ends with
#     a trailing `exit 0`; and nothing but the comment names a systemd unit
#     (ZERO systemd is a hard requirement, AGENTS.md / rule 5/10).
#
# The contract is checked twice: statically against the shipped file, and live by
# running the script offline against a scratch stub tree (supermox-logpipe,
# start-stop-daemon, a fake pve-firewall daemon, and an update-alternatives stub
# that logs each --auto backend release) so the release-before-start ORDER is
# pinned. Finally, four tamper self-tests inject a reap-orphans call, drop the
# alternatives release, insert systemctl, and turn the unknown-arg exit 2 into
# exit 0 -- each tampered copy MUST fail its matching assertion, proving this
# guard is not vacuous.
#
# start-stop-daemon is not installed on this machine, and the daemon/logpipe
# paths are absolute, so the lifecycle run uses a scratch copy of the script with
# those two absolute paths swapped for stubs. No root, no real /usr, no firewall.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/pve-firewall"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-pve-firewall.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin"

export ORDER_LOG="$tmp/order.log"
export STUB="$tmp/bin"

# --- stub tree: each one records what it was asked into the ordered log -------
# update-alternatives: logs every backend release it is asked to make.
cat > "$tmp/bin/update-alternatives" <<'EOF'
#!/bin/sh
case "${1:-}" in
  --auto) printf 'release:%s\n' "${2:-}" >> "${ORDER_LOG:?}" ;;
  *)      printf 'alternatives:%s\n' "$*" >> "${ORDER_LOG:?}" ;;
esac
exit 0
EOF

# supermox-logpipe: drop the tag, then run the rest (the daemon command).
cat > "$tmp/bin/supermox-logpipe" <<'EOF'
#!/bin/sh
printf 'logpipe-start\n' >> "${ORDER_LOG:?}"
shift
exec "$@"
EOF

# the fake pve-firewall daemon (the script's $DAEMON).
cat > "$tmp/bin/pve-firewall" <<'EOF'
#!/bin/sh
printf 'daemon-%s\n' "${1:-}" >> "${ORDER_LOG:?}"
exit 0
EOF

# start-stop-daemon: log the exact status arguments (no --user allowed).
cat > "$tmp/bin/start-stop-daemon" <<'EOF'
#!/bin/sh
printf 'ssd:%s\n' "$*" >> "${ORDER_LOG:?}"
exit 0
EOF

chmod +x "$tmp/bin/update-alternatives" "$tmp/bin/supermox-logpipe" \
  "$tmp/bin/pve-firewall" "$tmp/bin/start-stop-daemon"

fail=0

# ===========================================================================
# contract predicates: return 0 when the file holds the contract, 1 when not.
# Each is run against the shipped file (must pass) and against a deliberately
# tampered copy (must fail), so the guard cannot be vacuous.
# ===========================================================================

chk_lsb_header() {
  f="$1"
  grep -qE '^# Provides:[[:space:]]+pve-firewall$' "$f" || return 1
  grep -qE '^# Required-Start:[[:space:]]+pvefw-logger pve-cluster \$network kmod$' "$f" || return 1
  grep -qE '^# Required-Stop:[[:space:]]+pvefw-logger pve-cluster \$network kmod$' "$f" || return 1
  grep -qE '^# Default-Start:[[:space:]]+2 3 4 5$' "$f" || return 1
  grep -qE '^# Default-Stop:[[:space:]]+0 1 6$' "$f" || return 1
  return 0
}

chk_init_functions() {
  grep -qE '^[[:space:]]*\. +/lib/lsb/init-functions' "$1"
}

chk_pve_sysv_init() {
  grep -qE '^[[:space:]]*export PVE_SYSV_INIT=1' "$1"
}

chk_daemon_pidfile_name() {
  f="$1"
  grep -qE '^DAEMON=/usr/sbin/pve-firewall$' "$f" || return 1
  grep -qE '^PIDFILE=/run/pve-firewall\.pid$' "$f" || return 1
  grep -qE '^NAME=pve-firewall$' "$f" || return 1
  return 0
}

chk_alternatives_release() {
  f="$1"
  grep -qE 'update-alternatives --auto ebtables 2>/dev/null \|\| true' "$f" || return 1
  grep -qE 'update-alternatives --auto iptables 2>/dev/null \|\| true' "$f" || return 1
  grep -qE 'update-alternatives --auto ip6tables 2>/dev/null \|\| true' "$f" || return 1
  return 0
}

# pve-firewall must NOT reap orphans (sibling daemons do; this one must not).
chk_no_reap() {
  ! grep -q 'reap-orphans' "$1"
}

# pve-firewall must NOT carry the bounded pidfile-alive confirm loop that
# spiceproxy/pvedaemon use (tr-digits + kill -0 + bounded while on $i).
chk_no_alive_loop() {
  ! grep -qE "kill -0|tr -cd '0-9'|while \[ \"\\\$i\" -lt" "$1"
}

# status cross-checks the root-owned pidfile WITHOUT an owner (--user) guard.
chk_status_no_user() {
  f="$1"
  grep -qE -- '--status[^-]*--quiet[^-]*--pidfile' "$f" || return 1
  ! grep -qE -- '--status.*--user' "$f"
}

chk_trailing_exit0() {
  [ "$(tail -n 1 "$1" | tr -d '[:space:]')" = "exit0" ]
}

# ZERO systemd: no systemctl/systemd/sd_notify/journalctl outside our own
# systemd-tmpfiles naming (same rule tests/test-init-scripts.sh enforces).
chk_no_systemd() {
  ! sed 's/systemd-tmpfiles/SMXTMP/g' "$1" | grep -qE 'systemctl|systemd|sd_notify|journalctl'
}

# ===========================================================================
# offline lifecycle run: swap the two absolute paths for stubs, run an action,
# return its exit code; the ordered log shows exactly what it called.
# ===========================================================================
make_runnable() {
  cp "$1" "$tmp/pf.sh"
  sed -i -e "s#/usr/lib/supermox/supermox-logpipe#$STUB/supermox-logpipe#g" \
         -e "s#/usr/sbin/pve-firewall#$STUB/pve-firewall#g" "$tmp/pf.sh"
  # the repo ships init scripts non-executable (dh_installinit chmods at install),
  # but the restart branch re-dispatches through "$0", so the copy needs +x.
  chmod +x "$tmp/pf.sh"
}

run_action() {
  rm -f "$ORDER_LOG"
  local rc=0
  PATH="$STUB:$PATH" sh "$tmp/pf.sh" "$1" >"$tmp/out.log" 2>&1 || rc=$?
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

assert_ok "LSB header"            chk_lsb_header          "$src"
assert_ok "init-functions source" chk_init_functions      "$src"
assert_ok "PVE_SYSV_INIT=1"       chk_pve_sysv_init       "$src"
assert_ok "DAEMON/PIDFILE/NAME"   chk_daemon_pidfile_name "$src"
assert_ok "alternatives release"  chk_alternatives_release "$src"
assert_ok "no reap-orphans"       chk_no_reap             "$src"
assert_ok "no alive loop"         chk_no_alive_loop       "$src"
assert_ok "status has no --user"  chk_status_no_user      "$src"
assert_ok "trailing exit 0"       chk_trailing_exit0      "$src"
assert_ok "no systemd"            chk_no_systemd          "$src"
make_runnable "$src"
if ! usage_exits_2 "$src"; then
  echo "FAIL: $src unknown argument did not exit 2"
  fail=1
fi

# ===========================================================================
# 2) offline lifecycle ORDER: the three backend releases precede the start,
#    and start actually starts the daemon. This is what the stub tree pins.
# ===========================================================================
expect_order() { # $1 = action, $2 = expected log (tab via printf)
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

printf 'release:ebtables\nrelease:iptables\nrelease:ip6tables\nlogpipe-start\ndaemon-start\n' > "$tmp/exp-start"
printf 'daemon-stop\n' > "$tmp/exp-stop"
printf 'daemon-restart\n' > "$tmp/exp-reload"
printf 'daemon-stop\nrelease:ebtables\nrelease:iptables\nrelease:ip6tables\nlogpipe-start\ndaemon-start\n' > "$tmp/exp-restart"

expect_order start   "$tmp/exp-start"
expect_order stop    "$tmp/exp-stop"
expect_order reload  "$tmp/exp-reload"
expect_order restart "$tmp/exp-restart"

# status must reach start-stop-daemon with --status --quiet --pidfile and no --user
run_action status
if ! grep -qE '^ssd:--status --quiet --pidfile /run/pve-firewall\.pid$' "$ORDER_LOG"; then
  echo "FAIL: status did not call start-stop-daemon --status --quiet --pidfile (got: $(grep '^ssd:' "$ORDER_LOG" || echo none))"
  fail=1
fi
if grep -q -- '--user' "$ORDER_LOG"; then
  echo "FAIL: pve-firewall status cross-checks owner (--user); its pidfile is root-owned"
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

# insert a reap-orphans call before the logpipe start (sibling behaviour)
awk '/supermox-logpipe/ && !d { print "    /usr/lib/supermox/supermox-reap-orphans \"$NAME\" \"$PIDFILE\""; d=1 } { print }' \
  "$src" > "$tmp/tamper-reap.sh"
assert_tamper "no reap-orphans" chk_no_reap "$tmp/tamper-reap.sh"

# drop the three update-alternatives --auto release lines
sed '/update-alternatives --auto/d' "$src" > "$tmp/tamper-norel.sh"
assert_tamper "alternatives release" chk_alternatives_release "$tmp/tamper-norel.sh"

# insert a systemctl call (systemd would appear)
awk '/export PVE_SYSV_INIT=1/ && !d { print; print "systemctl is-active pve-firewall"; d=1; next } { print }' \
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
echo "OK: init.d/pve-firewall keeps its LSB contract, releases the ebtables/iptables/ip6tables pin before start, never reaps or confirms liveness, stops/reloads/reads status correctly, exits 2 on a bad argument, and stays systemd-free"
