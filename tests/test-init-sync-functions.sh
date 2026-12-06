#!/usr/bin/env bash
# Offline guards for the never-tested status reporter of init.d/supermox-sync:
# do_status.
#
# tests/test-init-sync.sh drives the start/stop ACTIONS end to end and
# tests/test-init-sync-flags.sh pins the syncthing argv, but neither names
# do_status: a word-boundary grep over tests/ finds no reference to it. The
# actions themselves are not re-guarded (the function is).
#
# The script's function prelude is cut before its dispatcher (`case "$1" in`
# with a QUOTED $1, like supermox-joind, so the cut removes the dispatch and
# the `exit $?` tail) so sourcing it only defines functions, exactly like
# tests/test-init-joind-functions.sh does for supermox-joind. The head runs
# `. /lib/lsb/init-functions` and assigns STATE_DIR/PID_DIR/LOG_DIR/
# USERS_FILE/BASE_PORT AT SOURCE TIME but do_status reads them at CALL time,
# so every case overrides all five AFTER the `.` and then calls do_status;
# where /lib/lsb/init-functions is absent its dot-source is replaced with
# stubs for the three log_*_msg helpers (do_status itself calls none of them).
# No root, no network, no real /run or /var/lib, no start-stop-daemon, no
# syncthing, no signals sent and no process spawned: the live pid is the
# harness's own $$ (running for its whole duration) and the dead one 999999.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-sync"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-sync-functions.tmp"
rm -rf "$tmp"
mkdir -p "$tmp"
trap 'rm -rf "$tmp"' EXIT

# Cut the script before its dispatcher so sourcing only defines functions, and
# pin here that the cut really removed the dispatcher and the exit tail.
if [ -r /lib/lsb/init-functions ]; then
  sed '/^case "$1" in/,$d' "$src" > "$tmp/head.sh"
else
  sed -e '/^case "$1" in/,$d' \
    -e 's|^\. /lib/lsb/init-functions$|log_action_msg() { :; }; log_warning_msg() { :; }; log_failure_msg() { :; }|' \
    "$src" > "$tmp/head.sh"
fi
bash -n "$tmp/head.sh"
if grep -E 'case "\$1" in' "$tmp/head.sh" || grep -F 'exit $?' "$tmp/head.sh"; then
  echo "FAIL: the head cut left the case dispatch or the exit \$? tail in"
  exit 1
fi

ST_OUT="$tmp/status.out"
ST_ERR="$tmp/status.err"
ST_RC="$tmp/status.rc"

fail=0
checks=0

# run_status USERS_FILE PID_DIR BASE_PORT: source the prelude in a fresh bash,
# override the five path/port variables AFTER the source (the head reassigns
# them at source time, and STATE_DIR/LOG_DIR move into $tmp too), then call
# do_status. stdout -> $ST_OUT, stderr -> $ST_ERR, rc -> $ST_RC.
run_status() {
  local uf=$1 pidd=$2 base_port=$3
  env SMX_USERS_FILE="$uf" SMX_PID_DIR="$pidd" SMX_BASE_PORT="$base_port" \
    SMX_STATE_DIR="$tmp/state" SMX_LOG_DIR="$tmp/log" \
    bash -c '. "$0"; USERS_FILE="$SMX_USERS_FILE" STATE_DIR="$SMX_STATE_DIR" PID_DIR="$SMX_PID_DIR" LOG_DIR="$SMX_LOG_DIR" BASE_PORT="$SMX_BASE_PORT"; \
      do_status > "$1" 2> "$2"; printf "%s\n" "$?" > "$3"' \
    "$tmp/head.sh" "$ST_OUT" "$ST_ERR" "$ST_RC"
}

# expect_status DESC WANT_RC WANT_OUT WANT_ERR: exact rc and exact stdout/stderr.
expect_status() {
  local desc=$1 want_rc=$2 want_out=$3 want_err=$4
  checks=$((checks + 1))
  if [ "$(cat "$ST_RC")" != "$want_rc" ] \
     || ! cmp -s "$ST_OUT" "$want_out" \
     || ! cmp -s "$ST_ERR" "$want_err"; then
    printf 'FAIL: %s: rc=[%s] out=[%s] err=[%s], expected rc=[%s] out=[%s] err=[%s]\n' \
      "$desc" "$(cat "$ST_RC")" "$(cat "$ST_OUT")" "$(cat "$ST_ERR")" \
      "$want_rc" "$(cat "$want_out")" "$(cat "$want_err")"
    fail=1
  fi
}

# A pid guaranteed running for the whole harness: the harness's own $$ (the
# inner bash running do_status is its child); a pid that is definitely dead:
# 999999. No signal is ever sent and no process is ever spawned.
live=$$

: > "$tmp/empty"

# USERS_FILE bodies. users() strips `#...` and blank lines, so a comment-only
# (or empty) USERS_FILE yields an empty klist.
printf 'alice\n' > "$tmp/users-one"
printf 'a\nb\nc\n' > "$tmp/users-three"
printf '# only a comment\n\n   \n' > "$tmp/users-comments"
printf 'x\n' > "$tmp/users-x"
: > "$tmp/users-empty"

# PID_DIRs: a live pid file, a dead one, an empty one, and one with no pid
# files at all. In the three-user dir only b has a (live) pid file.
mkdir -p "$tmp/run-none" "$tmp/run-live" "$tmp/run-dead" "$tmp/run-empty" "$tmp/run-three"
printf '%s\n' "$live" > "$tmp/run-live/alice.pid"
printf '999999\n' > "$tmp/run-dead/alice.pid"
: > "$tmp/run-empty/alice.pid"
printf '%s\n' "$live" > "$tmp/run-three/b.pid"

# The real dirs the script's defaults name must be untouched by this harness:
# record which exist BEFORE any case runs, and compare afterwards.
real_before=""
for real in /run/supermox-sync /var/lib/supermox-sync /var/log/supermox-sync; do
  [ -e "$real" ] && real_before="$real_before $real"
done

# --- empty klist: missing, empty or comment-only USERS_FILE -----------------

printf 'supermox-sync: no %s\n' "$tmp/users-missing" > "$tmp/want-nousers"
run_status "$tmp/users-missing" "$tmp/run-none" 8384
expect_status 'do_status: a missing USERS_FILE prints exactly supermox-sync: no <USERS_FILE>, rc 0' \
  0 "$tmp/want-nousers" "$tmp/empty"

printf 'supermox-sync: no %s\n' "$tmp/users-empty" > "$tmp/want-empty"
run_status "$tmp/users-empty" "$tmp/run-none" 8384
expect_status 'do_status: an empty USERS_FILE prints exactly supermox-sync: no <USERS_FILE>, rc 0' \
  0 "$tmp/want-empty" "$tmp/empty"

printf 'supermox-sync: no %s\n' "$tmp/users-comments" > "$tmp/want-comments"
run_status "$tmp/users-comments" "$tmp/run-none" 8384
expect_status 'do_status: a comment-only USERS_FILE is an empty klist, rc 0' \
  0 "$tmp/want-comments" "$tmp/empty"

# --- one live user, one dead/missing/empty pid file -------------------------

{ printf 'alice: running on 127.0.0.1:8384 (pid %s)\n' "$live"; } > "$tmp/want-live"
run_status "$tmp/users-one" "$tmp/run-live" 8384
expect_status 'do_status: a live pid prints exactly user: running on 127.0.0.1:<port> (pid <file contents>), rc 0' \
  0 "$tmp/want-live" "$tmp/empty"

printf 'alice: not running (would be 127.0.0.1:8384)\n' > "$tmp/want-dead"
run_status "$tmp/users-one" "$tmp/run-dead" 8384
expect_status 'do_status: a dead pid (999999) prints exactly user: not running (would be ...), rc 0' \
  0 "$tmp/want-dead" "$tmp/empty"

run_status "$tmp/users-one" "$tmp/run-none" 8384
expect_status 'do_status: no pid file prints exactly user: not running (would be ...), rc 0' \
  0 "$tmp/want-dead" "$tmp/empty"

run_status "$tmp/users-one" "$tmp/run-empty" 8384
expect_status 'do_status: an empty pid file prints exactly user: not running (would be ...), rc 0' \
  0 "$tmp/want-dead" "$tmp/empty"

# --- three users, only b live: the check is per user, ports ascend per user -

{
  printf 'a: not running (would be 127.0.0.1:8384)\n'
  printf 'b: running on 127.0.0.1:8385 (pid %s)\n' "$live"
  printf 'c: not running (would be 127.0.0.1:8386)\n'
} > "$tmp/want-three"
run_status "$tmp/users-three" "$tmp/run-three" 8384
expect_status 'do_status: a/b/c with only b live prints exactly those three pinned lines in file order, rc 0' \
  0 "$tmp/want-three" "$tmp/empty"

# The BASE_PORT override lands AFTER the source, not baked from it: the head
# reassigns BASE_PORT=8384 at source time, so this pins the ordering.
printf 'x: not running (would be 127.0.0.1:10000)\n' > "$tmp/want-baseport"
run_status "$tmp/users-x" "$tmp/run-none" 10000
expect_status 'do_status: BASE_PORT overridden after the source is used, not the source-time 8384' \
  0 "$tmp/want-baseport" "$tmp/empty"

# --- do_status never touches the real /run or /var/lib dirs -----------------

real_after=""
for real in /run/supermox-sync /var/lib/supermox-sync /var/log/supermox-sync; do
  [ -e "$real" ] && real_after="$real_after $real"
done
checks=$((checks + 1))
if [ "$real_before" != "$real_after" ]; then
  echo "FAIL: do_status created or removed one of the real supermox-sync dirs (before=[$real_before] after=[$real_after])"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: $checks do_status contracts (missing/empty/comment-only USERS_FILE, live" \
  'pid, dead/missing/empty pid file, the three-user ascending-port and per-user live' \
  'cases, the after-source BASE_PORT override, always rc 0 and the untouched real' \
  '/run, /var/lib and /var/log dirs) of init.d/supermox-sync pinned'
