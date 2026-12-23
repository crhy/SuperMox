#!/usr/bin/env bash
# f455: full-contract guard for the tmpfiles.d shim shipped by the
# supermox-tmpfiles package. The shim /usr/bin/systemd-tmpfiles is the
# systemd-free replacement for systemd-standalone-tmpfiles; its types d f L z r
# run under --create --root, but the types D v q Q F Z R, the --remove
# semantics, the --boot age-skipping, the /run > /etc > /usr/lib precedence,
# the usage-to-rc-2 contract, and the package wiring (debian/rules
# mkdir/cp/chmod + dh_installinit --name against config/init-scripts.txt,
# debian/control Provides/Conflicts) are pinned by ZERO offline test today:
# tests/test-supermox-tmpfiles.sh only exercises d f L z r with --create
# --root, tests/test-init-supermox-tmpfiles.sh STUBS the binary and pins the
# init script, tests/test-systemd-source-allowlist.sh only names the path, and
# tests/test-vm-test-install.sh is VM-only. This test md5-pins the shim,
# debian/rules and debian/control (re-checked after every tamper), pins the
# usage line and the control's Provides/Conflicts/Architecture/Build-Depends/
# Rules-Requires-Root/Standards-Version lines and the Description type list
# VERBATIM, and runs the UNTOUCHED shim offline over planted tmpfiles.d
# fixture dirs (gitignored build/, /tmp unused): each missing type (D v q Q
# F Z R) gets a fixture asserting the observable effect the shim implements,
# same-basename fixtures in usr/lib, etc and run prove the later dir wins,
# --remove with an r-typed conf deletes exactly the listed paths, --boot with
# an age-bearing conf skips the aged entry while plain --create makes it, and
# a usage-path invocation prints the usage line to stderr and exits 2. The
# wiring pin extracts the rules mkdir/cp/chmod lines VERBATIM and runs them
# with bash -e in a scratch copy of the package tree (the staged binary then
# exists with mode 0755), and the dh_installinit --name set equals the
# supermox-tmpfiles service of config/init-scripts.txt (diff -u empty). Two
# tamper self-tests on scratch COPIES (targets untouched, md5s re-checked
# after each), each measured FAIL: (a) a shim copy with D dropped from the
# d|D|v|q|Q case (:130) makes the D fixture's effect vanish so the D pin
# fails; (b) a control copy without the Provides: systemd-tmpfiles line fails
# the Provides pin. The shim, debian/rules, debian/control and
# config/init-scripts.txt are NEVER edited; tests/test-supermox-tmpfiles.sh
# and tests/test-init-supermox-tmpfiles.sh run once as untouched rc=0
# neighbours (rule 14, no whole tests/test-*.sh loop). ZERO systemd text in
# shim+rules+control: the systemd-tmpfiles NAME is the allowed replacement.
set -euo pipefail

cd "$(dirname "$0")/.."

pkg="packaging/supermox-tmpfiles"
shim="$pkg/usr/bin/systemd-tmpfiles"
rules="$pkg/debian/rules"
control="$pkg/debian/control"
init_scripts="config/init-scripts.txt"
root="build/test-tmpfiles-shim-full-contract"

md_shim="a66a8745f75602240d43d58a7208e771"
md_rules="a534be237b7cbe6d76c74611d8482a6f"
md_control="9e9d0af3a56bcf3e4cdd6805b6373d7e"

usage_line="usage: systemd-tmpfiles [--create|--remove|--boot] [--root DIR] [FILE...]"

fail=0

check_md5() {
  if ! printf '%s\n' \
    "$md_shim  $shim" \
    "$md_rules  $rules" \
    "$md_control  $control" \
    | md5sum --quiet -c -; then
    echo "FAIL: a pinned md5 changed: the shim, debian/rules or debian/control must never be edited by this test"
    fail=1
  fi
}

check() { # $1 = description, rest = predicate command
  local desc="$1"
  shift
  if ! "$@"; then
    echo "FAIL: $desc"
    fail=1
  fi
}

pin_line() { # $1 = file, $2 = VERBATIM line
  grep -qxF -- "$2" "$1"
}

mode_of() {
  stat -c '%a' "$1" 2>/dev/null || echo none
}

# ===========================================================================
# 1: md5-pin the three targets; re-checked after every tamper.
# ===========================================================================
check_md5

# ===========================================================================
# 2: VERBATIM pins: the shim's usage line, and the control lines the
#    supermox-tmpfiles package contract rests on (Provides/Conflicts/
#    Architecture/Build-Depends/Rules-Requires-Root/Standards-Version) plus
#    the Description's type list and flag promise.
# ===========================================================================
check "shim does not carry its pinned usage printf VERBATIM" \
  pin_line "$shim" "  printf 'usage: systemd-tmpfiles [--create|--remove|--boot] [--root DIR] [FILE...]\n' >&2"

for line in \
  "Provides: systemd-tmpfiles" \
  "Conflicts: systemd-standalone-tmpfiles" \
  "Architecture: all" \
  "Build-Depends: debhelper-compat (= 13)" \
  "Rules-Requires-Root: no" \
  "Standards-Version: 4.6.2" \
  "  tmpfiles.d line types needed by the PVE stack (d D v q Q f F L z Z r R)" \
  '  for --create, --remove and --boot. It satisfies the "systemd-tmpfiles"'
do
  check "$control lost the VERBATIM line: $line" pin_line "$control" "$line"
done

# ===========================================================================
# 3: behaviour of the UNTOUCHED shim offline (gitignored build/, /tmp
#    unused). Each type the existing coverage misses gets a fixture asserting
#    the observable effect the shim's branch body implements.
# ===========================================================================
rm -rf "$root"
mkdir -p "$root"

# 3a: --create --root: D v q Q F Z R (d as the known control type).
croot="$root/create/root"
mkdir -p "$croot/etc/tmpfiles.d"
cat > "$croot/etc/tmpfiles.d/types.conf" <<'EOF'
d /dir/d1 0750 - - -
D /dir/d2 0750 - - -
v /dir/d3 - - - -
q /qdeep/a/b - - - -
Q /Qdeep/a/b - - - -
F /file/f2 0644 - - -
z /zbase/z1 0600 - - -
Z /zbase/zdir 0700 - - -
R /Rpath - - - -
EOF
mkdir -p "$croot/zbase/zdir"
: > "$croot/zbase/z1"
: > "$croot/zbase/zdir/inner"
chmod 644 "$croot/zbase/z1" "$croot/zbase/zdir/inner"
chmod 755 "$croot/zbase/zdir"
sh "$shim" --root "$croot" --create

check "d did not create /dir/d1" test -d "$croot/dir/d1"
check "D did not create /dir/d2" test -d "$croot/dir/d2"
check "/dir/d2 mode is $(mode_of "$croot/dir/d2"), expected 750" \
  test "$(mode_of "$croot/dir/d2")" = "750"
check "v did not create /dir/d3" test -d "$croot/dir/d3"
check "q did not create the nested /qdeep/a/b" test -d "$croot/qdeep/a/b"
check "Q did not create the nested /Qdeep/a/b" test -d "$croot/Qdeep/a/b"
check "F did not create the file /file/f2" test -f "$croot/file/f2"
check "/file/f2 mode is $(mode_of "$croot/file/f2"), expected 644" \
  test "$(mode_of "$croot/file/f2")" = "644"
check "z did not set /zbase/z1 to 0600 (mode $(mode_of "$croot/zbase/z1"))" \
  test "$(mode_of "$croot/zbase/z1")" = "600"
check "Z did not set /zbase/zdir to 0700 (mode $(mode_of "$croot/zbase/zdir"))" \
  test "$(mode_of "$croot/zbase/zdir")" = "700"
check "Z did not descend: /zbase/zdir/inner mode $(mode_of "$croot/zbase/zdir/inner"), expected 700" \
  test "$(mode_of "$croot/zbase/zdir/inner")" = "700"
check "R did create /Rpath under --create (its branch is a no-op)" test ! -e "$croot/Rpath"
check_md5

# 3b: precedence: same-basename fixtures in usr/lib, etc and run; the later
# dir wins (/run overrides /etc overrides /usr/lib, shim comments :38-39 and
# :88-89) -- only the run copy is processed.
proot="$root/prec/root"
mkdir -p "$proot/usr/lib/tmpfiles.d" "$proot/etc/tmpfiles.d" "$proot/run/tmpfiles.d"
printf 'd /dup/usrlib - - - -\n' > "$proot/usr/lib/tmpfiles.d/dup.conf"
printf 'd /dup/etcd - - - -\n' > "$proot/etc/tmpfiles.d/dup.conf"
printf 'd /dup/run - - - -\n' > "$proot/run/tmpfiles.d/dup.conf"
sh "$shim" --root "$proot" --create
check "precedence: /dup/run NOT processed although run/tmpfiles.d/dup.conf is last" \
  test -d "$proot/dup/run"
check "precedence: /dup/usrlib processed despite the run/tmpfiles.d dup.conf" \
  test ! -e "$proot/dup/usrlib"
check "precedence: /dup/etcd processed despite the run/tmpfiles.d dup.conf" \
  test ! -e "$proot/dup/etcd"
check_md5

# 3c: --remove with an r-typed conf deletes exactly the listed paths (r
# branch :180-190); unlisted files and the rmdir-if-empty d semantics stay.
rroot="$root/remove/root"
mkdir -p "$rroot/etc/tmpfiles.d" "$rroot/rm"
cat > "$rroot/etc/tmpfiles.d/rm.conf" <<'EOF'
r /rm/gone - - - -
d /rm/empty - - - -
EOF
: > "$rroot/rm/gone"
: > "$rroot/rm/keep"
mkdir -p "$rroot/rm/empty"
sh "$shim" --root "$rroot" --remove
check "--remove did not delete the listed /rm/gone" test ! -e "$rroot/rm/gone"
check "--remove deleted the unlisted /rm/keep" test -f "$rroot/rm/keep"
check "--remove did not rmdir the empty /rm/empty" test ! -d "$rroot/rm/empty"
check_md5

# 3d: --boot skips entries that carry an age (:122-124); plain --create is
# the measured control that makes the aged entry.
broot="$root/boot/root"
mkdir -p "$broot/etc/tmpfiles.d"
cat > "$broot/etc/tmpfiles.d/boot.conf" <<'EOF'
d /b/fresh - - - -
d /b/aged - - - 10d
EOF
sh "$shim" --root "$broot" --boot --create
check "--boot --create did not create the ageless /b/fresh" test -d "$broot/b/fresh"
check "--boot --create created the aged /b/aged" test ! -d "$broot/b/aged"
b2root="$root/boot-plain/root"
mkdir -p "$b2root/etc/tmpfiles.d"
cp "$broot/etc/tmpfiles.d/boot.conf" "$b2root/etc/tmpfiles.d/boot.conf"
sh "$shim" --root "$b2root" --create
check "plain --create did not create /b/fresh (control)" test -d "$b2root/b/fresh"
check "plain --create did not create the SAME aged entry /b/aged (control)" \
  test -d "$b2root/b/aged"
check_md5

# 3e: usage: no action and --root without an argument print the usage line to
# stderr and exit 2 (:7, :21, :33-36).
uroot="$root/usage/root"
mkdir -p "$uroot"
rc=0
usage_err="$(sh "$shim" --root "$uroot" 2>&1 1>/dev/null)" || rc=$?
check "no-action invocation exited $rc, expected 2" test "$rc" -eq 2
check "no-action invocation printed '$usage_err' to stderr, expected the usage line" \
  test "$usage_err" = "$usage_line"
rc=0
usage_err="$(sh "$shim" --root 2>&1 1>/dev/null)" || rc=$?
check "--root without an argument exited $rc, expected 2" test "$rc" -eq 2
check "--root without an argument printed '$usage_err', expected the usage line" \
  test "$usage_err" = "$usage_line"
check_md5

# ===========================================================================
# 4: wiring pin + run: the rules mkdir/cp/chmod lines VERBATIM, run with
# bash -e in a scratch copy of the package tree -> the staged binary exists
# with mode 0755; the dh_installinit --name set equals the supermox-tmpfiles
# service of config/init-scripts.txt; ZERO systemd text in shim+rules+control
# (no systemctl, no dh_installsystemd; the systemd-tmpfiles NAME is the
# allowed replacement, as is the systemd-standalone-tmpfiles name it
# replaces).
# ===========================================================================
check "$rules lost the VERBATIM mkdir line" \
  pin_line "$rules" "	mkdir -p debian/supermox-tmpfiles/usr/bin"
check "$rules lost the VERBATIM cp line" \
  pin_line "$rules" "	cp -a usr/bin/systemd-tmpfiles debian/supermox-tmpfiles/usr/bin/systemd-tmpfiles"
check "$rules lost the VERBATIM chmod line" \
  pin_line "$rules" "	chmod 0755 debian/supermox-tmpfiles/usr/bin/systemd-tmpfiles"
check "$rules lost the VERBATIM dh_installinit line" \
  pin_line "$rules" "	dh_installinit --name=supermox-tmpfiles"

wcopy="$root/wiring/pkg"
mkdir -p "$root/wiring"
cp -a "$pkg" "$wcopy"
{
  grep -xF "	mkdir -p debian/supermox-tmpfiles/usr/bin" "$rules"
  grep -xF "	cp -a usr/bin/systemd-tmpfiles debian/supermox-tmpfiles/usr/bin/systemd-tmpfiles" "$rules"
  grep -xF "	chmod 0755 debian/supermox-tmpfiles/usr/bin/systemd-tmpfiles" "$rules"
} > "$root/wiring/install.sh"
n_install="$(wc -l < "$root/wiring/install.sh")"
if [ "$n_install" -ne 3 ]; then
  echo "FAIL: $rules must hold EXACTLY the three install lines mkdir/cp/chmod, found $n_install"
  fail=1
fi
abs_root="$PWD/$root"
if ! (cd "$wcopy" && bash -e "$abs_root/wiring/install.sh"); then
  echo "FAIL: the debian/rules install lines did not stage the binary (bash -e)"
  fail=1
fi
staged="$wcopy/debian/supermox-tmpfiles/usr/bin/systemd-tmpfiles"
check "the staged binary is missing (rules cp/chmod lines did not stage it)" test -f "$staged"
if [ -f "$staged" ]; then
  check "the staged binary has mode $(mode_of "$staged"), expected 755" \
    test "$(mode_of "$staged")" = "755"
  check "the staged binary md5 $(md5sum "$staged" | cut -d' ' -f1) differs from the pinned shim md5" \
    test "$(md5sum "$staged" | cut -d' ' -f1)" = "$md_shim"
fi

rules_names() { # $1 = rules file
  grep -oE 'dh_installinit --name=[a-z0-9-]+' "$1" | cut -d= -f2 | LC_ALL=C sort -u || true
}
init_svcs() {
  awk '!/^[[:space:]]*#/ && NF >= 3 && $2 == "supermox-tmpfiles" { print $3 }' "$init_scripts" |
    LC_ALL=C sort -u
}
n_names="$(rules_names "$rules" | wc -l)"
if [ "$n_names" -ne 1 ]; then
  echo "FAIL: $rules must carry EXACTLY ONE dh_installinit --name entry, found $n_names"
  fail=1
fi
if ! set_diff_out="$(diff -u <(rules_names "$rules") <(init_svcs))"; then
  echo "FAIL: the dh_installinit --name set of $rules drifted from the supermox-tmpfiles service of $init_scripts:"
  printf '%s\n' "$set_diff_out"
  fail=1
fi

no_systemd_text() { # $1 = file: ZERO systemd beyond the allowed replacement names
  local stripped
  stripped="$(sed -e 's/systemd-standalone-tmpfiles/SMXTMP/g' -e 's/systemd-tmpfiles/SMXTMP/g' "$1")"
  ! printf '%s\n' "$stripped" | grep -qE 'systemctl|dh_installsystemd|sd_notify|journalctl|libsystemd'
}
for target in "$shim" "$rules" "$control"; do
  check "$target carries forbidden systemd text (systemctl/dh_installsystemd/sd_notify/...)" \
    no_systemd_text "$target"
done
check_md5

# ===========================================================================
# 5: tamper self-tests on scratch COPIES (targets untouched, md5s re-checked
# after each), each measured FAIL: proving the pins above are not vacuous.
# ===========================================================================

# 5a: a shim COPY with D dropped from the d|D|v|q|Q case (:130) -> the D
# fixture's observable effect vanishes -> the D pin FAILS.
sed 's/d|D|v|q|Q)/d|v|q|Q)/' "$shim" > "$root/shim-without-D"
if ! grep -q 'd|v|q|Q)' "$root/shim-without-D" || grep -q 'd|D|v|q|Q)' "$root/shim-without-D"; then
  echo "FAIL: tamper (a) did not apply: D is still in the d|D|v|q|Q case of the copy"
  fail=1
fi
droot="$root/tamperD/root"
mkdir -p "$droot/etc/tmpfiles.d"
printf 'D /dir/d2 0750 - - -\n' > "$droot/etc/tmpfiles.d/onlyD.conf"
sh "$root/shim-without-D" --root "$droot" --create 2>/dev/null
if [ -d "$droot/dir/d2" ]; then
  echo "FAIL: tamper (a) not caught: the D pin passed with D dropped from the d|D|v|q|Q case"
  fail=1
fi
check_md5

# 5b: a control COPY without the Provides: systemd-tmpfiles line -> the
# Provides pin FAILS.
grep -v '^Provides: systemd-tmpfiles$' "$control" > "$root/control-without-provides"
if grep -qxF 'Provides: systemd-tmpfiles' "$root/control-without-provides"; then
  echo "FAIL: tamper (b) not caught: the Provides pin passed with the Provides line removed"
  fail=1
fi
check_md5

# ===========================================================================
# 6: neighbours, untouched, once (rc=0 expected); no whole tests/test-*.sh loop.
# ===========================================================================
for neighbour in tests/test-supermox-tmpfiles.sh tests/test-init-supermox-tmpfiles.sh; do
  neighbour_out="$(bash "$neighbour" 2>&1)" && neighbour_rc=0 || neighbour_rc=$?
  if [ "$neighbour_rc" -ne 0 ]; then
    echo "FAIL: neighbour $neighbour exited $neighbour_rc"
    printf '%s\n' "$neighbour_out"
    fail=1
  fi
done
check_md5

rm -rf "$root"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: supermox-tmpfiles shim full contract passes (md5-pinned shim/rules/control, VERBATIM usage line and control lines, D v q Q F Z R effects measured on the untouched shim, /run>/etc>/usr/lib precedence, --remove deletes exactly the listed paths, --boot skips aged entries where --create makes them, usage exits 2, rules mkdir/cp/chmod staged a 0755 binary, one --name entry equals config/init-scripts.txt, ZERO forbidden systemd text, both tamper self-tests failed as measured)"
