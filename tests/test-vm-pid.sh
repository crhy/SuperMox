#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-pid.sh (f410).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-pid\.sh` prints 0 on EVERY ref: vm-pid.sh has no test on any ref
# (measured), so this is a fresh contract test, not a re-guard. It pins the
# contracts read from the script source (scripts/vm-pid.sh is NOT edited; its
# md5 73bc593651b44078b227ff424b5bd3bb is re-checked at the end):
#   (1) supermox_canon_path: existing dir+file -> EXACTLY readlink -f (a
#       symlinked path component resolves); a path component that does not
#       exist (never-created VM_DIR, already-unlinked pidfile) -> the
#       readlink -m canonical answer (readlink -f prints NOTHING in that
#       case), measured against an independent `readlink -m` call, rc 0 both
#       ways. This is what kills the header bug: an unlinked pidfile made
#       vm-stop.sh canonicalise to an empty VM_DIR and print "No pidfile"
#       while the VM kept running (observed 3 times 2026-11-04).
#   (2) supermox_find_qemu_pid match rules, driven by a PATH-stub pgrep that
#       logs its arguments (EXACTLY `-x <comm>`, the comm gate) and echoes
#       planted pid lists from an env toggle: plain `-pidfile <want> ` ->
#       prints the planted pid rc 0; `-pidfile=<want> ` -> same; an
#       unreadable/absent pid in the planted list is skipped (a planted dead
#       pid); a decoy process whose cmdline carries `-pidfile <want>y.pid`
#       (path PREFIX, wrong boundary) must NOT match - the NUL->space
#       conversion plus the appended trailing space bounds the match; no
#       candidate -> empty stdout + rc 1.
#   (3) comm gate end-to-end with the REAL pgrep (no stub): the planted
#       blocking processes carry the marker in argv but their comm is
#       `bash`, so supermox_find_qemu_pid "$want" nosuchcomm returns rc 1
#       with no output, while supermox_find_qemu_pid "$want" bash finds one
#       of the planted pids - proving both the pgrep -x comm gate and the
#       command-line marker gate.
#   (4/5) tamper self-tests prove the pins are non-vacuous, run against a
#       scratch COPY of the sourced file: (a) loosening the case pattern to
#       `*"$want"*` makes the prefix decoy wrongly match (the (2) assertion
#       flips); (b) deleting the readlink -m fallback makes
#       supermox_canon_path print an empty string for the missing-component
#       case.
#
# The script is SOURCED, never executed (vm-start.sh:10 and vm-stop.sh:18
# source it). The test NEVER touches real VMs: this machine has rhY's live
# build VM (pgrep -x qemu-system-x86 -> pid 31401), which the real-pgrep
# probe can list but whose cmdline never carries the scratch marker, so it is
# never a match; no VM/KVM, no sudo, no network, no /tmp. Rule 5/10:
# sysvinit only - nothing here adds or names systemd. Everything lives under
# gitignored build/, trap-cleaned.

cd "$(dirname "$0")/.."

SCRIPT="scripts/vm-pid.sh"
MD5_EXPECTED="73bc593651b44078b227ff424b5bd3bb"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before="$(md5sum "$SCRIPT" | awk '{print $1}')"
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi

# absolute scratch path: vm-start.sh passes an absolute VM_DIR to the marker,
# and ln -s targets below need it absolute too (readlink -f on a relative
# symlink breaks with set -e).
root="$PWD/build/test-vm-pid"
rm -rf "$root"
mkdir -p "$root"

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

# --- planted REAL processes: blocking scratch scripts whose /proc/<pid>/cmdline
# literally carries the marker (comm is `bash`, which the comm-gate test needs)
fake_qemu="$root/fake-qemu"
cat > "$fake_qemu" <<'FAKE'
#!/usr/bin/env bash
# f410 scratch: blocks so the planted pid stays alive; argv is untouched.
while :; do sleep 60; done
FAKE

pids=()
cleanup() {
  local p
  for p in ${pids[@]+"${pids[@]}"}; do
    kill -KILL "$p" 2>/dev/null || true
    pkill -KILL -P "$p" 2>/dev/null || true
    wait "$p" 2>/dev/null || true
  done
  rm -rf "$root"
}
trap cleanup EXIT

want="$root/want"          # canonical pidfile path searched for
bash "$fake_qemu" -pidfile "$want" &
match_pid=$!
pids+=("$match_pid")
bash "$fake_qemu" "-pidfile=$want" &
eq_pid=$!
pids+=("$eq_pid")
# decoy: the marker path is a PREFIX of want (want + "y.pid"): the bounded
# spaces in the case patterns must reject it, like the other VM's pidfile.
bash "$fake_qemu" -pidfile "${want}y.pid" &
decoy_pid=$!
pids+=("$decoy_pid")

# dead pid: planted, killed and reaped -> /proc/<pid> is absent, the first
# skip branch of the loop.
sleep 30 &
dead_pid=$!
kill "$dead_pid" 2>/dev/null || true
wait "$dead_pid" 2>/dev/null || true

sleep 0.5   # give the planted processes time to exec and show a full cmdline

# --- source the script directly (it is a sourced helper; running it would do nothing)
# shellcheck disable=SC1090,SC1091
source "$SCRIPT"

# --- PATH-stub pgrep: logs every call's arguments, echoes planted pid lists
# from the PGREP_STUB_PIDS env toggle (unset/empty -> print nothing).
stub_dir="$root/stub-bin"
stub_log="$root/pgrep-calls.log"
mkdir -p "$stub_dir"
cat > "$stub_dir/pgrep" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$PGREP_STUB_LOG"
if [ -n "${PGREP_STUB_PIDS:-}" ]; then
  printf '%s\n' $PGREP_STUB_PIDS
fi
exit 0
STUB
chmod +x "$stub_dir/pgrep"

# find_stubbed <want> <comm> <pids-to-plant (space-separated, may be empty)>:
# runs the sourced supermox_find_qemu_pid with ONLY the stub pgrep on PATH.
stub_rc=0
stub_out=""
find_stubbed() {
  local old_path="$PATH"
  : > "$stub_log"
  PATH="$stub_dir:$PATH"
  PGREP_STUB_LOG="$stub_log"
  PGREP_STUB_PIDS="$3"
  export PGREP_STUB_LOG PGREP_STUB_PIDS
  stub_rc=0
  stub_out="$(supermox_find_qemu_pid "$1" "$2" 2>&1)" || stub_rc=$?
  PATH="$old_path"
  unset PGREP_STUB_LOG PGREP_STUB_PIDS
}

# === (1) supermox_canon_path ===

mkdir -p "$root/canon"
touch "$root/canon/existing.pid"
ln -s "$root/canon" "$root/link"
canon_rc=0
canon_out="$(supermox_canon_path "$root/link/existing.pid")" || canon_rc=$?
canon_ref="$(readlink -f -- "$root/link/existing.pid")"
if [ "$canon_rc" -ne 0 ] || [ "$canon_out" != "$canon_ref" ] || [ "$canon_ref" != "$root/canon/existing.pid" ]; then
  fail "supermox_canon_path on an existing symlinked path: rc=$canon_rc got=[$canon_out] want=[$canon_ref] (independent readlink -f: [$canon_ref])"
else
  ok "supermox_canon_path matches readlink -f (symlinked component resolved) with rc 0"
fi

missing_ref="$(readlink -m -- /nonexistent-dir/x.pid)"
canon_rc=0
canon_out="$(supermox_canon_path /nonexistent-dir/x.pid)" || canon_rc=$?
if [ "$canon_rc" -ne 0 ] || [ "$canon_out" != "$missing_ref" ] || [ "$missing_ref" != "/nonexistent-dir/x.pid" ]; then
  fail "supermox_canon_path /nonexistent-dir/x.pid: rc=$canon_rc got=[$canon_out] want=[$missing_ref] (independent readlink -m: [$missing_ref])"
else
  ok "supermox_canon_path falls back to readlink -m for a never-created VM_DIR (rc 0)"
fi

tail_ref="$(readlink -m -- "$root/canon/never-created.pid")"
canon_rc=0
canon_out="$(supermox_canon_path "$root/canon/never-created.pid")" || canon_rc=$?
if [ "$canon_rc" -ne 0 ] || [ "$canon_out" != "$tail_ref" ]; then
  fail "supermox_canon_path on a real dir with a never-created tail: rc=$canon_rc got=[$canon_out] want=[$tail_ref] (independent readlink -m: [$tail_ref])"
else
  ok "supermox_canon_path falls back to readlink -m for an already-unlinked pidfile (rc 0)"
fi

# === (2) supermox_find_qemu_pid match rules (stub pgrep records -x <comm>) ===

find_stubbed "$want" "stub_comm" "$match_pid"
if [ "$stub_rc" -ne 0 ] || [ "$stub_out" != "$match_pid" ] || ! grep -qxF -- "-x stub_comm" "$stub_log"; then
  fail "plain '-pidfile <want> ' match: rc=$stub_rc got=[$stub_out] want=[$match_pid]; stub pgrep calls recorded: $(tr '\n' '|' < "$stub_log")"
else
  ok "plain '-pidfile <want> ' prints the planted pid rc 0; the stub pgrep saw EXACTLY '-x stub_comm'"
fi

find_stubbed "$want" "stub_comm" "$eq_pid"
if [ "$stub_rc" -ne 0 ] || [ "$stub_out" != "$eq_pid" ]; then
  fail "'-pidfile=<want> ' match: rc=$stub_rc got=[$stub_out] want=[$eq_pid]"
else
  ok "'-pidfile=<want> ' prints the planted pid rc 0"
fi

# dead (absent /proc/<pid>) pid first: skipped, the live match still found
find_stubbed "$want" "stub_comm" "$dead_pid $match_pid"
if [ "$stub_rc" -ne 0 ] || [ "$stub_out" != "$match_pid" ]; then
  fail "unreadable/absent pid skip: rc=$stub_rc got=[$stub_out] want=[$match_pid] (dead pid $dead_pid planted first)"
else
  ok "an unreadable/absent pid in the candidate list is skipped, the live match still found"
fi

# prefix decoy: '-pidfile <want>y.pid' must NOT match '-pidfile <want> '
find_stubbed "$want" "stub_comm" "$decoy_pid"
if [ "$stub_rc" -ne 1 ] || [ -n "$stub_out" ]; then
  fail "prefix decoy '$(printf '%s' "${want}y.pid")' wrongly matched: rc=$stub_rc got=[$stub_out] want=(empty, rc 1)"
else
  ok "the bounded match rejects a decoy whose -pidfile path merely starts with want"
fi

# decoy BEFORE the match: the loop must still reach the real one
find_stubbed "$want" "stub_comm" "$decoy_pid $match_pid"
if [ "$stub_rc" -ne 0 ] || [ "$stub_out" != "$match_pid" ]; then
  fail "decoy+match list: rc=$stub_rc got=[$stub_out] want=[$match_pid]"
else
  ok "decoy skipped, the real qemu pid found in the same sweep"
fi

find_stubbed "$want" "stub_comm" ""
if [ "$stub_rc" -ne 1 ] || [ -n "$stub_out" ] || ! grep -qxF -- "-x stub_comm" "$stub_log"; then
  fail "no candidate: rc=$stub_rc got=[$stub_out] want=(empty, rc 1)"
else
  ok "no candidate -> empty stdout + rc 1"
fi

# === (3) comm gate end-to-end with the REAL pgrep (no stub, PATH untouched) ===
# The planted processes carry the marker in argv but their comm is `bash`.
real_rc=0
real_out="$(supermox_find_qemu_pid "$want" nosuchcomm 2>&1)" || real_rc=$?
if [ "$real_rc" -ne 1 ] || [ -n "$real_out" ]; then
  fail "real pgrep comm gate: rc=$real_rc got=[$real_out] want=(empty, rc 1) for comm nosuchcomm"
else
  ok "real pgrep -x nosuchcomm never lists the marker-carrying bash procs -> rc 1, empty (comm gate)"
fi

real_rc=0
real_out="$(supermox_find_qemu_pid "$want" bash 2>&1)" || real_rc=$?
if [ "$real_rc" -eq 0 ] && { [ "$real_out" = "$match_pid" ] || [ "$real_out" = "$eq_pid" ]; }; then
  ok "real pgrep -x bash finds a marker-carrying planted pid ($real_out): the -x gate AND the marker gate both fire"
else
  fail "real pgrep -x bash: rc=$real_rc got=[$real_out] want=[$match_pid or $eq_pid]"
fi

# === (4) tamper self-test (a): loosen the case pattern -> prefix decoy matches
cp "$SCRIPT" "$root/copy-a.sh"
sed 's#\*" -pidfile \$want "\* | \*" -pidfile=\$want "\*#*"$want"*#' "$root/copy-a.sh" > "$root/copy-a.tampered"
if ! grep -qxF '      *"$want"*)' "$root/copy-a.tampered"; then
  fail "tamper (a) not applied to $root/copy-a.tampered"
elif ! (
  # shellcheck disable=SC1090,SC1091
  source "$root/copy-a.tampered"
  find_stubbed "$want" "stub_comm" "$decoy_pid"
  [ "$stub_rc" -eq 0 ] && [ "$stub_out" = "$decoy_pid" ]
); then
  fail "tamper (a): loosened pattern did NOT wrongly match the prefix decoy"
else
  ok "tamper (a): pattern '*\"\$want\"*' wrongly matches the prefix decoy - the bounded pins are non-vacuous"
fi

# === (5) tamper self-test (b): delete the readlink -m fallback -> empty canon ===
# (the fallback CALL is replaced by an empty assignment: bash rejects an empty
# then-body, so the line cannot simply be deleted.)
sed 's/canon="\$(readlink -m -- "\$p")"/canon=""/' "$SCRIPT" > "$root/copy-b.tampered"
if grep -qF 'canon="$(readlink -m' "$root/copy-b.tampered"; then
  fail "tamper (b) not applied to $root/copy-b.tampered"
elif ! (
  # shellcheck disable=SC1090,SC1091
  source "$root/copy-b.tampered"
  out="$(supermox_canon_path /nonexistent-dir/x.pid)"
  [ -z "$out" ]
); then
  fail "tamper (b): without the readlink -m fallback supermox_canon_path did NOT print an empty string"
else
  ok "tamper (b): deleting the readlink -m fallback breaks supermox_canon_path (empty string) - the pin is non-vacuous"
fi

# === the sourced script itself was never edited ===
md5_after="$(md5sum "$SCRIPT" | awk '{print $1}')"
if [ "$md5_after" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 changed: $md5_after != $MD5_EXPECTED"
  exit 1
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-pid.sh f410 guard: canon readlink -m fallback, bounded cmdline marker, pgrep -x comm gate, and both tamper self-tests all pin"
