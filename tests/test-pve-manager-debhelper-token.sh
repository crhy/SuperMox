#!/usr/bin/env bash
# Offline guard for the pve-manager debhelper-token patch:
# patches/pve-manager/0003-debhelper-token.patch.
#
# The fixtures (tests/fixtures/pve-manager-debhelper-token/pve-manager/) are the
# verbatim pre-images the CURRENT patch applies to with --fuzz=0, reconstructed
# ONLY from the patch's own context/'-' lines (never by reading upstream/):
# debian/postinst (the @@ -176,4 block carrying the '     exit 0;;' + 'esac' +
# blank + 'exit 0' tail) and debian/prerm (the @@ -21,4 block, same shape). Each
# hunk region is padded with blank lines up to the hunk's own old-start line
# (176 / 21) so every hunk matches at its suggested position. The patch inserts
# the '#DEBHELPER#' token (dh_install/dh substitute the generated sysvinit
# enable/start snippets there - without it the package's sysvinit service hooks
# are silently dropped, breaking 'apt install pve-manager' on SuperMox) into
# BOTH maintainer scripts, before the trailing 'exit 0'. The basename
# 0003-debhelper-token.patch is referenced by NO test, and it does not collide
# across patches/<component>/ trees, but per the fleet convention we still pin by
# FULL PATH + md5. tests/test-supermox-ve.sh greps '#DEBHELPER#' but ONLY for the
# supermox-ve package's OWN postinst under packaging/ (a DIFFERENT file), and
# test-pve-manager-sysv-patches.sh / test-pve-manager-sources.sh pin 0001/0002/
# 0006 - never this 0003 patch. The patch applies to ONE scratch tree under
# build/test-pve-manager-debhelper-token/ with 'patch -p1 --forward --batch
# --no-backup-if-mismatch --fuzz=0' - no upstream checkout, no maintainer-script
# execution (text pins only), no network, ZERO systemd.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-manager/0003-debhelper-token.patch"
md5_1="b7f4acb0a5dfe0b4e7f4d9069a112bea"
fixtures="tests/fixtures/pve-manager-debhelper-token/pve-manager"
root="build/test-pve-manager-debhelper-token"
tree="$root/tree"

post="$tree/debian/postinst"
prer="$tree/debian/prerm"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
for f in "$fixtures/debian/postinst" "$fixtures/debian/prerm"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped patch must be byte-identical (full path + md5)
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"
  md5sum "$p1"
  exit 1
fi

# fresh scratch tree: the fixture files at the paths the patch carries
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian"
  cp "$fixtures/debian/postinst" "$t/debian/postinst"
  cp "$fixtures/debian/prerm" "$t/debian/prerm"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0 < "$p" ) 2>&1
}

# the '#DEBHELPER#' pin: exactly one token per script, sitting after the 'esac'
# block and before the trailing 'exit 0' (which stays the last meaningful line)
pin_debhelper() {
  local f="$1" label="$2"
  local tok esacln tokln exitln exitline
  tok="$(grep -cF -- "#DEBHELPER#" "$f" || true)"
  if [ "$tok" -ne 1 ]; then
    err "$label carries $tok '#DEBHELPER#' lines, expected 1"
    return
  fi
  esacln="$(grep -nF -- "esac" "$f" | tail -n 1 | cut -d: -f1)"
  tokln="$(grep -nF -- "#DEBHELPER#" "$f" | tail -n 1 | cut -d: -f1)"
  exitln="$(awk 'NF {ln=NR} END {print ln}' "$f")"
  exitline="$(awk 'NF {line=$0} END {print line}' "$f")"
  if [ -z "$esacln" ] || [ "$tokln" -le "$esacln" ]; then
    err "$label: '#DEBHELPER#' (line $tokln) not after the 'esac' block (line ${esacln:-none})"
  fi
  if [ -z "$exitln" ] || [ "$tokln" -ge "$exitln" ]; then
    err "$label: '#DEBHELPER#' (line $tokln) not before the trailing 'exit 0' (line ${exitln:-none})"
  fi
  if [ "$exitline" != "exit 0" ]; then
    err "$label: last meaningful line is [$exitline], expected [exit 0]"
  fi
}

# --- the fixtures prove the scripts lacked the token -----------------------------
# (the pre-image carries the '     exit 0;;' / 'esac' / blank / 'exit 0' tail but
#  NO '#DEBHELPER#' line, so the fixture alone proves the fork shipped without it)
for s in postinst prerm; do
  fx="$fixtures/debian/$s"
  if [ "$(grep -cF -- "#DEBHELPER#" "$fx" || true)" -ne 0 ]; then
    err "fixture $s already carries a '#DEBHELPER#' line (the patch would not be needed)"
  fi
  if ! grep -qF -- "exit 0;;" "$fx" || ! grep -qF -- "esac" "$fx"; then
    err "fixture $s does not even carry the original 'exit 0;;'/'esac' tail"
  fi
  if [ "$(awk 'NF {line=$0} END {print line}' "$fx")" != "exit 0" ]; then
    err "fixture $s does not end at the trailing 'exit 0' the patch keeps"
  fi
done

# --- the patch applies to the fixture with --fuzz=0 ------------------------------
rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- the patched tree carries exactly one token in each script, in place ---------
pin_debhelper "$post" "patched debian/postinst"
pin_debhelper "$prer" "patched debian/prerm"

# --- fixture discipline ----------------------------------------------------------
# (1) applying the patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi

# (2) a one-character context drift in either script (mutating its 'esac' line)
#     must make the --fuzz=0 application FAIL
for s in postinst prerm; do
  mut="$root/mut-$s"
  prep_tree "$mut"
  sed "s/^esac$/esacx/" "$fixtures/debian/$s" > "$mut/debian/$s"
  rc=0
  out="$(apply_patch "$mut" "$repo_root/$p1")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    err "$p1 applied over a one-character-mutated $s 'esac' line (--fuzz=0 should refuse)"
  fi
done

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch applies to the pinned fixture and pins the debhelper token (exactly one '#DEBHELPER#' after the 'esac' block and before the trailing 'exit 0' in BOTH debian/postinst and debian/prerm)"

# --- tamper self-tests: the pins are non-vacuous (the real patch untouched) ------
# (a) a copy of 0003 whose postinst hunk drops the '#DEBHELPER#' insertion (the two
#     '+' lines removed, counts shrunk 6->4): the apply must FAIL with --fuzz=0, or
#     if it somehow still applies then the postinst '#DEBHELPER#' pin must FAIL.
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
idx = src.index("diff -ruN orig/debian/prerm")
head, tail = src[:idx], src[idx:]
tok = "+#DEBHELPER#\n+\n"
assert head.count(tok) == 1, "postinst #DEBHELPER# insertion not found in 0003"
assert head.count("@@ -176,4 +176,6 @@") == 1, "postinst hunk header not found in 0003"
new = head.replace(tok, "").replace("@@ -176,4 +176,6 @@", "@@ -176,4 +176,4 @@") + tail
open(sys.argv[2], "w").write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "OK: tamper A (0003 with the postinst #DEBHELPER# insertion dropped) fails the --fuzz=0 apply"
elif [ "$(grep -cF -- "#DEBHELPER#" "$root/tA/debian/postinst" || true)" -ne 1 ]; then
  echo "OK: tamper A applies but the postinst #DEBHELPER# pin fails (the token is gone)"
else
  err "tamper A: postinst pin is vacuous (dropping the insertion neither failed the apply nor removed the token)"
fi

# (b) a copy of 0003 whose prerm hunk drops the '#DEBHELPER#' insertion: the prerm
#     pin must FAIL (or the apply must fail).
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p1" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
idx = src.index("diff -ruN orig/debian/prerm")
head, tail = src[:idx], src[idx:]
tok = "+#DEBHELPER#\n+\n"
assert tail.count(tok) == 1, "prerm #DEBHELPER# insertion not found in 0003"
assert tail.count("@@ -21,4 +21,6 @@") == 1, "prerm hunk header not found in 0003"
new = head + tail.replace(tok, "").replace("@@ -21,4 +21,6 @@", "@@ -21,4 +21,4 @@")
open(sys.argv[2], "w").write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "OK: tamper B (0003 with the prerm #DEBHELPER# insertion dropped) fails the --fuzz=0 apply"
elif [ "$(grep -cF -- "#DEBHELPER#" "$root/tB/debian/prerm" || true)" -ne 1 ]; then
  echo "OK: tamper B applies but the prerm #DEBHELPER# pin fails (the token is gone)"
else
  err "tamper B: prerm pin is vacuous (dropping the insertion neither failed the apply nor removed the token)"
fi

# the real patch must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0003 changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-manager debhelper-token patch guard (tests/test-pve-manager-debhelper-token.sh)"
