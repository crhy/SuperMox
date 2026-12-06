#!/usr/bin/env bash
# Offline guard for the pve-manager sysvservice-callers + debian-sysvinit patch
# pair: patches/pve-manager/0001-sysvservice-callers.patch +
# patches/pve-manager/0002-debian-sysvinit.patch.
#
# The fixtures (tests/fixtures/pve-manager-sysv-patches/pve-manager/) are the
# verbatim pre-images the CURRENT pair applies to with --fuzz=0, reconstructed
# ONLY from the patches' own context/'-' lines (never by reading upstream/):
# bin/pveupdate, PVE/API2/ACME.pm, PVE/API2/Certificates.pm and
# PVE/API2/Services.pm (the four caller sites carrying the systemctl
# run_command lines, the Services.pm parser/action-table/oneshot block),
# configs/Makefile (the proxmox-ve-default.link install line), debian/control
# (the Depends block carrying the systemd, line), debian/postinst (the
# update_ceph_conf + systemd-tmpfiles + deb-systemd-invoke + UNITS-loop +
# dh_start blocks), debian/rules (ending at override_dh_fixperms),
# debian/tmpfiles (the 2-line file 0002 deletes) and services/Makefile (the
# SERVICEDIR install block). Each hunk region is padded with blank lines up to
# the hunk's own old-start line so every hunk matches at its suggested position
# (bin-patch otherwise back-searches to the LAST match, and the two identical
# Certificates.pm hunks need one block each in fixture order). The basename
# 0002-debian-sysvinit.patch is shared with the pve-cluster/pve-container/
# pve-firewall/pve-ha-manager/qemu-server copies, so this guard pins by FULL
# PATH + md5, never by basename. Both patches apply to the SAME scratch tree
# (0001 touches bin/ + PVE/, 0002 touches configs/ + debian/ + services/), so
# nothing but the two patches and the fixtures is needed - no upstream
# checkout, no perl execution (text pins only), no network, ZERO systemd (the
# systemd strings pinned are debian target names and the dropped lines).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-manager/0001-sysvservice-callers.patch"
p2="patches/pve-manager/0002-debian-sysvinit.patch"
md5_1="8e37cd4dbac0062eea84c4390feef26f"
md5_2="73bea64d9e33b7fa16c218382cd45cb3"
fixtures="tests/fixtures/pve-manager-sysv-patches/pve-manager"
root="build/test-pve-manager-sysv"
tree="$root/tree"

pvu="$tree/bin/pveupdate"
acme="$tree/PVE/API2/ACME.pm"
certs="$tree/PVE/API2/Certificates.pm"
svc="$tree/PVE/API2/Services.pm"
cfgm="$tree/configs/Makefile"
ctl="$tree/debian/control"
post="$tree/debian/postinst"
crond="$tree/debian/pve-manager.cron.d"
rules="$tree/debian/rules"
svcm="$tree/services/Makefile"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p2" ] || { echo "FAIL: patch missing: $p2"; exit 1; }
for f in "$fixtures/bin/pveupdate" "$fixtures/PVE/API2/ACME.pm" \
         "$fixtures/PVE/API2/Certificates.pm" "$fixtures/PVE/API2/Services.pm" \
         "$fixtures/configs/Makefile" "$fixtures/debian/control" \
         "$fixtures/debian/postinst" "$fixtures/debian/rules" \
         "$fixtures/debian/tmpfiles" "$fixtures/services/Makefile"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped pair must be byte-identical (full path + md5, never basename:
# 0002-debian-sysvinit.patch is shared with the pve-cluster/pve-container/
# pve-firewall/pve-ha-manager/qemu-server copies, so basename pinning is wrong)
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
  mkdir -p "$t/bin" "$t/PVE/API2" "$t/configs" "$t/debian" "$t/services"
  cp "$fixtures/bin/pveupdate" "$t/bin/pveupdate"
  cp "$fixtures/PVE/API2/ACME.pm" "$t/PVE/API2/ACME.pm"
  cp "$fixtures/PVE/API2/Certificates.pm" "$t/PVE/API2/Certificates.pm"
  cp "$fixtures/PVE/API2/Services.pm" "$t/PVE/API2/Services.pm"
  cp "$fixtures/configs/Makefile" "$t/configs/Makefile"
  cp "$fixtures/debian/control" "$t/debian/control"
  cp "$fixtures/debian/postinst" "$t/debian/postinst"
  cp "$fixtures/debian/rules" "$t/debian/rules"
  cp "$fixtures/debian/tmpfiles" "$t/debian/tmpfiles"
  cp "$fixtures/services/Makefile" "$t/services/Makefile"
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

# --- 0001: every systemctl reload-or-restart pveproxy call is converted -------
if grep -rqF -- "['systemctl', 'reload-or-restart', 'pveproxy']" "$tree"; then
  err "patched tree still carries a ['systemctl', 'reload-or-restart', 'pveproxy'] call"
fi
n="$(grep -rhoF -- "PVE::SysvService::reload_or_restart('pveproxy')" "$tree" | wc -l)"
if [ "$n" -ne 6 ]; then
  err "patched tree carries $n PVE::SysvService::reload_or_restart('pveproxy') calls, expected 6"
fi
n="$(grep -rhoF -- 'use PVE::SysvService;' "$tree" | wc -l)"
if [ "$n" -ne 4 ]; then
  err "patched tree carries $n 'use PVE::SysvService;' imports, expected 4"
fi
n="$(grep -cF -- "PVE::SysvService::reload_or_restart('pveproxy')" "$pvu")"
if [ "$n" -ne 1 ]; then
  err "patched bin/pveupdate carries $n reload_or_restart('pveproxy') calls, expected 1"
fi
n="$(grep -cF -- "PVE::SysvService::reload_or_restart('pveproxy')" "$acme")"
if [ "$n" -ne 3 ]; then
  err "patched ACME.pm carries $n reload_or_restart('pveproxy') calls, expected 3"
fi
n="$(grep -cF -- "PVE::SysvService::reload_or_restart('pveproxy')" "$certs")"
if [ "$n" -ne 2 ]; then
  err "patched Certificates.pm carries $n reload_or_restart('pveproxy') calls, expected 2"
fi
absent "the pveupdate systemctl call survived" "$pvu" \
  "['systemctl', 'reload-or-restart', 'pveproxy']"
absent "an ACME.pm systemctl call survived" "$acme" \
  "['systemctl', 'reload-or-restart', 'pveproxy']"
absent "a Certificates.pm systemctl call survived" "$certs" \
  "['systemctl', 'reload-or-restart', 'pveproxy']"
# the fixtures prove the replaced lines were there
for f in bin/pveupdate PVE/API2/ACME.pm PVE/API2/Certificates.pm; do
  if ! grep -qF -- "['systemctl', 'reload-or-restart', 'pveproxy']" "$fixtures/$f"; then
    err "fixture $f does not even carry the original systemctl reload-or-restart call"
  fi
done

# --- 0001: Services.pm parser/action-table/oneshot conversion -------------------
need "the SysvService::show replacement" "$svc" 'return PVE::SysvService::show($service);'
absent "the systemctl show parser survived" "$svc" "['systemctl', 'show', \$service]"
absent "the outfunc parser survived" "$svc" 'outfunc => $parser'
n="$(grep -cF -- '=> \&PVE::SysvService::' "$svc")"
if [ "$n" -ne 5 ]; then
  err "patched Services.pm carries $n %action table entries, expected 5"
fi
for k in "'start'                 => \\&PVE::SysvService::start," \
         "'stop'                  => \\&PVE::SysvService::stop," \
         "'restart'               => \\&PVE::SysvService::restart," \
         "'reload'                => \\&PVE::SysvService::reload_or_restart," \
         "'try-reload-or-restart' => \\&PVE::SysvService::try_reload_or_restart,"; do
  need "the $k action-table wiring" "$svc" "$k"
done
absent "the systemctl \$cmd run_command survived" "$svc" \
  "['systemctl', \$cmd, \$service]"
need "the UnitFileState not-found guard" "$svc" \
  "if ((\$ss->{UnitFileState} // '') eq 'not-found') {"
absent "the LoadState guard survived" "$svc" "\$ss->{LoadState}"
absent "the oneshot Result branch survived" "$svc" 'oneshot'
absent "the \$ss->{Type} read survived" "$svc" '$ss->{Type}'
absent "the \$ss->{Result} read survived" "$svc" '$ss->{Result}'
need "the SubState state line" "$svc" "\$res->{state} = \$ss->{SubState} || 'unknown';"
if ! grep -qF -- "\$ss->{Type} eq 'oneshot' && \$ss->{Result}" \
     "$fixtures/PVE/API2/Services.pm"; then
  err "fixture Services.pm does not even carry the original oneshot Result branch"
fi

# --- 0002: control drops the systemd Depends line, keeps the neighbours --------
if grep -qE -- '^[[:space:]]*systemd,[[:space:]]*$' "$ctl"; then
  err "patched debian/control still carries the systemd, Depends line"
fi
need "the sqv, Depends line" "$ctl" 'sqv,'
need "the vncterm Depends line" "$ctl" 'vncterm (>= 1.9.2~),'
if ! grep -qE -- '^[[:space:]]*systemd,[[:space:]]*$' "$fixtures/debian/control"; then
  err "fixture debian/control does not even carry the systemd, Depends line"
fi

# --- 0002: postinst becomes invoke-rc.d-only ------------------------------------
for svc_name in pvedaemon pvestatd pveproxy spiceproxy pvescheduler; do
  need "the invoke-rc.d restart line for $svc_name" "$post" \
    "invoke-rc.d --quiet $svc_name restart || true"
done
need "the rc2.d svc loop header" "$post" \
  'for svc in pvedaemon pveproxy spiceproxy pvestatd pvebanner pvescheduler; do'
need "the rc2.d S?? probe" "$post" 'if ls /etc/rc2.d/S??${svc} >/dev/null 2>&1; then'
need "the invoke-rc.d restart on upgrade" "$post" 'invoke-rc.d --quiet "$svc" restart || true'
need "the invoke-rc.d start on install" "$post" 'invoke-rc.d "$svc" start || true'
need "the update_ceph_conf helper call" "$post" \
  '/usr/share/pve-manager/helpers/pve-init-ceph-crash || true'
for bad in 'deb-systemd-invoke' 'deb-systemd-helper' 'systemctl' 'systemd-tmpfiles' \
  "UNIT='ceph-crash.service'" 'UNITS=' 'NO_RESTART_UNITS=' 'dh_action='; do
  absent "the $bad remnant survived" "$post" "$bad"
done
for bad in 'deb-systemd-invoke' 'deb-systemd-helper' 'systemctl' 'systemd-tmpfiles' \
  "UNIT='ceph-crash.service'" 'UNITS='; do
  if ! grep -qF -- "$bad" "$fixtures/debian/postinst"; then
    err "fixture postinst does not even carry the original $bad block"
  fi
done

# --- 0002: debian/pve-manager.cron.d is the timer replacement -------------------
if [ ! -f "$crond" ]; then
  err "patched tree lacks debian/pve-manager.cron.d"
else
  if [ "$(wc -l < "$crond")" -ne 3 ]; then
    err "debian/pve-manager.cron.d has $(wc -l < "$crond") lines, expected 3"
  fi
  need "the exact pveupdate cron schedule" "$crond" \
    '0 1 * * * root sleep $(shuf -i 0-18000 -n 1); /usr/bin/pveupdate'
fi

# --- 0002: debian rules, EMPTY installsystemd + exactly eight installinit -------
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
name='	dh_installinit -ppve-manager --name='
n="$(grep -cF -- "$name" "$rules")"
if [ "$n" -ne 8 ]; then
  err "patched debian/rules carries $n dh_installinit lines, expected 8"
fi
plain="$(grep -F -- "$name" "$rules" | grep -vF -- '--no-start' | wc -l)"
nostart="$(grep -F -- "$name" "$rules" | grep -F -- '--no-start' | wc -l)"
if [ "$plain" -ne 5 ] || [ "$nostart" -ne 3 ]; then
  err "patched debian/rules carries $plain plain + $nostart --no-start \
dh_installinit lines, expected 5 + 3"
fi
for svc_name in pvedaemon pveproxy spiceproxy pvestatd pvescheduler; do
  need "the plain dh_installinit $svc_name line" "$rules" "${name}${svc_name}"
done
for svc_name in pvebanner pvenetcommit pve-guests; do
  need "the --no-start dh_installinit $svc_name line" "$rules" \
    "${name}${svc_name} --no-start"
done
absent "a .service argument survived" "$rules" '.service'
need "the surviving fixperms override" "$rules" 'override_dh_fixperms:'
need "the surviving fixperms recipe" "$rules" 'dh_fixperms -Xvar/log/pveproxy'
if grep -qF -- 'dh_installinit' "$fixtures/debian/rules"; then
  err "fixture debian/rules already carries dh_installinit (the block is an addition)"
fi

# --- 0002: tmpfiles, the network link line and the SERVICEDIR block are GONE ----
if [ -e "$tree/debian/tmpfiles" ]; then
  err "patched tree still carries debian/tmpfiles"
fi
if [ "$(wc -l < "$fixtures/debian/tmpfiles")" -ne 2 ] || \
   ! grep -qF -- 'd     /run/pve 0750 root www-data  -   -' "$fixtures/debian/tmpfiles"; then
  err "fixture debian/tmpfiles is not the 2-line file 0002 deletes"
fi
absent "the proxmox-ve-default.link install survived" "$cfgm" 'proxmox-ve-default.link'
absent "a systemd network install dir survived" "$cfgm" 'usr/lib/systemd/network'
need "the udev rules install" "$cfgm" \
  'virtual-function-pinning.rules $(DESTDIR)/usr/lib/udev/rules.d/70-virtual-function-pinning.rules'
if ! grep -qF -- 'proxmox-ve-default.link' "$fixtures/configs/Makefile"; then
  err "fixture configs/Makefile does not even carry the proxmox-ve-default.link line"
fi
absent "a SERVICEDIR install survived" "$svcm" '$(SERVICEDIR)'
absent "a ceph drop-in install survived" "$svcm" 'ceph-after-pve-cluster.conf'
need "the examples doc install" "$svcm" \
  'install -d $(DESTDIR)/usr/share/doc/$(PACKAGE)/examples/'
if ! grep -qF -- '$(SERVICEDIR)' "$fixtures/services/Makefile"; then
  err "fixture services/Makefile does not even carry the SERVICEDIR install block"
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
prep_tree "$root/mut-pvu"
sed "s/'systemctl'/'xystemctl'/" "$fixtures/bin/pveupdate" > "$root/mut-pvu/bin/pveupdate"
rc=0
out="$(apply_patch "$root/mut-pvu" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated pveupdate systemctl line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-svc"
sed "s/'systemctl', 'show'/'xystemctl', 'show'/" "$fixtures/PVE/API2/Services.pm" \
  > "$root/mut-svc/PVE/API2/Services.pm"
rc=0
out="$(apply_patch "$root/mut-svc" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated Services.pm systemctl line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-acme"
sed "s/'reload-or-restart', 'pveproxy'/'reload-or-restart', 'pveproxz'/" \
  "$fixtures/PVE/API2/ACME.pm" > "$root/mut-acme/PVE/API2/ACME.pm"
rc=0
out="$(apply_patch "$root/mut-acme" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated ACME.pm systemctl line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-ctl"
sed 's/systemd,/xystemd,/' "$fixtures/debian/control" > "$root/mut-ctl/debian/control"
rc=0
out="$(apply_patch "$root/mut-ctl" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated control systemd, line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-post"
sed 's/deb-systemd-invoke/debb-systemd-invoke/' "$fixtures/debian/postinst" \
  > "$root/mut-post/debian/postinst"
rc=0
out="$(apply_patch "$root/mut-post" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated postinst deb-systemd-invoke line (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-cfg"
sed 's/proxmox-ve-default.link/proxmox-ve-defaultXlink/' "$fixtures/configs/Makefile" \
  > "$root/mut-cfg/configs/Makefile"
rc=0
out="$(apply_patch "$root/mut-cfg" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated configs/Makefile link line (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixture and pins the sysvservice callers + debian-sysvinit conversion (six reload_or_restart('pveproxy') calls, no pveproxy systemctl call, SysvService::show + five-key %action table + UnitFileState guard with the oneshot Result branch gone, no systemd, Depends line, five invoke-rc.d restart lines + the rc2.d S?? loop with no deb-systemd-invoke/helper/systemctl/tmpfiles, the exact pveupdate cron schedule, the EMPTY override_dh_installsystemd + eight dh_installinit lines, tmpfiles + the network link line + the SERVICEDIR block gone)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -------
# (a) a copy of 0001 whose pveupdate hunk 'adds' the very line it deletes
#     (the + line rewritten identical to the - line, counts unchanged, a
#     no-op conversion) -> zero-fuzz apply still succeeds, so the tree keeps
#     the pveupdate systemctl run_command line and the no-systemctl pin must
#     FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
ctx = '         print "Restarting pveproxy after renewing certificate\\n";\n'
old = ctx + ("-"
             "        PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']);\n"
             "+        PVE::SysvService::reload_or_restart('pveproxy');\n")
assert src.count(old) == 1, 'pveupdate systemctl/SysvService pair not found in 0001'
new = src.replace(old, ctx
                  + "-        PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']);\n"
                  + "+        PVE::Tools::run_command(['systemctl', 'reload-or-restart', 'pveproxy']);\n")
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A ($p1 with the pveupdate conversion dropped) should still apply, but it failed (exit $rc)"
elif grep -qF -- "['systemctl', 'reload-or-restart', 'pveproxy']" "$root/tA/bin/pveupdate"; then
  echo "OK: tamper A (0001 without the pveupdate conversion) applies but the no-systemctl pin fails"
else
  err "tamper A: no-systemctl pin is vacuous (the dropped systemctl line did not reappear)"
fi

# (b) a copy of 0002 whose postinst invoke hunk 'adds' the five
#     deb-systemd-invoke lines it deletes (+ lines rewritten identical to the -
#     lines, counts unchanged) -> zero-fuzz apply still succeeds, so the tree
#     keeps the deb-systemd-invoke block and the invoke-rc.d-only pins must
#     FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p2" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
h = '@@ -148,11 +135,11 @@\n'
assert src.count(h) == 1, 'postinst invoke-rc.d hunk header not found in 0002'
i = src.index(h)
j = src.index('\n', i) + 1
k = src.find('\n@@ ', j)
end = len(src) if k == -1 else k + 1
lines = src[j:end].splitlines(keepends=True)
out = []
nd = ni = 0
for ln in lines:
    if ln.startswith('-    deb-systemd-invoke'):
        nd += 1
        out.append(ln)
    elif ln.startswith('+    invoke-rc.d'):
        svc = ln.split()[3]
        out.append('+    deb-systemd-invoke reload-or-try-restart '
                   '%s.service || true\n' % svc)
        ni += 1
    else:
        out.append(ln)
assert nd == 5 and ni == 5, (nd, ni)
new = src[:i] + h + ''.join(out) + src[end:]
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B ($p2 restoring the deb-systemd-invoke block) should still apply, but it failed (exit $rc)"
elif ! grep -qF -- 'invoke-rc.d --quiet pvedaemon restart || true' "$root/tB/debian/postinst" && \
     grep -qF -- 'deb-systemd-invoke reload-or-try-restart pvedaemon.service || true' "$root/tB/debian/postinst"; then
  echo "OK: tamper B (0002 restoring the deb-systemd-invoke block) applies but the invoke-rc.d-only pins fail"
else
  err "tamper B: invoke-rc.d-only pins are vacuous (the deb-systemd-invoke block did not reappear)"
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
echo "OK: pve-manager sysvservice-callers + debian-sysvinit patch guard (tests/test-pve-manager-sysv-patches.sh)"
