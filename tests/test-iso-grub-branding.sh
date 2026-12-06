#!/usr/bin/env bash
# Offline contract/lifecycle guard for scripts/iso-grub-branding.sh (task f375).
#
# iso-grub-branding.sh renames the ISO's GRUB to SuperMox across FIVE live-build
# files and never edits the Spaced Makefile/checkout. It is only invoked by
# build-iso.sh's post-prepare, and the ISO gate tests/test-build-iso.sh (which
# already exercises it) is environment-gated (needs a Spaced checkout + `lb
# build`, which needs root) so it FAILs offline and never runs there. That leaves
# the branding-edit / fail-when-string-missing CONTRACT unguarded offline. This
# guard reproduces that contract against a self-contained live-build fixture, so
# a Spaced change to any of the five files fails a plain
# `bash tests/test-iso-grub-branding.sh`.
#
# It pins, offline:
#   * SUCCESS: the five files each become SuperMox with NO "Spaced Linux" left,
#     the kernel command lines (linux /vmlinuz ... hostname=spaced) stay
#     byte-unchanged, the four GRUB art files are copied (splash.png x2,
#     SimpleBackb.png, spaced-icon-fancy.png), and both themes' desktop-color
#     becomes #092b32; the run prints "OK: GRUB branding is SuperMox <r> PC".
#   * FAIL contracts on separate fixtures: a missing HARD target string -> exit 1
#     "expected string not found"; a missing GRUB background/logo png -> exit 1
#     "missing GRUB background"/"missing GRUB logo"; a title-color too close to
#     #092b32 -> exit 1 "not readable"; an empty release arg -> "usage:" exit 2.
#   * NON-VACUITY by tampering a COPY (never the shipped script): neuter replace()
#     so a missing hard string no longer fails (must wrongly pass); flip the
#     luminance test to >= -1 so an unreadable title is accepted (must wrongly
#     pass); comment out the catch-all on branding.desc so a file is MISSED, then
#     show the trailing grep "Spaced Linux" backstop catches it (kept -> exit 1)
#     while dropping that backstop lets the missed file slip through (exit 0).
#
# It does NOT edit scripts/iso-grub-branding.sh, tests/test-build-iso.sh, the
# Spaced Makefile/checkout, and is NOT wired into scripts/monthly-build.sh.
set -euo pipefail

cd "$(dirname "$0")/.."

brand_script="$PWD/scripts/iso-grub-branding.sh"
if [ ! -f "$brand_script" ]; then
  echo "FAIL: $brand_script does not exist"
  exit 1
fi

fail=0
note() { echo "FAIL: $*"; fail=1; }

scratch="$PWD/build/test-iso-grub-branding"
rm -rf "$scratch"
mkdir -p "$scratch"

# tiny 1x1 PNG fixtures for the GRUB background/logo (magick is present here).
art_bg="$scratch/bg.png"
art_logo="$scratch/logo.png"
magick -size 1x1 xc:'#092b32' "$art_bg"
magick -size 1x1 xc:'#d8d8d8' "$art_logo"

# Seed one live-build dir with the FIVE files carrying the exact pinned target
# strings (a realistic grub.cfg with kernel command lines, the two theme.txt,
# etc/default/grub and branding.desc). Paths mirror scripts/iso-grub-branding.sh.
make_fixture() {
  local root="$1"
  mkdir -p "$root/config/bootloaders/grub-pc/live-theme" \
           "$root/config/includes.chroot/etc/default" \
           "$root/config/includes.chroot/etc/calamares/branding/spaced" \
           "$root/config/includes.chroot/boot/grub/themes/spaced"

  cat > "$root/config/bootloaders/grub-pc/grub.cfg" <<'GRUBCFG'
set default=0
set timeout=8
menuentry "Start Spaced Linux 10.26.8" --hotkey=s {
    linux /vmlinuz-linux live-config hostname=spaced
    initrd /initrd.img
}
menuentry "Spaced Linux 10.26.8 — Safe Graphics" {
    linux /vmlinuz-linux boot=live components username=user hostname=spaced
    initrd /initrd.img
}
submenu "Spaced Linux utilities" --hotkey=u {
    menuentry "Verify the Spaced Linux boot medium" --hotkey=v {
        linux /vmlinuz-linux
        initrd /initrd.img
    }
}
GRUBCFG

  cat > "$root/config/bootloaders/grub-pc/live-theme/theme.txt" <<'LIVETH'
desktop-image: "splash.png"
desktop-color: "#14151a"
title-color: "#d8d8d8"
title-font: "Unifont Regular 16"
title-text: "Spaced Linux 10.26.8"
LIVETH

  cat > "$root/config/includes.chroot/boot/grub/themes/spaced/theme.txt" <<'BOOTTH'
desktop-image: "SimpleBackb.png"
desktop-color: "#14151a"
title-color: "#cfd3d8"
title-font: "Unifont Regular 18"
title-text: "Spaced Linux"
BOOTTH

  cat > "$root/config/includes.chroot/etc/default/grub" <<'DEFGRO'
GRUB_DEFAULT=0
GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR="Spaced Linux"
GRUB_THEME="/boot/grub/themes/spaced/theme.txt"
DEFGRO

  cat > "$root/config/includes.chroot/etc/calamares/branding/spaced/branding.desc" <<'BRDESC'
---
componentName: spaced
strings:
    productName:         Spaced Linux
    versionedName:       Spaced Linux 10.26.8
    bootloaderEntryName: Spaced Linux
BRDESC
}

FIVE=(
  config/bootloaders/grub-pc/grub.cfg
  config/bootloaders/grub-pc/live-theme/theme.txt
  config/includes.chroot/boot/grub/themes/spaced/theme.txt
  config/includes.chroot/etc/default/grub
  config/includes.chroot/etc/calamares/branding/spaced/branding.desc
)

# --- 2/3. SUCCESS contract ------------------------------------------------
ok="$scratch/success"
make_fixture "$ok"
cp -f "$ok/config/bootloaders/grub-pc/grub.cfg" "$scratch/pristine-grub.cfg"

if out="$(bash "$brand_script" "$ok" 11.26 10.26.8 "$art_bg" "$art_logo" 2>&1)"; then
  if ! printf '%s\n' "$out" | grep -qF -- 'OK: GRUB branding is SuperMox 11.26 PC'; then
    note "success run did not print the OK branding line"
  fi
else
  note "success run exited non-zero:"
  printf '%s\n' "$out"
fi

for rel in "${FIVE[@]}"; do
  f="$ok/$rel"
  if [ ! -f "$f" ]; then
    note "missing file after branding: $rel"
    continue
  fi
  if ! grep -q "SuperMox" "$f"; then
    note "$rel has no SuperMox after branding"
  fi
  if grep -q "Spaced Linux" "$f"; then
    note "$rel still says Spaced Linux after branding"
  fi
done

# kernel command lines must be byte-unchanged (hostname=spaced, linux /vmlinuz-linux)
for pat in 'linux /vmlinuz-linux live-config hostname=spaced' \
           'linux /vmlinuz-linux boot=live components username=user hostname=spaced' \
           'hostname=spaced'; do
  if ! grep -qF -- "$pat" "$ok/config/bootloaders/grub-pc/grub.cfg"; then
    note "kernel command line changed/not preserved: $pat"
  fi
done
if ! diff -q <(grep -E '^[[:space:]]*(linux|initrd)' "$scratch/pristine-grub.cfg") \
              <(grep -E '^[[:space:]]*(linux|initrd)' "$ok/config/bootloaders/grub-pc/grub.cfg") >/dev/null; then
  note "a linux/initrd kernel command line was edited"
fi

# four GRUB art files copied from the supplied background/logo
bt="$ok/config/includes.chroot/boot/grub/themes/spaced"
if ! cmp -s "$art_bg" "$ok/config/bootloaders/grub-pc/live-theme/splash.png"; then
  note "live-theme/splash.png is not the SuperMox background"
fi
if ! cmp -s "$art_bg" "$ok/config/bootloaders/grub-pc/splash.png"; then
  note "grub-pc/splash.png is not the SuperMox background"
fi
if ! cmp -s "$art_bg" "$bt/SimpleBackb.png"; then
  note "installed SimpleBackb.png is not the SuperMox background"
fi
if ! cmp -s "$art_logo" "$bt/spaced-icon-fancy.png"; then
  note "installed spaced-icon-fancy.png is not the SuperMox logo"
fi

# both themes' desktop-color now #092b32 (SuperMox art background)
for t in "$ok/config/bootloaders/grub-pc/live-theme/theme.txt" "$bt/theme.txt"; do
  if ! grep -qF -- 'desktop-color: "#092b32"' "$t"; then
    note "$t desktop-color not #092b32"
  fi
done

# --- 4. FAIL contracts on separate fixtures -------------------------------
# (a) drop a HARD target string (GRUB_DISTRIBUTOR line gone) -> exit 1 + msg
a="$scratch/f-missing-hard"
make_fixture "$a"
grep -v 'GRUB_DISTRIBUTOR=' "$a/config/includes.chroot/etc/default/grub" > "$scratch.dg"
mv "$scratch.dg" "$a/config/includes.chroot/etc/default/grub"
if out="$(bash "$brand_script" "$a" 11.26 10.26.8 "$art_bg" "$art_logo" 2>&1)"; then
  note "accepted a fixture missing the hard GRUB_DISTRIBUTOR target string"
elif ! printf '%s\n' "$out" | grep -qF -- 'expected string not found'; then
  note "missing-hard-string failure does not say 'expected string not found'"
fi

# (b) missing background/logo png -> exit 1 + specific message
b="$scratch/f-missing-bg"
make_fixture "$b"
if out="$(bash "$brand_script" "$b" 11.26 10.26.8 "$scratch/nope.png" "$art_logo" 2>&1)"; then
  note "accepted a missing GRUB background png"
elif ! printf '%s\n' "$out" | grep -qF -- 'missing GRUB background'; then
  note "missing-background failure did not say 'missing GRUB background'"
fi
b="$scratch/f-missing-logo"
make_fixture "$b"
if out="$(bash "$brand_script" "$b" 11.26 10.26.8 "$art_bg" "$scratch/nope.png" 2>&1)"; then
  note "accepted a missing GRUB logo png"
elif ! printf '%s\n' "$out" | grep -qF -- 'missing GRUB logo'; then
  note "missing-logo failure did not say 'missing GRUB logo'"
fi

# (c) title-color too close to #092b32 -> exit 1 + 'not readable'
c="$scratch/f-dark-title"
make_fixture "$c"
sed -i 's/title-color: "#d8d8d8"/title-color: "#000000"/' \
  "$c/config/bootloaders/grub-pc/live-theme/theme.txt"
if out="$(bash "$brand_script" "$c" 11.26 10.26.8 "$art_bg" "$art_logo" 2>&1)"; then
  note "accepted a theme whose title colour is unreadable on #092b32"
elif ! printf '%s\n' "$out" | grep -qF -- 'not readable'; then
  note "unreadable-title failure did not say 'not readable'"
fi

# (d) empty release arg -> usage + exit 2
d="$scratch/f-empty-release"
make_fixture "$d"
rc=0
out="$(bash "$brand_script" "$d" '' 10.26.8 "$art_bg" "$art_logo" 2>&1)" || rc=$?
if [ "$rc" -ne 2 ]; then
  note "empty-release arg must exit 2, got $rc"
fi
if ! printf '%s\n' "$out" | grep -qF -- 'usage:'; then
  note "empty-release failure did not print usage:"
fi

# --- 5. NON-VACUITY: tamper a COPY, never the shipped script --------------
tamper="$scratch/tamper"
mkdir -p "$tamper"

# (a) neuter replace()'s hard check -> a missing hard string wrongly PASSES.
#     Turn the fail() into a no-op (:) so replace() == replace_if_present.
sed '/expected string not found/ s/^[[:space:]]*fail[[:space:]].*$/    :/' "$brand_script" > "$tamper/replace-soft.sh"
ta="$tamper/ta"
make_fixture "$ta"
grep -v 'GRUB_DISTRIBUTOR=' "$ta/config/includes.chroot/etc/default/grub" > "$scratch.dg"
mv "$scratch.dg" "$ta/config/includes.chroot/etc/default/grub"
rc=0
bash "$tamper/replace-soft.sh" "$ta" 11.26 10.26.8 "$art_bg" "$art_logo" >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
  note "tamper(replace->soft): missing hard string STILL failed; the hard check is not the load-bearing piece"
fi
# baseline: the shipped script MUST still fail this same fixture.
rc2=0
bash "$brand_script" "$ta" 11.26 10.26.8 "$art_bg" "$art_logo" >/dev/null 2>&1 || rc2=$?
if [ "$rc2" -eq 0 ]; then
  note "baseline broken: shipped iso-grub-branding.sh accepted a missing hard string"
fi

# (c) flip luminance >= 0.3 to >= -1 -> an unreadable title wrongly PASSES.
sed 's/>= 0\.3/>= -1/' "$brand_script" > "$tamper/lum-flip.sh"
tc="$tamper/tc"
make_fixture "$tc"
sed -i 's/title-color: "#d8d8d8"/title-color: "#000000"/' "$tc/config/bootloaders/grub-pc/live-theme/theme.txt"
rc=0
bash "$tamper/lum-flip.sh" "$tc" 11.26 10.26.8 "$art_bg" "$art_logo" >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
  note "tamper(lum >= -1): unreadable title STILL failed; the luminance test is not load-bearing"
fi

# (b) drop the final grep "Spaced Linux" backstop -> a MISSED file slips through.
# Comment out the catch-all on branding.desc so a bare "Spaced Linux" is left, then
# compare: backstop KEPT -> exit 1 (catches it); backstop DROPPED -> exit 0 (missed).
sed 's/^\(replace_if_present "\$branding_desc"\)/#\1/' "$brand_script" > "$tamper/no-catchall.sh"
tb_keep="$tamper/tb-keep"
make_fixture "$tb_keep"
rc=0
bash "$tamper/no-catchall.sh" "$tb_keep" 11.26 10.26.8 "$art_bg" "$art_logo" >/dev/null 2>&1 || rc=$?
if [ "$rc" -eq 0 ]; then
  note "with the catch-all removed the final grep backstop did NOT flag the missed branding.desc"
fi
if ! grep -q "Spaced Linux" "$tb_keep/config/includes.chroot/etc/calamares/branding/spaced/branding.desc"; then
  note "expected the missed branding.desc to still say Spaced Linux under no-catchall"
fi
# now also neutralise the backstop (make its condition always false) -> missed file passes.
sed 's/^\(replace_if_present "\$branding_desc"\)/#\1/; s/if grep -n "Spaced Linux" "\$f"; then/if false; then/' \
  "$brand_script" > "$tamper/no-catchall-no-backstop.sh"
tb_drop="$tamper/tb-drop"
make_fixture "$tb_drop"
rc=0
bash "$tamper/no-catchall-no-backstop.sh" "$tb_drop" 11.26 10.26.8 "$art_bg" "$art_logo" >/dev/null 2>&1 || rc=$?
if [ "$rc" -ne 0 ]; then
  note "tamper(drop backstop): dropping the final grep still failed; the backstop is not load-bearing"
fi

# --- 6. the guard must NOT have touched the shipped inputs ----------------
if [ ! -f "$brand_script" ]; then
  note "shipped iso-grub-branding.sh vanished"
fi
if ! git diff --quiet -- scripts/iso-grub-branding.sh tests/test-build-iso.sh; then
  note "this guard edited a script it must not touch (iso-grub-branding.sh / test-build-iso.sh)"
fi

rm -rf "$scratch"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: iso-grub-branding.sh renames all five live-build files to SuperMox with no 'Spaced Linux' left, leaves kernel command lines (hostname=spaced) byte-unchanged, installs the four GRUB art files and the #092b32 desktop colour, and fails on a missing hard string / missing background or logo / unreadable title / empty release; tamper self-tests prove replace()'s hard check, the luminance test and the trailing 'Spaced Linux' grep are all load-bearing"
