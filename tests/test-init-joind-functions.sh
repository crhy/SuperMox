#!/usr/bin/env bash
# Offline guards for the never-tested functions of init.d/supermox-joind:
# cluster_probe and start_daemon.
#
# tests/test-init-joind.sh drives the start/stop/status ACTIONS end to end
# (real start-stop-daemon, a real supermox.state probe via SUPERMOX_ETC +
# PYTHONPATH=src) but never names a function: a word-boundary grep over tests/
# finds no reference to cluster_probe or start_daemon. The actions themselves
# are not re-guarded (the functions are).
#
# The script's function prelude is cut before its dispatcher (`case "$1" in`
# with a QUOTED $1, like supermox-wg, not `case "${1:-}" in` like the other
# scripts) so sourcing it only defines functions, exactly like
# tests/test-init-wg-functions.sh does for supermox-wg. The head runs
# `. /lib/lsb/init-functions` and reads JOIND_BIN/JOIND_PIDFILE/JOIND_LOGPIPE/
# JOIND_PYTHON/JOIND_HOST/JOIND_PORT AT SOURCE TIME but SUPERMOX_ETC only at
# CALL time (the python -c reads it via base_dir()), so every case sets the
# JOIND_* env before sourcing and the state dir at the call.
# No root, no network, no real /run, no real daemon (JOIND_BIN is a stub), no systemd.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-joind"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-joind-functions.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin"

# Cut the script before its dispatcher so sourcing only defines functions.
sed '/^case "$1" in/,$d' "$src" > "$tmp/head.sh"
bash -n "$tmp/head.sh"

# Recording logpipe stub: one `ARG [<arg>]` line per "$@", exit $LP_RC (read
# from an exported env so the stub is EXPORT-safe for the rc-passthrough case).
cat > "$tmp/lp" <<'EOF'
#!/bin/sh
for a in "$@"; do printf 'ARG [%s]\n' "$a"; done
exit "${LP_RC:-0}"
EOF
chmod +x "$tmp/lp"

PROBE_OUT="$tmp/probe.out"
PROBE_ERR="$tmp/probe.err"
PROBE_RC="$tmp/probe.rc"
SD_OUT="$tmp/sd.out"
SD_RC="$tmp/sd.rc"

# A real cluster member dir, created the way the probe finds one (measured at
# this tip), and a broken state dir the probe cannot read.
member="$tmp/member"; empty="$tmp/empty"; broken="$tmp/broken"
mkdir -p "$member" "$empty" "$broken"
SUPERMOX_ETC="$member" PYTHONPATH="$PWD/src" python3 - <<'EOF'
from supermox import secret, state
st = state.NodeState()
st.create_cluster(secret.generate(), "node1", ["127.0.0.1:8743"])
st.save()
EOF
printf 'not json\n' > "$broken/cluster.keys"
chmod 0600 "$broken/cluster.keys"

fail=0
checks=0

# run_probe PYTHON STATE_DIR: source the prelude in a fresh bash with
# PYTHONPATH=src and JOIND_PYTHON=$PYTHON exported at SOURCE time, then set
# SUPERMOX_ETC=$STATE_DIR at CALL time and call cluster_probe. rc -> $PROBE_RC,
# stdout -> $PROBE_OUT, stderr -> $PROBE_ERR.
run_probe() {
  local py=$1 state_dir=$2
  env PYTHONPATH="$PWD/src" JOIND_PYTHON="$py" \
    bash -c '. "$0"; export SUPERMOX_ETC="'"$state_dir"'"; \
      cluster_probe > "$1" 2> "$2"; printf "%s\n" "$?" > "$3"' \
    "$tmp/head.sh" "$PROBE_OUT" "$PROBE_ERR" "$PROBE_RC"
}

# expect_probe DESC WANT_RC WANT_OUT WANT_ERR: exact rc and exact stdout/stderr.
expect_probe() {
  local desc=$1 want_rc=$2 want_out=$3 want_err=$4
  checks=$((checks + 1))
  if [ "$(cat "$PROBE_RC")" != "$want_rc" ] \
     || ! cmp -s "$PROBE_OUT" "$want_out" \
     || ! cmp -s "$PROBE_ERR" "$want_err"; then
    printf 'FAIL: %s: rc=[%s] out=[%s] err=[%s], expected rc=[%s] out=[%s] err=[%s]\n' \
      "$desc" "$(cat "$PROBE_RC")" "$(cat "$PROBE_OUT")" "$(cat "$PROBE_ERR")" \
      "$want_rc" "$(cat "$want_out")" "$(cat "$want_err")"
    fail=1
  fi
}

# run_sd BIN PIDFILE HOST PORT LP_RC: source the prelude in a fresh bash with
# JOIND_BIN/JOIND_PIDFILE/JOIND_LOGPIPE and (when given) JOIND_HOST/JOIND_PORT
# exported at SOURCE TIME, then call start_daemon against the recording stub.
# The recorded args -> $SD_OUT, the function rc -> $SD_RC.
run_sd() {
  local bin=$1 pidfile=$2 host=$3 port=$4 lp_rc=$5 extra=''
  [ -n "$host" ] && extra="$extra JOIND_HOST=$host"
  [ -n "$port" ] && extra="$extra JOIND_PORT=$port"
  env JOIND_BIN="$bin" JOIND_PIDFILE="$pidfile" JOIND_LOGPIPE="$tmp/lp" \
    LP_RC="$lp_rc" $extra \
    bash -c '. "$0"; start_daemon > "$1" 2>/dev/null; printf "%s\n" "$?" > "$2"' \
    "$tmp/head.sh" "$SD_OUT" "$SD_RC"
}

# want_sd DESC WANT_FILE: $SD_OUT must hold EXACTLY these recorded args, in
# exactly this order.
want_sd() {
  local desc=$1 want=$2
  checks=$((checks + 1))
  if ! cmp -s "$SD_OUT" "$want"; then
    echo "FAIL: $desc: recorded start_daemon args differ from:"
    sed 's/^/  want   /' "$want"
    sed 's/^/  actual /' "$SD_OUT"
    fail=1
  fi
}

# --- cluster_probe ---------------------------------------------------------

: > "$tmp/no"      ; printf 'no\n'  > "$tmp/no"
: > "$tmp/yes"     ; printf 'yes\n' > "$tmp/yes"
: > "$tmp/emptyf"
: > "$tmp/nodead"

# Empty state dir: the probe says no, in silence, rc 0.
run_probe python3 "$empty"
expect_probe 'cluster_probe: no cluster says exactly no, rc 0, silent' 0 "$tmp/no" "$tmp/emptyf"

# A real cluster member: the probe says yes, in silence, rc 0.
run_probe python3 "$member"
expect_probe 'cluster_probe: a cluster member says exactly yes, rc 0, silent' 0 "$tmp/yes" "$tmp/emptyf"

# Broken state (cluster.keys is not JSON): python raises, the probe's
# 2>/dev/null swallows it, so stdout is empty and rc is 1.
run_probe python3 "$broken"
expect_probe 'cluster_probe: unreadable state is silent, rc 1' 1 "$tmp/emptyf" "$tmp/emptyf"

# The probe could not run at all (dead python): rc 127, no stdout, no stderr
# (the 2>/dev/null swallows the shell's "command not found").
run_probe /nonexistent "$member"
expect_probe 'cluster_probe: dead python is rc 127, silent' 127 "$tmp/emptyf" "$tmp/emptyf"

# SUPERMOX_ETC is read at CALL time, not at source time: source with the empty
# dir exported, then override it to the member dir at the call -> yes.
checks=$((checks + 1))
out="$(env SUPERMOX_ETC="$empty" \
  bash -c 'export PYTHONPATH="$PWD/src" JOIND_PYTHON=python3; . "$0"; \
    export SUPERMOX_ETC="'"$member"'"; cluster_probe' "$tmp/head.sh" 2>/dev/null)"
if [ "$out" != "yes" ]; then
  echo "FAIL: cluster_probe: SUPERMOX_ETC is not read at CALL time (got [$out])"
  fail=1
fi

# JOIND_PYTHON is read at SOURCE time, not at call time: source with python3,
# then set JOIND_PYTHON=/nonexistent at the call -> still python3 (yes),
# whereas baking a dead python at source would be rc 127.
checks=$((checks + 1))
out="$(env SUPERMOX_ETC="$member" \
  bash -c 'export PYTHONPATH="$PWD/src" JOIND_PYTHON=python3; . "$0"; \
    JOIND_PYTHON=/nonexistent; cluster_probe' "$tmp/head.sh" 2>/dev/null)"
if [ "$out" != "yes" ]; then
  echo "FAIL: cluster_probe: JOIND_PYTHON is not baked at SOURCE time (got [$out])"
  fail=1
fi

# --- start_daemon ----------------------------------------------------------

# The exact recorded list with the default host/`:port` (no JOIND_HOST/
# JOIND_PORT at source -> --host * and --port 8743). NAME is hardcoded: the
# FIRST recorded arg is literally supermox-joind.
{
  printf '%s\n' \
    'ARG [supermox-joind]' \
    'ARG [start-stop-daemon]' \
    'ARG [--start]' \
    'ARG [--quiet]' \
    'ARG [--background]' \
    'ARG [--make-pidfile]' \
    'ARG [--pidfile]' \
    'ARG [/stub/pid]' \
    'ARG [--exec]' \
    'ARG [/stub/daemon]' \
    'ARG [--]' \
    'ARG [--host]' \
    'ARG [*]' \
    'ARG [--port]' \
    'ARG [8743]'
} > "$tmp/want-default"
run_sd /stub/daemon /stub/pid '' '' 0
want_sd 'start_daemon: the exact 15-arg call with defaults * and 8743' "$tmp/want-default"
checks=$((checks + 1))
if [ "$(head -n 1 "$SD_OUT")" != "ARG [supermox-joind]" ]; then
  echo "FAIL: start_daemon: the hardcoded NAME tag is not the first recorded arg"
  fail=1
fi

# Explicit overrides at source time are used verbatim.
{
  printf '%s\n' \
    'ARG [supermox-joind]' \
    'ARG [start-stop-daemon]' \
    'ARG [--start]' \
    'ARG [--quiet]' \
    'ARG [--background]' \
    'ARG [--make-pidfile]' \
    'ARG [--pidfile]' \
    'ARG [/run/joind.pid]' \
    'ARG [--exec]' \
    'ARG [/usr/sbin/supermox-joind]' \
    'ARG [--]' \
    'ARG [--host]' \
    'ARG [127.0.0.1]' \
    'ARG [--port]' \
    'ARG [1]'
} > "$tmp/want-explicit"
run_sd /usr/sbin/supermox-joind /run/joind.pid 127.0.0.1 1 0
want_sd 'start_daemon: explicit host/port at source are used verbatim' "$tmp/want-explicit"

# rc passthrough: the stub (which reads its exit code from an exported env)
# exits 3 -> start_daemon rc 3. start_daemon guards nothing: the same call and
# rc happen whether or not any cluster state exists (the dispatcher decides).
run_sd /stub/daemon /stub/pid '' '' 3
checks=$((checks + 1))
if [ "$(cat "$SD_RC")" != "3" ]; then
  echo "FAIL: start_daemon: stub exit 3 did not pass through as rc 3 (got [$(cat "$SD_RC")])"
  fail=1
fi
want_sd 'start_daemon: rc passthrough still runs the exact same call' "$tmp/want-default"

if [ "$fail" -ne 0 ]; then
  exit 1
fi
rm -rf "$tmp"
echo "OK: $checks cluster_probe contracts (yes/no/broken/dead, CALL-time SUPERMOX_ETC" \
  'vs SOURCE-time JOIND_PYTHON) and the start_daemon arg list, hardcoded tag,' \
  'host/port defaults vs overrides and rc passthrough of init.d/supermox-joind pinned'
