#!/usr/bin/env bash
# Offline check for the pve-ha-manager sysvinit + pve-storage bootstrap-zfs
# packaging patch pair: patches/pve-ha-manager/0001-debian-sysvinit.patch +
# patches/pve-storage/0001-bootstrap-zfs.patch.
#
# The fixtures (tests/fixtures/pve-ha-manager-storage-packaging-patches/) are
# the verbatim pre-images the CURRENT pair applies to with --fuzz=0,
# reconstructed ONLY from the patches' own context/'-' lines (never by reading
# upstream/): pve-ha-manager's debian/control (the @@ -28,7 Depends block
# carrying the 'systemd,' line), debian/lintian-overrides (the two-line file
# whose maintainer-script-calls-systemctl override the patch drops),
# debian/pve-ha-manager.postinst (the @@ -4,13 triggered/systemctl block),
# debian/rules (the @@ -31,10 override_dh_installsystemd region carrying the
# three .service recipes) and pve-storage's debian/control (the @@ -16,7
# Depends block carrying the bare 'zfsutils-linux,' line). The basename
# 0001-debian-sysvinit.patch is shared with the pve-cluster/qemu-server
# copies, so this guard pins by FULL PATH + md5, never by basename. Each patch
# applies to its own scratch tree (both carry debian/ paths under a/), so
# nothing but the two patches and the fixtures is needed - no upstream
# checkout, no perl/ha-manager execution (text pins only), no network,
# ZERO systemd (the systemd strings pinned are debian target names).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-ha-manager/0001-debian-sysvinit.patch"
p2="patches/pve-storage/0001-bootstrap-zfs.patch"
md5_1="7b4f099b5bd0e0311623bab5d72a08c9"
md5_2="b95be26fb02719fd69b7b6bfa99fd74b"
fixtures="tests/fixtures/pve-ha-manager-storage-packaging-patches"
root="build/test-pve-ha-manager-storage"
ha="$root/ha-manager"
st="$root/pve-storage"

ctl="$ha/debian/control"
ovr="$ha/debian/lintian-overrides"
post="$ha/debian/pve-ha-manager.postinst"
rules="$ha/debian/rules"
sctl="$st/debian/control"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p2" ] || { echo "FAIL: patch missing: $p2"; exit 1; }
for f in "$fixtures/pve-ha-manager/debian/control" \
         "$fixtures/pve-ha-manager/debian/lintian-overrides" \
         "$fixtures/pve-ha-manager/debian/pve-ha-manager.postinst" \
         "$fixtures/pve-ha-manager/debian/rules" \
         "$fixtures/pve-storage/debian/control"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped pair must be byte-identical (full path + md5, never basename)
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

# fresh scratch trees: the fixture files at the paths the patches carry
prep_ha() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian"
  cp "$fixtures/pve-ha-manager/debian/control" "$t/debian/control"
  cp "$fixtures/pve-ha-manager/debian/lintian-overrides" "$t/debian/lintian-overrides"
  cp "$fixtures/pve-ha-manager/debian/pve-ha-manager.postinst" "$t/debian/pve-ha-manager.postinst"
  cp "$fixtures/pve-ha-manager/debian/rules" "$t/debian/rules"
}

prep_storage() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian"
  cp "$fixtures/pve-storage/debian/control" "$t/debian/control"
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

# --- the pair applies to the fixtures with --fuzz=0 -----------------------------
rm -rf "$root"
prep_ha "$ha"
rc=0
out="$(apply_patch "$ha" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
prep_storage "$st"
rc=0
out="$(apply_patch "$st" "$repo_root/$p2")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p2 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- 0001: debian/control drops the systemd Depends line, keeps the rest --------
need "pve-cluster (>= 3.0-17) Depends line" "$ctl" 'pve-cluster (>= 3.0-17),'
need "the \${shlibs:Depends} tail" "$ctl" '${shlibs:Depends},'
absent "the systemd, Depends line survived" "$ctl" 'systemd,'
if ! grep -qF -e 'systemd,' "$fixtures/pve-ha-manager/debian/control"; then
  err "fixture control pre-image does not even carry the systemd, Depends line"
fi

# --- 0001: lintian-overrides drops the systemctl override, keeps the other ------
need "the repeated-trigger-name override" "$ovr" \
  'pve-ha-manager: repeated-trigger-name pve-api-updates (lines 1 2)*'
absent "the maintainer-script-calls-systemctl override survived" "$ovr" \
  'maintainer-script-calls-systemctl'

# --- 0001: postinst reloads via invoke-rc.d only, NO systemctl path -------------
need "the plain triggered test" "$post" 'if [ "$1" = "triggered" ]; then'
need "the pve-ha-lrm status check" "$post" \
  'if invoke-rc.d --quiet pve-ha-lrm status >/dev/null 2>&1; then'
need "the pve-ha-lrm force-reload" "$post" 'invoke-rc.d pve-ha-lrm force-reload || true'
need "the pve-ha-crm status check" "$post" \
  'if invoke-rc.d --quiet pve-ha-crm status >/dev/null 2>&1; then'
need "the pve-ha-crm force-reload" "$post" 'invoke-rc.d pve-ha-crm force-reload || true'
absent "systemctl survived in postinst" "$post" 'systemctl'
absent "deb-systemd-invoke survived in postinst" "$post" 'deb-systemd-invoke'
absent "a /run/systemd/system guard survived in postinst" "$post" '/run/systemd/system'
if ! grep -qF -e 'systemctl --quiet is-active pve-ha-lrm.service' \
     "$fixtures/pve-ha-manager/debian/pve-ha-manager.postinst"; then
  err "fixture postinst pre-image does not even carry the systemctl is-active block"
fi
if grep -qF -e 'invoke-rc.d' "$fixtures/pve-ha-manager/debian/pve-ha-manager.postinst"; then
  err "fixture postinst pre-image already carries invoke-rc.d"
fi

# --- 0001: debian/rules has an EMPTY override_dh_installsystemd and three ------
#     dh_installinit --name lines (init scripts, not .service units)
if ! grep -qxF 'override_dh_installsystemd:' "$rules"; then
  err "patched debian/rules lacks the override_dh_installsystemd target"
else
  n="$(grep -nxF 'override_dh_installsystemd:' "$rules" | head -1 | cut -d: -f1)"
  if [ -n "$(sed -n "$((n + 1))p" "$rules")" ] || \
     [ "$(sed -n "$((n + 2))p" "$rules")" != "override_dh_installinit:" ]; then
    err "override_dh_installsystemd is not an EMPTY target (next line not blank, \
next target not override_dh_installinit)"
  fi
fi
grep -qxF "$(printf '\tdh_installinit -ppve-ha-manager --name watchdog-mux --no-restart-after-upgrade --no-stop-on-upgrade')" "$rules" || \
  err "patched debian/rules lacks the exact dh_installinit --name watchdog-mux line"
grep -qxF "$(printf '\tdh_installinit -ppve-ha-manager --name pve-ha-lrm')" "$rules" || \
  err "patched debian/rules lacks the exact dh_installinit --name pve-ha-lrm line"
grep -qxF "$(printf '\tdh_installinit -ppve-ha-manager --name pve-ha-crm')" "$rules" || \
  err "patched debian/rules lacks the exact dh_installinit --name pve-ha-crm line"
cnt="$(grep -c 'dh_installinit -ppve-ha-manager --name' "$rules" || true)"
if [ "$cnt" != "3" ]; then
  err "patched debian/rules carries $cnt (not 3) dh_installinit --name lines"
fi
absent "a dh_installsystemd recipe survived" "$rules" 'dh_installsystemd -p'
absent "a .service argument survived" "$rules" '.service'
absent "the dh_systemd_enable comment survived" "$rules" 'dh_systemd_enable'

# the init SCRIPTS come from the three --name lines + the shipped init.d files,
# not from units: every installed init name must match a shipped init.d script
names="$(sed -n 's/.*--name \([^ ]*\).*/\1/p' "$rules" | sort | paste -sd' ' -)"
if [ "$names" != "pve-ha-crm pve-ha-lrm watchdog-mux" ]; then
  err "patched debian/rules installs init names: $names"
fi
for svc in pve-ha-crm pve-ha-lrm watchdog-mux; do
  if [ ! -f "init.d/$svc" ]; then
    err "shipped init.d/$svc missing: the --name $svc init script has no source"
  fi
done

# --- 0002: pve-storage control carries the bootstrap <!nocheck>, bare gone ------
need "the zfsutils-linux <!nocheck> annotation" "$sctl" 'zfsutils-linux <!nocheck>,'
absent "the original zfsutils-linux, line survived" "$sctl" 'zfsutils-linux,'
if ! grep -qF -e 'zfsutils-linux,' "$fixtures/pve-storage/debian/control"; then
  err "fixture control pre-image does not even carry the bare zfsutils-linux, line"
fi

# --- fixture discipline ---------------------------------------------------------
# (1) applying either patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$ha" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi
rc=0
out="$(apply_patch "$st" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p2 a second time should fail, but it succeeded"
fi

# (2) context drift must make --fuzz=0 application FAIL
prep_ha "$root/mut-ctl"
sed 's/(>= 3\.0-17)/(>= 3.1-17)/' "$fixtures/pve-ha-manager/debian/control" \
  > "$root/mut-ctl/debian/control"
rc=0
out="$(apply_patch "$root/mut-ctl" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated control fixture (--fuzz=0 should refuse)"
fi
prep_ha "$root/mut-post"
sed 's/systemctl --quiet/sistemctl --quiet/' "$fixtures/pve-ha-manager/debian/pve-ha-manager.postinst" \
  > "$root/mut-post/debian/pve-ha-manager.postinst"
rc=0
out="$(apply_patch "$root/mut-post" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated postinst fixture (--fuzz=0 should refuse)"
fi
prep_storage "$root/mut-sctl"
sed 's/(>= 5\.0-32)/(>= 5.1-32)/' "$fixtures/pve-storage/debian/control" \
  > "$root/mut-sctl/debian/control"
rc=0
out="$(apply_patch "$root/mut-sctl" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated control fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixtures and pins the sysvinit + bootstrap fix (no systemd, Depends line, no systemctl lintian override, invoke-rc.d-only postinst with no systemctl/deb-systemd-invoke/run guard, EMPTY override_dh_installsystemd, three exact dh_installinit --name lines with no .service argument, zfsutils-linux <!nocheck> annotation)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -------
# (a) a copy of 0001 restoring the systemctl/deb-systemd-invoke postinst block
#     (+ lines only, counts unchanged) -> zero-fuzz apply still succeeds, so the
#     invoke-rc.d-only pins themselves must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
for old, new in [
    ('+if [ "$1" = "triggered" ]; then\n',
     '+if [ "$1" = "triggered" ] && [ -d "/run/systemd/system" ]; then\n'),
    ('+    if invoke-rc.d --quiet pve-ha-lrm status >/dev/null 2>&1; then\n',
     '+    if systemctl --quiet is-active pve-ha-lrm.service; then\n'),
    ('+      invoke-rc.d pve-ha-lrm force-reload || true\n',
     '+      deb-systemd-invoke reload-or-try-restart pve-ha-lrm.service || true\n'),
    ('+    if invoke-rc.d --quiet pve-ha-crm status >/dev/null 2>&1; then\n',
     '+    if systemctl --quiet is-active pve-ha-crm.service; then\n'),
    ('+      invoke-rc.d pve-ha-crm force-reload || true\n',
     '+      deb-systemd-invoke reload-or-try-restart pve-ha-crm.service || true\n'),
]:
    assert src.count(old) == 1, "postinst + line not found once in 0001: %r" % old
    src = src.replace(old, new)
open(sys.argv[2], 'w').write(src)
PY
prep_ha "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (0001 restoring the systemctl postinst block) should still apply, but it failed (exit $rc)"
elif grep -qF -e 'invoke-rc.d' "$root/tA/debian/pve-ha-manager.postinst"; then
  err "tamper A: invoke-rc.d-only pins are vacuous (invoke-rc.d survived its removal)"
else
  echo "OK: tamper A (0001 restoring the systemctl/deb-systemd-invoke postinst block) applies but the invoke-rc.d-only pins fail"
fi

# (b) a copy of 0001 dropping the --name pve-ha-crm dh_installinit line (hunk
#     new count bumped) -> zero-fuzz apply still succeeds, so the three
#     dh_installinit --name pins must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p1" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+\tdh_installinit -ppve-ha-manager --name pve-ha-crm\n'
assert src.count(old) == 1, "--name pve-ha-crm dh_installinit line not found in 0001"
out = src.replace(old, '')
assert out.count('@@ -31,10 +31,10 @@') == 1, "0001 rules hunk header not found"
out = out.replace('@@ -31,10 +31,10 @@', '@@ -31,10 +31,9 @@')
open(sys.argv[2], 'w').write(out)
PY
prep_ha "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (0001 without the --name pve-ha-crm line) should still apply, but it failed (exit $rc)"
elif grep -qxF "$(printf '\tdh_installinit -ppve-ha-manager --name pve-ha-crm')" "$root/tB/debian/rules" || \
     [ "$(grep -c 'dh_installinit -ppve-ha-manager --name' "$root/tB/debian/rules" || true)" != "2" ]; then
  err "tamper B: the three --name pins are vacuous (the dropped pve-ha-crm line still pinned)"
else
  echo "OK: tamper B (0001 without the --name pve-ha-crm dh_installinit line) applies but the three --name pins fail"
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
echo "OK: pve-ha-manager sysvinit + pve-storage bootstrap-zfs packaging patch guard (tests/test-pve-ha-manager-storage-packaging-patches.sh)"
