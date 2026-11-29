#!/usr/bin/env bash
# Contract/lifecycle guard for init.d/supermox-binfmt (task f372).
#
# init.d/supermox-binfmt is a 181-line POSIX-sh sysvinit LSB init script: it
# mounts binfmt_misc and feeds every binfmt.d/*.conf rule to the kernel
# register file itself, so a sysvinit node can run foreign-arch binaries. It
# already has a thorough BEHAVIOURAL test tests/test-supermox-binfmt.sh
# (register-conf precedence /etc>usr/lib>run, skip-already-registered, no-op
# stop, status listing, re-run no-dup, usage exit 2, missing-mount, and
# start-without-mount failing). That test NEVER pins the LSB INIT INFO header,
# the restart redispatch, the conf_dirs precedence ORDER as a static contract,
# the start `exit "$rc"` contract, the trailing exit 0, or the ZERO-systemd
# rule -- and there is no init-script contract guard for it on any branch, so
# the LSB contract is guarded only by the generic tests/test-init-scripts.sh
# family lint.
#
# THIS guard pins ONLY what that behavioural test leaves unguarded (rule 8:
# never duplicate an existing test). It does NOT re-implement the register-conf
# assertions. What is NEW here (static contract + lifecycle dispatch order):
#   * LSB header: Provides supermox-binfmt; Required-Start "mountkernfs
#     $local_fs"; Required-Stop EMPTY; Default-Start "S"; Default-Stop EMPTY;
#     Short-Description "Register binfmt_misc handlers from binfmt.d";
#   * sources /lib/lsb/init-functions and does NOT export PVE_SYSV_INIT=1
#     (this is not a PVE::Daemon service -- pinning the ABSENCE is the point);
#     NAME=supermox-binfmt; ROOT=${BINFMT_ROOT:-}; BINMNT/REGISTER/STATUS are
#     derived from $ROOT/proc/sys/fs/binfmt_misc;
#   * conf_dirs() emits the three binfmt.d directories in precedence order
#     lowest-first (usr/lib, etc, run) so the last existing copy of a name
#     wins -- the precedence-ORDER CONTRACT, not the register mechanics;
#   * start = mount "|| true", non-writable-register WARN + rc=1, then register
#     winners, then log_end_msg "$rc" and exit "$rc" (start CAN exit non-zero);
#     stop is a deliberate bare `exit 0` no-op (the comment says why); restart
#     re-dispatches "$0" stop then "$0" start; status exits 1 only if
#     list_registered fails, prints binfmt_misc is <status> when present, then
#     exit 0; unknown arg prints the usage line and exits 2; trailing exit 0;
#     no DAEMON/PIDFILE variables, no supermox-logpipe, no start-stop-daemon
#     (this is not a daemon), and ZERO systemd/systemctl/sd_notify/journalctl
#     (AGENTS.md / rule 5/10).
#
# The contract is checked statically against the shipped file, and a small
# lifecycle-DISPATCH stub run (a fake binfmt_misc tree: register file, fake
# mounts, three conf dirs sharing one name) pins ONLY the call order: start =
# mount-then-register-winners, restart = stop-then-start reaching the start
# dispatch. The precedence/skip/dup behaviour stays the behavioural test's job.
#
# Finally, tamper self-tests add an export PVE_SYSV_INIT=1, reorder conf_dirs
# run-first, make stop do real work, turn start's exit "$rc" into exit 0, and
# turn the unknown-arg exit 2 into exit 0 -- each tampered copy MUST fail its
# matching assertion, proving this guard is not vacuous.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-binfmt"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

fail=0

# ===========================================================================
# contract predicates: return 0 when the file holds the contract, 1 when not.
# Each runs against the shipped file (must pass) and a tampered copy (must
# fail), so the guard cannot be vacuous.
# ===========================================================================

chk_lsb_header() {
  f="$1"
  grep -qE '^#[[:space:]]*Provides:[[:space:]]+supermox-binfmt$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Start:[[:space:]]+mountkernfs \$local_fs$' "$f" || return 1
  grep -qE '^#[[:space:]]*Required-Stop:[[:space:]]*$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Start:[[:space:]]+S$' "$f" || return 1
  grep -qE '^#[[:space:]]*Default-Stop:[[:space:]]*$' "$f" || return 1
  grep -qE '^#[[:space:]]*Short-Description:[[:space:]]+Register binfmt_misc handlers from binfmt\.d$' "$f" || return 1
  return 0
}

chk_init_functions() {
  grep -qE '^[[:space:]]*\. +/lib/lsb/init-functions' "$1"
}

# THE point of the oneshot shape: binfmt is not a PVE::Daemon service, so it
# must NOT export PVE_SYSV_INIT (test-init-scripts.sh only requires that for
# the daemon_scripts list; supermox-binfmt is not in that list).
chk_no_pve_sysv_init() {
  ! grep -qE '^[[:space:]]*export PVE_SYSV_INIT=1' "$1"
}

chk_name() { grep -qE '^NAME=supermox-binfmt$' "$1"; }

chk_root() { grep -qE '^ROOT=\$\{BINFMT_ROOT:-\}$' "$1"; }

chk_binmnt() { grep -qE '^BINMNT="\$ROOT/proc/sys/fs/binfmt_misc"$' "$1"; }

chk_register() { grep -qE '^REGISTER="\$BINMNT/register"$' "$1"; }

chk_status_path() { grep -qE '^STATUS="\$BINMNT/status"$' "$1"; }

# The precedence ORDER of conf_dirs: usr/lib before etc before run, so the last
# existing copy of a name wins. This pins the ORDER as a contract; the register
# precedence itself (which copy actually wins) is the behavioural test's job.
chk_conf_dirs_order() {
  f="$1"
  line="$(awk '/conf_dirs\(\)/{inc=1; next} inc && /printf/{print; exit}' "$f")"
  [ -n "$line" ] || return 1
  u="$(printf '%s' "$line" | grep -ob 'usr/lib/binfmt.d' | cut -d: -f1 | head -1)"
  e="$(printf '%s' "$line" | grep -ob 'etc/binfmt.d' | cut -d: -f1 | head -1)"
  r="$(printf '%s' "$line" | grep -ob 'run/binfmt.d' | cut -d: -f1 | head -1)"
  [ -n "$u" ] && [ -n "$e" ] && [ -n "$r" ] || return 1
  [ "$u" -lt "$e" ] && [ "$e" -lt "$r" ]
}

# start: mount "|| true", non-writable-register WARN + rc=1, then
# log_end_msg "$rc" and exit "$rc" (start CAN exit non-zero).
chk_start_contract() {
  f="$1"
  grep -qE '^[[:space:]]*binfmt_mount \|\| true$' "$f" || return 1
  grep -qE '^[[:space:]]*if \[ ! -w "\$REGISTER" \]; then$' "$f" || return 1
  grep -qE '^[[:space:]]*rc=1$' "$f" || return 1
  grep -qE '^[[:space:]]*log_end_msg "\$rc"$' "$f" || return 1
  grep -qE '^[[:space:]]*exit "\$rc"$' "$f" || return 1
  return 0
}

# stop is a deliberate no-op: after stripping comments/blanks, the only command
# in the stop branch is `exit 0`.
chk_stop_noop() {
  f="$1"
  body="$(awk '/^[[:space:]]*stop\)/{inc=1; next} inc && /^[[:space:]]*;;/{exit} inc{print}' "$f")"
  cmds="$(printf '%s\n' "$body" | grep -vE '^[[:space:]]*(#|$)' || true)"
  # every surviving command line must be exactly "exit 0"
  if printf '%s\n' "$cmds" | grep -qvE '^[[:space:]]*exit 0[[:space:]]*$'; then
    return 1
  fi
  return 0
}

# restart re-dispatches "$0" stop then "$0" start.
chk_redispatch() {
  f="$1"
  grep -qE '^[[:space:]]*"\$0" stop$' "$f" || return 1
  grep -qE '^[[:space:]]*"\$0" start$' "$f" || return 1
}

# status: exit 1 only if list_registered fails, print binfmt_misc is <status>
# when present, then exit 0.
chk_status_contract() {
  f="$1"
  grep -qE '^[[:space:]]*if ! list_registered; then$' "$f" || return 1
  grep -qE '^[[:space:]]*exit 1$' "$f" || return 1
  grep -qF 'binfmt_misc is ' "$f" || return 1
  grep -qE '^[[:space:]]*exit 0$' "$f" || return 1
  return 0
}

chk_usage_line() { grep -qE 'Usage: \$0 \{start\|stop\|restart\|status\}' "$1"; }

chk_usage_exit2() { grep -qE '^[[:space:]]*exit 2$' "$1"; }

chk_trailing_exit0() {
  [ "$(tail -n 1 "$1" | tr -d '[:space:]')" = "exit0" ]
}

# not a daemon: no DAEMON/PIDFILE variables, no logpipe wrapper, no
# start-stop-daemon, no pidfile options.
chk_no_daemon_plumbing() {
  f="$1"
  ! grep -qE '(DAEMON|PIDFILE)=' "$f" || return 1
  ! grep -qE 'supermox-logpipe|--pidfile|--make-pidfile' "$f" || return 1
  return 0
}

chk_no_start_stop_daemon() { ! grep -q 'start-stop-daemon' "$1"; }

chk_no_systemd() {
  ! sed 's/systemd-tmpfiles/SMXTMP/g' "$1" | grep -qE 'systemctl|systemd|sd_notify|journalctl'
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

assert_ok "LSB header"              chk_lsb_header          "$src"
assert_ok "init-functions source"   chk_init_functions      "$src"
assert_ok "no PVE_SYSV_INIT=1"      chk_no_pve_sysv_init    "$src"
assert_ok "NAME=supermox-binfmt"    chk_name                "$src"
assert_ok "ROOT=\${BINFMT_ROOT:-}"  chk_root                "$src"
assert_ok "BINMNT derivation"       chk_binmnt              "$src"
assert_ok "REGISTER derivation"     chk_register            "$src"
assert_ok "STATUS derivation"       chk_status_path         "$src"
assert_ok "conf_dirs precedence order" chk_conf_dirs_order  "$src"
assert_ok "start contract (exit \$rc)" chk_start_contract   "$src"
assert_ok "stop is a no-op"         chk_stop_noop           "$src"
assert_ok "restart redispatch"      chk_redispatch          "$src"
assert_ok "status contract"         chk_status_contract     "$src"
assert_ok "usage line"              chk_usage_line          "$src"
assert_ok "usage exits 2"           chk_usage_exit2         "$src"
assert_ok "trailing exit 0"         chk_trailing_exit0      "$src"
assert_ok "no daemon plumbing"      chk_no_daemon_plumbing  "$src"
assert_ok "no start-stop-daemon"    chk_no_start_stop_daemon "$src"
assert_ok "no systemd"              chk_no_systemd          "$src"

# ===========================================================================
# 2) offline lifecycle DISPATCH order (kept minimal -- the register-conf
#    precedence/skip/dup behaviour is tests/test-supermox-binfmt.sh's job).
#    A fake binfmt_misc tree with three conf dirs sharing one name; the mount
#    stub records a marker into the register file so the file shows the ORDER.
#    start must mount BEFORE registering the winner; restart must reach start.
# ===========================================================================
tmp="$(pwd)/build/test-init-supermox-binfmt"
rm -rf "$tmp"
root="$tmp/tree"
mkdir -p "$tmp/bin" \
  "$root/proc/sys/fs/binfmt_misc" \
  "$root/usr/lib/binfmt.d" "$root/etc/binfmt.d" "$root/run/binfmt.d"

# NOT already mounted: start must call mount (via the PATH stub below).
printf 'proc /proc proc 0 0\n' > "$root/proc/mounts"

# one name in all three dirs, distinct bodies; the /run copy is the winner.
cat > "$root/usr/lib/binfmt.d/qemu-arm64.conf" <<'EOF'
:qemu-arm64:M::FROM-USR-LIB::/usr/bin/qemu-arm64:POC
EOF
cat > "$root/etc/binfmt.d/qemu-arm64.conf" <<'EOF'
:qemu-arm64:M::FROM-ETC::/usr/bin/qemu-arm64:POC
EOF
cat > "$root/run/binfmt.d/qemu-arm64.conf" <<'EOF'
:qemu-arm64:M::FROM-RUN::/usr/bin/qemu-arm64:POC
EOF

# fake mount: records a marker into the register file (the last arg is the
# binfmt_misc mount point) so the register file shows the call ORDER.
cat > "$tmp/bin/mount" <<'EOF'
#!/bin/sh
target=""
for a in "$@"; do target="$a"; done
printf '#MOUNT#%s\n' "$target" >> "$target/register"
exit 0
EOF
chmod +x "$tmp/bin/mount"

# the repo ships init scripts non-executable (dh_installinit chmods at install),
# but restart re-dispatches through "$0", so the live run needs an +x copy.
binfmt_copy="$tmp/supermox-binfmt"
cp "$src" "$binfmt_copy"
chmod +x "$binfmt_copy"

reg="$root/proc/sys/fs/binfmt_misc/register"

# --- start: mount happens BEFORE the winning rule is registered -----------
: > "$reg"
rm -f "$reg"
BINFMT_ROOT="$root" PATH="$tmp/bin:$PATH" "$binfmt_copy" start >"$tmp/start.out" 2>&1 || true
if [ ! -f "$reg" ]; then
  echo "FAIL: start dispatch did not touch the register file at all"
  fail=1
else
  mount_ln="$(grep -n '#MOUNT#' "$reg" | cut -d: -f1 | head -1 || true)"
  rule_ln="$(grep -n 'FROM-RUN' "$reg" | cut -d: -f1 | head -1 || true)"
  if [ -z "$mount_ln" ] || [ -z "$rule_ln" ]; then
    echo "FAIL: start did not both mount and register the winner: got ['$(tr '\n' '|' < "$reg")']"
    fail=1
  elif [ "$mount_ln" -ge "$rule_ln" ]; then
    echo "FAIL: start registered the winner before mounting (mount line $mount_ln, rule line $rule_ln)"
    fail=1
  fi
  # start registers the WINNER (/run copy wins), not the earlier directories.
  if grep -q 'FROM-USR-LIB' "$reg" || grep -q 'FROM-ETC' "$reg"; then
    echo "FAIL: start registered a non-winning copy (conf_dirs precedence order broken)"
    fail=1
  fi
fi

# --- restart: reaches the start dispatch (stop is a no-op, then start) -----
: > "$reg"
rm -f "$reg"
BINFMT_ROOT="$root" PATH="$tmp/bin:$PATH" "$binfmt_copy" restart >"$tmp/restart.out" 2>&1 || true
if [ ! -f "$reg" ] || ! grep -q '#MOUNT#' "$reg" || ! grep -q 'FROM-RUN' "$reg"; then
  echo "FAIL: restart did not redispatch to a mount-then-register start"
  printf '%s\n' "restart register file:"
  sed 's/^/  /' "$reg" 2>/dev/null || true
  fail=1
fi

# --- status is a no-op on the register file (it only lists) ---------------
printf 'qemu-arm64\n' > "$root/proc/sys/fs/binfmt_misc/qemu-arm64"
: > "$reg"
before="$(cat "$reg")"
BINFMT_ROOT="$root" PATH="$tmp/bin:$PATH" "$binfmt_copy" status >/dev/null 2>&1 || true
after="$(cat "$reg")"
if [ "$before" != "$after" ]; then
  echo "FAIL: status changed the register file"
  fail=1
fi

# ===========================================================================
# 3) tamper self-tests: every tampered copy MUST break its matching
#    assertion, proving the guard above is not vacuous.
# ===========================================================================
assert_tamper() { # $1 = name, $2 = predicate fn, $3 = tampered file
  if "$2" "$3"; then
    echo "FAIL: guard for $1 is vacuous -- the tampered copy still passed"
    fail=1
  fi
}

# add an export PVE_SYSV_INIT=1 (binfmt is not a PVE::Daemon service)
sed '/^NAME=supermox-binfmt$/a export PVE_SYSV_INIT=1' "$src" > "$tmp/tamper-sysvinit.sh"
assert_tamper "no PVE_SYSV_INIT=1" chk_no_pve_sysv_init "$tmp/tamper-sysvinit.sh"

# reorder conf_dirs run-first (breaks the precedence-order contract)
sed 's#printf .*usr/lib/binfmt\.d.*etc/binfmt\.d.*run/binfmt\.d#printf '"'"'%s\\n'"'"' "$ROOT/run/binfmt.d" "$ROOT/etc/binfmt.d" "$ROOT/usr/lib/binfmt.d"#' \
  "$src" > "$tmp/tamper-order.sh"
assert_tamper "conf_dirs precedence order" chk_conf_dirs_order "$tmp/tamper-order.sh"

# make stop do real work instead of the bare exit 0 (breaks the no-op pin)
awk '/^[[:space:]]*stop\)/{print; print "    register_conf x"; next} {print}' \
  "$src" > "$tmp/tamper-stop.sh"
assert_tamper "stop is a no-op" chk_stop_noop "$tmp/tamper-stop.sh"

# change start's exit "$rc" to exit 0 (breaks the start-can-fail pin)
sed 's/^[[:space:]]*exit "\$rc"$/    exit 0/' "$src" > "$tmp/tamper-startrc.sh"
assert_tamper "start contract (exit \$rc)" chk_start_contract "$tmp/tamper-startrc.sh"

# turn the unknown-argument exit 2 into exit 0
sed 's/^    exit 2$/    exit 0/' "$src" > "$tmp/tamper-usage.sh"
assert_tamper "usage exits 2" chk_usage_exit2 "$tmp/tamper-usage.sh"

rm -rf "$tmp"

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: init.d/supermox-binfmt keeps its LSB contract (no PVE_SYSV_INIT), sources init-functions, derives BINMNT/REGISTER/STATUS, orders conf_dirs usr/lib<etc<run, mounts before registering the winner, exits \$rc on start, is a no-op on stop, redispatches stop-then-start on restart, exits 2 on a bad argument, ends exit 0, and stays daemon- and systemd-free"
