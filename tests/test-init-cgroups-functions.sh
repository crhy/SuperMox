#!/usr/bin/env bash
# Offline guards for the never-tested functions of init.d/supermox-cgroups:
# is_mounted, mount_cgroups and delegate_controllers.
#
# tests/test-init-cgroups.sh drives the start/stop/restart/status ACTIONS end
# to end with PATH-stubbed mount/mountpoint, but never names a function: a
# word-boundary grep over tests/ finds no reference to is_mounted,
# mount_cgroups or delegate_controllers. This test pins each function's
# contract directly (the actions themselves are not re-guarded).
#
# The script's function prelude is cut before its dispatcher (`case "${1:-}"
# in`) so sourcing it only defines functions, exactly like
# tests/test-init-corosync-functions.sh does for init.d/supermox-corosync. The
# script honours CGROUP_MNT, MOUNT_CMD and MOUNTPOINT_CMD, so every check
# points them at a fake hierarchy and argument-recording stubs under build/.
# No root, no network, no real /sys/fs/cgroup, no sudo.
set -euo pipefail

cd "$(dirname "$0")/.."

src="init.d/supermox-cgroups"
if [ ! -f "$src" ]; then
  echo "FAIL: $src does not exist"
  exit 1
fi

tmp="$(pwd)/build/test-init-cgroups-functions.tmp"
rm -rf "$tmp"
mkdir -p "$tmp"

# Cut the script before its dispatcher so sourcing only defines functions.
sed '/^case "${1:-}" in/,$d' "$src" > "$tmp/head.sh"

# Stubs: record each argument on its own line to $STUB_LOG, then exit with the
# code written to $STUB_EXIT. The mountpoint stub also writes to stderr, which
# is_mounted must suppress (2>/dev/null in the function).
cat > "$tmp/mount" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >> "$STUB_LOG"
exit "$(cat "$STUB_EXIT")"
EOF
cat > "$tmp/mountpoint" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >> "$STUB_LOG"
printf 'mountpoint stub noise\n' >&2
exit "$(cat "$STUB_EXIT")"
EOF
chmod +x "$tmp/mount" "$tmp/mountpoint"

export MOUNT_CMD="$tmp/mount" MOUNTPOINT_CMD="$tmp/mountpoint"
export STUB_LOG="$tmp/stub.log" STUB_EXIT="$tmp/stub.exit"

fail=0
checks=0

# check DESC WANT_RC WANT_OUT FN [ARGS...]
# Sources the function prelude in a fresh subshell and calls FN there, so
# every case sees the environment exported above.
check() {
  local desc=$1 want_rc=$2 want_out=$3
  shift 3
  local got rc=0
  got=$( . "$tmp/head.sh" 2>/dev/null; "$@" ) || rc=$?
  checks=$((checks + 1))
  if [ "$rc" != "$want_rc" ] || [ "$got" != "$want_out" ]; then
    printf 'FAIL: %s: rc=%s out=[%s], expected rc=%s out=[%s]\n' \
      "$desc" "$rc" "$got" "$want_rc" "$want_out"
    fail=1
  fi
}

# want_file DESC ACTUAL WANT: the actual file's bytes must match WANT exactly.
want_file() {
  local desc=$1 want=$3
  checks=$((checks + 1))
  if ! cmp -s "$2" "$want"; then
    echo "FAIL: $desc: bytes differ from $(printf '%q' "$want"):"
    od -c "$2" 2>&1 | sed 's/^/  actual /'
    od -c "$want" 2>&1 | sed 's/^/  want   /'
    fail=1
  fi
}

# --- is_mounted -------------------------------------------------------------

CGROUP_MNT="$tmp/mnt-im"
export CGROUP_MNT
printf -- '-q\n%s\n' "$CGROUP_MNT" > "$tmp/want-mp-argv"

# Stub exit 0 -> rc 0, stub saw exactly `-q $CGROUP_MNT`, stub stderr silenced.
: > "$STUB_LOG"
printf '0\n' > "$STUB_EXIT"
rc=0
out=$( { . "$tmp/head.sh" 2>/dev/null; is_mounted; } 2>&1 ) || rc=$?
checks=$((checks + 1))
if [ "$rc" != 0 ] || [ "$out" != '' ]; then
  echo "FAIL: is_mounted stub exit 0: rc=$rc out=[$out], expected rc=0 and no" \
    'output (stub stderr must be suppressed)'
  fail=1
fi
want_file 'is_mounted passes exactly -q and $CGROUP_MNT to $MOUNTPOINT_CMD' \
  "$STUB_LOG" "$tmp/want-mp-argv"

# Stub exit 1 -> rc 1, same exact argv.
: > "$STUB_LOG"
printf '1\n' > "$STUB_EXIT"
check 'is_mounted stub exit 1 returns rc 1' 1 '' is_mounted
want_file 'is_mounted passes exactly -q and $CGROUP_MNT (unmounted case)' \
  "$STUB_LOG" "$tmp/want-mp-argv"

# --- mount_cgroups ----------------------------------------------------------

# $CGROUP_MNT below a regular file: mkdir -p fails, rc 1, $MOUNT_CMD untouched.
touch "$tmp/regular-file"
CGROUP_MNT="$tmp/regular-file/cgroot"
export CGROUP_MNT
: > "$STUB_LOG"
printf '0\n' > "$STUB_EXIT"
rc=0
err=$( { . "$tmp/head.sh" 2>/dev/null; mount_cgroups; } 2>&1 >/dev/null ) || rc=$?
checks=$((checks + 1))
if [ "$rc" != 1 ]; then
  echo "FAIL: mount_cgroups with \$CGROUP_MNT under a regular file: rc=$rc, expected 1"
  fail=1
fi
checks=$((checks + 1))
case "$err" in
  *'Not a directory'*) ;;
  *) echo "FAIL: mount_cgroups mkdir failure said [$err], expected 'Not a directory'"
     fail=1 ;;
esac
checks=$((checks + 1))
if [ -s "$STUB_LOG" ]; then
  echo 'FAIL: mount_cgroups ran $MOUNT_CMD after mkdir failed:'
  sed 's/^/  /' "$STUB_LOG"
  fail=1
fi

# mkdir -p creates the mount point, then the exact cgroup2 mount argv and rc 0.
CGROUP_MNT="$tmp/mnt-mc/cg"
export CGROUP_MNT
: > "$STUB_LOG"
printf '0\n' > "$STUB_EXIT"
check 'mount_cgroups mounts cgroup2 (stub exit 0 -> rc 0)' 0 '' mount_cgroups
checks=$((checks + 1))
if [ ! -d "$CGROUP_MNT" ]; then
  echo "FAIL: mount_cgroups did not mkdir -p $CGROUP_MNT before mounting"
  fail=1
fi
{
  printf '%s\n' -t cgroup2 -o rw,nosuid,nodev,noexec,relatime,nsdelegate \
    cgroup2 "$CGROUP_MNT"
} > "$tmp/want-mount-argv"
want_file 'mount_cgroups passes the exact cgroup2 mount argv to $MOUNT_CMD' \
  "$STUB_LOG" "$tmp/want-mount-argv"

# Stub exit 32 -> rc 32 (mount failure rc passes through to the caller).
printf '32\n' > "$STUB_EXIT"
check 'mount_cgroups stub exit 32 returns rc 32' 32 '' mount_cgroups

# --- delegate_controllers ---------------------------------------------------

# fake hierarchy: $1 is the mount dir, $2 the cgroup.controllers content.
fake_hier() {
  mkdir -p "$1"
  printf '%b' "$2" > "$1/cgroup.controllers"
}

# controllers 'cpu\tmemory\tpids', no subtree file: the subtree is written
# exactly '+cpu +memory +pids' (printf '%s', NO trailing newline).
fake_hier "$tmp/hier-a" 'cpu\tmemory\tpids'
CGROUP_MNT="$tmp/hier-a"
export CGROUP_MNT
check 'delegate_controllers: cpu/memory/pids offered, no subtree file -> rc 0' 0 '' \
  delegate_controllers
printf '+cpu +memory +pids' > "$tmp/want-sub-a"
want_file 'delegate_controllers writes the whole offered set as +c tokens' \
  "$tmp/hier-a/cgroup.subtree_control" "$tmp/want-sub-a"

# controllers 'cpu\tmemory\tpids\tio', subtree '+cpu\tmemory': only io and
# pids are still missing, so the subtree is rewritten exactly '+io +pids'
# (+ normalised so already-delegated controllers are not added again).
fake_hier "$tmp/hier-b" 'cpu\tmemory\tpids\tio'
printf '+cpu\tmemory' > "$tmp/hier-b/cgroup.subtree_control"
CGROUP_MNT="$tmp/hier-b"
export CGROUP_MNT
check 'delegate_controllers: already-delegated +cpu/+memory not re-added' 0 '' \
  delegate_controllers
printf '+io +pids' > "$tmp/want-sub-b"
want_file 'delegate_controllers rewrites the subtree with only the missing set' \
  "$tmp/hier-b/cgroup.subtree_control" "$tmp/want-sub-b"

# controllers 'cpu memory', subtree 'cpu memory': the add set is empty ->
# early return 0, NOTHING written (writing the empty set would clear the
# delegation), so the subtree stays exactly as it was.
fake_hier "$tmp/hier-c" 'cpu memory'
printf 'cpu memory\n' > "$tmp/hier-c/cgroup.subtree_control"
CGROUP_MNT="$tmp/hier-c"
export CGROUP_MNT
check 'delegate_controllers: everything already delegated -> rc 0' 0 '' \
  delegate_controllers
printf 'cpu memory\n' > "$tmp/want-sub-c"
want_file 'delegate_controllers leaves an already-complete subtree untouched' \
  "$tmp/hier-c/cgroup.subtree_control" "$tmp/want-sub-c"

# controllers 'cpu io', subtree missing: only the offered controllers are
# added, in WANT_CONTROLLERS (cpu memory io pids cpuset) order -> '+cpu +io'.
fake_hier "$tmp/hier-d" 'cpu io'
CGROUP_MNT="$tmp/hier-d"
export CGROUP_MNT
check 'delegate_controllers: cpu and io offered, none delegated' 0 '' \
  delegate_controllers
printf '+cpu +io' > "$tmp/want-sub-d"
want_file 'delegate_controllers orders the add set by WANT_CONTROLLERS' \
  "$tmp/hier-d/cgroup.subtree_control" "$tmp/want-sub-d"

# controllers file missing: rc 0, a warning naming the path on stdout, and no
# subtree written at all.
mkdir -p "$tmp/hier-e"
CGROUP_MNT="$tmp/hier-e"
export CGROUP_MNT
check 'delegate_controllers: unreadable controllers file -> rc 0 with warning' \
  0 "supermox-cgroups: $tmp/hier-e/cgroup.controllers is not readable, controllers not delegated ... (warning)." \
  delegate_controllers
checks=$((checks + 1))
if [ -e "$tmp/hier-e/cgroup.subtree_control" ]; then
  echo 'FAIL: delegate_controllers wrote a subtree without a controllers file'
  fail=1
fi

# subtree path is a directory: the write fails, bash says so on stderr, the
# script warns on stdout and still returns rc 0 (a mount failure is never a
# boot failure).
fake_hier "$tmp/hier-f" 'cpu'
mkdir -p "$tmp/hier-f/cgroup.subtree_control"
CGROUP_MNT="$tmp/hier-f"
export CGROUP_MNT
rc=0
out=$( { . "$tmp/head.sh" 2>/dev/null; delegate_controllers; } 2>"$tmp/err-f" ) || rc=$?
checks=$((checks + 1))
if [ "$rc" != 0 ]; then
  echo "FAIL: delegate_controllers with subtree as directory: rc=$rc, expected 0"
  fail=1
fi
checks=$((checks + 1))
case "$out" in
  "supermox-cgroups: cannot write $tmp/hier-f/cgroup.subtree_control (controllers not delegated)"*) ;;
  *) echo "FAIL: delegate_controllers with subtree as directory said [$out]," \
     'expected the cannot-write warning'; fail=1 ;;
esac
checks=$((checks + 1))
if ! grep -q 'Is a directory' "$tmp/err-f"; then
  echo "FAIL: delegate_controllers with subtree as directory: no 'Is a directory" \
    'on stderr:'
  sed 's/^/  /' "$tmp/err-f"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
rm -rf "$tmp"
echo "OK: $checks is_mounted/mount_cgroups cases and the six delegate_controllers" \
  'contracts of init.d/supermox-cgroups pinned'
