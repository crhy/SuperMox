#!/usr/bin/env bash
# f454: guard for the shipped supermox-ve package's payload/install completeness.
# The EXACT payload file set under packaging/supermox-ve/{etc,usr} (five files,
# md5-pinned), each payload's cp/chmod/conffiles wiring in debian/rules and
# debian/conffiles, the offline install run of debian/rules' payload lines, and
# the override_dh_installinit --name set against the supermox-ve lines of
# config/init-scripts.txt are pinned by ZERO completeness tests today: the
# per-file greps in tests/test-supermox-ve.sh (:224, :302, :310, :314-315) and
# tests/test-apt-pins.sh (:217-237) loop HARDCODED names only - add an unwired
# payload under etc/, or drop/rename a --name line, and no offline test fails.
# tests/test-supermox-ve.sh:335-346 (no-duplicate --name) and :352-359 (marker
# token exactly once) already exist and are NOT duplicated here.
# This test md5-pins the five payload files plus debian/rules and
# debian/conffiles (re-checked after every tamper); pins on the untouched tree
# that find over {etc,usr} yields EXACTLY those five, that each appears in
# EXACTLY ONE cp -a line of debian/rules, that each of the four etc/ files
# appears in EXACTLY ONE conffiles line AND every staged path is covered by a
# chmod 0644 line, and that conffiles holds EXACTLY FOUR lines (the keyring is
# never a conffile); runs the five payload cp lines, the three chmod lines and
# their three mkdir guards VERBATIM from debian/rules in a scratch copy of the
# package (the f452 scratch precedent, gitignored build/, /tmp unused) and
# asserts the staged tree holds exactly the five payload files with EQUAL md5s
# and mode 0644; and pins the --name set (EXACTLY EIGHT) against the
# supermox-ve service set of config/init-scripts.txt (sort -u both, diff -u
# empty). Two tamper self-tests on scratch COPIES (targets untouched, md5s
# re-checked after each), each measured FAIL: (a) a debian/rules copy with the
# dh_installinit --name=supermox-corosync line removed trips the set diff; (b)
# a scratch payload tree with a planted sixth etc/ payload (no rules cp, no
# chmod, no conffiles entry) trips the completeness pin.
# packaging/supermox-ve/debian/{rules,conffiles}, the payload tree and
# config/init-scripts.txt are NEVER edited; tests/test-supermox-ve.sh and
# tests/test-apt-pins.sh run once as untouched rc=0 neighbours (rule 14, no
# whole tests/test-*.sh loop). ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."

pkg_root="packaging/supermox-ve"
rules="$pkg_root/debian/rules"
conffiles="$pkg_root/debian/conffiles"
init_scripts="config/init-scripts.txt"
root="build/test-supermox-ve-payload-completeness"

md_no_systemd="67e76a5b548b055fb8cd94b8705ac9b1"
md_origins="fa03c1b0910c8dd0e6d8e2f14876317a"
md_sources="004b0f530b4e87bc00d081f207b7930d"
md_dpkg_cfg="eba8a6f2fe60f3db3299160167e363af"
md_keyring="194f68fb4f2e9b5c824445952a2c4a57"
md_rules="ee9d6aed7c456d62e6e3c881d79bfe6d"
md_conffiles="ef2592e3c46c5153193b8b4314444790"

# The EXACT payload file set, paths relative to the package source root.
payload_files="etc/apt/preferences.d/supermox-no-systemd
etc/apt/preferences.d/supermox-origins
etc/apt/sources.list.d/supermox.sources
etc/dpkg/dpkg.cfg.d/supermox-no-systemd-units
usr/share/keyrings/supermox-archive-keyring.gpg"

payload_md5() { # the md5 pinned for one payload path
  case "$1" in
    etc/apt/preferences.d/supermox-no-systemd) printf '%s' "$md_no_systemd" ;;
    etc/apt/preferences.d/supermox-origins) printf '%s' "$md_origins" ;;
    etc/apt/sources.list.d/supermox.sources) printf '%s' "$md_sources" ;;
    etc/dpkg/dpkg.cfg.d/supermox-no-systemd-units) printf '%s' "$md_dpkg_cfg" ;;
    usr/share/keyrings/supermox-archive-keyring.gpg) printf '%s' "$md_keyring" ;;
    *) printf '%s' "unknown-payload" ;;
  esac
}

fail=0

check_md5() {
  if ! printf '%s\n' \
    "$md_no_systemd  $pkg_root/etc/apt/preferences.d/supermox-no-systemd" \
    "$md_origins  $pkg_root/etc/apt/preferences.d/supermox-origins" \
    "$md_sources  $pkg_root/etc/apt/sources.list.d/supermox.sources" \
    "$md_dpkg_cfg  $pkg_root/etc/dpkg/dpkg.cfg.d/supermox-no-systemd-units" \
    "$md_keyring  $pkg_root/usr/share/keyrings/supermox-archive-keyring.gpg" \
    "$md_rules  $rules" \
    "$md_conffiles  $conffiles" \
    | md5sum --quiet -c -; then
    echo "FAIL: a pinned md5 changed: the payload tree, debian/rules or debian/conffiles must never be edited by this test"
    fail=1
  fi
}

# 1: md5-pin the five payload files, debian/rules and debian/conffiles;
# re-checked after every tamper.
check_md5

# 2: completeness of the payload tree: find over {etc,usr} of the untouched
# package source yields EXACTLY the five payload files - an added or dropped
# payload is caught even though no other test enumerates the set.
payload_tree_diff() { # $1 = package source root containing etc/ and usr/
  local found want
  found="$( (cd "$1" && find etc usr -type f) | LC_ALL=C sort)"
  want="$(printf '%s\n' "$payload_files" | LC_ALL=C sort)"
  diff -u <(printf '%s\n' "$want") <(printf '%s\n' "$found")
}
if ! tree_diff_out="$(payload_tree_diff "$pkg_root")"; then
  echo "FAIL: the payload set of $pkg_root drifted from the pinned five files:"
  printf '%s\n' "$tree_diff_out"
  fail=1
fi

# 3: wiring on the untouched tree: each payload appears in EXACTLY ONE cp -a
# line of debian/rules (source rel path, staged dest); each of the four etc/
# payloads appears in EXACTLY ONE line of debian/conffiles; every staged path
# (keyring included) is covered by a chmod 0644 line; conffiles holds EXACTLY
# FOUR lines and never names the keyring.
count_cp_lines() { # $1 = rules file, $2 = payload rel path
  awk -v s="$2" -v d="debian/supermox-ve/$2" \
    '$1=="cp" && $2=="-a" && $3==s && $4==d { n++ } END { print n+0 }' "$1"
}
count_conffiles_lines() { # $1 = conffiles file, $2 = /etc path
  awk -v p="$2" '$0==p { n++ } END { print n+0 }' "$1"
}
has_chmod_line() { # $1 = rules file, $2 = staged path (0644 argument)
  awk -v p="$2" \
    '$1=="chmod" && $2=="0644" { for (i=3; i<=NF; i++) if ($i==p) found=1 } END { exit(found ? 0 : 1) }' "$1"
}
while IFS= read -r rel; do
  n="$(count_cp_lines "$rules" "$rel")"
  if [ "$n" -ne 1 ]; then
    echo "FAIL: $rules must stage $rel in EXACTLY ONE cp -a line, found $n"
    fail=1
  fi
  if ! has_chmod_line "$rules" "debian/supermox-ve/$rel"; then
    echo "FAIL: $rules never installs $rel as 0644 (no chmod 0644 line covers it)"
    fail=1
  fi
  if [ "${rel#usr/}" != "$rel" ]; then
    if grep -qF "keyrings" "$conffiles"; then
      echo "FAIL: $conffiles names the keyring, which is not a conffile"
      fail=1
    fi
    continue
  fi
  n="$(count_conffiles_lines "$conffiles" "/$rel")"
  if [ "$n" -ne 1 ]; then
    echo "FAIL: $conffiles must declare /$rel in EXACTLY ONE line, found $n"
    fail=1
  fi
done <<EOF
$payload_files
EOF
n_conffiles="$(wc -l < "$conffiles")"
if [ "$n_conffiles" -ne 4 ]; then
  echo "FAIL: $conffiles must hold EXACTLY FOUR lines, found $n_conffiles"
  fail=1
fi

# 4: offline install run (the f452 scratch precedent, gitignored build/, /tmp
# unused): a COPY of the package source, the three mkdir guards, the EXACTLY
# FIVE payload cp -a lines and the EXACTLY THREE chmod 0644 lines VERBATIM from
# debian/rules, run with bash -e; the staged tree under debian/supermox-ve
# must hold exactly the five payload files with EQUAL md5s and mode 0644.
rm -rf "$root"
mkdir -p "$root"
cp -a "$pkg_root" "$root/pkg"
grep -E '^[[:space:]]*mkdir -p debian/supermox-ve/(etc|usr/share/keyrings)' "$rules" > "$root/install.sh"
grep -E '^[[:space:]]*cp -a (etc|usr/share/keyrings)/' "$rules" >> "$root/install.sh"
grep -E '^[[:space:]]*chmod 0644 debian/supermox-ve/(etc|usr/share/keyrings)' "$rules" >> "$root/install.sh"
n_cp="$(grep -cE '^[[:space:]]*cp -a (etc|usr/share/keyrings)/' "$rules" || true)"
n_chmod="$(grep -cE '^[[:space:]]*chmod 0644 debian/supermox-ve/(etc|usr/share/keyrings)' "$rules" || true)"
if [ "$n_cp" -ne 5 ] || [ "$n_chmod" -ne 3 ]; then
  echo "FAIL: $rules must hold EXACTLY FIVE payload cp -a lines and THREE payload chmod lines, found $n_cp and $n_chmod"
  fail=1
fi
if ! (cd "$root/pkg" && bash -e ../install.sh); then
  echo "FAIL: the debian/rules payload lines did not stage the payload tree (bash -e)"
  fail=1
fi
staged="$( (cd "$root/pkg/debian/supermox-ve" && find . -type f) | sed 's|^\./||' | LC_ALL=C sort)"
want="$(printf '%s\n' "$payload_files" | LC_ALL=C sort)"
if [ "$staged" != "$want" ]; then
  echo "FAIL: the staged tree does not hold exactly the five payload files:"
  diff <(printf '%s\n' "$want") <(printf '%s\n' "$staged") | sed 's/^/  /'
  fail=1
fi
expected_md5="$(while IFS= read -r rel; do printf '%s  %s\n' "$(payload_md5 "$rel")" "$rel"; done <<EOF
$payload_files
EOF
)"
if ! printf '%s\n' "$expected_md5" | (cd "$root/pkg/debian/supermox-ve" && md5sum --quiet -c -); then
  echo "FAIL: a staged payload file does not match its pinned md5"
  fail=1
fi
while IFS= read -r rel; do
  mode="$(stat -c '%a' "$root/pkg/debian/supermox-ve/$rel")"
  if [ "$mode" != "644" ]; then
    echo "FAIL: staged $rel has mode $mode, expected 0644"
    fail=1
  fi
done <<EOF
$payload_files
EOF
check_md5

# 5: init-service set pin: the EXACTLY EIGHT dh_installinit --name entries of
# debian/rules must equal the supermox-ve lines' service names in
# config/init-scripts.txt (sort -u both, diff -u empty).
rules_names() { # $1 = rules file
  grep -oE 'dh_installinit --name=[a-z0-9-]+' "$1" | cut -d= -f2 | LC_ALL=C sort -u || true
}
init_svcs() {
  awk '!/^[[:space:]]*#/ && NF >= 3 && $2 == "supermox-ve" { print $3 }' "$init_scripts" | LC_ALL=C sort -u
}
n_names="$(rules_names "$rules" | wc -l)"
if [ "$n_names" -ne 8 ]; then
  echo "FAIL: $rules must carry EXACTLY EIGHT dh_installinit --name entries, found $n_names"
  fail=1
fi
if ! set_diff_out="$(diff -u <(rules_names "$rules") <(init_svcs))"; then
  echo "FAIL: the dh_installinit --name set of $rules drifted from the supermox-ve services of $init_scripts:"
  printf '%s\n' "$set_diff_out"
  fail=1
fi

# 5a: tamper on a scratch COPY of debian/rules: the
# dh_installinit --name=supermox-corosync line removed -> the --name set vs the
# supermox-ve lines of config/init-scripts.txt diff -u must FAIL (measured - a
# dropped --name line would stop shipping an enabled boot service and no
# existing test notices). Original untouched, md5 re-checked.
sed '/dh_installinit --name=supermox-corosync/d' "$rules" > "$root/rules-without-corosync"
if diff -u <(rules_names "$root/rules-without-corosync") <(init_svcs) > /dev/null; then
  echo "FAIL: tamper (a) not caught: the set diff passed with dh_installinit --name=supermox-corosync removed"
  fail=1
fi
check_md5

# 5b: tamper on the scratch payload tree: a planted SIXTH etc/ payload with NO
# rules cp line, NO chmod line and NO conffiles entry -> the completeness pin
# must FAIL (measured - an unwired payload would ship in the source tree and
# silently never reach a node). Package source untouched, md5 re-checked.
printf 'Pin-Priority: -1\n' > "$root/pkg/etc/apt/preferences.d/supermox-planted"
if payload_tree_diff "$root/pkg" > /dev/null; then
  echo "FAIL: tamper (b) not caught: the completeness pin passed with a sixth unwired payload under etc/"
  fail=1
fi
check_md5

# 6: neighbours, untouched, once (rc=0 expected); no whole tests/test-*.sh loop.
for neighbour in tests/test-supermox-ve.sh tests/test-apt-pins.sh; do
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

echo "OK: supermox-ve payload completeness passes (five md5-pinned payloads, EXACT-ONE cp/chmod/conffiles wiring, VERBATIM offline install to a 0644 staged tree, eight --name entries equal to config/init-scripts.txt)"
