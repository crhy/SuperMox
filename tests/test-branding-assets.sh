#!/usr/bin/env bash
set -euo pipefail

# Offline guard for scripts/branding-assets.sh (f327): the branding export
# produces EXACTLY the twelve web/site assets pinned below from
# website/assets/supermox-symbol.svg, and pins the measured relationships
# between them. Everything here runs offline - rsvg-convert and magick only -
# no VMs, no sudo, no network.
#
# The contract measured at the checkout tip (run `bash scripts/branding-assets.sh
# <scratch>` -> exit 0, exactly these 12 files):
#   logo-16/32/48/128/256/512.png      rsvg-convert at those pixel sizes
#   favicon-16/32/48.png               plain cp of the matching logo
#   favicon.ico                        magick of the three favicons
#   grub-background-1920x1080.png      symbol centred on the #092b32 background
#   supermox-logo.svg                  cp of the source SVG
# The grub-symbol.png intermediate is rm -f'd, so it must NOT be in the set.
#
# Rule 14: bounded. branding-assets.sh is rsvg-convert/magick/cp only, so it
# runs a handful of times per case, never the whole tests/test-*.sh loop.
# Scratch lives under the gitignored build/ and is trap-cleaned.
#
# Rule 10: sysvinit only - nothing here names systemd.
#
# The tamper self-tests at the end prove the guards are load-bearing: an
# empty/absent SVG cannot produce the set, and a wrong output set (grub
# background missing, or a favicon no longer matching its logo) is flagged.

cd "$(dirname "$0")/.."

SCRIPT="scripts/branding-assets.sh"
SRC="website/assets/supermox-symbol.svg"
root="build/branding-assets-test"

# SKIP unless both tools and the source SVG are present (offline toolchain probe).
for tool in rsvg-convert magick; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "SKIP"
    exit 0
  fi
done
if [ ! -r "$SRC" ]; then
  echo "SKIP"
  exit 0
fi

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi

rm -rf "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

# expected_list: the exact twelve files the export produces.
expected_list() {
  cat <<'EOF'
favicon-16.png
favicon-32.png
favicon-48.png
favicon.ico
grub-background-1920x1080.png
logo-128.png
logo-16.png
logo-256.png
logo-32.png
logo-48.png
logo-512.png
supermox-logo.svg
EOF
}

# tree_list <dir>: produced files, relative to <dir>, sorted.
tree_list() { find "$1" -type f -printf '%P\n' | LC_ALL=C sort; }

# check_tree <dir>: the produced set is exactly the twelve files, nothing else.
check_tree() {
  local dir="$1"
  if [ ! -d "$dir" ]; then
    echo "FAIL: no output tree at $dir"
    return 1
  fi
  local diff_out
  diff_out="$(diff -u <(expected_list) <(tree_list "$dir") || true)"
  if [ -n "$diff_out" ]; then
    echo "FAIL: output set is not exactly the 12 branding assets:"
    printf '%s\n' "$diff_out"
    return 1
  fi
  return 0
}

# check_rels <out>: the measured relationships between the produced files.
# favicon-NN == logo-NN (byte-identical cp), supermox-logo.svg == source SVG,
# the grub-symbol.png intermediate is absent, favicon.ico exists.
check_rels() {
  local dir="$1" rc=0
  for s in 16 32 48; do
    if ! cmp -s "$dir/favicon-$s.png" "$dir/logo-$s.png"; then
      echo "FAIL: favicon-$s.png is not byte-identical to logo-$s.png"
      rc=1
    fi
  done
  if ! cmp -s "$dir/supermox-logo.svg" "$SRC"; then
    echo "FAIL: supermox-logo.svg is not byte-identical to $SRC"
    rc=1
  fi
  if [ -e "$dir/grub-symbol.png" ]; then
    echo "FAIL: intermediate grub-symbol.png is present in the output set"
    rc=1
  fi
  if [ ! -f "$dir/favicon.ico" ]; then
    echo "FAIL: favicon.ico is missing"
    rc=1
  fi
  return "$rc"
}

# check_dims <out>: each logo-NN is NNxNN; the grub background is 1920x1080.
check_dims() {
  local dir="$1" rc=0 actual
  for size in 16 32 48 128 256 512; do
    actual="$(magick identify -format '%wx%h' "$dir/logo-$size.png")"
    if [ "$actual" != "${size}x${size}" ]; then
      echo "FAIL: logo-$size.png is $actual, expected ${size}x${size}"
      rc=1
    fi
  done
  actual="$(magick identify -format '%wx%h' "$dir/grub-background-1920x1080.png")"
  if [ "$actual" != "1920x1080" ]; then
    echo "FAIL: grub-background-1920x1080.png is $actual, expected 1920x1080"
    rc=1
  fi
  return "$rc"
}

fail=0

# --- 1. the real script, run from the checkout, produces the exact set ------
out="$root/real"
if ! bash "$SCRIPT" "$out" >/dev/null; then
  echo "FAIL: $SCRIPT exited non-zero"
  exit 1
fi
check_tree "$out" || fail=1
check_rels "$out" || fail=1
check_dims "$out" || fail=1

# --- 2. the missing-source error contract (offline) -------------------------
# With the tools present but the source SVG absent, the script must exit
# non-zero and report "missing <src>" - proving the guard is not vacuous. We
# never uninstall a tool to reach this branch; only the missing source.
missing="$root/missing-src/scripts"
mkdir -p "$missing"
cp -a "$SCRIPT" "$missing/"
run_rc=0
run_msg="$(bash "$missing/branding-assets.sh" "$root/missing-src/out" 2>&1)" || run_rc=$?
if [ "$run_rc" -eq 0 ]; then
  echo "FAIL: $SCRIPT exited 0 with the source SVG missing"
  fail=1
elif ! printf '%s\n' "$run_msg" | grep -qF "missing $SRC"; then
  echo "FAIL: $SCRIPT did not report 'missing $SRC' on a missing source"
  printf '%s\n' "$run_msg"
  fail=1
fi

# --- 3. tamper: an empty SVG cannot produce the set -------------------------
empty="$root/tamper-empty/scripts"
mkdir -p "$empty/website/assets"
cp -a "$SCRIPT" "$empty/"
: > "$empty/website/assets/supermox-symbol.svg"
run_rc=0
bash "$empty/branding-assets.sh" "$empty/out" >/dev/null 2>&1 || run_rc=$?
if [ "$run_rc" -eq 0 ]; then
  echo "FAIL: tamper self-test inconclusive - an empty SVG exited 0"
  fail=1
elif [ -d "$empty/out" ] && check_tree "$empty/out" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - an empty SVG produced the full set"
  fail=1
else
  echo "tamper self-test: empty SVG did not produce the set (expected)"
fi

# --- 4. tamper: a wrong output set is flagged -------------------------------
# (a) the grub background missing -> check_tree catches the short set.
short="$root/tamper-short"
cp -a "$out" "$short"
rm -f "$short/grub-background-1920x1080.png"
if check_tree "$short" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_tree missed a missing grub background"
  fail=1
else
  echo "tamper self-test: check_tree flagged the missing grub background (expected)"
fi

# (b) a favicon no longer matching its logo -> check_rels catches it.
badfav="$root/tamper-badfav"
cp -a "$out" "$badfav"
rsvg-convert -w 24 -h 24 "$SRC" -o "$badfav/favicon-16.png"
if check_rels "$badfav" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_rels missed a favicon/logo mismatch"
  fail=1
else
  echo "tamper self-test: check_rels flagged the mismatched favicon (expected)"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: branding-assets.sh exports exactly the 12 branding assets with the pinned favicon==logo copies, SVG copy, grub background 1920x1080, grub-symbol removed, and the missing-src exit contract"
