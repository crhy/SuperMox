#!/usr/bin/env bash
# Offline guard for the pve-container debian-sysvinit + sysv lxc-start patch
# pair: patches/pve-container/0001-debian-sysvinit.patch +
# patches/pve-container/0002-sysv-start.patch.
#
# The fixtures (tests/fixtures/pve-container-sysv-patches/pve-container/) are
# the verbatim pre-images the CURRENT pair applies to with --fuzz=0,
# reconstructed ONLY from the patches' own context/'-' lines (never by reading
# upstream/): pve-container's debian/rules (the @@ -13,7 override_dh_installsystemd
# region carrying the dh_installsystemd recipe line), src/Makefile (the
# @@ -42,7 install prerequisite list carrying the two .service names plus the
# @@ -50,10 SERVICEDIR block) and src/PVE/LXC.pm (the @@ -3217,9 base_unit/
# systemctl-start block). The basename 0001-debian-sysvinit.patch is shared with
# the pve-cluster/pve-firewall/pve-ha-manager/qemu-server copies, so this guard
# pins by FULL PATH + md5, never by basename. Each patch applies to the same
# scratch tree (0001 touches debian/rules + src/Makefile; 0002 touches
# src/PVE/LXC.pm), so nothing but the two patches and the fixtures is needed -
# no upstream checkout, no perl/container execution (text pins only), no
# network, ZERO systemd (the systemd strings pinned are debian target names and
# one upstream comment).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-container/0001-debian-sysvinit.patch"
p2="patches/pve-container/0002-sysv-start.patch"
md5_1="ef0815f5d48ef54dc20337b0301881ca"
md5_2="c90feb1516eef994e0d5f99018eb39a9"
fixtures="tests/fixtures/pve-container-sysv-patches/pve-container"
root="build/test-pve-container-sysv"
pc="$root/pc"

rules="$pc/debian/rules"
makefile="$pc/src/Makefile"
lxc="$pc/src/PVE/LXC.pm"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p2" ] || { echo "FAIL: patch missing: $p2"; exit 1; }
for f in "$fixtures/debian/rules" "$fixtures/src/Makefile" "$fixtures/src/PVE/LXC.pm"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped pair must be byte-identical (full path + md5, never basename:
# 0001-debian-sysvinit.patch is shared with pve-cluster/pve-firewall/
# pve-ha-manager/qemu-server copies, so pinning by basename would be wrong)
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

# fresh scratch tree: the three fixture files at the paths the patches carry
prep() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian" "$t/src/PVE"
  cp "$fixtures/debian/rules" "$t/debian/rules"
  cp "$fixtures/src/Makefile" "$t/src/Makefile"
  cp "$fixtures/src/PVE/LXC.pm" "$t/src/PVE/LXC.pm"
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
prep "$pc"
rc=0
out="$(apply_patch "$pc" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
rc=0
out="$(apply_patch "$pc" "$repo_root/$p2")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p2 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- 0001: debian/rules drops the dh_installsystemd recipe, keeps the override --
need "the override_dh_installsystemd target header" "$rules" 'override_dh_installsystemd:'
need "the override_dh_install target header" "$rules" 'override_dh_install:'
need "the dh_apparmor profile install survived" "$rules" \
  'dh_apparmor -p pve-container --profile-name=pve-container-mounthotplug'
absent "the dh_installsystemd -ppve-container recipe survived" "$rules" \
  'dh_installsystemd -ppve-container'
absent "the system-pve\x2dcontainer.slice recipe arg survived" "$rules" \
  'system-pve\x2dcontainer.slice'
if ! grep -qF -e 'dh_installsystemd -ppve-container' "$fixtures/debian/rules"; then
  err "fixture debian/rules pre-image does not even carry the dh_installsystemd recipe line"
fi
# override_dh_installsystemd is now an EMPTY target (recipe dropped): the next
# line is blank and the target after that is override_dh_install:
if grep -qxF 'override_dh_installsystemd:' "$rules"; then
  n="$(grep -nxF 'override_dh_installsystemd:' "$rules" | head -1 | cut -d: -f1)"
  if [ -n "$(sed -n "$((n + 1))p" "$rules")" ] || \
     [ "$(sed -n "$((n + 2))p" "$rules")" != "override_dh_install:" ]; then
    err "patched override_dh_installsystemd is not an EMPTY target (next line not blank, next target not override_dh_install)"
  fi
else
  err "patched debian/rules lacks the override_dh_installsystemd target"
fi

# --- 0001: src/Makefile prerequisites carry no .service names and no SERVICEDIR --
absent "the .service install prerequisite survived" "$makefile" '.service'
absent "the pve-container@.service name survived" "$makefile" 'pve-container@.service'
absent "the pve-container-debug@.service name survived" "$makefile" 'pve-container-debug@.service'
absent "any \$(SERVICEDIR) install line survived" "$makefile" '$(SERVICEDIR)'
need "the pve-userns.seccomp prerequisite tail" "$makefile" 'pve-userns.seccomp \'
need "the lxcnetaddbr install survived" "$makefile" 'install -m 0755 lxcnetaddbr $(LXC_SCRIPT_DIR)'
need "the pve-container-stop-wrapper install survived" "$makefile" \
  'install -m 0755 pve-container-stop-wrapper $(LXC_SCRIPT_DIR)'
need "the LXC_HOOK_DIR install survived" "$makefile" 'install -d $(LXC_HOOK_DIR)'
need "the lxc-pve-prestart-hook install survived" "$makefile" \
  'install -m 0755 lxc-pve-prestart-hook $(LXC_HOOK_DIR)'
need "the lxc-pve-autodev-hook install survived" "$makefile" \
  'install -m 0755 lxc-pve-autodev-hook $(LXC_HOOK_DIR)'
if ! grep -qF -e '.service' "$fixtures/src/Makefile"; then
  err "fixture src/Makefile pre-image does not even carry the .service prerequisites"
fi
if ! grep -qF -e '$(SERVICEDIR)' "$fixtures/src/Makefile"; then
  err "fixture src/Makefile pre-image does not even carry the \$(SERVICEDIR) install block"
fi

# --- 0002: LXC.pm starts the container with lxc-start, the systemctl call is GONE -
need "the /bin/sh -c wrapper" "$lxc" "['/bin/sh', '-c',"
need "the plain detached lxc-start" "$lxc" '/usr/bin/lxc-start -d -n $vmid 2>> $ctlog'
need "the DEBUG lxc-start (-l DEBUG -o \$ctlog 2>> \$ctlog)" "$lxc" \
  '/usr/bin/lxc-start -d -n $vmid -l DEBUG -o $ctlog 2>> $ctlog'
need "the ctlog assignment" "$lxc" 'my $ctlog = "/run/pve/ct-$vmid.stderr";'
absent "the systemctl start call survived" "$lxc" "['systemctl', 'start'"
absent "the base_unit assignment survived" "$lxc" 'base_unit'
if ! grep -qF -e "['systemctl', 'start'" "$fixtures/src/PVE/LXC.pm"; then
  err "fixture LXC.pm pre-image does not even carry the systemctl start call"
fi
if ! grep -qF -e 'base_unit' "$fixtures/src/PVE/LXC.pm"; then
  err "fixture LXC.pm pre-image does not even carry the base_unit assignment"
fi
if grep -qF -e 'lxc-start' "$fixtures/src/PVE/LXC.pm"; then
  err "fixture LXC.pm pre-image already carries lxc-start"
fi
if grep -qF -e '$ctlog' "$fixtures/src/PVE/LXC.pm"; then
  err "fixture LXC.pm pre-image already carries the ctlog line"
fi

# --- fixture discipline ---------------------------------------------------------
# (1) applying either patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$pc" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi
rc=0
out="$(apply_patch "$pc" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p2 a second time should fail, but it succeeded"
fi

# (2) context drift must make --fuzz=0 application FAIL
prep "$root/mut-rules"
sed 's/system-pve.x2dcontainer.slice/system-pve-yycontainer.slice/' \
  "$fixtures/debian/rules" > "$root/mut-rules/debian/rules"
rc=0
out="$(apply_patch "$root/mut-rules" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated rules fixture (--fuzz=0 should refuse)"
fi
prep "$root/mut-make"
sed 's/\$(SERVICEDIR)/$(SERVICEDIRX)/' "$fixtures/src/Makefile" \
  > "$root/mut-make/src/Makefile"
rc=0
out="$(apply_patch "$root/mut-make" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated Makefile fixture (--fuzz=0 should refuse)"
fi
prep "$root/mut-lxc"
sed "s/\['systemctl', 'start'/['systemctlx', 'start'/" "$fixtures/src/PVE/LXC.pm" \
  > "$root/mut-lxc/src/PVE/LXC.pm"
rc=0
out="$(apply_patch "$root/mut-lxc" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated LXC.pm fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixtures and pins the sysvinit + lxc-start fix (no dh_installsystemd recipe, empty override_dh_installsystemd, no .service prerequisites, no \$(SERVICEDIR) installs with lxcnetaddbr/stop-wrapper/hook installs surviving, lxc-start detached start with \$ctlog and no systemctl/base_unit)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -------
# (a) a copy of 0001 that removes the dh_installsystemd recipe line and then
#     re-adds an identical one (so the recipe line survives) -> zero-fuzz apply
#     still succeeds, so the no-recipe pin itself must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
lines = open(sys.argv[1]).read().splitlines(keepends=True)
out = []
hits = 0
for ln in lines:
    out.append(ln)
    if ln.startswith('-') and 'dh_installsystemd -ppve-container' in ln:
        out.append('+' + ln[1:])   # re-add the identical recipe line
        hits += 1
assert hits == 1, "dh_installsystemd -ppve-container removal line not found once in 0001"
src = ''.join(out)
assert src.count('@@ -13,7 +13,6 @@') == 1, "0001 rules hunk header not found"
src = src.replace('@@ -13,7 +13,6 @@', '@@ -13,7 +13,7 @@')
open(sys.argv[2], 'w').write(src)
PY
prep "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (0001 re-adding the dh_installsystemd recipe line) should still apply, but it failed (exit $rc)"
elif ! grep -qF -e 'dh_installsystemd -ppve-container' "$root/tA/debian/rules"; then
  err "tamper A: the no-recipe pin is vacuous (the re-added recipe line was not pinned)"
else
  echo "OK: tamper A (0001 re-adding the dh_installsystemd recipe line) applies but the no-recipe pin fails"
fi

# (b) a copy of 0002 that drops the SuperMox lxc-start block and instead re-adds
#     the original systemctl/base_unit block -> zero-fuzz apply still succeeds,
#     so the lxc-start pins themselves must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p2" "$tamB" <<'PY'
import sys
lines = open(sys.argv[1]).read().splitlines(keepends=True)
s = e = None
for k, ln in enumerate(lines):
    if ln.startswith('+    # SuperMox'):
        s = k
    if ln.startswith('+') and 'lxc-start -d -n $vmid 2>> $ctlog")];' in ln:
        e = k
assert s is not None and e is not None and e >= s, "SuperMox + block not found in 0002"
del lines[s:e + 1]
out = []
hits = 0
for ln in lines:
    out.append(ln)
    if ln.startswith("-    my $cmd = ['systemctl', 'start'"):
        out.append("+    my $base_unit = $is_debug ? 'pve-container-debug' : 'pve-container';\n")
        out.append("+\n")
        out.append("+    my $cmd = ['systemctl', 'start', \"$base_unit\\@$vmid\"];\n")
        hits += 1
assert hits == 1, "systemctl start removal line not found once in 0002"
src = ''.join(out)
assert src.count('@@ -3217,9 +3217,16 @@') == 1, "0002 LXC.pm hunk header not found"
src = src.replace('@@ -3217,9 +3217,16 @@', '@@ -3217,9 +3217,10 @@')
open(sys.argv[2], 'w').write(src)
PY
prep "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (0002 restoring the systemctl/base_unit block) should still apply, but it failed (exit $rc)"
elif grep -qF -e "['/bin/sh', '-c'," "$root/tB/src/PVE/LXC.pm" || \
     grep -qF -e 'lxc-start' "$root/tB/src/PVE/LXC.pm"; then
  err "tamper B: the lxc-start pins are vacuous (a lxc-start line survived its removal)"
else
  echo "OK: tamper B (0002 restoring the systemctl/base_unit block) applies but the lxc-start pins fail"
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
echo "OK: pve-container debian-sysvinit + sysv lxc-start patch guard (tests/test-pve-container-sysv-patches.sh)"
