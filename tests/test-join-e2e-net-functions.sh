#!/usr/bin/env bash
# Offline guards for the never-tested WireGuard path helpers of
# scripts/join-e2e-net.sh: wg_dir_of and conf_of.
#
# tests/test-join-e2e.sh drives join-e2e.sh itself (its calls, flags and trap)
# but never names a function: a word-boundary grep over tests/ finds no
# reference to wg_dir_of or conf_of. The netns/ip/wg helpers of the same file
# (net_star, net_teardown, check_conf, manual_up, ping_across) are NOT
# offline-testable and are never called here: no `ip`, no `wg`, no `systemctl`,
# no netns, no root, no network.
#
# The file is SOURCED, not executed: it is entirely function definitions, with
# no `case "$1"` dispatcher and no top-level statements, so no sed head-cut is
# needed and sourcing runs nothing - pinned below, even under `set -u`.
# Both helpers print with printf and NO trailing newline, so the RAW bytes of
# every result are compared with cmp; a $(...) capture would strip a trailing
# newline and hide a change to echo.
set -euo pipefail

cd "$(dirname "$0")/.."

src="scripts/join-e2e-net.sh"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-join-e2e-net-functions.tmp"
rm -rf "$tmp"
mkdir -p "$tmp"
trap 'rm -rf "$tmp"' EXIT

fail=0
checks=0

# check DESC FN ARG WANT: source the file in a fresh bash (it defines the
# functions and runs nothing), call FN with exactly ARG, and pin the raw bytes
# printed and that the rc is 0.
check() {
  local desc=$1 fn=$2 arg=$3 want=$4 out="$tmp/out" rc=0
  checks=$((checks + 1))
  printf '%s' "$want" > "$tmp/want"
  bash -c '. "$0"; '"$fn"' "$1" > "$2"' "$src" "$arg" "$out" || rc=$?
  if [ "$rc" -ne 0 ] || ! cmp -s "$out" "$tmp/want"; then
    printf 'FAIL: %s: %s [%s] gave rc %s bytes [%s], expected rc 0 bytes [%s]\n' \
      "$desc" "$fn" "$arg" "$rc" "$(cat "$out")" "$want"
    fail=1
  fi
}

# --- wg_dir_of ---------------------------------------------------------------

# The hub name is an EXACT, case-sensitive match on the literal sma: only
# lowercase sma keeps the bare /etc/wireguard, with no trailing slash.
check 'wg_dir_of sma is the hub: bare /etc/wireguard, no trailing slash' wg_dir_of sma '/etc/wireguard'

# Every other value nests under /etc/wireguard/<value>.
check 'wg_dir_of smb nests under /etc/wireguard/smb' wg_dir_of smb '/etc/wireguard/smb'
check 'wg_dir_of node-a nests under /etc/wireguard/node-a' wg_dir_of node-a '/etc/wireguard/node-a'

# The hub match is case-sensitive: SMA is NOT the hub, it nests verbatim.
check 'wg_dir_of SMA is not the hub (case-sensitive): nests as /etc/wireguard/SMA' wg_dir_of SMA '/etc/wireguard/SMA'

# The empty argument keeps the nested form's slash: /etc/wireguard/.
check 'wg_dir_of "" keeps the trailing slash: /etc/wireguard/' wg_dir_of '' '/etc/wireguard/'

# --- conf_of -----------------------------------------------------------------

# conf_of = the wg_dir_of result + the literal /wg0.conf.
check 'conf_of sma is /etc/wireguard/wg0.conf' conf_of sma '/etc/wireguard/wg0.conf'
check 'conf_of smb is /etc/wireguard/smb/wg0.conf' conf_of smb '/etc/wireguard/smb/wg0.conf'
check 'conf_of node-a is /etc/wireguard/node-a/wg0.conf' conf_of node-a '/etc/wireguard/node-a/wg0.conf'

# With the empty argument the nesting slash and the /wg0.conf slash double up.
check 'conf_of "" doubles the slash: /etc/wireguard//wg0.conf' conf_of '' '/etc/wireguard//wg0.conf'

# --- sourcing and missing arguments ------------------------------------------

# Sourcing runs nothing: no dispatcher, no top-level assignments, so even
# under set -u the source alone is rc 0, silent, and overrides nothing.
checks=$((checks + 1))
if ! bash -c 'set -u; . "$0"' "$src" > "$tmp/s.out" 2> "$tmp/s.err" \
  || [ -s "$tmp/s.out" ] || [ -s "$tmp/s.err" ]; then
  echo "FAIL: sourcing $src under set -u must run nothing and exit 0 in silence"
  fail=1
fi

# A missing argument is the only non-zero path for wg_dir_of: $1 is unbound,
# which kills the shell with rc 127 before anything prints (measured). Hence
# every call above passes an argument, even the empty string.
checks=$((checks + 1))
rc=0
bash -c 'set -u; . "$0"; wg_dir_of' "$src" > "$tmp/n.out" 2> "$tmp/n.err" || rc=$?
if [ "$rc" -ne 127 ] || [ -s "$tmp/n.out" ] \
  || ! grep -q 'unbound variable' "$tmp/n.err"; then
  printf 'FAIL: wg_dir_of with no argument under set -u: expected rc 127, no'
  printf ' stdout, "unbound variable" on stderr; got rc %s out [%s] err [%s]\n' \
    "$rc" "$(cat "$tmp/n.out")" "$(cat "$tmp/n.err")"
  fail=1
fi

# Measured 2026-11-30: conf_of alone does NOT die rc 127 the way wg_dir_of
# does - its "$1" sits inside the $(wg_dir_of "$1") command substitution, so
# only that subshell dies on the unbound variable, the outer printf still
# prints with the empty expansion, and conf_of returns 0. Pinned as measured.
checks=$((checks + 1))
rc=0
printf '/wg0.conf' > "$tmp/want-noarg"
bash -c 'set -u; . "$0"; conf_of' "$src" > "$tmp/c.out" 2> "$tmp/c.err" || rc=$?
if [ "$rc" -ne 0 ] || ! cmp -s "$tmp/c.out" "$tmp/want-noarg" \
  || ! grep -q 'unbound variable' "$tmp/c.err"; then
  printf 'FAIL: conf_of with no argument under set -u: expected rc 0, stdout'
  printf ' [/wg0.conf], "unbound variable" on stderr; got rc %s out [%s] err [%s]\n' \
    "$rc" "$(cat "$tmp/c.out")" "$(cat "$tmp/c.err")"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: $checks wg_dir_of/conf_of contracts of scripts/join-e2e-net.sh pinned:" \
  'the case-sensitive hub sma bare vs every other value nested under' \
  '/etc/wireguard/<value>, the empty-argument trailing slash and conf_of' \
  'double slash, exact bytes with no trailing newline, a silent source under' \
  'set -u, wg_dir_of dying rc 127 on a missing argument and conf_of surviving' \
  'it as /wg0.conf'
