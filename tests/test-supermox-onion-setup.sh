#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

# Guard scripts/supermox-onion-setup.sh, which had zero test refs until now:
# it gives this node a Tor onion service for the join daemon (rendezvous
# mechanism 2). The script is fully offline-guardable: every path is
# overridable via SUPERMOX_ONION_{TORRC,TORRC_D,INIT,HS_DIR,PORT,WAIT} and
# --dry-run prints the whole plan and changes nothing. This test pins:
#   * arg parsing: --hs-dir PATH sets HS_DIR, --port N accepts only all-digit
#     N ("", "80x" and a missing value die with "--port needs a port number"),
#     --hs-dir with no value dies, an unknown flag dies with
#     "unknown argument: ...";
#   * the sysvinit guard: a tor whose $INIT (/etc/init.d/tor) is missing or not
#     executable dies with "install tor first" before writing anything
#     (a systemd-only tor "does not qualify"; the script never calls systemctl);
#   * detect_tor_user: the User line of $TORRC wins (it is read last, after
#     /usr/share/tor/tor-service-defaults-torrc, which has no offline override
#     and exists on no gate machine), and no User line falls back to debian-tor;
#   * %include detection: a matching "%include <TORRC_D>/" line already in
#     $TORRC prints "already included" and nothing gets appended;
#   * the --dry-run plan: "plan: write <CONF>", the two HiddenService lines
#     from snippet(), "plan: append %include", "plan: chown ...; chmod 0700",
#     "plan: <INIT> reload ...", "plan: read <HS_DIR>/hostname" - and that a
#     dry-run creates/modifies nothing on disk.
# It never runs the live tor reload/wait path, so no tor, sudo, network or VM.

fail=0

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

torrc="$tmp/one/torrc"
torrcd="$tmp/one/torrc.d"
init="$tmp/one/init.d/tor"
hsdir="$tmp/one/hs"
conf="$torrcd/supermox.conf"

onion() {
  SUPERMOX_ONION_TORRC="$torrc" \
    SUPERMOX_ONION_TORRC_D="$torrcd" \
    SUPERMOX_ONION_INIT="$init" \
    SUPERMOX_ONION_HS_DIR="$hsdir" \
    SUPERMOX_ONION_PORT=9999 \
    SUPERMOX_ONION_WAIT=2 \
    bash scripts/supermox-onion-setup.sh "$@"
}

# expect_fail_with <msg> [args..]: the script must exit non-zero and report msg.
expect_fail_with() {
  local want="$1" rc=0 out
  shift
  out="$(onion "$@" 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "FAIL: expected non-zero exit for: onion $*"
    fail=1
  fi
  if ! printf '%s\n' "$out" | grep -qF -- "$want"; then
    echo "FAIL: 'onion $*' did not report '$want'"
    fail=1
  fi
}

# want_line <substring>: the last dry-run capture must contain the line.
want_line() {
  if ! printf '%s\n' "$out" | grep -qF -- "$1"; then
    echo "FAIL: dry-run output missing: $1"
    fail=1
  fi
}

# 1. Arg parsing: --port wants all digits, --hs-dir wants a value, unknown dies.
for bad in '' '80x'; do
  expect_fail_with '--port needs a port number' --port "$bad"
done
expect_fail_with '--port needs a port number' --port
expect_fail_with '--hs-dir needs a path' --hs-dir
expect_fail_with 'unknown argument: --no-such-flag' --no-such-flag

# 2. sysvinit guard: $INIT exists but is not executable -> die BEFORE writing.
mkdir -p "$(dirname "$init")"
printf '#!/bin/sh\nexit 0\n' >"$init"
chmod 0644 "$init"
expect_fail_with 'install tor first' --dry-run
expect_fail_with 'does not qualify' --dry-run
if [ -e "$conf" ] || [ -e "$torrcd" ] || [ -e "$hsdir" ] || [ -s "$torrc" ]; then
  echo "FAIL: missing-\$INIT die wrote config anyway"
  fail=1
fi

# 3. Fake torrc: User line (tor, not the fallback) and a matching %include line
#    already present, with an executable fake \$INIT: dry-run must exit 0,
#    print "already included" (append suppressed) and chown the detected user.
chmod 0755 "$init"
{
  printf '# fake torrc for the offline guard\n'
  printf 'User tor\n'
  printf '%%include %s/\n' "$torrcd"
} >"$torrc"
rc=0
out="$(onion --dry-run 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: dry-run with executable \$INIT and matching %include exited $rc"
  fail=1
fi
want_line 'already included'
want_line "HiddenServiceDir $hsdir"
want_line 'HiddenServicePort 9999 127.0.0.1:9999'
want_line "plan: chown tor:tor $hsdir"
if printf '%s\n' "$out" | grep -qF 'plan: append'; then
  echo "FAIL: dry-run wanted to append %include though torrc already has one"
  fail=1
fi
if [ "$(grep -cF '%include' "$torrc")" -ne 1 ]; then
  echo "FAIL: dry-run appended to a torrc that already includes torrc.d/"
  fail=1
fi

# 4. Fresh paths, no %include and no User line, --hs-dir/--port flags override
#    the env: the whole plan is printed and NOTHING is created on disk.
torrc="$tmp/two/torrc"
torrcd="$tmp/two/torrc.d"
init="$tmp/two/init.d/tor"
hsdir="$tmp/two/hs"
conf="$torrcd/supermox.conf"
mkdir -p "$(dirname "$init")"
printf '#!/bin/sh\nexit 0\n' >"$init"
chmod 0755 "$init"
rc=0
out="$(onion --dry-run --hs-dir "$tmp/two/hs-flag" --port 4242 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: dry-run plan exited $rc"
  fail=1
fi
want_line "plan: write $conf"
want_line "HiddenServiceDir $tmp/two/hs-flag"
want_line 'HiddenServicePort 4242 127.0.0.1:4242'
want_line "plan: append %include $torrcd/ to $torrc"
want_line "plan: chown debian-tor:debian-tor $tmp/two/hs-flag; chmod 0700"
want_line "plan: $init reload"
want_line "plan: read $tmp/two/hs-flag/hostname"
if [ -e "$conf" ] || [ -e "$torrcd" ] || [ -e "$tmp/two/hs-flag" ] || [ -e "$torrc" ]; then
  echo "FAIL: --dry-run changed the disk: conf, torrc.d, HS_DIR or torrc appeared"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: supermox-onion-setup.sh guards its args, the sysvinit tor script, detect_tor_user and %include, and its dry-run plan touches nothing"
