#!/usr/bin/env bash
# Offline structural guard for the whole isc-dhcp fork patch set:
# patches/isc-dhcp/0001-supermox.patch (drop the systemd-resolved dhclient hooks:
# the debian/isc-dhcp-client.install lines and the debian/resolved +
# debian/resolved-enter files themselves, plus an EMPTY override_dh_installsystemd
# so debhelper never installs or enables a unit) and
# patches/isc-dhcp/0002-gcc15-c23-compat.patch (CFLAGS+=-std=gnu17 immediately
# before CFLAGS+=-Wall so GCC 15's -std=c23 does not break isc-dhcp 4.4.3's
# DHCPv6-over-PPP callbacks in server/dhcpv6.c).
#
# tests/test-apt-pins.sh pins the apt pins that keep the fork,
# tests/test-fetch-upstream.sh pins the isc-dhcp tarball (its .dsc sha256 line) -
# the fork's OWN patches were pinned by nothing. The fixtures
# (tests/fixtures/isc-dhcp-fork-patch/debian/*) are the verbatim pre-images the
# CURRENT patches apply to with --fuzz=0, reconstructed from the patches' own
# context/'-' lines: debian/changelog (hunk @@ -1,3), debian/isc-dhcp-client.install
# (its 2 leading lines + hunk @@ -3,7), debian/resolved (all 138 deleted lines),
# debian/resolved-enter (all 12 deleted lines) and debian/rules (0002's @@ -10,6
# region followed by 0001's trailing @@ -117,3 region). Both patches apply to a
# scratch COPY of the fixtures with patch -p1 --fuzz=0 - no upstream checkout, no
# network, no apt/dpkg invocation, ZERO systemd invocation.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/isc-dhcp/0001-supermox.patch"
p2="patches/isc-dhcp/0002-gcc15-c23-compat.patch"
p1_md5="fcb46f56de522509287a95bb5cd71430"
p2_md5="5ea3b4472f16c55584be160d979a548b"
fixtures="tests/fixtures/isc-dhcp-fork-patch"
root="build/test-isc-dhcp-fork-patch"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$p1" "$p2"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: fork patch missing: $f"
    exit 1
  fi
done
if [ ! -f "$fixtures/debian/rules" ] || [ ! -f "$fixtures/debian/resolved" ]; then
  echo "FAIL: fixture missing: $fixtures/debian"
  exit 1
fi

# the real patch files must be byte-identical to the shipped fork patches
check_md5() {
  if ! md5sum "$p1" | grep -q "$p1_md5"; then
    echo "FAIL: $p1 md5 changed (expected $p1_md5)"
    md5sum "$p1"
    exit 1
  fi
  if ! md5sum "$p2" | grep -q "$p2_md5"; then
    echo "FAIL: $p2 md5 changed (expected $p2_md5)"
    md5sum "$p2"
    exit 1
  fi
}
check_md5

prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t"
  cp -a "$fixtures/debian" "$t/debian"
}

# apply the fork set in series order, zero fuzz: drifting fixture context fails
apply_set() {
  local t="$1" first="$2" second="$3"
  ( cd "$t" && patch -p1 --batch --no-backup-if-mismatch --fuzz=0 < "$repo_root/$first" ) &&
  ( cd "$t" && patch -p1 --batch --no-backup-if-mismatch --fuzz=0 < "$repo_root/$second" )
}

line_of() {
  local pat="$1" file="$2"
  grep -nE -- "$pat" "$file" 2>/dev/null | head -1 | cut -d: -f1 || true
}

rm -rf "$root"
tree="$root/tree"
prep_tree "$tree"
rc=0
out="$(apply_set "$tree" "$p1" "$p2")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: the fork patch set does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

install="$tree/debian/isc-dhcp-client.install"
rules="$tree/debian/rules"
chlog="$tree/debian/changelog"

# --- debian/isc-dhcp-client.install keeps its surviving lines ------------------
grep -qxF 'dhclient usr/sbin' "$install" ||
  err "patched client.install lost 'dhclient usr/sbin'"
grep -qxF 'debian/dhclient.conf etc/dhcp' "$install" ||
  err "patched client.install lost 'debian/dhclient.conf etc/dhcp'"
grep -qxF 'debian/debug etc/dhcp' "$install" ||
  err "patched client.install lost 'debian/debug etc/dhcp'"
grep -qxF 'debian/apparmor/usr.sbin.dhclient etc/apparmor.d' "$install" ||
  err "patched client.install lost 'debian/apparmor/usr.sbin.dhclient etc/apparmor.d'"

# --- and has NEITHER resolved hook line (ZERO systemd in dhclient's hooks) -----
if grep -qE 'debian/resolved' "$install"; then
  err "patched client.install still installs a systemd-resolved dhclient hook"
fi

# --- the resolved hook files are deleted by the patch ---------------------------
[ ! -e "$tree/debian/resolved" ] ||
  err "patch did not delete debian/resolved"
[ ! -e "$tree/debian/resolved-enter" ] ||
  err "patch did not delete debian/resolved-enter"

# --- debian/rules: empty override_dh_installsystemd -----------------------------
grep -qxF 'override_dh_installsystemd:' "$rules" ||
  err "patched rules lacks the override_dh_installsystemd target"
if awk '/^override_dh_installsystemd:/{f=1;next} f&&/^[ \t]/{print "recipe";exit} f&&NF{exit}' \
     "$rules" | grep -q x; then
  err "override_dh_installsystemd is not empty (it carries a recipe line)"
fi

# --- debian/rules: CFLAGS+=-std=gnu17 on its own line BEFORE CFLAGS+=-Wall -----
g17="$(line_of '^CFLAGS\+=-std=gnu17$' "$rules")"
wall="$(line_of '^CFLAGS\+=-Wall$' "$rules")"
if [ -z "$g17" ] || [ -z "$wall" ]; then
  err "patched rules lacks CFLAGS+=-std=gnu17 or CFLAGS+=-Wall"
elif [ "$g17" -ge "$wall" ]; then
  err "CFLAGS+=-std=gnu17 (line $g17) must sit BEFORE CFLAGS+=-Wall (line $wall)"
fi

# --- the 0002 comment names -std=c23, 4.4.3 and the DHCPv6-over-PPP code -------
grep -qF -- '-std=c23' "$rules" || err "the 0002 comment must mention -std=c23"
grep -qF '4.4.3' "$rules" || err "the 0002 comment must mention 4.4.3"
grep -qF 'server/dhcpv6.c' "$rules" || err "the 0002 comment must name server/dhcpv6.c"
grep -qF '0013-DHCPv6-over-PPP-support-626514.patch' "$rules" ||
  err "the 0002 comment must name debian/patches/0013-DHCPv6-over-PPP-support-626514.patch"

# --- the fork changelog: versions, explanations, cross-references --------------
grep -qF '4.4.3-P1-8+supermox1' "$chlog" ||
  err "changelog lacks the 4.4.3-P1-8+supermox1 version string"
grep -qF '4.4.3-P1-8+supermox2' "$chlog" ||
  err "changelog lacks the 4.4.3-P1-8+supermox2 version string"
grep -qF 'override_dh_installsystemd' "$chlog" ||
  err "the +supermox1 entry must mention override_dh_installsystemd"
grep -qF 'debian/resolved' "$chlog" && grep -qF 'debian/resolved-enter' "$chlog" ||
  err "the +supermox1 entry must mention the debian/resolved hooks"
if ! grep -A4 '4.4.3-P1-8+supermox2' "$chlog" | grep -qF '0002-gcc15-c23-compat'; then
  err "the +supermox2 entry must name patch 0002-gcc15-c23-compat"
fi

# --- tamper self-tests on scratch COPIES (the real patches stay untouched) -----

# (a) re-add one removed debian/resolved hook line to a scratch copy of the
#     fixture install pre-image (above the hunk region, so the set still
#     applies at offset +1): the "no systemd hooks installed" pin must FAIL.
tA="$root/tA"
prep_tree "$tA"
sed -i '1i debian/resolved etc/dhcp/dhclient-exit-hooks.d/' \
  "$tA/debian/isc-dhcp-client.install"
rc=0
out="$(apply_set "$tA" "$p1" "$p2")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (hook line re-added to the fixture) should still apply, but it failed (exit $rc)"
  printf '%s\n' "$out"
elif ! grep -qE 'debian/resolved ' "$tA/debian/isc-dhcp-client.install"; then
  err "tamper A: the no-systemd-hooks pin is vacuous (the re-added hook line did not survive the apply)"
fi

# (b) delete the CFLAGS+=-std=gnu17 added line (and fix the hunk count) from a
#     scratch copy of 0002: zero-fuzz application must FAIL or the pin must FAIL.
mkdir -p "$root"
python3 - "$p2" "$root/tamper-b.patch" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+CFLAGS+=-std=gnu17\n'
assert src.count(old) == 1, "cannot locate the CFLAGS+=-std=gnu17 added line"
src = src.replace(old, '')
hdr = '@@ -10,6 +10,14 @@'
assert src.count(hdr) == 1, "cannot locate the 0002 hunk header"
src = src.replace(hdr, '@@ -10,6 +10,13 @@')
open(sys.argv[2], 'w').write(src)
PY
tB="$root/tB"
prep_tree "$tB"
rc=0
out="$(apply_set "$tB" "$p1" "build/test-isc-dhcp-fork-patch/tamper-b.patch")" || rc=$?
if [ "$rc" -ne 0 ]; then
  : # the tampered patch refuses to apply with --fuzz=0: pin tripped the gate
else
  b17="$(line_of '^CFLAGS\+=-std=gnu17$' "$tB/debian/rules")"
  if [ -n "$b17" ]; then
    err "tamper B: the -std=gnu17 pin is vacuous (CFLAGS+=-std=gnu17 survived the tampered 0002)"
  fi
  if ! grep -qxF 'CFLAGS+=-Wall' "$tB/debian/rules"; then
    err "tamper B: scratch tree lost CFLAGS+=-Wall (the tamper corrupted the wrong line)"
  fi
fi

# the real fork patches must be untouched by every tamper
check_md5

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: 0001+0002 apply to the pinned fixture with --fuzz=0; hooks gone, files deleted, empty override_dh_installsystemd, CFLAGS+=-std=gnu17 before CFLAGS+=-Wall, changelog mentions it all; both tampers fail loudly (tests/test-isc-dhcp-fork-patch.sh)"
