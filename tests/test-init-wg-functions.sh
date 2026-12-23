#!/usr/bin/env bash
# Offline guards for the never-tested functions of init.d/supermox-wg:
# sync_routes, not_for_this_script and up.
#
# tests/test-init-wg.sh drives the start/stop/restart/reload/status ACTIONS
# end to end with PATH-stubbed ip/wg-quick, but never names a function: a
# word-boundary grep over tests/ finds no reference to sync_routes or
# not_for_this_script, and the only `up` there is that test's OWN stub
# (up() { touch "$IP_UP"; }), so `up` is pinned below by behaviour (the
# `ip link show wg0` rc passthrough), never by grep name. The actions
# themselves are not re-guarded (the functions are).
#
# The script's function prelude is cut before its dispatcher (`case "$1" in`
# with a QUOTED $1, not `case "${1:-}" in` like the other scripts) so
# sourcing it only defines functions, exactly like
# tests/test-init-cgroups-functions.sh and tests/test-init-corosync-functions.sh
# do for their scripts. The script honours SUPERMOX_WG_ROOT, SUPERMOX_WG_DIR
# and SUPERMOX_WG_LOG, so every check points them at a scratch tree under
# build/ with a recording `ip` stub first on PATH. The sourced head runs
# `set -eu`, so every failing function return is caught inside its own
# bash -c and kills nothing but the report.
# No root, no network, no real /etc/wireguard, no systemd.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-wg"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-wg-functions.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin" "$tmp/root/nested"

# Cut the script before its dispatcher so sourcing only defines functions.
sed '/^case "$1" in/,$d' "$src" > "$tmp/head.sh"

# ip stub: args starting `-6 route show` cat $ROUTES and exit $SHOW_RC (the
# show itself is not recorded); every other call records "$*" to $CALLS and
# exits $DEL_RC for dels and $REPLACE_RC for everything else.
cat > "$tmp/bin/ip" <<'EOF'
#!/bin/sh
case "$*" in
  "-6 route show"*) cat "$ROUTES"; exit "$SHOW_RC" ;;
esac
printf '%s\n' "$*" >> "$CALLS"
case "$*" in
  "-6 route del"*) exit "$DEL_RC" ;;
  *) exit "$REPLACE_RC" ;;
esac
EOF
chmod +x "$tmp/bin/ip"

# CONF and the shown-routes table, as measured at this tip.
cat > "$tmp/root/wg0.conf" <<'EOF'
Interface = x
AllowedIPs = fd0a:1::1/128, fd0a:1::2/128, 10.0.0.5/32

AllowedIPs = fd0a:1::2/128
EOF
cat > "$tmp/routes" <<'EOF'
fd0a:1::1/128 proto kernel metric 256 pref medium
fd0a:1::9/128 metric 256 pref medium
fd0a:1::2 dev wg0 metric 256 pref medium
fd0a:2::7/128 dev wg0 proto ra metric 100
EOF

CALLS="$tmp/calls"
OUT="$tmp/out"
RCFILE="$tmp/rc"
export CALLS OUT RCFILE ROUTES="$tmp/routes"

fail=0
checks=0

# run_fn FN [ARGS...]: source the function prelude in a fresh bash -c and
# call FN there with SUPERMOX_WG_ROOT = $tmp/root, SUPERMOX_WG_LOG =
# $tmp/wg.log, SUPERMOX_WG_DIR = $WG_DIR (empty falls back to the default
# ${SUPERMOX_WG_DIR:-$WG_ROOT}) and the ip stub first on PATH. The function's
# rc lands in $RCFILE, its combined stdout+stderr in $OUT, and every
# non-show ip call in $CALLS (both truncated first).
WG_DIR=''
REPLACE_RC=0
DEL_RC=0
SHOW_RC=0
run_fn() {
  : > "$CALLS"
  : > "$OUT"
  env PATH="$tmp/bin:$PATH" REPLACE_RC="$REPLACE_RC" DEL_RC="$DEL_RC" SHOW_RC="$SHOW_RC" \
    SUPERMOX_WG_ROOT="$tmp/root" SUPERMOX_WG_LOG="$tmp/wg.log" SUPERMOX_WG_DIR="$WG_DIR" \
    bash -c '. "$0" 2>/dev/null; rc=0; "$@" > "$OUT" 2>&1 || rc=$?; printf "%s\n" "$rc" > "$RCFILE"' \
    "$tmp/head.sh" "$@"
}

# expect_rc_out DESC WANT_RC [WANT_OUT_FILE]: exact rc and exact combined output.
expect_rc_out() {
  local desc=$1 want_rc=$2 want_out=${3:-/dev/null}
  checks=$((checks + 1))
  if [ "$(cat "$RCFILE")" != "$want_rc" ] || ! cmp -s "$OUT" "$want_out"; then
    printf 'FAIL: %s: rc=[%s] out=[%s], expected rc=[%s] out=[%s]\n' \
      "$desc" "$(cat "$RCFILE")" "$(cat "$OUT")" "$want_rc" "$(cat "$want_out")"
    fail=1
  fi
}

# want_calls DESC WANT_FILE: $CALLS must hold EXACTLY these ip calls, in
# exactly this order.
want_calls() {
  local desc=$1 want=$2
  checks=$((checks + 1))
  if ! cmp -s "$CALLS" "$want"; then
    echo "FAIL: $desc: ip calls differ from:"
    sed 's/^/  want   /' "$want"
    sed 's/^/  actual /' "$CALLS"
    fail=1
  fi
}

# --- sync_routes: happy path -------------------------------------------------

# The table below is pinned in one byte-exact shot: the two replaces keep the
# FULL prefix (fd0a:1::1/128, fd0a:1::2/128); grep '^AllowedIPs' | cut -d' '
# -f3 keeps only the third space-field, so a multi-address line routes just
# its FIRST address - exactly two replaces, 10.0.0.5/32 and the line's
# duplicate fd0a:1::2/128 are never replaced; awk drops the proto kernel
# line, so the interface's own kernel address route fd0a:1::1/128 stays; a
# shown route whose mask-stripped $1 is wanted (fd0a:1::2) is kept; and the
# stale routes go by mask-STRIPPED prefix (fd0a:1::9, fd0a:2::7, no /128).
printf '%s\n' \
  '-6 route replace fd0a:1::1/128 dev wg0' \
  '-6 route replace fd0a:1::2/128 dev wg0' \
  '-6 route del fd0a:1::9 dev wg0' \
  '-6 route del fd0a:2::7 dev wg0' > "$tmp/want-sync"
run_fn sync_routes
expect_rc_out 'sync_routes: happy path returns 0 in silence' 0
want_calls 'sync_routes: the four route calls in exactly this order' "$tmp/want-sync"

# --- sync_routes: replace failure ---------------------------------------------

# REPLACE_RC=1: `|| return 1` fires after the FIRST replace: rc 1, one call,
# no show, no dels.
REPLACE_RC=1
run_fn sync_routes
expect_rc_out 'sync_routes: failed replace returns 1 after the first replace only' 1
printf '%s\n' '-6 route replace fd0a:1::1/128 dev wg0' > "$tmp/want-one-call"
want_calls 'sync_routes: failed replace: single call, no show, no dels' "$tmp/want-one-call"
REPLACE_RC=0

# --- sync_routes: show failure -------------------------------------------------

# SHOW_RC=9: the failed command substitution inside the for-word list is NOT
# fatal under the head's set -eu: rc stays 0 and the dels still run.
SHOW_RC=9
run_fn sync_routes
expect_rc_out 'sync_routes: failed ip -6 route show still returns 0' 0
want_calls 'sync_routes: failed ip -6 route show: the dels still run' "$tmp/want-sync"
SHOW_RC=0

# --- sync_routes: del failure ---------------------------------------------------

# The dels run `|| true`: a failing del changes nothing, rc stays 0 and both
# dels still run.
DEL_RC=1
run_fn sync_routes
expect_rc_out 'sync_routes: failing dels do not change rc (|| true)' 0
want_calls 'sync_routes: failing dels still run, in order' "$tmp/want-sync"
DEL_RC=0

# --- not_for_this_script ----------------------------------------------------------

# Nested-namespace config (SUPERMOX_WG_DIR below WG_ROOT): warns through
# log_warning_msg and returns 0.
WG_DIR="$tmp/root/nested"
run_fn not_for_this_script
printf 'supermox-wg: %s is a nested-namespace config; bring it up in its own namespace ... (warning).\n' \
  "$tmp/root/nested/wg0.conf" > "$tmp/want-nested"
expect_rc_out 'not_for_this_script: nested config warns and returns 0' 0 "$tmp/want-nested"

# Default CONF_DIR == WG_ROOT: returns 1 and prints NOTHING. Under set -e a
# plain `func; echo` sequence dies on the rc 1, so the rc is caught inside
# the bash -c (|| rc=$?) exactly like above.
WG_DIR=''
run_fn not_for_this_script
expect_rc_out 'not_for_this_script: default config dir returns 1, silent' 1

# --- up ---------------------------------------------------------------------------

# up is the `ip link show wg0` rc passthrough, output suppressed: stub exit 1
# -> rc 1, stub exit 0 -> rc 0, and the stub sees exactly `link show wg0`.
REPLACE_RC=1
run_fn up
expect_rc_out 'up: ip link show failing returns 1' 1
printf '%s\n' 'link show wg0' > "$tmp/want-link-show"
want_calls 'up: calls exactly ip link show wg0 (stub rc 1)' "$tmp/want-link-show"
REPLACE_RC=0
run_fn up
expect_rc_out 'up: ip link show succeeding returns 0' 0
want_calls 'up: calls exactly ip link show wg0 (stub rc 0)' "$tmp/want-link-show"

if [ "$fail" -ne 0 ]; then
  exit 1
fi
rm -rf "$tmp"
echo "OK: $checks sync_routes table-and-failure cases, both not_for_this_script" \
  'branches and the up passthrough of init.d/supermox-wg pinned'
