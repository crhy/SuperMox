#!/usr/bin/env bash
# Offline check for the rrdtool sysvinit + rados-lock patch pair:
# patches/rrdtool/0001-supermox-sysvinit.patch + 0002-fix-rrd-rados-lock.patch.
#
# The fixtures (tests/fixtures/rrdtool-sysvinit-rados/) are the verbatim
# pre-images the CURRENT pair applies to with --fuzz=0, built from the patches'
# own context/'-' lines: the debian/changelog head (the 3 lines the +45-line
# supermox entry block sits above), debian/patches/series (8 lines),
# debian/patches/systemd-service-defaults.patch (the 88 lines the patch
# deletes wholesale), debian/rrdcached.install (6 lines), debian/rrdcached.
# maintscript (1 line), debian/rules (the @@ -33,7 configure region + a blank
# line + the @@ -91,9 override region), debian/tests/control (7 lines),
# debian/tests/rrdcached-test (52 lines, systemctl-driven), debian/rrdtool.
# install (the @@ -70,6 tail) and src/rrd_open.c (the @@ -229,7 region around
# the rrd_rwlock call). Every fixture was diff-verified byte-identical to the
# pinned upstream when written; the test never reads upstream/. The pair is
# applied in a scratch tree, so nothing but the two patches and the fixtures
# is needed - no upstream checkout, no perl/rrdtool execution, no network,
# ZERO systemd.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/rrdtool/0001-supermox-sysvinit.patch"
p2="patches/rrdtool/0002-fix-rrd-rados-lock.patch"
md5_1="19dd98cd3412c66c327ee53af19f6798"
md5_2="f714b499363e0255a7407956c582b9cb"
fixtures="tests/fixtures/rrdtool-sysvinit-rados"
root="build/test-rrdtool-sysvinit-rados-patches"
tree="$root/tree"

cl="$tree/debian/changelog"
ser="$tree/debian/patches/series"
sdp="$tree/debian/patches/systemd-service-defaults.patch"
rci="$tree/debian/rrdcached.install"
msc="$tree/debian/rrdcached.maintscript"
rules="$tree/debian/rules"
ctl="$tree/debian/tests/control"
rct="$tree/debian/tests/rrdcached-test"
rui="$tree/debian/rrdtool.install"
roc="$tree/src/rrd_open.c"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p2" ] || { echo "FAIL: patch missing: $p2"; exit 1; }
for f in "$fixtures/debian/changelog" "$fixtures/debian/patches/series" \
         "$fixtures/debian/patches/systemd-service-defaults.patch" \
         "$fixtures/debian/rrdcached.install" "$fixtures/debian/rrdcached.maintscript" \
         "$fixtures/debian/rules" "$fixtures/debian/tests/control" \
         "$fixtures/debian/tests/rrdcached-test" "$fixtures/debian/rrdtool.install" \
         "$fixtures/src/rrd_open.c"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped pair must be byte-identical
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
  mkdir -p "$t/debian/patches" "$t/debian/tests" "$t/src"
  cp "$fixtures/debian/changelog" "$t/debian/changelog"
  cp "$fixtures/debian/patches/series" "$t/debian/patches/series"
  cp "$fixtures/debian/patches/systemd-service-defaults.patch" \
    "$t/debian/patches/systemd-service-defaults.patch"
  cp "$fixtures/debian/rrdcached.install" "$t/debian/rrdcached.install"
  cp "$fixtures/debian/rrdcached.maintscript" "$t/debian/rrdcached.maintscript"
  cp "$fixtures/debian/rules" "$t/debian/rules"
  cp "$fixtures/debian/tests/control" "$t/debian/tests/control"
  cp "$fixtures/debian/tests/rrdcached-test" "$t/debian/tests/rrdcached-test"
  cp "$fixtures/debian/rrdtool.install" "$t/debian/rrdtool.install"
  cp "$fixtures/src/rrd_open.c" "$t/src/rrd_open.c"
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

# --- 0001: debian/changelog carries the two supermox entries -------------------
need "the 1.9.0-2.1+supermox1 entry" "$cl" 'rrdtool (1.9.0-2.1+supermox1) unstable; urgency=medium'
need "the 1.9.0-2.1+supermox entry" "$cl" 'rrdtool (1.9.0-2.1+supermox) unstable; urgency=medium'
n="$(grep -cF -e '-- SuperMox <noreply@supermox.me>' "$cl")"
if [ "$n" -ne 2 ]; then
  err "patched debian/changelog carries $n SuperMox trailer lines, not exactly 2"
fi
if ! grep -qF -e 'rrdtool (1.9.0-2.1) unstable; urgency=medium' "$fixtures/debian/changelog"; then
  err "fixture pre-image does not even carry the upstream 1.9.0-2.1 head"
fi

# --- 0001: debian/rules configures WITHOUT units and installs the init script ---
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
grep -qxF "$(printf '\t --with-systemdsystemunitdir=no \\')" "$rules" || \
  err "patched debian/rules lacks the exact --with-systemdsystemunitdir=no line"
absent "the old --with-systemdsystemunitdir=/usr/lib/systemd/system line survived" \
  "$rules" '--with-systemdsystemunitdir=/usr/lib/systemd/system'
grep -qxF "$(printf '\tdh_installinit -prrdcached --name=rrdcached')" "$rules" || \
  err "patched debian/rules lacks the exact dh_installinit -prrdcached --name=rrdcached line"
absent "the old dh_installsystemd recipes survived" "$rules" 'dh_installsystemd -prrdcached'
if ! grep -qF -e '--with-systemdsystemunitdir=/usr/lib/systemd/system' \
     -e 'dh_installsystemd -prrdcached' "$fixtures/debian/rules"; then
  err "fixture pre-image does not even carry the old configure line / install-systemd recipes"
fi

# the rrdcached init SCRIPT comes from --name=rrdcached + the shipped init.d
# file, not from a unit: the name the patch installs must match init.d/rrdcached
svc="$(sed -n 's/.*dh_installinit -prrdcached --name=\([^ ]*\).*/\1/p' "$rules" | head -1)"
if [ "$svc" != "rrdcached" ]; then
  err "patched debian/rules installs init name '$svc', not rrdcached"
fi
if [ ! -f init.d/rrdcached ]; then
  err "shipped init.d/rrdcached missing: the --name=rrdcached init script has no source"
fi

# --- 0001: no systemd units anywhere in the rrdcached packaging -----------------
absent "systemd-service-defaults.patch survived in the quilt series" "$ser" \
  'systemd-service-defaults.patch'
need "the surviving series lines" "$ser" 'tcl-9.0-compat'
need "the surviving series lines (2)" "$ser" 'rrdcache_socket_location.patch'
if ! grep -qF -e 'systemd-service-defaults.patch' "$fixtures/debian/patches/series"; then
  err "fixture series does not even carry systemd-service-defaults.patch"
fi
if [ -f "$sdp" ]; then
  err "debian/patches/systemd-service-defaults.patch survived the wholesale deletion"
fi
if ! grep -qF -e 'rrdcached.service.in' "$fixtures/debian/patches/systemd-service-defaults.patch"; then
  err "fixture systemd-service-defaults.patch pre-image is wrong"
fi
absent "a usr/lib/systemd/system line survived in rrdcached.install" "$rci" \
  'usr/lib/systemd/system'
need "the rrdcached man page install" "$rci" 'usr/share/man/man1/rrdcached.1'
n="$(grep -cF -e 'usr/lib/systemd/system' "$fixtures/debian/rrdcached.install")"
if [ "$n" -ne 2 ]; then
  err "fixture rrdcached.install does not even carry the two systemd lines ($n)"
fi
if [ -f "$msc" ]; then
  err "debian/rrdcached.maintscript survived its deletion"
fi
if [ -e "$tree/debian/rrdcached.maintscript" ] || [ -n "$(find "$tree/debian" -name '*.maintscript')" ]; then
  err "a .maintscript file survives under debian/"
fi
if grep -rnxF -e 'rm_conffile /etc/init.d/rrdcached 1.9.0-1~ rrdcached' "$tree/debian" >/dev/null; then
  err "an rm_conffile of /etc/init.d/rrdcached survives as a maintscript entry under debian/"
fi
if ! grep -qF -e 'rm_conffile /etc/init.d/rrdcached 1.9.0-1~ rrdcached' \
     "$fixtures/debian/rrdcached.maintscript"; then
  err "fixture rrdcached.maintscript does not even carry the rm_conffile entry"
fi

# --- 0001: the systemctl-driven rrdcached-test is gone --------------------------
absent "the rrdcached-test stanza survived in tests/control" "$ctl" 'rrdcached-test'
need "the surviving tests/control stanza" "$ctl" \
  'Tests: rrdtool-smoke, perl-bindings, python-bindings, upstream-tests'
if [ -f "$rct" ]; then
  err "debian/tests/rrdcached-test survived its deletion"
fi
if [ ! -f "$fixtures/debian/tests/rrdcached-test" ] || \
   ! grep -qF -e 'Tests: rrdcached-test' "$fixtures/debian/tests/control"; then
  err "fixture pre-images for debian/tests/* are wrong"
fi

# --- 0002: rrdtool.install ships rrdrados.1, rrd_open.c locks with the mask ----
need "usr/share/man/man1/rrdrados.1" "$rui" 'usr/share/man/man1/rrdrados.1'
need "the surviving man install" "$rui" 'usr/share/man/man3/librrd.3'
need "the three-arg rrd_rwlock call" "$roc" \
  'if (rrd_rwlock(rrd_file, rdwr & RRD_READWRITE, rdwr & RRD_LOCK_MASK) != 0) {'
absent "the original two-arg rrd_rwlock call survived" "$roc" \
  'rrd_rwlock(rrd_file, rdwr & RRD_READWRITE) != 0'
if ! grep -qF -e 'rrd_rwlock(rrd_file, rdwr & RRD_READWRITE) != 0' "$fixtures/src/rrd_open.c"; then
  err "fixture pre-image does not even carry the original two-arg rrd_rwlock call"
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
prep_tree "$root/mut-rules"
sed 's/RRDDOCDIR=/RRDDOCXIR=/' "$fixtures/debian/rules" > "$root/mut-rules/debian/rules"
rc=0
out="$(apply_patch "$root/mut-rules" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated debian/rules fixture (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-open"
sed 's/could not lock RRD/could not lock RRDX/' "$fixtures/src/rrd_open.c" \
  > "$root/mut-open/src/rrd_open.c"
rc=0
out="$(apply_patch "$root/mut-open" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated rrd_open.c fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixture and pins the sysvinit conversion + rados-lock fix (two supermox changelog entries, --with-systemdsystemunitdir=no, empty override_dh_installsystemd, exact --name=rrdcached + init.d/rrdcached, no quilt systemd patch, no unit installs, no maintscript rm_conffile, no rrdcached-test, rrdrados.1, three-arg rrd_rwlock, no bare two-arg call)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -----
# (a) a copy of 0001 with '--name=rrdcached' renamed away on the dh_installinit
#     line -> zero-fuzz apply still succeeds, so the exact --name=rrdcached pin
#     must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
sed 's/dh_installinit -prrdcached --name=rrdcached/dh_installinit -prrdcached --name=rrdcachex/' \
  "$p1" > "$tamA"
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (--name renamed) should still apply, but it failed (exit $rc)"
elif grep -qxF "$(printf '\tdh_installinit -prrdcached --name=rrdcached')" "$root/tA/debian/rules"; then
  err "tamper A: rrdcached pin is vacuous (--name=rrdcached still pinned after renaming it away)"
else
  echo "OK: tamper A (0001 without --name=rrdcached) applies but the rrdcached pin fails"
fi

# (b) a copy of 0002 reverting the rrd_rwlock hunk to the bare two-arg call
#     (line counts unchanged) -> zero-fuzz apply still succeeds, so the
#     three-arg pin must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p2" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ('+            if (rrd_rwlock(rrd_file, rdwr & RRD_READWRITE, rdwr & RRD_LOCK_MASK) != 0) {\n')
new = ('+            if (rrd_rwlock(rrd_file, rdwr & RRD_READWRITE) != 0) {\n')
assert src.count(old) == 1, "three-arg rrd_rwlock +line not found in 0002"
open(sys.argv[2], 'w').write(src.replace(old, new))
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (two-arg rrd_rwlock) should still apply, but it failed (exit $rc)"
elif grep -qF -e 'rdwr & RRD_LOCK_MASK) != 0' "$root/tB/src/rrd_open.c"; then
  err "tamper B: three-arg rrd_rwlock pin is vacuous (the mask arg survived its removal)"
else
  echo "OK: tamper B (0002 with the rrd_rwlock fix reverted) applies but the three-arg pin fails"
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
echo "OK: rrdtool sysvinit + rados-lock patch guard (tests/test-rrdtool-sysvinit-rados-patches.sh)"
