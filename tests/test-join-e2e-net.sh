#!/usr/bin/env bash
set -euo pipefail

# Offline guard for scripts/join-e2e-net.sh (f405): the helper SOURCED by both
# phases of join-e2e.sh ships with NO test on any ref (git ls-tree -r --name-only
# HEAD | grep -c test-join-e2e-net -> 0). The script itself is NOT edited
# (md5 c0f0f6226c23ea000b2090a2f4bbfac6 before/after; re-checked at the end).
#
# This guard pins the OFFLINE (pure-filesystem) meat only — the logic whose whole
# purpose is keeping the e2e honest:
#
#   1. wg_dir_of <ns>: sma keeps the default /etc/wireguard; a nested node sm*
#      gets its own directory below it (SUPERMOX_WG_DIR), or it overwrites
#      node-a's config and brings up the wrong overlay in its own namespace;
#   2. conf_of <ns>: <wg_dir_of>/wg0.conf;
#   3. check_conf: a missing wg0.conf reports "<ns> wg0.conf missing" and
#      returns non-zero; an Endpoint ending in :$WG_PORT passes; an Endpoint
#      ending in :$JOIN_PORT is reported "wg0.conf points at the join port"
#      and returns non-zero; any other Endpoint is reported
#      "<ns>: Endpoint <e>" and returns non-zero. The exact reported strings
#      are the e2e's failure signals, so they are pinned to the character.
#
# The netns-bound helpers (net_star, manual_up, net_teardown, ping_across) run
# only in the test VM under root/netns: this test only asserts they EXIST after
# sourcing (join-e2e.sh calls them in both phases) and NEVER calls them — no
# sudo, no netns, no ip commands (rule 14). Scratch lives under the gitignored
# build/ and is trap-cleaned.
#
# The two tamper self-tests at the end patch scratch COPIES of the script (never
# the real one): drop the *:"$WG_PORT" accept case so a CORRECT endpoint is
# wrongly flagged (rc 0 -> 1 + a bogus "Endpoint" line), and drop the
# :$JOIN_PORT grep so the dedicated "points at the join port" signal disappears.
# Each tamper flips its pinned signal; the real script must not (md5 re-checked).

cd "$(dirname "$0")/.."

SCRIPT="scripts/join-e2e-net.sh"
root="build/join-e2e-net-test"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

fail=0

MD5_EXPECTED='c0f0f6226c23ea000b2090a2f4bbfac6'

# --- sourcing preamble: exactly what join-e2e.sh's remote shells define -------
# JOIN_PORT/WG_PORT are read by the sourced check_conf; STATE/BIN complete the
# sourcing contract (used by the netns helpers, which this test never runs).
JOIN_PORT=8743
WG_PORT=51820
# shellcheck disable=SC2034  # sourcing contract; only the netns helpers use it
STATE="$root/state"
# shellcheck disable=SC2034  # sourcing contract; only the netns helpers use it
BIN=/opt/supermox/bin
pass() { printf 'PASS: %s\n' "$1"; }
fmsg() { printf 'FAIL: %s\n' "$1"; fail=1; }

set +e
# shellcheck disable=SC1090  # sourced helper has no shebang on purpose
source "$SCRIPT"
set -e

# assert_eq <what> <want> <got>
assert_eq() {
  local what="$1" want="$2" got="$3"
  if [ "$want" != "$got" ]; then
    echo "FAIL: $what: got '$got' want '$want'"
    fail=1
    return
  fi
  pass "$what"
}

# assert_fn <name>: the sourced helper defines <name> as a function (join-e2e.sh
# calls it in both phases); it is only pinned to EXIST, never executed here.
assert_fn() {
  if [ "$(type -t "$1" 2>/dev/null || true)" != function ]; then
    echo "FAIL: sourced $SCRIPT does not define $1() (join-e2e.sh calls it)"
    fail=1
    return
  fi
  pass "$1 defined"
}

# --- 1. the pure helpers, pinned exactly --------------------------------------
assert_eq 'wg_dir_of sma' '/etc/wireguard' "$(wg_dir_of sma)"
assert_eq 'wg_dir_of smb' '/etc/wireguard/smb' "$(wg_dir_of smb)"
assert_eq 'wg_dir_of smc' '/etc/wireguard/smc' "$(wg_dir_of smc)"
assert_eq 'conf_of sma' '/etc/wireguard/wg0.conf' "$(conf_of sma)"
assert_eq 'conf_of smc' '/etc/wireguard/smc/wg0.conf' "$(conf_of smc)"

# netns-bound helpers: exist, never run offline.
assert_fn net_star
assert_fn manual_up
assert_fn net_teardown
assert_fn ping_across

# --- 2. check_conf unit tests, offline ----------------------------------------
# wg_dir_of/conf_of point at /etc/wireguard, which only the VM (root) can write.
# The endpoint/missing-conf MEAT below runs against scratch fixtures: each run
# sources the script in a subshell that REPLACES only wg_dir_of's root with a
# scratch dir (conf_of and check_conf stay the sourced ones; the real wg_dir_of
# path rules are pinned above), so nothing under /etc is ever touched.
wgroot="$root/wg"
mkdir -p "$wgroot/smb" "$wgroot/smc"

# seed fixtures: one good conf (both peers on the WG port), one pointing at the
# join port, one on some other port; smmissing has no conf at all.
cat >"$wgroot/wg0.conf" <<CONF
[Interface]
PrivateKey = REDACTED
Address = fd00::a/128
[Peer]
Endpoint = 10.99.0.1:$WG_PORT
AllowedIPs = fd00::b/128
[Peer]
Endpoint = 10.99.1.2:$WG_PORT
AllowedIPs = fd00::c/128
CONF
cat >"$wgroot/smb/wg0.conf" <<CONF
[Interface]
PrivateKey = REDACTED
Address = fd00::b/128
[Peer]
Endpoint = 10.99.0.1:$JOIN_PORT
AllowedIPs = fd00::a/128
CONF
cat >"$wgroot/smc/wg0.conf" <<'CONF'
[Interface]
PrivateKey = REDACTED
Address = fd00::c/128
[Peer]
Endpoint = 10.99.0.1:51821
AllowedIPs = fd00::a/128
CONF

# run_cc <script> <ns...>: source <script> in a subshell with the preamble and
# a scratch-rooted wg_dir_of, run check_conf on <ns...>, capture output+rc.
cc_out=""
cc_rc=0
run_cc() {
  local script="$1"
  shift
  cc_rc=0
  cc_out="$(SCRATCH_WG="$wgroot" bash -c '
    set -u
    JOIN_PORT=8743
    WG_PORT=51820
    fail=0
    pass() { printf "PASS: %s\n" "$1"; }
    fmsg() { printf "FAIL: %s\n" "$1"; fail=1; }
    source "$0"
    wg_dir_of() {
      if [ "$1" = sma ]; then printf "%s" "$SCRATCH_WG"
      else printf "%s/%s" "$SCRATCH_WG" "$1"; fi
    }
    check_conf "$@"
  ' "$script" "$@" 2>&1)" || cc_rc=$?
}

# exact string match: every reported line carries four leading spaces.
cc_has_line() {
  printf '%s\n' "$cc_out" | grep -qF -- "$1"
}

# (a) missing wg0.conf -> "<ns> wg0.conf missing", non-zero.
run_cc "$SCRIPT" smmissing
if [ "$cc_rc" -eq 0 ]; then
  echo "FAIL: check_conf accepted a node with no wg0.conf (rc 0)"
  fail=1
fi
if ! cc_has_line '    smmissing wg0.conf missing'; then
  echo "FAIL: check_conf did not report 'smmissing wg0.conf missing'"
  printf '%s\n' "$cc_out"
  fail=1
fi

# (b) every Endpoint ends in :$WG_PORT -> clean pass.
run_cc "$SCRIPT" sma
if [ "$cc_rc" -ne 0 ]; then
  echo "FAIL: check_conf rejected a wg0.conf whose endpoints all use :$WG_PORT (rc $cc_rc)"
  printf '%s\n' "$cc_out"
  fail=1
fi
if [ -n "$cc_out" ]; then
  echo "FAIL: check_conf reported lines for a clean wg0.conf:"
  printf '%s\n' "$cc_out"
  fail=1
fi

# (c) an Endpoint on the JOIN port -> "wg0.conf points at the join port", non-zero.
run_cc "$SCRIPT" smb
if [ "$cc_rc" -eq 0 ]; then
  echo "FAIL: check_conf accepted a wg0.conf pointing at the join port (rc 0)"
  fail=1
fi
if ! cc_has_line '    smb: wg0.conf points at the join port'; then
  echo "FAIL: check_conf did not report 'smb: wg0.conf points at the join port'"
  printf '%s\n' "$cc_out"
  fail=1
fi

# (d) an Endpoint on some other port -> "<ns>: Endpoint <e>", non-zero.
run_cc "$SCRIPT" smc
if [ "$cc_rc" -eq 0 ]; then
  echo "FAIL: check_conf accepted an Endpoint on a foreign port (rc 0)"
  fail=1
fi
if ! cc_has_line '    smc: Endpoint 10.99.0.1:51821'; then
  echo "FAIL: check_conf did not report 'smc: Endpoint 10.99.0.1:51821'"
  printf '%s\n' "$cc_out"
  fail=1
fi

# (e) aggregate: one run over all four nodes reports every offender and fails.
run_cc "$SCRIPT" sma smb smc smmissing
if [ "$cc_rc" -eq 0 ]; then
  echo "FAIL: check_conf(sma smb smc smmissing) exited 0 with three offenders"
  fail=1
fi
for needle in \
  '    smmissing wg0.conf missing' \
  '    smb: wg0.conf points at the join port' \
  '    smc: Endpoint 10.99.0.1:51821'; do
  if ! cc_has_line "$needle"; then
    echo "FAIL: aggregate check_conf run missing line: $needle"
    printf '%s\n' "$cc_out"
    fail=1
  fi
done

# --- 3. tamper self-tests: each pin must catch its own sabotage ---------------

# (a) drop the *:"$WG_PORT" accept case: a CORRECT endpoint must then be flagged
# (rc 0 -> 1 and a bogus "Endpoint" line), so pin (b) above is not vacuous.
ta="$root/tamper-no-wgport-accept.sh"
sed '/\*:"\$WG_PORT") ;;/d' "$SCRIPT" >"$ta"
if grep -qF -- '*:"$WG_PORT") ;;' "$ta"; then
  echo "FAIL: tamper self-test setup inconclusive - sed did not drop the accept case"
  fail=1
fi
run_cc "$ta" sma
if [ "$cc_rc" -eq 0 ] && ! cc_has_line "    sma: Endpoint 10.99.0.1:$WG_PORT"; then
  echo "FAIL: tamper self-test inconclusive - dropping the WG_PORT accept case flipped no signal"
  fail=1
else
  echo "tamper self-test: dropped accept case flags the correct endpoint (expected)"
fi

# (b) drop the :$JOIN_PORT grep: the dedicated "points at the join port" signal
# must disappear, so pin (c) above is not vacuous. (The case statement still
# flags the :$JOIN_PORT endpoint by rc; the flipped signal is the diagnostic
# join-e2e.sh keys on, and it must be load-bearing.)
tb="$root/tamper-no-joinport-grep.sh"
sed '/if grep -q "\^Endpoint = .*:\$JOIN_PORT/,/^[[:space:]]*fi$/d' "$SCRIPT" >"$tb"
if grep -qF -- 'wg0.conf points at the join port' "$tb"; then
  echo "FAIL: tamper self-test setup inconclusive - sed did not drop the join-port grep"
  fail=1
fi
run_cc "$tb" smb
if cc_has_line '    smb: wg0.conf points at the join port'; then
  echo "FAIL: tamper self-test inconclusive - dropped join-port grep still reported it"
  fail=1
else
  echo "tamper self-test: dropped join-port grep lost the join-port signal (expected)"
fi

# --- 4. the real script was never edited --------------------------------------
md5_actual="$(md5sum "$SCRIPT" | cut -d' ' -f1)"
assert_eq 'script md5 unchanged' "$MD5_EXPECTED" "$md5_actual"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: join-e2e-net.sh pins wg_dir_of/conf_of (nested-node wg dir rule), check_conf reports missing/join-port/foreign endpoints with the exact e2e failure signals, the netns helpers exist but never ran offline, and both tamper self-tests flip their signals; script md5 $md5_actual"
