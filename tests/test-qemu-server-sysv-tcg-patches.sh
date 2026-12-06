#!/usr/bin/env bash
# Offline check for the qemu-server sysvinit + no-KVM TCG-default patch pair:
# patches/qemu-server/0001-debian-sysvinit.patch + 0003-tcg-default-without-kvm.patch.
#
# The fixtures (tests/fixtures/qemu-server-sysv-tcg-patches/) are the verbatim
# pre-images the CURRENT pair applies to with --fuzz=0, built from the patches'
# own context/'-' lines: debian/rules (the 13-line pre-image ending in the
# '%: dh $@' tail), the three Makefiles 0001 drops service installs from
# (src/qmeventd, src/query-machine-capabilities, src/usr) and the src/PVE/
# QemuServer.pm region around 'my $machine_version = extract_version(...)'
# carrying the original '$kvm //= 1 if is_native_arch($arch);' line. The
# debian/rules and the three Makefiles were diff-verified byte-identical to the
# pinned upstream when written; the QemuServer.pm region content-identical
# (an extracted 17-line region, so patch applies the hunk with a line offset
# but never fuzz; the rebased 0003 header @@ -3160 matches the pinned
# upstream exactly). The pair is applied in a scratch tree, so nothing but the two
# patches and the fixtures is needed - no upstream checkout, no perl execution,
# no network, ZERO systemd.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/qemu-server/0001-debian-sysvinit.patch"
p3="patches/qemu-server/0003-tcg-default-without-kvm.patch"
md5_1="49b8472e6eb8e49f1fd1e76f5189e911"
md5_3="b7f80013d1dfadb720be91d598b228a1"
fixtures="tests/fixtures/qemu-server-sysv-tcg-patches"
root="build/test-qemu-server-sysv-tcg-patches"
tree="$root/tree"

rules="$tree/debian/rules"
qme="$tree/src/qmeventd/Makefile"
qmca="$tree/src/query-machine-capabilities/Makefile"
usrm="$tree/src/usr/Makefile"
pm="$tree/src/PVE/QemuServer.pm"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p3" ] || { echo "FAIL: patch missing: $p3"; exit 1; }
for f in "$fixtures/debian/rules" "$fixtures/src/qmeventd/Makefile" \
         "$fixtures/src/query-machine-capabilities/Makefile" "$fixtures/src/usr/Makefile" \
         "$fixtures/src/PVE/QemuServer.pm"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped pair must be byte-identical
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"
  md5sum "$p1"
  exit 1
fi
if ! md5sum "$p3" | grep -q "$md5_3"; then
  echo "FAIL: patch md5 changed (expected $md5_3)"
  md5sum "$p3"
  exit 1
fi

# fresh scratch tree: the fixture files at the paths the patches carry
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian" "$t/src/qmeventd" "$t/src/query-machine-capabilities" \
    "$t/src/usr" "$t/src/PVE"
  cp "$fixtures/debian/rules" "$t/debian/rules"
  cp "$fixtures/src/qmeventd/Makefile" "$t/src/qmeventd/Makefile"
  cp "$fixtures/src/query-machine-capabilities/Makefile" \
    "$t/src/query-machine-capabilities/Makefile"
  cp "$fixtures/src/usr/Makefile" "$t/src/usr/Makefile"
  cp "$fixtures/src/PVE/QemuServer.pm" "$t/src/PVE/QemuServer.pm"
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
out="$(apply_patch "$tree" "$repo_root/$p3")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p3 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- 0001: debian/rules keeps dh but installs NO unit --------------------------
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
grep -qxF "$(printf '\tdh_installinit -pqemu-server --name=qmeventd')" "$rules" || \
  err "patched debian/rules lacks the exact dh_installinit -pqemu-server --name=qmeventd line"
if grep -qE 'dh-systemd|dh_systemd|\.service' "$rules"; then
  err "patched debian/rules still carries dh-systemd/service remnants"
fi

# the qmeventd init SCRIPT comes from --name=qmeventd + the shipped init.d file,
# not from a unit: the name the patch installs must match init.d/qmeventd
svc="$(sed -n 's/.*--name=\([^ ]*\).*/\1/p' "$rules" | head -1)"
if [ "$svc" != "qmeventd" ]; then
  err "patched debian/rules installs init name '$svc', not qmeventd"
fi
if [ ! -f init.d/qmeventd ]; then
  err "shipped init.d/qmeventd missing: the --name=qmeventd init script has no source"
fi

# --- 0001: the three Makefiles drop service installs, keep the rest ------------
need "qmeventd installs to SBINDIR" "$qme" 'install -m 0755 qmeventd $(DESTDIR)/$(SBINDIR)'
need "qmeventd man page install" "$qme" 'install -m 0644 qmeventd.8 $(DESTDIR)/$(MANDIR)/man8'
absent "qmeventd.service install survived" "$qme" '$(SERVICEDIR)'
need "query-machine-capabilities install" "$qmca" \
  'install -m 0755 query-machine-capabilities $(DESTDIR)$(BINDIR)'
absent "pve-query-machine-capabilities.service install survived" "$qmca" '$(SERVICEDIR)'
need "dbus-vmstate install" "$usrm" 'install -D -m 0755 dbus-vmstate $(LIBEXECDIR)/dbus-vmstate'
need "org.qemu.VMState1.conf install" "$usrm" \
  'install -D -m 0644 org.qemu.VMState1.conf $(DBUSDIR)/system.d/org.qemu.VMState1.conf'
absent "LIBSYSTEMDDIR install survived" "$usrm" '$(LIBSYSTEMDDIR)'
absent "pve-dbus-vmstate@.service install survived" "$usrm" 'pve-dbus-vmstate@.service'

# --- 0003: the TCG default replaces the bare kvm// line ------------------------
need 'the !defined($kvm) guard block' "$pm" 'if (!defined($kvm) && is_native_arch($arch)) {'
need "the defined kvm_version() branch" "$pm" 'if (defined kvm_version()) {'
need '$kvm = 1' "$pm" '$kvm = 1;'
need "the else branch" "$pm" '} else {'
need '$kvm = 0' "$pm" '$kvm = 0;'
need "warn fragment 1" "$pm" "no KVM virtualisation available on node"
need "warn fragment 2" "$pm" "defaulting VM '\$vmid' to TCG software emulation (slow)"
need "warn fragment 3" "$pm" "set 'kvm: 1' in the VM configuration to make this an error"
absent "the original \$kvm //= 1 line survived" "$pm" '$kvm //= 1 if is_native_arch($arch);'
if ! grep -qF -e '$kvm //= 1 if is_native_arch($arch);' "$fixtures/src/PVE/QemuServer.pm"; then
  err "fixture pre-image does not even carry the original \$kvm //= 1 line"
fi

# --- fixture discipline --------------------------------------------------------
# (1) applying either patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi
rc=0
out="$(apply_patch "$tree" "$repo_root/$p3")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p3 a second time should fail, but it succeeded"
fi

# (2) one-character context mutations must make --fuzz=0 application FAIL
prep_tree "$root/mut-rules"
sed 's/dh \$@/dh $A/' "$fixtures/debian/rules" > "$root/mut-rules/debian/rules"
rc=0
out="$(apply_patch "$root/mut-rules" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated debian/rules fixture (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-pm"
sed 's/\$kvm \/\/= 1 if is_native_arch/$Kvm \/\/= 1 if is_native_arch/' \
  "$fixtures/src/PVE/QemuServer.pm" > "$root/mut-pm/src/PVE/QemuServer.pm"
rc=0
out="$(apply_patch "$root/mut-pm" "$repo_root/$p3")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p3 applied over a one-character-mutated QemuServer.pm fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixture and pins the sysvinit + TCG default (empty override_dh_installsystemd, exact --name=qmeventd + init.d/qmeventd, surviving Makefile installs, kvm_version() branch, three warn fragments, \$kvm = 0, no bare kvm// line)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -----
# (a) a copy of 0003 with the else-branch warn + $kvm = 0 removed (hunk line
#     counts fixed to match) -> zero-fuzz apply still succeeds, so the
#     TCG-default pins themselves must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p3" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ('+        } else {\n'
       '+            warn\n'
       '+                "warning: no KVM virtualisation available on node \'$nodename\',"\n'
       '+                . " defaulting VM \'$vmid\' to TCG software emulation (slow);"\n'
       '+                . " set \'kvm: 1\' in the VM configuration to make this an error\\n";\n'
       '+            $kvm = 0;\n')
assert src.count(old) == 1, "else branch (warn + $kvm = 0) not found in 0003"
new = src.replace(old, '')
assert new.count('@@ -3160,7 +3160,23 @@') == 1, "0003 hunk header not found"
new = new.replace('@@ -3160,7 +3160,23 @@', '@@ -3160,7 +3160,17 @@')
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "OK: tamper A ($p3 without the else branch) is refused at --fuzz=0"
elif grep -qF -e '} else {' "$root/tA/src/PVE/QemuServer.pm" && \
     grep -qF -e '$kvm = 0;' "$root/tA/src/PVE/QemuServer.pm" && \
     grep -qF -e 'no KVM virtualisation' "$root/tA/src/PVE/QemuServer.pm"; then
  err "tamper A: TCG-default pins are vacuous (warn + \$kvm = 0 survived their removal)"
else
  echo "OK: tamper A (0003 without the else branch) applies but the TCG-default pins fail"
fi

# (b) a copy of 0001 with '--name=qmeventd' dropped from the dh_installinit line
#     -> the exact --name=qmeventd pin and the init.d name match must FAIL
tamB="$root/tamper-b.patch"
sed 's/--name=qmeventd/--name=qmdel/' "$p1" > "$tamB"
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (--name renamed) should still apply, but it failed (exit $rc)"
elif grep -qxF "$(printf '\tdh_installinit -pqemu-server --name=qmeventd')" "$root/tB/debian/rules"; then
  err "tamper B: qmeventd pin is vacuous (--name=qmeventd still pinned after renaming it away)"
else
  echo "OK: tamper B (0001 without --name=qmeventd) applies but the qmeventd pin fails"
fi

# the real pair must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0001 changed during the tamper tests"
fi
if ! md5sum "$p3" | grep -q "$md5_3"; then
  err "the real 0003 changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: qemu-server sysvinit + TCG-default patch guard (tests/test-qemu-server-sysv-tcg-patches.sh)"
