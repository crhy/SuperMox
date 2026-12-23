#!/usr/bin/env bash
set -euo pipefail

# Offline guard for scripts/build-manager.sh's deb-staging contract (f320):
# it builds the arch-neutral supermox-manager package WITHOUT a server, from
# config/shipped-scripts.txt + packaging/supermox-manager/. The measured run
# in this checkout: build/supermox-manager_11.26.2_all.deb, DEBIAN
# "Version: 11.26.2", 83 files under usr/, usr/bin/supermox-manager mode 0755,
# the desktop file, and the eight hicolor icon sizes 16/24/32/48/64/128/256/512
# rendered from website/assets/supermox-symbol.svg.
#
# Rule 14: the script runs once here (it finishes in under a second), never
# the whole tests/test-*.sh loop. Scratch lives under the gitignored build/,
# the built deb and the scratch trees are trap-cleaned.
#
# Rule 10: sysvinit only - nothing here names systemd. No network, no audio,
# no sudo. build-manager.sh does `cd "$(dirname "$0")/.."`, so the scratch
# copies operate on their own scratch roots (symlinks to the read-only repo
# content, plus copied packaging/ and config/ for the tamper self-tests).
#
# The tamper self-tests prove the guards are not vacuous: bumping the
# changelog version in a scratch packaging/ copy must move the deb filename
# and DEBIAN Version, and dropping the shipped-scripts svg line must make the
# icon step fail.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/build-manager.sh"
CHANGELOG="packaging/supermox-manager/debian/changelog"
root="build/test-build-manager"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
if [ ! -f "$CHANGELOG" ]; then
  echo "FAIL: $CHANGELOG does not exist"
  exit 1
fi

# version: the same parse build-manager.sh does, but read independently here.
version="$(python3 -c 'import re,sys; print(re.search(r"\(([^)]+)\)", open(sys.argv[1]).read()).group(1))' "$CHANGELOG")"

rm -rf "$root"
cleanup() {
  rm -rf "$root"
  rm -f "build/supermox-manager_${version}_all.deb"
}
trap cleanup EXIT

fail=0
run_rc=0
run_out=""

# run_script <script>: run a build-manager.sh (real or scratch copy).
run_script() {
  run_rc=0
  run_out="$(bash "$1" 2>&1)" || run_rc=$?
}

# check_deb <deb> <label> <expected version>: pin the staged contract.
check_deb() {
  local deb="$1" label="$2" want="$3" listing field
  if [ ! -f "$deb" ]; then
    echo "FAIL: $label built no deb at $deb"
    return 1
  fi
  listing="$(dpkg-deb -c "$deb")"
  local got
  got="$(dpkg-deb -f "$deb" Version)"
  if [ "$got" != "$want" ]; then
    echo "FAIL: $label DEBIAN Version is '$got', changelog says '$want'"
    fail=1
  fi
  # the launcher must be in bin/ and executable, the desktop entry present.
  if ! printf '%s\n' "$listing" | grep -qE '^-rwxr-xr-x[^(]*\./usr/bin/supermox-manager$'; then
    echo "FAIL: $label deb does not contain usr/bin/supermox-manager with mode 0755"
    printf '%s\n' "$listing" | grep -F 'usr/bin/supermox-manager' || true
    fail=1
  fi
  if ! printf '%s\n' "$listing" | grep -qE '^-rw-r--r--[^(]*\./usr/share/applications/supermox-manager\.desktop$'; then
    echo "FAIL: $label deb is missing usr/share/applications/supermox-manager.desktop"
    fail=1
  fi
  # every icon size hicolor apps must render from the shipped svg.
  for size in 16 24 32 48 64 128 256 512; do
    if ! printf '%s\n' "$listing" | grep -qF "./usr/share/icons/hicolor/${size}x${size}/apps/supermox-manager.png"; then
      echo "FAIL: $label deb is missing the ${size}x${size} hicolor icon"
      fail=1
    fi
  done
  if ! printf '%s\n' "$listing" | grep -qF "./usr/share/icons/hicolor/scalable/apps/supermox-manager.svg"; then
    echo "FAIL: $label deb is missing the scalable svg from config/shipped-scripts.txt"
    fail=1
  fi
  field="$(printf '%s\n' "$listing" | grep -c '/usr/' || true)"
  echo "measured: $deb has $field paths under usr/ (Version: $got)"
  if [ "$field" -lt 80 ]; then
    echo "FAIL: $label staged only $field paths under usr/ (measured 83)"
    fail=1
  fi
}

# mk_scratch <name>: scratch root build-manager.sh can run in, symlinking the
# read-only repo content and copying the parts the tampers modify.
mk_scratch() {
  local tree="$checkout/$root/$1"
  mkdir -p "$tree/scripts" "$tree/build"
  cp "$SCRIPT" "$tree/scripts/build-manager.sh"
  ln -s "$checkout/bin" "$tree/bin"
  ln -s "$checkout/src" "$tree/src"
  ln -s "$checkout/website" "$tree/website"
  echo "$tree"
}

# 1. the real script, run once from the checkout.
run_script "$SCRIPT"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: $SCRIPT exited $run_rc"
  printf '%s\n' "$run_out"
  exit 1
fi
if ! printf '%s\n' "$run_out" | grep -qF "supermox-manager_${version}_all.deb"; then
  echo "FAIL: $SCRIPT did not report building supermox-manager_${version}_all.deb"
  printf '%s\n' "$run_out"
  fail=1
fi
debs=(build/supermox-manager_*_all.deb)
if [ "${#debs[@]}" -ne 1 ] || [ ! -f "${debs[0]}" ]; then
  echo "FAIL: build/ holds no single supermox-manager_*_all.deb"
  ls -l build/ || true
  exit 1
fi
if [ "${debs[0]}" != "build/supermox-manager_${version}_all.deb" ]; then
  echo "FAIL: deb name build/$(basename "${debs[0]}") does not track changelog version $version"
  fail=1
fi
check_deb "build/supermox-manager_${version}_all.deb" "real run" "$version"

# Tamper T1: bump the changelog version in a scratch packaging/ copy; the deb
# filename and DEBIAN Version must track the change (the version is parsed,
# never hardcoded).
tamver="99.0.0-f320tamper"
t1="$(mk_scratch tamper-version)"
mkdir -p "$t1/packaging"
cp -a "$checkout/packaging/supermox-manager" "$t1/packaging/supermox-manager"
ln -s "$checkout/config" "$t1/config"
python3 - "$t1/packaging/supermox-manager/debian/changelog" "$version" "$tamver" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
lines = open(path).read().split('\n')
lines[0] = lines[0].replace('(%s)' % old, '(%s)' % new, 1)
open(path, 'w').write('\n'.join(lines))
PY
if ! head -1 "$t1/packaging/supermox-manager/debian/changelog" | grep -qF "($tamver)"; then
  echo "FAIL: tamper self-test setup: could not bump the scratch changelog version"
  fail=1
fi
run_script "$t1/scripts/build-manager.sh"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: tamper T1: scratch build with version $tamver exited $run_rc"
  printf '%s\n' "$run_out"
  fail=1
elif [ ! -f "$t1/build/supermox-manager_${tamver}_all.deb" ]; then
  echo "FAIL: tamper T1 inconclusive - the scratch build did not follow the bumped changelog:"
  ls -l "$t1/build/" || true
  fail=1
elif ! check_deb "$t1/build/supermox-manager_${tamver}_all.deb" "tamper T1" "$tamver"; then
  : # check_deb already reported
fi

# Tamper T2: drop the shipped-scripts line that stages the scalable svg; the
# hicolor icon step must fail (rsvg-convert has no input) and no deb appear.
t2="$(mk_scratch tamper-no-svg)"
mkdir -p "$t2/config"
if ! grep -vF 'usr/share/icons/hicolor/scalable/apps/supermox-manager.svg' \
  "$checkout/config/shipped-scripts.txt" > "$t2/config/shipped-scripts.txt"; then
  echo "FAIL: tamper self-test setup: grep -vF left no output"
  fail=1
fi
if grep -qF 'supermox-manager.svg' "$t2/config/shipped-scripts.txt"; then
  echo "FAIL: tamper T2 setup: the svg line is still in the scratch config"
  fail=1
fi
mkdir -p "$t2/packaging"
cp -a "$checkout/packaging/supermox-manager" "$t2/packaging/supermox-manager"
run_script "$t2/scripts/build-manager.sh"
if [ "$run_rc" -eq 0 ]; then
  echo "FAIL: tamper T2 inconclusive - the build succeeded without the shipped svg"
  printf '%s\n' "$run_out"
  fail=1
elif ls "$t2/build"/supermox-manager_*_all.deb >/dev/null 2>&1; then
  echo "FAIL: tamper T2 inconclusive - a deb was built despite the missing svg source"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: build-manager.sh builds supermox-manager_${version}_all.deb (version from the changelog, 0755 launcher, desktop file, 8 hicolor icon sizes)"
