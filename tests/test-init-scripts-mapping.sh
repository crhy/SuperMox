#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for the shipped config/init-scripts.txt (f446).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-init-scripts-mapping\.sh` prints 0 on EVERY ref: this is a fresh contract
# test, not a re-guard. No test reads the shipped mapping today:
#   - tests/test-apply-patches.sh uses its OWN fixture-init-scripts.txt, never the
#     shipped file, and does not touch it (rc=0 neighbour, rule 14);
#   - tests/test-init-scripts.sh validates each init.d/<svc> script's CONTENT,
#     never this shipped mapping (rc=0 neighbour, rule 14).
# The file's header pins the mapping contract:
#   init.d/<svc> is the single source of truth; apply-patches.sh copies
#   init.d/<svc> to <out>/<component>/<component>/debian/<binary-package>.<svc>.init
#   for every line whose first field is the component being patched; format
#   "<component-or-packaging-name> <binary-package> <svc>"; full-line and inline
#   "#" comments are ignored. The entry set, the package-ownership rules the
#   comments encode, and the rationale are pinned here by md5 + the active-line
#   set + ownership pins, and proven NON-VACUOUS by three tamper self-tests on
#   scratch COPIES (the shipped target is never edited; its md5 is re-checked
#   after every tamper). scripts/apply-patches.sh, scripts/vm-build-pkg.sh,
#   tests/test-apply-patches.sh and tests/test-init-scripts.sh are NOT edited.
#
# Rule 14: bounded and OFFLINE. Scratch lives under the gitignored build/ dir
# (trap-cleaned), never /tmp. No apt/network/root/VM. Rule 5/10: sysvinit only -
# nothing here adds or names systemd.

cd "$(dirname "$0")/.."

TARGET="config/init-scripts.txt"
MD5_EXPECTED="487b4dea21a618520d083a7713f34eb9"
scratch="build/test-init-scripts-mapping"

fail=0

if [ ! -f "$TARGET" ]; then
  echo "FAIL: $TARGET does not exist"
  exit 1
fi

# md5_of <file>: the file's md5, first field.
md5_of() { md5sum "$1" | awk '{print $1}'; }

# check_md5 <context>: re-assert the shipped target's md5 (after every tamper).
check_md5() {
  local got
  got="$(md5_of "$TARGET")"
  if [ "$got" != "$MD5_EXPECTED" ]; then
    echo "FAIL: $TARGET md5 $got != expected $MD5_EXPECTED ($1)"
    fail=1
    return 1
  fi
  return 0
}

# active_lines <file>: the mapping's ACTIVE lines, normalized to "comp pkg svc",
# using the file's own rule (identical to scripts/apply-patches.sh:96-100):
# strip the inline "#" tail, trim leading/trailing whitespace, skip empties
# (which covers full-line comments), then split into the three fields.
active_lines() {
  local f="$1" line comp pkg svc
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || continue
    read -r comp pkg svc <<< "$line"
    printf '%s %s %s\n' "$comp" "$pkg" "$svc"
  done < "$f"
}

# The active-line set, EXACTLY, in the file's own order. Adding, removing or
# reordering a mapping line is caught by this pin.
expected_active_set="$(cat <<'EOF'
pve-cluster pve-cluster pve-cluster
pve-firewall pve-firewall pve-firewall
pve-firewall pve-firewall pvefw-logger
pve-ha-manager pve-ha-manager pve-ha-crm
pve-ha-manager pve-ha-manager pve-ha-lrm
pve-ha-manager pve-ha-manager watchdog-mux
pve-manager pve-manager pvebanner
pve-manager pve-manager pve-guests
pve-manager pve-manager pvedaemon
pve-manager pve-manager pvenetcommit
pve-manager pve-manager pveproxy
pve-manager pve-manager pvescheduler
pve-manager pve-manager pvestatd
pve-manager pve-manager spiceproxy
qemu-server qemu-server qmeventd
supermox-ve supermox-ve networking
rrdtool rrdcached rrdcached
supermox-ve supermox-ve supermox-binfmt
supermox-ve supermox-ve supermox-hosts
supermox-ve supermox-ve supermox-cgroups
supermox-ve supermox-ve supermox-corosync
supermox-tmpfiles supermox-tmpfiles supermox-tmpfiles
supermox-ve supermox-ve supermox-joind
supermox-ve supermox-ve supermox-wg
supermox-ve supermox-ve supermox-sync
supermox-android supermox-android waydroid-container
EOF
)"

# pin_active_set <file>: the active-line set must equal the pinned set exactly.
pin_active_set() {
  local actual
  actual="$(active_lines "$1")"
  if [ "$actual" != "$expected_active_set" ]; then
    echo "FAIL: active-line set of $1 does not match the pinned set"
    diff <(printf '%s\n' "$expected_active_set") <(printf '%s\n' "$actual") || true
    return 1
  fi
  return 0
}

# pin_rrdcached_once <file>: rrdcached ships exactly once, from component rrdtool
# as binary package rrdcached. (Debian ships only a systemd unit; the rrdtool
# Debian source package is forked, so the script ships from the rrdcached package
# itself and not from supermox-ve - two packages owning /etc/init.d/rrdcached
# would conflict.)
pin_rrdcached_once() {
  local lines n_all n_right
  lines="$(active_lines "$1")"
  n_all="$(printf '%s\n' "$lines" | awk '$3=="rrdcached"{c++} END{print c+0}')"
  n_right="$(printf '%s\n' "$lines" | awk '$1=="rrdtool" && $2=="rrdcached" && $3=="rrdcached"{c++} END{print c+0}')"
  if [ "$n_all" -ne 1 ] || [ "$n_right" -ne 1 ]; then
    echo "FAIL: rrdcached must ship exactly once from component rrdtool as package rrdcached (found $n_all rrdcached line(s), $n_right correct)"
    return 1
  fi
  return 0
}

# pin_no_ve_rrdcached <file>: NO supermox-ve line may own rrdcached (the comment
# conflict above). This is the load-bearing conflict pin.
pin_no_ve_rrdcached() {
  local lines n
  lines="$(active_lines "$1")"
  n="$(printf '%s\n' "$lines" | awk '$1=="supermox-ve" && $3=="rrdcached"{c++} END{print c+0}')"
  if [ "$n" -ne 0 ]; then
    echo "FAIL: no supermox-ve line may own rrdcached (found $n supermox-ve rrdcached line(s))"
    return 1
  fi
  return 0
}

# pin_supermox_ve_owned <file>: these services are supermox-ve scripts.
# supermox-corosync writes its identity at boot, not at install; supermox-cgroups
# mounts cgroup2 before containers; the rest ship from supermox-ve.
pin_supermox_ve_owned() {
  local lines svc bad=0
  lines="$(active_lines "$1")"
  for svc in networking supermox-hosts supermox-cgroups supermox-corosync supermox-joind supermox-wg supermox-sync; do
    if ! printf '%s\n' "$lines" | grep -qE "^supermox-ve supermox-ve $svc\$"; then
      echo "FAIL: $svc must be owned by supermox-ve (no 'supermox-ve supermox-ve $svc' line)"
      bad=1
    fi
  done
  return "$bad"
}

# pin_waydroid_android <file>: waydroid-container is owned by supermox-android.
pin_waydroid_android() {
  local lines
  lines="$(active_lines "$1")"
  if ! printf '%s\n' "$lines" | grep -qE "^supermox-android supermox-android waydroid-container\$"; then
    echo "FAIL: waydroid-container must be owned by supermox-android"
    return 1
  fi
  return 0
}

# pin_svc_exists <file>: every active line's <svc> names an existing init.d/<svc>
# (the single source of truth the copy loop relies on).
pin_svc_exists() {
  local comp pkg svc rc=0
  while read -r comp pkg svc; do
    [ -n "$svc" ] || continue
    if [ ! -f "init.d/$svc" ]; then
      echo "FAIL: active line names svc '$svc' but init.d/$svc does not exist"
      rc=1
    fi
  done < <(active_lines "$1")
  return "$rc"
}

# --- shipped target: every pin must hold ------------------------------------
check_md5 "initial" || true
pin_active_set "$TARGET" || fail=1
pin_rrdcached_once "$TARGET" || fail=1
pin_no_ve_rrdcached "$TARGET" || fail=1
pin_supermox_ve_owned "$TARGET" || fail=1
pin_waydroid_android "$TARGET" || fail=1
pin_svc_exists "$TARGET" || fail=1

# --- tamper self-tests on scratch COPIES (target untouched) -----------------
rm -rf "$scratch"
mkdir -p "$scratch"
trap 'rm -rf "$scratch"' EXIT

# (A) drop the rrdcached mapping line -> "rrdcached ships once from
#     rrdtool/rrdcached" pin FAILS.
grep -vxF 'rrdtool rrdcached rrdcached' "$TARGET" >"$scratch/a.txt"
if pin_rrdcached_once "$scratch/a.txt"; then
  echo "FAIL: tamper A inconclusive - dropping the rrdcached line did not fail the rrdcached-ownership pin"
  fail=1
else
  echo "TAMPER FLAGGED (A): removing the rrdcached line breaks 'rrdcached ships exactly once from rrdtool/rrdcached'"
fi
check_md5 "after tamper A" || true

# (B) re-own rrdcached by supermox-ve -> "no supermox-ve line owns rrdcached"
#     conflict pin FAILS.
sed 's|^rrdtool rrdcached rrdcached$|supermox-ve supermox-ve rrdcached|' "$TARGET" >"$scratch/b.txt"
if pin_no_ve_rrdcached "$scratch/b.txt"; then
  echo "FAIL: tamper B inconclusive - re-owning rrdcached by supermox-ve did not fail the conflict pin"
  fail=1
else
  echo "TAMPER FLAGGED (B): re-owning rrdcached by supermox-ve breaks the 'no supermox-ve line owns rrdcached' conflict pin"
fi
check_md5 "after tamper B" || true

# (C) point one <svc> at a name with no init.d/<svc> file -> "every svc exists"
#     pin FAILS.
sed 's|^supermox-ve supermox-ve supermox-sync$|supermox-ve supermox-ve supermox-typo|' "$TARGET" >"$scratch/c.txt"
if pin_svc_exists "$scratch/c.txt"; then
  echo "FAIL: tamper C inconclusive - an active line naming a missing init.d/<svc> did not fail the svc-exists pin"
  fail=1
else
  echo "TAMPER FLAGGED (C): an active line naming init.d/<nonexistent> breaks the 'every svc exists' pin"
fi
check_md5 "after tamper C" || true

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: config/init-scripts.txt mapping pins (md5 $MD5_EXPECTED + exact 26-line active set + ownership: rrdcached once from rrdtool/rrdcached and never under supermox-ve, supermox-ve owns networking/hosts/cgroups/corosync/joind/wg/sync, supermox-android owns waydroid-container, every svc has an init.d file); tamper (A) drop-rrdcached, (B) supermox-ve-owns-rrdcached, (C) missing init.d svc all flagged; shipped target untouched, md5 re-checked after every tamper; scratch trap-cleaned, no tmp/sudo/network/systemd"
