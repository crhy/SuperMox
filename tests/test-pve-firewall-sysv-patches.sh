#!/usr/bin/env bash
# Offline guard for the pve-firewall sysvservice-callers + debian-sysvinit
# patch pair: patches/pve-firewall/0001-sysvservice-callers.patch +
# patches/pve-firewall/0002-debian-sysvinit.patch.
#
# The fixtures (tests/fixtures/pve-firewall-sysv-patches/pve-firewall/) are the
# verbatim pre-images the CURRENT pair applies to with --fuzz=0, reconstructed
# ONLY from the patches' own context/'-' lines (never by reading upstream/):
# src/PVE/Firewall.pm (the use block carrying the PVE::Tools use lines around
# the SysvService import + the log_nf_conntrack block carrying the
# systemctl try-reload-or-restart pvefw-logger.service run line),
# debian/postinst (the configure) block carrying the dh_systemd_start comment,
# the systemctl daemon-reload line, the _dh_action=try-reload-or-restart line
# and the deb-systemd-invoke line) and debian/rules (the region carrying the
# two dh_installsystemd lines above override_dh_installinit:). Each hunk
# region is padded with blank lines up to the hunk's own old-start line so
# every hunk matches at its suggested position. The basename
# 0001-sysvservice-callers.patch collides with the pve-manager and pve-cluster
# copies and 0002-debian-sysvinit.patch with the pve-cluster/pve-container/
# pve-ha-manager/qemu-server copies, so this guard pins by FULL PATH + md5,
# never by basename. Both patches apply to the SAME scratch tree, so nothing
# but the two patches and the fixtures is needed - no upstream checkout, no
# perl execution (text pins only), no network, ZERO systemd (the systemd
# strings pinned are debian target names and the dropped lines).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-firewall/0001-sysvservice-callers.patch"
p2="patches/pve-firewall/0002-debian-sysvinit.patch"
md5_1="47ff4b66d81b711311d8ab963a00aae9"
md5_2="e7d2feafd47733273e854fbd36fc7c99"
fixtures="tests/fixtures/pve-firewall-sysv-patches/pve-firewall"
root="build/test-pve-firewall-sysv"
tree="$root/tree"

fw="$tree/src/PVE/Firewall.pm"
post="$tree/debian/postinst"
rules="$tree/debian/rules"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p2" ] || { echo "FAIL: patch missing: $p2"; exit 1; }
for f in "$fixtures/src/PVE/Firewall.pm" "$fixtures/debian/postinst" \
         "$fixtures/debian/rules"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped pair must be byte-identical (full path + md5, never basename:
# the 0001-sysvservice-callers.patch basename collides with the pve-manager
# and pve-cluster copies, the 0002-debian-sysvinit.patch basename with the
# pve-cluster/pve-container/pve-ha-manager/qemu-server copies)
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"
  md5sum "$p1"
  exit 1
fi
if ! md5sum "$p2" | grep -q "$md5_2"; then
  echo "FAIL: patch md5 changed (expected $md5_2)"
  md5sum "$p2"
  exit 1
fi

# fresh scratch tree: the fixture files at the paths the patches carry
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/src/PVE" "$t/debian"
  cp "$fixtures/src/PVE/Firewall.pm" "$t/src/PVE/Firewall.pm"
  cp "$fixtures/debian/postinst" "$t/debian/postinst"
  cp "$fixtures/debian/rules" "$t/debian/rules"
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

# --- the pair applies to the fixture with --fuzz=0 -----------------------------
rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
rc=0
out="$(apply_patch "$tree" "$repo_root/$p2")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p2 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- 0001: Firewall.pm converts the pvefw-logger caller to PVE::SysvService ----
absent "a systemctl try-reload-or-restart pvefw-logger call survived" "$fw" \
  'systemctl try-reload-or-restart pvefw-logger'
need "the PVE::SysvService import" "$fw" 'use PVE::SysvService;'
need "the try_reload_or_restart('pvefw-logger') call" "$fw" \
  "PVE::SysvService::try_reload_or_restart('pvefw-logger');"
n="$(grep -cF -- 'use PVE::SysvService;' "$fw")"
if [ "$n" -ne 1 ]; then
  err "patched Firewall.pm carries $n use PVE::SysvService imports, expected 1"
fi
n="$(grep -cF -- "PVE::SysvService::try_reload_or_restart('pvefw-logger')" "$fw")"
if [ "$n" -ne 1 ]; then
  err "patched Firewall.pm carries $n try_reload_or_restart('pvefw-logger') calls, expected 1"
fi
# the fixture proves the replaced line was there
if ! grep -qF -- 'run_command([qw(systemctl try-reload-or-restart pvefw-logger.service)]);' \
     "$fixtures/src/PVE/Firewall.pm"; then
  err "fixture Firewall.pm does not even carry the original systemctl run line"
fi

# --- 0002: postinst becomes invoke-rc.d-only ------------------------------------
need "the invoke-rc.d pve-firewall line" "$post" 'invoke-rc.d pve-firewall $_dh_action'
need "the force-reload action" "$post" '_dh_action=force-reload'
for bad in 'deb-systemd-invoke' 'systemctl --system daemon-reload' \
           'try-reload-or-restart' '# modeled after dh_systemd_start output'; do
  absent "the $bad remnant survived" "$post" "$bad"
done
for bad in 'deb-systemd-invoke' 'systemctl --system daemon-reload' \
           '_dh_action=try-reload-or-restart' '# modeled after dh_systemd_start output'; do
  if ! grep -qF -- "$bad" "$fixtures/debian/postinst"; then
    err "fixture postinst does not even carry the original $bad line"
  fi
done

# --- 0002: debian rules swaps dh_installsystemd for dh_installinit --------------
for svc_name in pvefw-logger pve-firewall; do
  need "the dh_installinit $svc_name line" "$rules" \
    "dh_installinit -ppve-firewall --name=$svc_name"
done
need "the pve-firewall upgrade flags" "$rules" \
  'dh_installinit -ppve-firewall --name=pve-firewall --no-stop-on-upgrade --no-restart-after-upgrade'
n="$(grep -cF -- 'dh_installinit -ppve-firewall --name=' "$rules")"
if [ "$n" -ne 2 ]; then
  err "patched debian/rules carries $n dh_installinit lines, expected 2"
fi
if grep -qE -- '^[[:space:]]*dh_installsystemd' "$rules"; then
  err "patched debian/rules still carries a dh_installsystemd command line"
fi
absent "a .service argument survived" "$rules" '.service'
n="$(grep -cE -- '^[[:space:]]*dh_installsystemd ' "$fixtures/debian/rules")" || n=0
if [ "$n" -ne 2 ]; then
  err "fixture debian/rules carries $n dh_installsystemd command lines, expected 2"
fi

# --- fixture discipline ---------------------------------------------------------
# (1) applying either patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi
rc=0
out="$(apply_patch "$tree" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p2 a second time should fail, but it succeeded"
fi

# (2) one-character context mutations must make --fuzz=0 application FAIL
prep_tree "$root/mut-fw"
sed 's/qw(systemctl try-reload/qw(xystemctl try-reload/' "$fixtures/src/PVE/Firewall.pm" \
  > "$root/mut-fw/src/PVE/Firewall.pm"
rc=0
out="$(apply_patch "$root/mut-fw" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated Firewall.pm systemctl line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-post"
sed 's/deb-systemd-invoke/debb-systemd-invoke/' "$fixtures/debian/postinst" \
  > "$root/mut-post/debian/postinst"
rc=0
out="$(apply_patch "$root/mut-post" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated postinst deb-systemd-invoke line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-rules"
sed 's/--name pve-firewall /--name pve-firewal /' "$fixtures/debian/rules" \
  > "$root/mut-rules/debian/rules"
rc=0
out="$(apply_patch "$root/mut-rules" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated rules dh_installsystemd line (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixture and pins the sysvservice caller + debian-sysvinit conversion (no systemctl try-reload-or-restart pvefw-logger call, one use PVE::SysvService import + one try_reload_or_restart('pvefw-logger') call, the invoke-rc.d pve-firewall \$_dh_action line with _dh_action=force-reload and no deb-systemd-invoke/systemctl daemon-reload/try-reload-or-restart/dh_systemd_start comment, and exactly two dh_installinit -ppve-firewall --name lines with no dh_installsystemd command line or .service argument)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -------
# (a) a copy of 0001 whose run-line hunk 'adds' the very line it deletes
#     (the + line rewritten identical to the - line, counts unchanged, a
#     no-op conversion) -> zero-fuzz apply still succeeds, so the tree keeps
#     the systemctl try-reload-or-restart pvefw-logger.service run line and
#     the no-systemctl pin must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ("-        run_command([qw(systemctl try-reload-or-restart pvefw-logger.service)]);\n"
       "+        PVE::SysvService::try_reload_or_restart('pvefw-logger');\n")
assert src.count(old) == 1, 'pvefw-logger run-line/SysvService pair not found in 0001'
new = src.replace(old,
                  "-        run_command([qw(systemctl try-reload-or-restart pvefw-logger.service)]);\n"
                  "+        run_command([qw(systemctl try-reload-or-restart pvefw-logger.service)]);\n")
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A ($p1 with the pvefw-logger conversion dropped) should still apply, but it failed (exit $rc)"
elif grep -qF -- 'systemctl try-reload-or-restart pvefw-logger' "$root/tA/src/PVE/Firewall.pm"; then
  echo "OK: tamper A (0001 without the pvefw-logger conversion) applies but the no-systemctl pin fails"
else
  err "tamper A: no-systemctl pin is vacuous (the dropped systemctl line did not reappear)"
fi

# (b) a copy of 0002 whose postinst hunk 'adds' the deb-systemd-invoke line it
#     deletes (+ line rewritten identical to the - line, counts unchanged) ->
#     zero-fuzz apply still succeeds, so the tree keeps the deb-systemd-invoke
#     line and the invoke-rc.d-only pins must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p2" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ("-\tdeb-systemd-invoke $_dh_action pve-firewall.service >/dev/null || true\n"
       "+\tinvoke-rc.d pve-firewall $_dh_action >/dev/null || true\n")
assert src.count(old) == 1, 'postinst deb-systemd-invoke/invoke-rc.d pair not found in 0002'
new = src.replace(old,
                  "-\tdeb-systemd-invoke $_dh_action pve-firewall.service >/dev/null || true\n"
                  "+\tdeb-systemd-invoke $_dh_action pve-firewall.service >/dev/null || true\n")
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B ($p2 restoring the deb-systemd-invoke line) should still apply, but it failed (exit $rc)"
elif ! grep -qF -- 'invoke-rc.d pve-firewall $_dh_action' "$root/tB/debian/postinst" && \
     grep -qF -- 'deb-systemd-invoke $_dh_action pve-firewall.service' "$root/tB/debian/postinst"; then
  echo "OK: tamper B (0002 restoring the deb-systemd-invoke line) applies but the invoke-rc.d-only pins fail"
else
  err "tamper B: invoke-rc.d-only pins are vacuous (the deb-systemd-invoke line did not reappear)"
fi

# the real pair must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0001 changed during the tamper tests"
fi
if ! md5sum "$p2" | grep -q "$md5_2"; then
  err "the real 0002 changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-firewall sysvservice-callers + debian-sysvinit patch guard (tests/test-pve-firewall-sysv-patches.sh)"
