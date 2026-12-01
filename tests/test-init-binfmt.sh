#!/usr/bin/env bash
# Offline guards for the never-tested functions AND actions of
# init.d/supermox-binfmt.
#
# No test names this script's functions: a word-boundary grep over tests/
# finds no reference to binfmt_mount, binfmt_mounted, conf_dirs,
# list_registered or register_conf, and the only 'winner' hit is the word
# inside a comment in tests/test-sync-live.sh. And no test drives its
# start/stop/restart/status actions to pin what they print or return:
# tests/test-init-scripts.sh never mentions binfmt at all.
#
# The script honours BINFMT_ROOT, which prefixes EVERY path (the mount
# point, the fake mounts file, the three conf dirs), so the whole thing
# runs against a fake tree under build/: no root, no mount, no network,
# no sudo. The function prelude is cut before the dispatcher (`case
# "${1:-}" in`) so sourcing it only defines functions, exactly like
# tests/test-init-hosts-functions.sh; the functions are then run under
# /bin/sh (sh -c), which is what ships them. Actions run the whole
# script with BINFMT_ROOT exported. `mount` is stubbed through a bin
# dir on PATH: state/rc sets its exit code, state/calls records how it
# was called. CAUTION: every case writes the fake mounts file - this
# machine's real /proc/mounts contains a binfmt_misc line, and the
# function falls back to it when the fake one is missing, so no check
# may rely on that fallback.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-binfmt"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-binfmt.tmp"
rm -rf "$tmp"
mkdir -p "$tmp/bin" "$tmp/mstate"

# mount stub: records its arguments, honours state/rc, and simulates the
# kernel creating register/status/off inside a successful mount point.
cat > "$tmp/bin/mount" <<'EOF'
#!/bin/sh
printf 'mount %s\n' "$*" >> "$MOUNT_STATE_DIR/calls"
code=0
if [ -f "$MOUNT_STATE_DIR/rc" ]; then
  code=$(cat "$MOUNT_STATE_DIR/rc")
fi
if [ "$code" = 0 ]; then
  target=""
  for a in "$@"; do
    target=$a
  done
  if [ -d "$target" ]; then
    : > "$target/register"
    : > "$target/status"
    : > "$target/off"
  fi
fi
exit "$code"
EOF
chmod +x "$tmp/bin/mount"

# Cut the script before its dispatcher so sourcing only defines functions.
sed '/^case "${1:-}" in/,$d' "$src" > "$tmp/head.sh"

export MOUNT_STATE_DIR="$tmp/mstate"
export PATH="$tmp/bin:$PATH"

root="$tmp/root"
case_root="$root"

fail=0
checks=0

# fresh_root: the standard fake tree - mounted (the fake mounts file names
# binfmt_misc), three empty conf dirs, an empty register file.
fresh_root() {
  rm -rf "$root"
  mkdir -p "$root/proc/sys/fs/binfmt_misc" \
    "$root/usr/lib/binfmt.d" "$root/etc/binfmt.d" "$root/run/binfmt.d"
  printf 'proc /proc proc 0 0\nbinfmt_misc %s binfmt_misc 0 0\n' \
    "$root/proc/sys/fs/binfmt_misc" > "$root/proc/mounts"
  : > "$root/proc/sys/fs/binfmt_misc/register"
  rm -f "$tmp/mstate/calls" "$tmp/mstate/rc"
}

# check DESC WANT_RC WANT_STDOUT WANT_STDERR FN [ARGS...]
check() {
  local desc=$1 want_rc=$2 want_out=$3 want_err=$4
  shift 4
  local got_out got_err rc=0
  got_out=$( BINFMT_ROOT="$case_root" \
    sh -c '. "$1/head.sh" 2>/dev/null; shift; "$@"' sh "$tmp" "$@" \
    2>"$tmp/err" ) || rc=$?
  got_err=$(cat "$tmp/err")
  checks=$((checks + 1))
  if [ "$rc" != "$want_rc" ] || [ "$got_out" != "$want_out" ] \
     || [ "$got_err" != "$want_err" ]; then
    printf 'FAIL: %s: rc=%s out=[%s] err=[%s], expected rc=%s out=[%s] err=[%s]\n' \
      "$desc" "$rc" "$got_out" "$got_err" "$want_rc" "$want_out" "$want_err"
    fail=1
  fi
}

# run_action / run_logged DESC WANT_RC WANT_... CMD [ARGS...]: run the
# whole script; run_action pins stdout too, run_logged ignores stdout
# (the start action writes the LSB log_begin_msg/log_end_msg noise there).
run_action() {
  local desc=$1 want_rc=$2 want_out=$3 want_err=$4
  shift 4
  local got_out got_err rc=0
  got_out=$( "$@" 2>"$tmp/err" ) || rc=$?
  got_err=$(cat "$tmp/err")
  checks=$((checks + 1))
  if [ "$rc" != "$want_rc" ] || [ "$got_out" != "$want_out" ] \
     || [ "$got_err" != "$want_err" ]; then
    printf 'FAIL: %s: rc=%s out=[%s] err=[%s], expected rc=%s out=[%s] err=[%s]\n' \
      "$desc" "$rc" "$got_out" "$got_err" "$want_rc" "$want_out" "$want_err"
    fail=1
  fi
}

run_logged() {
  local desc=$1 want_rc=$2 want_err=$3
  shift 3
  local got_err rc=0
  "$@" >"$tmp/out" 2>"$tmp/err" || rc=$?
  got_err=$(cat "$tmp/err")
  checks=$((checks + 1))
  if [ "$rc" != "$want_rc" ] || [ "$got_err" != "$want_err" ]; then
    printf 'FAIL: %s: rc=%s err=[%s], expected rc=%s err=[%s]\n' \
      "$desc" "$rc" "$got_err" "$want_rc" "$want_err"
    fail=1
  fi
}

# --- conf_dirs -------------------------------------------------------------

fresh_root
check 'conf_dirs: the three binfmt.d dirs, lowest precedence first' 0 \
  "$(printf '%s\n%s\n%s' "$root/usr/lib/binfmt.d" "$root/etc/binfmt.d" \
    "$root/run/binfmt.d")" '' conf_dirs

# --- winner ------------------------------------------------------------------

: > "$root/usr/lib/binfmt.d/qemu-one.conf"
check 'winner: only in usr/lib -> that path' 0 \
  "$root/usr/lib/binfmt.d/qemu-one.conf" '' winner qemu-one.conf
: > "$root/etc/binfmt.d/qemu-one.conf"
check 'winner: usr/lib and etc -> etc wins (later dir)' 0 \
  "$root/etc/binfmt.d/qemu-one.conf" '' winner qemu-one.conf
: > "$root/run/binfmt.d/qemu-one.conf"
check 'winner: all three -> run wins (last existing)' 0 \
  "$root/run/binfmt.d/qemu-one.conf" '' winner qemu-one.conf
check 'winner: no copy -> empty string' 0 '' '' winner qemu-none.conf

# --- binfmt_mounted ------------------------------------------------------------

# Fake mounts file written in every case (see CAUTION above).
check 'binfmt_mounted: fake mounts names binfmt_misc -> rc 0' 0 '' '' binfmt_mounted
printf 'proc /proc proc 0 0\nsysfs /sys sysfs 0 0\n' > "$root/proc/mounts"
check 'binfmt_mounted: fake mounts without binfmt_misc -> rc 1' 1 '' '' binfmt_mounted

# --- binfmt_mount ----------------------------------------------------------------

fresh_root
check 'binfmt_mount: already mounted -> rc 0 without touching mount' 0 '' '' binfmt_mount
checks=$((checks + 1))
if [ -e "$tmp/mstate/calls" ]; then
  echo 'FAIL: binfmt_mount called mount although the fake mounts file named binfmt_misc'
  fail=1
fi

fresh_root
printf 'proc /proc proc 0 0\n' > "$root/proc/mounts"
rm -rf "$root/proc/sys/fs/binfmt_misc"
check 'binfmt_mount: not mounted, mount succeeds -> rc 0' 0 '' '' binfmt_mount
checks=$((checks + 1))
if ! cmp -s <(printf 'mount -t binfmt_misc binfmt_misc %s\n' \
     "$root/proc/sys/fs/binfmt_misc") "$tmp/mstate/calls" \
   || [ ! -f "$root/proc/sys/fs/binfmt_misc/register" ]; then
  echo 'FAIL: binfmt_mount did not run mount -t binfmt_misc binfmt_misc <BINMNT> and end mounted'
  fail=1
fi

fresh_root
printf 'proc /proc proc 0 0\n' > "$root/proc/mounts"
rm -rf "$root/proc/sys/fs/binfmt_misc"
printf '1\n' > "$tmp/mstate/rc"
check 'binfmt_mount: not mounted, mount fails -> WARN and rc 1' 1 '' \
  "WARN: cannot mount binfmt_misc on $root/proc/sys/fs/binfmt_misc" binfmt_mount
checks=$((checks + 1))
if [ -e "$root/proc/sys/fs/binfmt_misc/register" ]; then
  echo 'FAIL: binfmt_mount left a register file after a failed mount'
  fail=1
fi

# --- register_conf -----------------------------------------------------------------

fresh_root
check 'register_conf: missing file -> rc 0 with no output' 0 '' '' \
  register_conf "$root/no-such.conf"

cat > "$tmp/one.conf" <<'EOF'
:q-one:M::\x7fELF\x0a::/usr/bin/q-one:POC
EOF
check 'register_conf: valid rule appended verbatim' 0 '' '' register_conf "$tmp/one.conf"
checks=$((checks + 1))
if ! cmp -s "$root/proc/sys/fs/binfmt_misc/register" "$tmp/one.conf"; then
  echo 'FAIL: register_conf did not append the rule verbatim to the register file:'
  diff -u "$tmp/one.conf" "$root/proc/sys/fs/binfmt_misc/register" || true
  fail=1
fi

# the last line has no newline: it is still registered, with one added.
printf '%s' ':q-last:M::\x7f::/usr/bin/q-last:OC' > "$tmp/last.conf"
check 'register_conf: last line without newline still registered' 0 '' '' \
  register_conf "$tmp/last.conf"
checks=$((checks + 1))
printf '%s\n%s\n' ':q-one:M::\x7fELF\x0a::/usr/bin/q-one:POC' \
  ':q-last:M::\x7f::/usr/bin/q-last:OC' > "$tmp/register.want"
if ! cmp -s "$root/proc/sys/fs/binfmt_misc/register" "$tmp/register.want"; then
  echo 'FAIL: register file after two register_conf calls:'
  diff -u "$tmp/register.want" "$root/proc/sys/fs/binfmt_misc/register" || true
  fail=1
fi

# comments and blanks skipped; a junk line and a nameless rule WARN without
# failing; a rule whose entry already exists under the mount point skipped
# silently; rc still 0 and the register file untouched.
fresh_root
mkdir "$root/proc/sys/fs/binfmt_misc/q-pre"
cat > "$tmp/mixed.conf" <<'EOF'
# a comment is not a rule

not a binfmt rule here
::M::x::/bin/sh:OC
:q-pre:M::\x7f::/usr/bin/q-pre:POC
EOF
check 'register_conf: blanks/comments skipped, junk and nameless WARN (rc 0), existing entry skipped' 0 '' \
  "$(printf '%s\n%s' \
    "WARN: $tmp/mixed.conf: line is not a binfmt rule: not a binfmt rule here" \
    "WARN: $tmp/mixed.conf: rule has no name: ::M::x::/bin/sh:OC")" \
  register_conf "$tmp/mixed.conf"
checks=$((checks + 1))
if [ -s "$root/proc/sys/fs/binfmt_misc/register" ]; then
  echo 'FAIL: register_conf wrote a junk, nameless or already-registered line:'
  cat "$root/proc/sys/fs/binfmt_misc/register"
  fail=1
fi

# An unwritable register file: WARN 'cannot register <name>' and rc 1, with
# nothing written. Skipped as root, where 0444 is still writable.
if [ "$(id -u)" != "0" ]; then
  fresh_root
  cat > "$tmp/unw.conf" <<'EOF'
:q-yes:M::\x7f::/usr/bin/q-yes:OC
EOF
  chmod 0444 "$root/proc/sys/fs/binfmt_misc/register"
  rc=0
  err=$( BINFMT_ROOT="$root" \
    sh -c '. "$1/head.sh" 2>/dev/null; register_conf "$2"' \
    sh "$tmp" "$tmp/unw.conf" 2>&1 >/dev/null ) || rc=$?
  checks=$((checks + 1))
  if [ "$rc" != 1 ] || ! printf '%s\n' "$err" | grep -qF \
       "WARN: $tmp/unw.conf: cannot register q-yes"; then
    echo "FAIL: register_conf on an unwritable (0444) register file returned $rc, expected 1 with WARN 'cannot register q-yes': [$err]"
    fail=1
  fi
  if [ -s "$root/proc/sys/fs/binfmt_misc/register" ]; then
    echo 'FAIL: register_conf wrote to an unwritable register file'
    fail=1
  fi
fi

# --- list_registered ---------------------------------------------------------------

fresh_root
rm -f "$root/proc/sys/fs/binfmt_misc/register"
check 'list_registered: empty mount point -> no-handlers message, rc 0' 0 '' \
  'supermox-binfmt: no binfmt handlers registered' list_registered

fresh_root
: > "$root/proc/sys/fs/binfmt_misc/status"
: > "$root/proc/sys/fs/binfmt_misc/off"
check 'list_registered: only register|status|off -> no-handlers message, rc 0' 0 '' \
  'supermox-binfmt: no binfmt handlers registered' list_registered

fresh_root
mkdir "$root/proc/sys/fs/binfmt_misc/q-pre"
: > "$root/proc/sys/fs/binfmt_misc/q-xtra"
: > "$root/proc/sys/fs/binfmt_misc/.hidden"
printf 'enabled' > "$root/proc/sys/fs/binfmt_misc/status"
: > "$root/proc/sys/fs/binfmt_misc/off"
check 'list_registered: every entry named, register|status|off and dot entries skipped' 0 \
  "$(printf 'q-pre\nq-xtra')" '' list_registered

case_root="$tmp/nomount"
rm -rf "$tmp/nomount"
mkdir -p "$tmp/nomount"
check 'list_registered: missing mount point -> message and rc 1' 1 '' \
  "supermox-binfmt: no binfmt_misc mount point at $tmp/nomount/proc/sys/fs/binfmt_misc" \
  list_registered

# --- actions: the whole script with BINFMT_ROOT -------------------------------------

case_root="$root"
BINMNT="$root/proc/sys/fs/binfmt_misc"

# qemu-arm64.conf exists in usr/lib (shadowed: nothing from it may appear)
# and in etc (the winner); run/ adds a drop-in. q-pre is already an entry
# under the mount point. The two WARNs must come from the run drop-in only.
action_conf() {
  fresh_root
  cat > "$root/usr/lib/binfmt.d/qemu-arm64.conf" <<'EOF'
# shadowed by the etc copy: nothing from this file may register or WARN
:q-pre:M::\x7fELF\x0a::/usr/bin/qemu-shadow:PFC
:q-arm:M::FROM-USR-LIB::/usr/bin/qemu-arm64:POC
junk line in the shadowed copy
::M::x::/bin/sh:OC
EOF
  cat > "$root/etc/binfmt.d/qemu-arm64.conf" <<'EOF'
:q-arm:M::FROM-ETC::/usr/bin/qemu-arm64:POC
:q-pre:M::\x7fELF\x0a::/usr/bin/qemu-pre:PFC
EOF
  cat > "$root/run/binfmt.d/extra.conf" <<'EOF'
junk line in the run drop-in
::M::x::/bin/sh:OC
:q-xyz:M::FROM-RUN::/usr/bin/qemu-xyz:OC
EOF
  mkdir "$BINMNT/q-pre"
}

start_warn='WARN: '"$root/run/binfmt.d/extra.conf: line is not a binfmt rule: junk line in the run drop-in"
start_warn="$start_warn
WARN: $root/run/binfmt.d/extra.conf: rule has no name: ::M::x::/bin/sh:OC"

printf '%s\n%s\n' ':q-arm:M::FROM-ETC::/usr/bin/qemu-arm64:POC' \
  ':q-xyz:M::FROM-RUN::/usr/bin/qemu-xyz:OC' > "$tmp/register.want"

action_start_checks() {
  checks=$((checks + 1))
  if ! cmp -s "$BINMNT/register" "$tmp/register.want"; then
    echo 'FAIL: the register file does not hold exactly the winning copies once:'
    diff -u "$tmp/register.want" "$BINMNT/register" || true
    fail=1
  fi
  checks=$((checks + 1))
  if [ -e "$tmp/mstate/calls" ]; then
    echo 'FAIL: mount was called although the fake mounts file names binfmt_misc'
    fail=1
  fi
}

# start: two shadowing copies, one registered; pre-existing entry not
# duplicated; junk and nameless lines WARN'd without aborting; rc 0.
action_conf
run_logged 'start: registers every winner exactly once, rc 0' 0 "$start_warn" \
  env BINFMT_ROOT="$root" sh "$src" start
action_start_checks

# start on an unmounted tree: the mount stub succeeds (creating the fake
# kernel files), the handler registers, rc 0, and the stub was called with
# the exact mount command.
fresh_root
printf 'proc /proc proc 0 0\n' > "$root/proc/mounts"
rm -rf "$BINMNT"
cat > "$root/usr/lib/binfmt.d/one.conf" <<'EOF'
:q-single:M::\x7f::/usr/bin/q-single:OC
EOF
run_logged 'start: unmounted + successful mount -> handlers registered, rc 0' 0 '' \
  env BINFMT_ROOT="$root" sh "$src" start
checks=$((checks + 1))
if ! cmp -s <(printf 'mount -t binfmt_misc binfmt_misc %s\n' "$BINMNT") "$tmp/mstate/calls" \
   || ! cmp -s "$BINMNT/register" "$root/usr/lib/binfmt.d/one.conf"; then
  echo 'FAIL: start on an unmounted tree did not mount exactly once and register the handler'
  diff -u "$root/usr/lib/binfmt.d/one.conf" "$BINMNT/register" || true
  fail=1
fi

# start when the mount fails: WARN + not-writable WARN, rc 1.
fresh_root
printf 'proc /proc proc 0 0\n' > "$root/proc/mounts"
rm -rf "$BINMNT"
printf '1\n' > "$tmp/mstate/rc"
run_logged 'start: mount fails -> two WARNs and rc 1' 1 \
  "WARN: cannot mount binfmt_misc on $BINMNT
WARN: $BINMNT/register is not writable; binfmt handlers not loaded" \
  env BINFMT_ROOT="$root" sh "$src" start

# stop: a no-op: rc 0, no output at all, register file untouched.
action_conf
run_action 'stop: no-op with rc 0 and no output' 0 '' '' \
  env BINFMT_ROOT="$root" sh "$src" stop
checks=$((checks + 1))
if [ -s "$BINMNT/register" ]; then
  echo 'FAIL: stop wrote to the register file'
  fail=1
fi

# restart: stop then start. The init.d script is not executable in git, so
# its own `"$0" stop` / `"$0" start` run against an executable copy under
# build/ (same file, chmod +x).
action_conf
cp "$src" "$tmp/copy"
chmod +x "$tmp/copy"
run_logged 'restart: stop then start, same as start, rc 0' 0 "$start_warn" \
  env BINFMT_ROOT="$root" sh "$tmp/copy" restart
action_start_checks

# status: lists the entries, skipping register|status|off (and dot
# entries), and prints the status file's value.
action_conf
: > "$BINMNT/q-xtra"
: > "$BINMNT/.hidden"
printf 'enabled' > "$BINMNT/status"
: > "$BINMNT/off"
run_action 'status: lists entries and honours the status file' 0 \
  "$(printf 'q-pre\nq-xtra\nsupermox-binfmt: binfmt_misc is enabled')" '' \
  env BINFMT_ROOT="$root" sh "$src" status
rm -f "$BINMNT/status"
run_action 'status: no status file -> just the entries' 0 \
  "$(printf 'q-pre\nq-xtra')" '' \
  env BINFMT_ROOT="$root" sh "$src" status

# status with a missing mount point: message and rc 1.
rm -rf "$root"
mkdir -p "$tmp/nomount"
run_action 'status: missing mount point -> message and rc 1' 1 '' \
  "supermox-binfmt: no binfmt_misc mount point at $tmp/nomount/proc/sys/fs/binfmt_misc" \
  env BINFMT_ROOT="$tmp/nomount" sh "$src" status

# Any other argument: usage on stderr, rc 2.
run_action 'bogus argument: usage on stderr and rc 2' 2 '' \
  'Usage: init.d/supermox-binfmt {start|stop|restart|status}' \
  env BINFMT_ROOT="$root" sh "$src" bogus

if [ "$fail" -ne 0 ]; then
  exit 1
fi
rm -rf "$tmp"
echo "OK: $checks contracts of init.d/supermox-binfmt's functions and its start/stop/restart/status actions pinned"
