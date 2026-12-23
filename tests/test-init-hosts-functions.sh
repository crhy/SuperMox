#!/usr/bin/env bash
# Offline guards for the never-tested helpers of init.d/supermox-hosts.
#
# tests/test-init-hosts.sh drives the script's start/status ACTIONS end to
# end but never names a function: a word-boundary grep over tests/ finds no
# reference to node_hn, node_fqdn, is_loopback, node_addrs, is_node_ip,
# primary_ip, wait_ip, line_names, line_ip, is_managed, admin_static,
# managed_line, strip_names, write_hosts or resolved_ip. This test pins each
# function's contract directly.
#
# The script's function prelude is cut before its dispatcher (`case "${1:-}"
# in`) so sourcing it only defines functions, exactly like
# tests/test-init-sync-flags.sh does for init.d/supermox-sync; every check
# then runs in a subshell that sources that head. `ip`, `hostname` and
# `getent` are stubbed through a bin dir on PATH and a state dir; the hosts
# file is a temp file under build/. No root, no network, no real /etc/hosts.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-hosts"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-hosts-functions.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin" "$tmp/state"

# --- stubs -------------------------------------------------------------

# ip: `route get` answers from state/route.txt (state/route_rc sets its exit
# code); `addr show scope global` answers from state/addr.txt.
cat > "$tmp/bin/ip" <<'EOF'
#!/bin/sh
st=${IP_STATE_DIR:?}
mode=other
for a in "$@"; do
  case "$a" in
    route) mode=route ;;
    addr) mode=addr ;;
  esac
done
if [ "$mode" = route ]; then
  if [ -f "$st/route_rc" ]; then
    exit "$(cat "$st/route_rc")"
  fi
  if [ -f "$st/route.txt" ]; then
    cat "$st/route.txt"
  fi
  exit 0
fi
if [ "$mode" = addr ]; then
  if [ -f "$st/addr.txt" ]; then
    cat "$st/addr.txt"
  fi
  exit 0
fi
exit 1
EOF

# hostname / hostname -f: the names this node answers to.
cat > "$tmp/bin/hostname" <<'EOF'
#!/bin/sh
st=${IP_STATE_DIR:?}
if [ "${1:-}" = -f ]; then
  if [ -f "$st/fqdn" ]; then
    cat "$st/fqdn"
  fi
  exit 0
fi
cat "$st/hostname" 2>/dev/null
EOF

# getent hosts: only consulted when HOSTS_FILE is /etc/hosts.
cat > "$tmp/bin/getent" <<'EOF'
#!/bin/sh
st=${IP_STATE_DIR:?}
if [ -f "$st/getent.txt" ]; then
  cat "$st/getent.txt"
fi
exit 0
EOF

chmod +x "$tmp/bin/ip" "$tmp/bin/hostname" "$tmp/bin/getent"

# Cut the script before its dispatcher so sourcing only defines functions.
sed '/^case "${1:-}" in/,$d' "$src" > "$tmp/init-head.sh"

export IP_STATE_DIR="$tmp/state"
export HOSTS_FILE="$tmp/hosts"
export PATH="$tmp/bin:$PATH"

fail=0
checks=0

# check DESC EXPECTED_RC EXPECTED_STDOUT FN [ARGS...]
# Sources the function prelude in a fresh subshell and calls FN there, so
# every case sees the environment exported above.
check() {
  local desc=$1 want_rc=$2 want_out=$3
  shift 3
  local got rc=0
  got=$( . "$tmp/init-head.sh" 2>/dev/null; "$@" ) || rc=$?
  checks=$((checks + 1))
  if [ "$rc" != "$want_rc" ] || [ "$got" != "$want_out" ]; then
    printf 'FAIL: %s: rc=%s out=[%s], expected rc=%s out=[%s]\n' \
      "$desc" "$rc" "$got" "$want_rc" "$want_out"
    fail=1
  fi
}

# --- is_loopback --------------------------------------------------------
check 'is_loopback 127.0.0.1' 0 '' is_loopback 127.0.0.1
check 'is_loopback 127.0.0.256 (junk shaped like loopback)' 0 '' is_loopback 127.0.0.256
check 'is_loopback ::1' 0 '' is_loopback '::1'
check 'is_loopback 0:0:0:0' 0 '' is_loopback 0:0:0:0
check 'is_loopback 10.0.2.15' 1 '' is_loopback 10.0.2.15
check 'is_loopback 1.2.3.4' 1 '' is_loopback 1.2.3.4
check 'is_loopback 128.0.0.1' 1 '' is_loopback 128.0.0.1
check 'is_loopback 127x' 1 '' is_loopback 127x

# --- line_names ---------------------------------------------------------
check 'line_names: a field equals HN' 0 'yes' \
  line_names '10.0.2.15 myhost myhost.example.com' myhost myhost.example.com
check 'line_names: a field equals FQN' 0 'yes' \
  line_names '10.0.2.15 otherhost myhost.example.com' myhost myhost.example.com
check 'line_names: no field names the node' 0 '' \
  line_names '10.0.2.15 otherhost other.example.com' myhost myhost.example.com
check 'line_names: first field (the address) never counts' 0 '' \
  line_names 'myhost otherhost' myhost ''
check 'line_names: empty FQN never fuzzy-matches' 0 '' \
  line_names '127.0.1.1 host.example' host ''

# --- line_ip ------------------------------------------------------------
check 'line_ip: first field of a hosts line' 0 '10.0.2.15' \
  line_ip '10.0.2.15 myhost myhost.example.com'
check 'line_ip: comment line gives # ' 0 '#' line_ip '# comment'
check 'line_ip: tab-separated line' 0 '127.0.1.1' line_ip '127.0.1.1	myhost'

# --- is_managed -----------------------------------------------------------
check 'is_managed: line ends with the marker' 0 '' \
  is_managed '10.0.2.15 myhost.example.com myhost # supermox-managed'
check 'is_managed: marker mid-line is not a managed line' 1 '' \
  is_managed '10.0.2.15 myhost # supermox-managed trailing'
check 'is_managed: plain line' 1 '' is_managed '127.0.0.1 localhost'

# --- managed_line ---------------------------------------------------------
check 'managed_line: no FQN' 0 '10.0.2.15 myhost # supermox-managed' \
  managed_line myhost '' 10.0.2.15
check 'managed_line: with FQN' 0 \
  '10.0.2.15 myhost.example.com myhost # supermox-managed' \
  managed_line myhost myhost.example.com 10.0.2.15

# --- strip_names ----------------------------------------------------------
check 'strip_names: tabs collapse to single spaces' 0 '127.0.1.1 localhost' \
  strip_names '127.0.1.1	localhost myhost' myhost ''
check 'strip_names: only the address is left' 0 '127.0.1.1' \
  strip_names '127.0.1.1 myhost myhost.example.com' myhost myhost.example.com
check 'strip_names: other names survive' 0 '127.0.1.1 localhost otherhost' \
  strip_names '127.0.1.1 localhost myhost otherhost' myhost ''

# --- node_addrs / is_node_ip ----------------------------------------------
cat > "$tmp/state/addr.txt" <<'EOF'
2: eth0	inet 10.0.2.15/24 brd 10.0.2.255 scope global dynamic noprefixroute eth0
3: eth1	inet 10.0.3.9/24 scope global alias eth0
EOF
check 'node_addrs: inet addresses, /mask stripped, in order' 0 \
  "$(printf '10.0.2.15\n10.0.3.9')" node_addrs
check 'is_node_ip: exact address of this node' 0 '' is_node_ip 10.0.2.15
check 'is_node_ip: second address of this node' 0 '' is_node_ip 10.0.3.9
check 'is_node_ip: prefix of an address is not one' 1 '' is_node_ip 10.0.2.1
check 'is_node_ip: address with mask is not one' 1 '' is_node_ip 10.0.2.15/24
cat > "$tmp/state/addr.txt" <<'EOF'
2: eth0	inet6 fe80::1/64 scope link
EOF
check 'node_addrs: no inet field gives no output' 0 '' node_addrs
cat > "$tmp/state/addr.txt" <<'EOF'
2: eth0	inet 10.0.2.15/24 brd 10.0.2.255 scope global dynamic noprefixroute eth0
EOF

# --- primary_ip -------------------------------------------------------------
printf '1.1.1.1 via 10.0.2.2 dev eth0 src 10.0.2.15\n' > "$tmp/state/route.txt"
check 'primary_ip: non-loopback route src wins over the fallback' 0 \
  '10.0.2.15' primary_ip
printf '1.1.1.1 via 10.0.2.2 dev eth0 src 127.0.0.1\n' > "$tmp/state/route.txt"
cat > "$tmp/state/addr.txt" <<'EOF'
3: eth1	inet 10.0.3.9/24 scope global alias eth0
EOF
check 'primary_ip: loopback route src falls back to first addr' 0 \
  '10.0.3.9' primary_ip
printf '1\n' > "$tmp/state/route_rc"
check 'primary_ip: failing route command falls back to first addr' 0 \
  '10.0.3.9' primary_ip
rm -f "$tmp/state/route_rc"
printf '1.1.1.1 via 10.0.2.2 dev eth0\n' > "$tmp/state/route.txt"
check 'primary_ip: route output without src falls back to first addr' 0 \
  '10.0.3.9' primary_ip
rm -f "$tmp/state/route.txt" "$tmp/state/addr.txt"
printf '1\n' > "$tmp/state/route_rc"
check 'primary_ip: no addresses at all prints nothing' 0 '' primary_ip
rm -f "$tmp/state/route_rc"
cat > "$tmp/state/addr.txt" <<'EOF'
2: eth0	inet 10.0.2.15/24 brd 10.0.2.255 scope global dynamic noprefixroute eth0
EOF

# --- node_hn / node_fqdn ----------------------------------------------------
printf 'myhost extra words\n' > "$tmp/state/hostname"
printf 'myhost.example.com\n' > "$tmp/state/fqdn"
check 'node_hn: first word of hostname' 0 'myhost' node_hn
check 'node_fqdn: real FQDN' 0 'myhost.example.com' node_fqdn myhost
printf '.\n' > "$tmp/state/fqdn"
check 'node_fqdn: a bare dot means no FQDN' 0 '' node_fqdn myhost
printf 'myhost\n' > "$tmp/state/fqdn"
check 'node_fqdn: FQDN equal to HN means no FQDN' 0 '' node_fqdn myhost
: > "$tmp/state/fqdn"
check 'node_fqdn: empty hostname -f means no FQDN' 0 '' node_fqdn myhost
printf 'myhost.example.com\n' > "$tmp/state/fqdn"

# --- admin_static -------------------------------------------------------------
cat > "$tmp/admin-node-ip" <<'EOF'
127.0.0.1 localhost
10.0.2.15 myhost myhost.example.com
EOF
check 'admin_static: unmanaged line mapping HN to an address of this node' 0 '' \
  admin_static myhost myhost.example.com "$tmp/admin-node-ip"
cat > "$tmp/admin-loopback" <<'EOF'
127.0.1.1 myhost myhost.example.com
EOF
check 'admin_static: loopback mapping does not count' 1 '' \
  admin_static myhost myhost.example.com "$tmp/admin-loopback"
cat > "$tmp/admin-foreign" <<'EOF'
10.9.9.9 myhost myhost.example.com
EOF
check 'admin_static: address of another host does not count' 1 '' \
  admin_static myhost myhost.example.com "$tmp/admin-foreign"
cat > "$tmp/admin-managed-only" <<'EOF'
10.0.2.15 myhost myhost.example.com # supermox-managed
EOF
check 'admin_static: our own managed line does not count as the admin s' 1 '' \
  admin_static myhost myhost.example.com "$tmp/admin-managed-only"
cat > "$tmp/admin-no-name" <<'EOF'
10.0.2.15 otherhost other.example.com
EOF
check 'admin_static: line not naming this node does not count' 1 '' \
  admin_static myhost myhost.example.com "$tmp/admin-no-name"
check 'admin_static: missing file' 1 '' \
  admin_static myhost myhost.example.com "$tmp/admin-no-such-file"

# --- resolved_ip ---------------------------------------------------------------
cat > "$tmp/hosts" <<'EOF'
127.0.0.1 localhost
127.0.1.1 myhost myhost.example.com
EOF
check 'resolved_ip: first line naming HN gives its address (loopback included)' 0 \
  '127.0.1.1' resolved_ip myhost myhost.example.com
cat > "$tmp/hosts" <<'EOF'
10.0.2.77 myhost
127.0.1.1 myhost
EOF
check 'resolved_ip: the FIRST matching line wins' 0 '10.0.2.77' \
  resolved_ip myhost ''
cat > "$tmp/hosts" <<'EOF'
127.0.0.1 localhost
EOF
check 'resolved_ip: no line names the node' 1 '' resolved_ip myhost myhost.example.com
rm -f "$tmp/hosts"
check 'resolved_ip: missing file' 1 '' resolved_ip myhost myhost.example.com
printf '10.0.2.15 myhost\n' > "$tmp/state/getent.txt"
HOSTS_FILE=/etc/hosts
check 'resolved_ip: /etc/hosts consults getent hosts' 0 \
  '10.0.2.15' resolved_ip myhost myhost.example.com
rm -f "$tmp/state/getent.txt"
export HOSTS_FILE="$tmp/hosts"

# --- write_hosts ---------------------------------------------------------------
# loopback line: hostname stripped in place; managed line appended; every
# other line (blank and comment included) copied verbatim.
cat > "$tmp/hosts" <<'EOF'
127.0.0.1 localhost
::1 localhost ip6-localhost ip6-loopback

# a comment line survives
127.0.1.1 myhost myhost.example.com
EOF
if ! ( . "$tmp/init-head.sh" 2>/dev/null; write_hosts myhost myhost.example.com 10.0.2.15 ); then
  echo 'FAIL: write_hosts returned non-zero on a writable file'
  fail=1
fi
cat > "$tmp/hosts.want" <<'EOF'
127.0.0.1 localhost
::1 localhost ip6-localhost ip6-loopback

# a comment line survives
127.0.1.1
10.0.2.15 myhost.example.com myhost # supermox-managed
EOF
if ! cmp -s "$tmp/hosts" "$tmp/hosts.want"; then
  echo 'FAIL: write_hosts did not strip the loopback line, append the managed line and copy the rest verbatim:'
  diff -u "$tmp/hosts.want" "$tmp/hosts" || true
  fail=1
fi
if [ "$(stat -c '%a' "$tmp/hosts")" != 644 ]; then
  echo "FAIL: write_hosts left mode $(stat -c '%a' "$tmp/hosts"), expected 644"
  fail=1
fi
if [ -e "$tmp/hosts.supermox-tmp" ]; then
  echo 'FAIL: write_hosts left a tmp file behind'
  fail=1
fi

# managed line replaced in place, extra managed lines dropped.
cat > "$tmp/hosts" <<'EOF'
127.0.0.1 localhost
10.0.2.15 myhost.example.com myhost # supermox-managed
10.0.2.16 old.example oldhost # supermox-managed
EOF
if ! ( . "$tmp/init-head.sh" 2>/dev/null; write_hosts myhost myhost.example.com 10.0.2.77 ); then
  echo 'FAIL: write_hosts returned non-zero on a file with a managed line'
  fail=1
fi
cat > "$tmp/hosts.want" <<'EOF'
127.0.0.1 localhost
10.0.2.77 myhost.example.com myhost # supermox-managed
EOF
if ! cmp -s "$tmp/hosts" "$tmp/hosts.want"; then
  echo 'FAIL: write_hosts did not replace the first managed line in place and drop the extra one:'
  diff -u "$tmp/hosts.want" "$tmp/hosts" || true
  fail=1
fi

# idempotent: a second run with the same address leaves the file byte-identical.
cp "$tmp/hosts" "$tmp/hosts.before"
if ! ( . "$tmp/init-head.sh" 2>/dev/null; write_hosts myhost myhost.example.com 10.0.2.77 ); then
  echo 'FAIL: write_hosts returned non-zero on the second run'
  fail=1
fi
if ! cmp -s "$tmp/hosts" "$tmp/hosts.before"; then
  echo 'FAIL: write_hosts is not idempotent'
  diff -u "$tmp/hosts.before" "$tmp/hosts" || true
  fail=1
fi

# creates the file when it is missing.
rm -f "$tmp/hosts"
if ! ( . "$tmp/init-head.sh" 2>/dev/null; write_hosts myhost myhost.example.com 10.0.2.15 ); then
  echo 'FAIL: write_hosts failed on a missing hosts file'
  fail=1
fi
printf '10.0.2.15 myhost.example.com myhost # supermox-managed\n' > "$tmp/hosts.want"
if ! cmp -s "$tmp/hosts" "$tmp/hosts.want"; then
  echo 'FAIL: write_hosts did not create the missing file with just the managed line:'
  diff -u "$tmp/hosts.want" "$tmp/hosts" || true
  fail=1
fi
if [ "$(stat -c '%a' "$tmp/hosts")" != 644 ]; then
  echo "FAIL: write_hosts created the file with mode $(stat -c '%a' "$tmp/hosts"), expected 644"
  fail=1
fi

# a 0444 file: rc 1, a message on stderr, no tmp file created.
printf '127.0.0.1 localhost\n' > "$tmp/hosts"
chmod 0444 "$tmp/hosts"
errout=$( { . "$tmp/init-head.sh"; write_hosts myhost myhost.example.com 10.0.2.15; } 2>&1 >/dev/null ) && rc=0 || rc=$?
if [ "$rc" != 1 ]; then
  echo "FAIL: write_hosts on a 0444 file returned $rc, expected 1"
  fail=1
fi
if [ "$errout" != "supermox-hosts: $tmp/hosts is not writable" ]; then
  echo "FAIL: write_hosts on a 0444 file said [$errout]"
  fail=1
fi
if [ -e "$tmp/hosts.supermox-tmp" ]; then
  echo 'FAIL: write_hosts made a tmp file for a 0444 file'
  fail=1
fi
rm -f "$tmp/hosts" "$tmp/hosts.want" "$tmp/hosts.before"

# --- wait_ip bounded by WAIT_SECS ----------------------------------------------
# ip always fails (route exits 1, no addresses): one second of waiting, rc 1.
printf '1\n' > "$tmp/state/route_rc"
rm -f "$tmp/state/addr.txt" "$tmp/state/route.txt"
export WAIT_SECS=1
start=$(date +%s)
check 'wait_ip: WAIT_SECS=1 with a failing ip gives rc 1' 1 '' wait_ip
waited=$(( $(date +%s) - start ))
if [ "$waited" -gt 5 ]; then
  echo "FAIL: wait_ip waited $waited s although WAIT_SECS=1"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
rm -rf "$tmp"
echo "OK: $checks contracts of init.d/supermox-hosts' helpers pinned"
