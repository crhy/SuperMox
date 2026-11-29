#!/usr/bin/env bash
# Offline check for the proxmox-perl-rs no-journald + pve-rs bootstrap patch pair:
# patches/proxmox-perl-rs/0001-no-journald.patch + 0002-pve-rs-bootstrap.patch.
#
# The fixtures (tests/fixtures/proxmox-perl-rs-bootstrap/) are the verbatim
# pre-images the CURRENT pair applies to with --fuzz=0, built from the patches'
# own context/'-' lines: common/src/logger.rs (the @@ -6,9 region around the
# proxmox_log builder chain, carrying the original '.journald()' call between
# '.stderr_pve()' and '.init()') and pve-rs/debian/control (the @@ -4,7
# Build-Depends block carrying 'libproxmox-rs-perl (>= 0.3.5),'). The fixtures
# were reconstructed ONLY from the patches' own context/'-' lines (never by
# reading upstream/) and diff-verified byte-identical to the pinned upstream at
# write time; the test never reads upstream/. The pair is applied in a scratch
# tree, so nothing but the two patches and the fixtures is needed - no upstream
# checkout, no cargo/rustc execution (text pins only), no network, ZERO systemd.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/proxmox-perl-rs/0001-no-journald.patch"
p2="patches/proxmox-perl-rs/0002-pve-rs-bootstrap.patch"
md5_1="05ebffc16a52fc0b1c1b08ff5f18fcb4"
md5_2="0518b52afac6dc43de8830f079749e07"
fixtures="tests/fixtures/proxmox-perl-rs-bootstrap"
root="build/test-proxmox-perl-rs-bootstrap"
tree="$root/tree"

logger="$tree/common/src/logger.rs"
ctl="$tree/pve-rs/debian/control"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
[ -f "$p2" ] || { echo "FAIL: patch missing: $p2"; exit 1; }
for f in "$fixtures/common/src/logger.rs" "$fixtures/pve-rs/debian/control"; do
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
  mkdir -p "$t/common/src" "$t/pve-rs/debian"
  cp "$fixtures/common/src/logger.rs" "$t/common/src/logger.rs"
  cp "$fixtures/pve-rs/debian/control" "$t/pve-rs/debian/control"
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

# --- 0001: logger.rs keeps stderr_pve()+init(), drops journald, adds the note ---
need "the .stderr_pve() call" "$logger" '.stderr_pve()'
need "the .init() call" "$logger" '.init()'
need "the exact SuperMox no-journald comment" "$logger" \
  '// SuperMox has no journald. Rust log output goes to stderr only; see docs/PLAN.md follow-ups.'
absent "the .journald() call survived the chain edit" "$logger" '.journald()'
if ! grep -qF -e '.journald()' "$fixtures/common/src/logger.rs"; then
  err "fixture logger.rs pre-image does not even carry the original .journald() call"
fi

# --- 0002: pve-rs control carries the bootstrap <!nocheck>, original gone -------
need "the libproxmox-rs-perl (>= 0.3.5) <!nocheck> annotation" "$ctl" \
  'libproxmox-rs-perl (>= 0.3.5) <!nocheck>,'
absent "the original libproxmox-rs-perl (>= 0.3.5), line survived" "$ctl" \
  'libproxmox-rs-perl (>= 0.3.5),'
if ! grep -qF -e 'libproxmox-rs-perl (>= 0.3.5),' "$fixtures/pve-rs/debian/control"; then
  err "fixture control pre-image does not even carry the original libproxmox-rs-perl (>= 0.3.5), line"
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
prep_tree "$root/mut-logger"
sed 's/journald()/journamd()/' "$fixtures/common/src/logger.rs" \
  > "$root/mut-logger/common/src/logger.rs"
rc=0
out="$(apply_patch "$root/mut-logger" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated logger.rs fixture (--fuzz=0 should refuse)"
fi
prep_tree "$root/mut-ctl"
sed 's/0\.3\.5),/0.3.6),/' "$fixtures/pve-rs/debian/control" \
  > "$root/mut-ctl/pve-rs/debian/control"
rc=0
out="$(apply_patch "$root/mut-ctl" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated control fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch pair applies to the pinned fixture and pins the no-journald + bootstrap fix (.stderr_pve()+.init() kept, .journald() gone, exact SuperMox no-journald comment, libproxmox-rs-perl (>= 0.3.5) <!nocheck> annotation, no bare (>= 0.3.5), line)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -----
# (a) a copy of 0001 that leaves .journald() in place (the '-' line turned into
#     context, +count bumped) -> zero-fuzz apply still succeeds, so the
#     no-journald pin itself must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '-                .journald()\n'
new = '                 .journald()\n'
assert src.count(old) == 1, "removed .journald() line not found in 0001"
out = src.replace(old, new)
assert out.count('@@ -6,9 +6,9 @@') == 1, "0001 hunk header not found"
out = out.replace('@@ -6,9 +6,9 @@', '@@ -6,9 +6,10 @@')
open(sys.argv[2], 'w').write(out)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (0001 that no longer removes .journald()) should still apply, but it failed (exit $rc)"
elif grep -qF -e '.journald()' "$root/tA/common/src/logger.rs"; then
  echo "OK: tamper A (0001 leaving .journald() in place) applies but the no-journald pin fails"
else
  err "tamper A: the no-journald pin is vacuous (.journald() already absent without the removal)"
fi

# (b) a copy of 0002 reverting the <!nocheck> annotation to the bare
#     libproxmox-rs-perl (>= 0.3.5), line (line counts unchanged) -> zero-fuzz
#     apply still succeeds, so the bootstrap <!nocheck> pin must FAIL there
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p2" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+               libproxmox-rs-perl (>= 0.3.5) <!nocheck>,\n'
new = '+               libproxmox-rs-perl (>= 0.3.5),\n'
assert src.count(old) == 1, "added <!nocheck> line not found in 0002"
open(sys.argv[2], 'w').write(src.replace(old, new))
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (0002 reverting the <!nocheck> annotation) should still apply, but it failed (exit $rc)"
elif grep -qF -e 'libproxmox-rs-perl (>= 0.3.5) <!nocheck>,' "$root/tB/pve-rs/debian/control"; then
  err "tamper B: the bootstrap <!nocheck> pin is vacuous (the annotation survived its removal)"
else
  echo "OK: tamper B (0002 reverting the <!nocheck> annotation) applies but the bootstrap pin fails"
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
echo "OK: proxmox-perl-rs no-journald + pve-rs bootstrap patch guard (tests/test-proxmox-perl-rs-sysv-bootstrap-patches.sh)"
