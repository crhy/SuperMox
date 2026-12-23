#!/usr/bin/env bash
# Offline guard for the supermox-ui packaging tree:
# packaging/supermox-ui/debian/{rules,control,source/format} and
# packaging/supermox-ui/themes/theme-supermox-dark.css.
#
# The fork's web-UI asset package renders the SuperMox logo/favicon and ships
# the dark theme, and is pinned by ZERO test: a basename/full-path grep of
# tests/ (excl fixtures) for 'supermox-ui/debian', 'supermox-ui/themes' and
# 'theme-supermox-dark' returns only tests/test-pve-manager-branding.sh,
# which pins the 0004-branding PATCH source literals - NOT this package's
# debian/rules install contract or its CSS. So this is the first guard for
# the package; it pins by FULL PATH + md5.
#
# The guard runs the rules' install -d / install -m 0644 lines VERBATIM
# (extracted from the rules, backslash continuations joined, the
# branding-assets.sh render line dropped) against a scratch tree under
# build/test-pkg-supermox-ui/ (gitignored, /tmp unused) holding stand-in
# inputs, and asserts the four destinations land at
#   debian/supermox-ui/usr/share/supermox-ui/images/{logo.png,favicon.png,supermox-symbol.svg}
#   debian/supermox-ui/usr/share/javascript/proxmox-widget-toolkit/themes/theme-supermox-dark.css
# each with mode 0644. Two tamper self-tests on scratch COPIES of the rules
# (a themes/ install retargeted to a wrong dir, a favicon install dropped)
# show the destination pins FAIL there - the guard is non-vacuous. The real
# targets are never edited: md5s are re-checked after every tamper.
#
# Offline: no dh/dpkg-buildpackage, no apt, no network, rsvg/magick NOT
# required (stand-in PNGs planted); ZERO systemd (the package is
# sysvinit-served; no systemd/OnCalendar text in the four files).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

pkg="packaging/supermox-ui"
rules="$pkg/debian/rules"
control="$pkg/debian/control"
format="$pkg/debian/source/format"
css="$pkg/themes/theme-supermox-dark.css"
md5_rules="f4ecd46b050774648b925e471bf46bec"
md5_control="5cd597f78a21abfab81439345025f0a5"
md5_format="c5fc031a250b2d76fe051ac3621620ab"
md5_css="e9725aff6085f7ee1e051885f8302a29"
root="build/test-pkg-supermox-ui"

# the four install destinations, as the rules carry them
imgdir="debian/supermox-ui/usr/share/supermox-ui/images"
themidir="debian/supermox-ui/usr/share/javascript/proxmox-widget-toolkit/themes"
logo="$imgdir/logo.png"
favicon="$imgdir/favicon.png"
symbol="$imgdir/supermox-symbol.svg"
theme="$themidir/theme-supermox-dark.css"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$rules" "$control" "$format" "$css"; do
  [ -f "$f" ] || { echo "FAIL: missing target: $f"; exit 1; }
done

# --- md5-pin all four targets (full path; no test references them) ----------
pin_md5s() {
  local f want bad=0
  for pair in "$rules $md5_rules" "$control $md5_control" "$format $md5_format" "$css $md5_css"; do
    f="${pair% *}" want="${pair##* }"
    if ! md5sum "$f" | grep -q "$want"; then
      echo "FAIL: $f md5 changed (expected $want)"
      md5sum "$f"
      bad=1
    fi
  done
  return "$bad"
}

if ! pin_md5s; then
  exit 1
fi

# --- text-pin the contract on the targets (never edited) --------------------
# rules: names the branding-assets.sh renderer and the four destinations
if ! grep -qF -- 'scripts/branding-assets.sh' "$rules"; then
  err "rules does not name scripts/branding-assets.sh"
fi
for dest in "$logo" "$favicon" "$symbol" "$theme"; do
  if ! grep -qF -- "$dest" "$rules"; then
    err "rules does not name the install destination $dest"
  fi
done
if ! grep -qF -- 'bash scripts/branding-assets.sh build-branding' "$rules"; then
  err "rules does not run scripts/branding-assets.sh build-branding"
fi

# control: Source/Package supermox-ui, Architecture all, the three
# Build-Depends, Depends proxmox-widget-toolkit, Rules-Requires-Root: no
grep -qxF -- 'Source: supermox-ui' "$control" || err "control lacks 'Source: supermox-ui'"
grep -qxF -- 'Package: supermox-ui' "$control" || err "control lacks 'Package: supermox-ui'"
grep -qxF -- 'Architecture: all' "$control" || err "control lacks 'Architecture: all'"
grep -qF -- 'debhelper-compat (= 13)' "$control" || err "control lacks Build-Depends debhelper-compat (= 13)"
grep -qF -- 'librsvg2-bin' "$control" || err "control lacks Build-Depends librsvg2-bin"
grep -qF -- 'imagemagick' "$control" || err "control lacks Build-Depends imagemagick"
grep -qF -- 'Depends: proxmox-widget-toolkit' "$control" || err "control lacks Depends proxmox-widget-toolkit"
grep -qxF -- 'Rules-Requires-Root: no' "$control" || err "control lacks 'Rules-Requires-Root: no'"

# source/format: exactly "3.0 (native)"
if [ "$(wc -c < "$format")" -ne 13 ] || [ "$(cat "$format")" != '3.0 (native)' ]; then
  err "source/format is not exactly '3.0 (native)': $(cat "$format")"
fi

# CSS: non-empty, 210 lines, starts with a valid theme selector
if [ ! -s "$css" ]; then
  err "CSS is empty"
fi
if [ "$(wc -l < "$css")" -ne 210 ]; then
  err "CSS is not 210 lines ($(wc -l < "$css"))"
fi
first_selector="$(awk '!/^[[:space:]]*(\/\*|\*|\*\/)/ && NF { print; exit }' "$css")"
if [ "${first_selector:0:6}" != ':root{' ]; then
  err "CSS does not start with a valid theme selector: $first_selector"
fi

# ZERO systemd: the package is sysvinit-served
for f in "$rules" "$control" "$format" "$css"; do
  if grep -qiE 'systemd|OnCalendar' "$f"; then
    err "$f mentions systemd/OnCalendar"
  fi
done

# --- scratch: stand-in inputs, then the rules' install lines VERBATIM -------
# extract_install_cmds RULESFILE: the override_dh_auto_install recipe's
# install commands, one per line, continuations joined, comments and the
# branding-assets.sh render line dropped (stand-in PNGs planted).
extract_install_cmds() {
  python3 - "$1" <<'PY'
import sys
raw = open(sys.argv[1]).read().split('\n')
out, i = [], 0
while i < len(raw):
    line = raw[i]
    i += 1
    if not line.startswith('\t'):
        continue
    s = line.strip()
    while i < len(raw) and s.endswith('\\'):
        s = s[:-1].rstrip() + ' ' + raw[i].strip()
        i += 1
    if s.startswith('install'):
        out.append(s)
print('\n'.join(out))
PY
}

prep_scratch() {
  local s="$1"
  rm -rf "$s"
  mkdir -p "$s/build-branding" "$s/website/assets" "$s/themes"
  # stand-in PNGs: rsvg/magick are NOT run, the bytes are only install inputs
  printf '\211PNG\nstand-in logo (branding-assets.sh not run)\n' > "$s/build-branding/logo-256.png"
  printf '\211PNG\nstand-in favicon (branding-assets.sh not run)\n' > "$s/build-branding/favicon-48.png"
  cp "$repo_root/website/assets/supermox-symbol.svg" "$s/website/assets/supermox-symbol.svg"
  cp "$repo_root/$css" "$s/themes/theme-supermox-dark.css"
}

run_contract() {
  local s="$1" rulesfile="$2" script
  script="$repo_root/$s/install-contract.sh"
  extract_install_cmds "$rulesfile" > "$script"
  ( cd "$s" && bash -e "$script" ) 2>&1
}

dest_ok() {
  local dest="$1"
  [ -f "$root/main/$dest" ] && [ "$(stat -c '%a' "$root/main/$dest")" = "644" ]
}

rm -rf "$root"
prep_scratch "$root/main"
n="$(extract_install_cmds "$rules" | grep -c '^install ')"
if [ "$n" -ne 6 ]; then
  err "rules recipe carries $n install commands, expected 6 (2 install -d + 4 install -m 0644)"
fi
rc=0
out="$(run_contract "$root/main" "$rules")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: the rules' install lines do not run in the scratch tree (exit $rc)"
  printf '%s\n' "$out"
  rm -rf "$root"
  exit 1
fi
for dest in "$logo" "$favicon" "$symbol" "$theme"; do
  if ! dest_ok "$dest"; then
    err "install contract did not land $dest at mode 0644"
  fi
done

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the rules' install lines land all four destinations (logo.png, favicon.png, supermox-symbol.svg under /usr/share/supermox-ui/images/ and theme-supermox-dark.css under /usr/share/javascript/proxmox-widget-toolkit/themes/), each at mode 0644"

# --- tamper self-tests on scratch COPIES (targets untouched) ----------------
# (a) a rules copy whose themes/ install is retargeted to a wrong dir ->
#     the themes/ destination pin FAILS
sed 's|/proxmox-widget-toolkit/themes|/proxmox-widget-toolkit/erroneous|g' \
  "$rules" > "$root/rules-tamper-a"
if [ "$(grep -c 'erroneous' "$root/rules-tamper-a")" -ne 2 ]; then
  err "tamper A did not retarget both themes/ lines"
fi
prep_scratch "$root/tA"
rc=0
out="$(run_contract "$root/tA" "$repo_root/$root/rules-tamper-a")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A install run failed (exit $rc): the pin can't tell a missing dest from a broken run"
  printf '%s\n' "$out"
elif [ -f "$root/tA/$theme" ]; then
  err "tamper A: the themes/ destination pin is vacuous (the theme still landed at the right path)"
else
  echo "OK: tamper A (themes/ install retargeted to a wrong dir) makes the themes/ destination pin fail"
fi

# (b) a rules copy with the favicon install dropped -> favicon pin FAILS
python3 - "$rules" "$root/rules-tamper-b" <<'PY'
import sys
src = open(sys.argv[1]).read()
block = ('\tinstall -m 0644 build-branding/favicon-48.png \\\n'
         '\t    debian/supermox-ui/usr/share/supermox-ui/images/favicon.png\n')
assert src.count(block) == 1, 'favicon install command not found in rules'
open(sys.argv[2], 'w').write(src.replace(block, ''))
PY
prep_scratch "$root/tB"
n="$(extract_install_cmds "$root/rules-tamper-b" | grep -c '^install ')"
if [ "$n" -ne 5 ]; then
  err "tamper B carries $n install commands, expected 5 (favicon install dropped)"
fi
rc=0
out="$(run_contract "$root/tB" "$repo_root/$root/rules-tamper-b")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B install run failed (exit $rc)"
  printf '%s\n' "$out"
elif [ -f "$root/tB/$favicon" ]; then
  err "tamper B: the favicon destination pin is vacuous (favicon landed without its install line)"
else
  for dest in "$logo" "$symbol" "$theme"; do
    if ! [ -f "$root/tB/$dest" ]; then
      err "tamper B: the other install $dest was collaterally dropped"
    fi
  done
  echo "OK: tamper B (favicon install line dropped) makes the favicon destination pin fail"
fi

# the real targets must be untouched by every tamper
if ! pin_md5s; then
  err "a target changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: supermox-ui packaging tree guard (tests/test-pkg-supermox-ui.sh)"
