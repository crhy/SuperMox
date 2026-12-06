#!/usr/bin/env bash
# Offline guard for the pve-cluster sysvservice-callers patch:
# patches/pve-cluster/0001-sysvservice-callers.patch.
#
# The fixtures (tests/fixtures/pve-cluster-sysvservice-callers/pve-cluster/)
# are the verbatim pre-images the CURRENT patch applies to with --fuzz=0,
# reconstructed ONLY from the patch's own context/'-' lines (never by reading
# upstream/): src/PVE/API2/ClusterConfig.pm (the @@ -13,6 use block and the
# @@ -156,7 block carrying the run_command('systemctl restart corosync
# pve-cluster') line), src/PVE/CLI/pvecm.pm (the @@ -276,11 start/enable block
# and the @@ -340,8 stop/disable block, four systemctl corosync-qdevice lines)
# and src/PVE/Cluster/Setup.pm (the @@ -18,6 use block, the @@ -171,7 sshd
# reload-or-restart line, the @@ -940,8 stop pve-cluster run, the @@ -951,8
# start corosync pve-cluster run and the @@ -970,7 pvedaemon/pveproxy
# reload-or-restart line). Each hunk region is padded with blank lines up to
# the hunk's own old-start line so every hunk matches at its suggested
# position. The basename 0001-sysvservice-callers.patch is shared with the
# pve-manager (f431) and pve-firewall (f434) copies, so this guard pins by
# FULL PATH + md5, never by basename. The patch applies to ONE scratch tree
# under build/test-pve-cluster-sysvservice-callers/ with 'patch -p1 --forward
# --batch --no-backup-if-mismatch --fuzz=0' - no upstream checkout, no perl
# execution (text pins only), no network, ZERO systemd (the systemctl strings
# pinned are the DROPPED lines; the fixture proves them present, the patched
# tree proves them gone). tests/test-init-pve-cluster.sh pins the pve-cluster
# INIT SCRIPT, not these caller patches.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-cluster/0001-sysvservice-callers.patch"
md5_1="e4ec8c8520f4f840cbe520fdc38baf1c"
fixtures="tests/fixtures/pve-cluster-sysvservice-callers/pve-cluster"
root="build/test-pve-cluster-sysvservice-callers"
tree="$root/tree"

cc="$tree/src/PVE/API2/ClusterConfig.pm"
pcm="$tree/src/PVE/CLI/pvecm.pm"
setup="$tree/src/PVE/Cluster/Setup.pm"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
for f in "$fixtures/src/PVE/API2/ClusterConfig.pm" \
         "$fixtures/src/PVE/CLI/pvecm.pm" \
         "$fixtures/src/PVE/Cluster/Setup.pm"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped patch must be byte-identical (full path + md5, never basename:
# 0001-sysvservice-callers.patch collides with the pve-manager (f431) and
# pve-firewall (f434) copies, so basename pinning is wrong)
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"
  md5sum "$p1"
  exit 1
fi

# fresh scratch tree: the fixture files at the paths the patch carries
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/src/PVE/API2" "$t/src/PVE/CLI" "$t/src/PVE/Cluster"
  cp "$fixtures/src/PVE/API2/ClusterConfig.pm" "$t/src/PVE/API2/ClusterConfig.pm"
  cp "$fixtures/src/PVE/CLI/pvecm.pm" "$t/src/PVE/CLI/pvecm.pm"
  cp "$fixtures/src/PVE/Cluster/Setup.pm" "$t/src/PVE/Cluster/Setup.pm"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0 < "$p" ) 2>&1
}

need() {
  local desc="$1" file="$2"; shift 2
  if ! grep -qF -e "$@" -- "$file"; then
    err "patched text missing: $desc"
  fi
}

absent() {
  local desc="$1" file="$2"; shift 2
  if grep -qF -e "$@" -- "$file"; then
    err "patched text present: $desc"
  fi
}

# --- the patch applies to the fixture with --fuzz=0 ------------------------------
rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- the fixtures prove the three files carried the dropped systemctl lines ------
if ! grep -qF -- "run_command('systemctl restart corosync pve-cluster')" "$fixtures/src/PVE/API2/ClusterConfig.pm"; then
  err "fixture ClusterConfig.pm does not even carry the original systemctl restart call"
fi
for l in "'systemctl', 'start', 'corosync-qdevice'" \
         "'systemctl', 'enable', 'corosync-qdevice'" \
         "'systemctl', 'stop', 'corosync-qdevice'" \
         "'systemctl', 'disable', 'corosync-qdevice'"; do
  if ! grep -qF -- "$l" "$fixtures/src/PVE/CLI/pvecm.pm"; then
    err "fixture pvecm.pm does not even carry the original systemctl $l line"
  fi
done
for l in "['systemctl', 'reload-or-restart', 'sshd']" \
         "['systemctl', 'stop', 'pve-cluster']" \
         "['systemctl', 'start', 'corosync', 'pve-cluster']" \
         "['systemctl', 'reload-or-restart', 'pvedaemon', 'pveproxy']"; do
  if ! grep -qF -- "$l" "$fixtures/src/PVE/Cluster/Setup.pm"; then
    err "fixture Setup.pm does not even carry the original systemctl $l line"
  fi
done

# --- every systemctl call is gone from all three files on the patched tree -------
for f in "$cc" "$pcm" "$setup"; do
  absent "a systemctl string survived in ${f#$tree/}" "$f" "systemctl"
done

# --- ClusterConfig.pm: restart corosync + restart pve-cluster --------------------
need "the restart('corosync') call" "$cc" "PVE::SysvService::restart('corosync');"
need "the restart('pve-cluster') call" "$cc" "PVE::SysvService::restart('pve-cluster');"
n="$(grep -cF -- "PVE::SysvService::restart(" "$cc")"
if [ "$n" -ne 2 ]; then
  err "patched ClusterConfig.pm carries $n PVE::SysvService::restart calls, expected 2"
fi

# --- pvecm.pm: the four corosync-qdevice lines converted to init.d + update-rc.d --
need "the init.d start line" "$pcm" "[@\$ssh_cluster_cmd, '--', '/etc/init.d/corosync-qdevice', 'start'],"
need "the update-rc.d defaults line" "$pcm" "[@\$ssh_cluster_cmd, '--', 'update-rc.d', 'corosync-qdevice', 'defaults'],"
need "the init.d stop line" "$pcm" "run_command([@\$ssh_cluster_cmd, '--', '/etc/init.d/corosync-qdevice', 'stop']);"
need "the update-rc.d disable line" "$pcm" "run_command([@\$ssh_cluster_cmd, '--', 'update-rc.d', 'corosync-qdevice', 'disable']);"
n="$(grep -cF -- "update-rc.d" "$pcm")"
if [ "$n" -ne 2 ]; then
  err "patched pvecm.pm carries $n update-rc.d lines, expected 2"
fi
n="$(grep -cF -- "/etc/init.d/corosync-qdevice" "$pcm")"
if [ "$n" -ne 2 ]; then
  err "patched pvecm.pm carries $n /etc/init.d/corosync-qdevice lines, expected 2"
fi

# --- Setup.pm: sshd->ssh, eval-guarded stop/start, pvedaemon/pveproxy reload ------
need "the reload_or_restart('ssh') call" "$setup" "PVE::SysvService::reload_or_restart('ssh');"
absent "the sshd service name survived" "$setup" "'sshd'"
need "the eval-guarded stop('pve-cluster')" "$setup" "eval { PVE::SysvService::stop('pve-cluster') };"
need "the start('corosync') call" "$setup" "PVE::SysvService::start('corosync');"
need "the start('pve-cluster') call" "$setup" "PVE::SysvService::start('pve-cluster');"
need "the reload_or_restart('pvedaemon') call" "$setup" "PVE::SysvService::reload_or_restart('pvedaemon');"
need "the reload_or_restart('pveproxy') call" "$setup" "PVE::SysvService::reload_or_restart('pveproxy');"
need "the use PVE::SysvService import" "$setup" "use PVE::SysvService;"
n="$(grep -cF -- "PVE::SysvService::reload_or_restart(" "$setup")"
if [ "$n" -ne 3 ]; then
  err "patched Setup.pm carries $n reload_or_restart calls, expected 3"
fi
# ClusterConfig.pm also carries the use import
need "the ClusterConfig use PVE::SysvService import" "$cc" "use PVE::SysvService;"

# --- fixture discipline -----------------------------------------------------------
# (1) applying the patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi

# (2) one-character context mutations must make --fuzz=0 application FAIL
prep_tree "$root/mut-cc"
sed "s/'systemctl restart corosync pve-cluster'/'xystemctl restart corosync pve-cluster'/" \
  "$fixtures/src/PVE/API2/ClusterConfig.pm" > "$root/mut-cc/src/PVE/API2/ClusterConfig.pm"
rc=0
out="$(apply_patch "$root/mut-cc" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated ClusterConfig.pm systemctl line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-pcm"
sed "s/'systemctl', 'enable', 'corosync-qdevice'/'xystemctl', 'enable', 'corosync-qdevice'/" \
  "$fixtures/src/PVE/CLI/pvecm.pm" > "$root/mut-pcm/src/PVE/CLI/pvecm.pm"
rc=0
out="$(apply_patch "$root/mut-pcm" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated pvecm.pm systemctl line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-setup"
sed "s/'reload-or-restart', 'sshd'/'reload-or-restart', 'xssh'/" \
  "$fixtures/src/PVE/Cluster/Setup.pm" > "$root/mut-setup/src/PVE/Cluster/Setup.pm"
rc=0
out="$(apply_patch "$root/mut-setup" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated Setup.pm systemctl line (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch applies to the pinned fixture and pins the sysvservice callers (no systemctl in ClusterConfig.pm/pvecm.pm/Setup.pm, restart corosync+pve-cluster, four init.d/update-rc.d corosync-qdevice lines, reload_or_restart('ssh') + eval stop/start + pvedaemon/pveproxy reload with use PVE::SysvService)"

# --- tamper self-tests: the pins are non-vacuous (the real patch untouched) -------
# (a) a copy of 0001 whose Setup.pm sshd hunk 'adds' the very systemctl line it
#     deletes (+ line rewritten identical to the - line, counts unchanged, a
#     no-op conversion) -> zero-fuzz apply still succeeds, so the tree keeps the
#     ['systemctl', 'reload-or-restart', 'sshd'] run line and the no-systemctl
#     pin must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
minus = "-    PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'sshd']);\n"
plus = "+    PVE::SysvService::reload_or_restart('ssh');\n"
assert src.count(minus) == 1, 'Setup.pm sshd systemctl line not found in 0001'
assert src.count(plus) == 1, 'Setup.pm sshd SysvService line not found in 0001'
new = src.replace(plus, "+" + minus[1:])
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A ($p1 with the sshd conversion dropped) should still apply, but it failed (exit $rc)"
elif grep -qF -- "['systemctl', 'reload-or-restart', 'sshd']" "$root/tA/src/PVE/Cluster/Setup.pm"; then
  echo "OK: tamper A (0001 without the sshd conversion) applies but the no-systemctl pin fails"
else
  err "tamper A: no-systemctl pin is vacuous (the dropped systemctl line did not reappear)"
fi

# (b) a copy of 0001 whose pvecm.pm enable hunk 'adds' the very systemctl line it
#     deletes (+ line rewritten identical to the - line, counts unchanged) ->
#     zero-fuzz apply still succeeds, so the tree keeps the systemctl enable
#     corosync-qdevice line and the update-rc.d defaults pin must FAIL
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p1" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ("-[@$ssh_cluster_cmd, '--', 'systemctl', 'enable', 'corosync-qdevice'],\n"
       "+[@$ssh_cluster_cmd, '--', 'update-rc.d', 'corosync-qdevice', 'defaults'],\n")
minus = "-                [@$ssh_cluster_cmd, '--', 'systemctl', 'enable', 'corosync-qdevice'],\n"
assert src.count(minus) == 1, 'pvecm.pm systemctl enable line not found in 0001'
plus = "+                [@$ssh_cluster_cmd, '--', 'update-rc.d', 'corosync-qdevice', 'defaults'],\n"
assert src.count(plus) == 1, 'pvecm.pm update-rc.d defaults line not found in 0001'
new = src.replace(plus, "+" + minus[1:])
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B ($p1 restoring the systemctl enable line) should still apply, but it failed (exit $rc)"
elif grep -qF -- "[@\$ssh_cluster_cmd, '--', 'systemctl', 'enable', 'corosync-qdevice']," "$root/tB/src/PVE/CLI/pvecm.pm" && \
     ! grep -qF -- "[@\$ssh_cluster_cmd, '--', 'update-rc.d', 'corosync-qdevice', 'defaults']," "$root/tB/src/PVE/CLI/pvecm.pm"; then
  echo "OK: tamper B (0001 restoring the systemctl enable line) applies but the update-rc.d pin fails"
else
  err "tamper B: update-rc.d pin is vacuous (the systemctl enable line did not reappear)"
fi

# the real patch must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0001 changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-cluster sysvservice-callers patch guard (tests/test-pve-cluster-sysvservice-callers.sh)"
