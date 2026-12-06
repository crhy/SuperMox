#!/usr/bin/env bash
# Output-contract guard for scripts/supermox-pin-packages.sh (task f373).
#
# scripts/supermox-pin-packages.sh prints the binary package names SuperMox
# builds itself: every Package: line in every */debian/control AND
# */debian/control.in under the patched upstream tree (default build/patched;
# proxmox-perl-rs ships three debian/ dirs, one per Rust/Perl sub-package;
# librados2-perl ships only a control.in template). It find-prunes .git, sorts the
# NUL file list (LC ALL=C sort -z), pulls the name with
# xargs -0 -r awk '/^Package: /{print $2}', then LC_ALL=C sort -u -- one name
# per line, sorted and deduplicated. That list is the source of truth for the
# -1 stanza of packaging/supermox-ve/etc/apt/preferences.d/supermox-origins.
#
# No dedicated test for this script exists on any ref (all-ref ls-tree measured
# this run), and the only caller, tests/test-supermox-ve.sh, is one of the three
# environment-gated FAILs on this machine (it needs the full patched tree /
# upstream debian-src trees absent here). So the script's OWN stdout/error
# contract is unguarded offline. This test pins it WITHOUT the patched tree: a
# small mktemp -d fake patched tree stands in for build/patched (NEVER the real
# build/patched), and tamper self-tests on COPIES prove the guard is not vacuous.
#
# What is pinned (all offline, no patched tree needed):
#   * stdout contract: sorted, deduplicated, one package name per line -- a
#     package name that appears in TWO control files collapses to ONE line, a
#     Package: line with MULTIPLE spaces after the colon still yields the name
#     via awk $2, a debian/control.in template contributes its package too
#     (librados2-perl has no generated debian/control in the tree), and a
#     control file under a .git/ path is PRUNED (find's
#     -name .git -prune) so its package never leaks into the pin;
#   * error contract: a missing patched dir exits 2 and prints the
#     "ERROR: patched tree not found:" line on stderr;
#   * default-dir contract: scripts/supermox-pin-packages.sh is bash -n clean,
#     and with no build/patched present the no-arg invocation exits 2 (not a
#     crash) rather than emitting an empty list.
#
# Tamper self-tests (COPIES only, never the shipped script): drop the final
# LC_ALL=C sort -u (a duplicate survives -> the stdout assertion fails); remove
# the .git -prune (the pruned package leaks in -> the stdout assertion fails);
# turn the missing-dir exit 2 into exit 0 (the error-contract assertion fails).
set -euo pipefail

cd "$(dirname "$0")/.."

script="scripts/supermox-pin-packages.sh"
if [ ! -f "$script" ]; then
  echo "FAIL: $script does not exist"
  exit 1
fi

fail=0

# ---------------------------------------------------------------------------
# Run a pin script against a patched-tree dir and capture stdout/stderr/rc
# without tripping set -e (the script legitimately exits 2 on a missing dir).
# Sets PIN_RC, PIN_OUT, PIN_ERR for the caller.
# ---------------------------------------------------------------------------
pin() { # $1 = script to run, $2 = patched-dir arg (empty string = no arg)
  local target="$1" dir="$2" errf
  errf="$(mktemp)"
  set +e
  if [ "$dir" = "__noarg__" ]; then
    PIN_OUT="$(bash "$target" 2>"$errf")"
  else
    PIN_OUT="$(bash "$target" "$dir" 2>"$errf")"
  fi
  PIN_RC=$?
  set -e
  PIN_ERR="$(cat "$errf")"
  rm -f "$errf"
}

# ---------------------------------------------------------------------------
# 1) stdout contract on a fake patched tree (mktemp -d, never build/patched):
#      pkg-a/debian/control + pkg-b/debian/control share supermox-shared
#        (dedup -> exactly ONE line);
#      pkg-c/debian/control has a Package: line with MULTIPLE spaces after the
#        colon (awk $2 must still yield supermox-multi);
#      pkg-d/debian/control.in is a TEMPLATE with no generated debian/control
#        (librados2-perl's shape) and MUST still contribute supermox-template;
#      pkg-a/.git/debian/control declares supermox-pruned and MUST be pruned.
# ---------------------------------------------------------------------------
fixture="$(mktemp -d)"
mkdir -p "$fixture/pkg-a/debian" "$fixture/pkg-b/debian" "$fixture/pkg-c/debian" \
         "$fixture/pkg-d/debian" "$fixture/pkg-a/.git/debian"

cat > "$fixture/pkg-a/debian/control" <<'EOF'
Source: supermox-alpha-src
Package: supermox-shared
Architecture: any
Description: shared package (first control file)
EOF

cat > "$fixture/pkg-b/debian/control" <<'EOF'
Source: supermox-beta-src
Package: supermox-shared
Architecture: any
Description: shared package (second control file -> dedup)
EOF

# multiple spaces after the colon: awk $2 still yields the name
cat > "$fixture/pkg-c/debian/control" <<'EOF'
Source: supermox-gamma-src
Package:        supermox-multi
Architecture: any
Description: multiple-space Package line
EOF

# a control.in template (librados2-perl ships only this): the script must read
# the template's Package: line even though no debian/control was generated
cat > "$fixture/pkg-d/debian/control.in" <<'EOF'
Source: supermox-delta-src
Package: supermox-template
Architecture: any
Description: template-only package
EOF

# inside a .git path -> find -name .git -prune must skip it entirely
cat > "$fixture/pkg-a/.git/debian/control" <<'EOF'
Source: never-built
Package: supermox-pruned
Architecture: any
Description: must be pruned by find
EOF

expected="$(printf 'supermox-multi\nsupermox-shared\nsupermox-template\n')"

pin "$script" "$fixture"
if [ "$PIN_RC" -ne 0 ]; then
  echo "FAIL: pin on a valid fixture exited $PIN_RC, want 0"
  echo "  stderr: $PIN_ERR"
  fail=1
fi
if [ "$PIN_OUT" != "$expected" ]; then
  echo "FAIL: pin stdout contract broken"
  printf '  want:\n'; printf '%s\n' "$expected" | sed 's/^/    /'
  printf '  got:\n';  printf '%s\n' "$PIN_OUT"   | sed 's/^/    /'
  fail=1
fi
# The shared name must appear EXACTLY once (dedup), supermox-multi
# (multiple-space line) and supermox-template (control.in-only) exactly once;
# supermox-pruned must be absent.
shared_n="$(printf '%s\n' "$PIN_OUT" | grep -c '^supermox-shared$' || true)"
if [ "$shared_n" -ne 1 ]; then
  echo "FAIL: supermox-shared appears $shared_n times, want 1 (dedup)"
  fail=1
fi
multi_n="$(printf '%s\n' "$PIN_OUT" | grep -c '^supermox-multi$' || true)"
if [ "$multi_n" -ne 1 ]; then
  echo "FAIL: supermox-multi appears $multi_n times, want 1 (awk \$2 on multiple spaces)"
  fail=1
fi
template_n="$(printf '%s\n' "$PIN_OUT" | grep -c '^supermox-template$' || true)"
if [ "$template_n" -ne 1 ]; then
  echo "FAIL: supermox-template appears $template_n times, want 1 (debian/control.in not scanned)"
  fail=1
fi
if printf '%s\n' "$PIN_OUT" | grep -q '^supermox-pruned$'; then
  echo "FAIL: supermox-pruned leaked from a .git path (find -prune broken)"
  fail=1
fi

# ---------------------------------------------------------------------------
# 2) error contract: a non-existent patched dir -> exit 2 + the ERROR line.
# ---------------------------------------------------------------------------
pin "$script" "$fixture/no-such-dir"
if [ "$PIN_RC" -ne 2 ]; then
  echo "FAIL: missing patched dir exited $PIN_RC, want 2"
  fail=1
fi
if ! printf '%s\n' "$PIN_ERR" | grep -q 'ERROR: patched tree not found:'; then
  echo "FAIL: missing patched dir did not print the ERROR line"
  echo "  stderr: $PIN_ERR"
  fail=1
fi

# ---------------------------------------------------------------------------
# 3) default-dir contract: script is bash -n clean, and with no build/patched
#    present the no-arg invocation exits 2 (not a crash, not an empty list).
#    Done against a COPY in an empty fake root so the real repo's build/ is
#    never touched and the "no build/patched" precondition is guaranteed.
# ---------------------------------------------------------------------------
if ! bash -n "$script"; then
  echo "FAIL: $script is not bash -n clean"
  fail=1
fi

fakeroot="$(mktemp -d)"
mkdir -p "$fakeroot/scripts"
cp "$script" "$fakeroot/scripts/supermox-pin-packages.sh"
# no build/patched under the fake root
if [ -e "$fakeroot/build/patched" ]; then
  echo "FAIL: fake root unexpectedly has build/patched"
  fail=1
fi
pin "$fakeroot/scripts/supermox-pin-packages.sh" "__noarg__"
if [ "$PIN_RC" -ne 2 ]; then
  echo "FAIL: no-arg invocation with no build/patched exited $PIN_RC, want 2"
  echo "  stderr: $PIN_ERR"
  fail=1
fi
if ! printf '%s\n' "$PIN_ERR" | grep -q 'ERROR: patched tree not found:'; then
  echo "FAIL: no-arg invocation with no build/patched did not print the ERROR line"
  echo "  stderr: $PIN_ERR"
  fail=1
fi

# ---------------------------------------------------------------------------
# 4) tamper self-tests on COPIES only: each tampered copy MUST break its
#    matching assertion, proving the guard above is not vacuous.
# ---------------------------------------------------------------------------
assert_tamper_fails() { # $1 = name, $2 = tampered script
  pin "$2" "$fixture"
  if [ "$PIN_OUT" = "$expected" ]; then
    echo "FAIL: guard is vacuous -- $1 tampered copy still produced the expected list"
    fail=1
  fi
}
assert_tamper_exit2_fails() { # $1 = name, $2 = tampered script
  pin "$2" "$fixture/no-such-dir"
  if [ "$PIN_RC" -eq 2 ] && printf '%s\n' "$PIN_ERR" | grep -q 'ERROR: patched tree not found:'; then
    echo "FAIL: guard is vacuous -- $1 tampered copy still exited 2 with the ERROR line"
    fail=1
  fi
}

# (a) drop the final LC_ALL=C sort -u (replace with cat): the supermox-shared
#     duplicate survives -> the stdout-equality assertion must fail.
sed 's#LC_ALL=C sort -u#cat#' "$script" > "$fixture/tamper-nodedup.sh"
if grep -q 'LC_ALL=C sort -u' "$fixture/tamper-nodedup.sh"; then
  echo "FAIL: tamper-nodedup.sh did not remove the final LC_ALL=C sort -u"
  fail=1
fi
assert_tamper_fails "final LC_ALL=C sort -u removed" "$fixture/tamper-nodedup.sh"

# (b) remove the .git prune: the pruned package leaks in -> stdout differs.
sed 's#-name .git -prune -o ##' "$script" > "$fixture/tamper-noprune.sh"
if grep -q '\-name .git -prune' "$fixture/tamper-noprune.sh"; then
  echo "FAIL: tamper-noprune.sh did not actually remove the -name .git -prune clause"
  fail=1
fi
assert_tamper_fails ".git -prune removed" "$fixture/tamper-noprune.sh"

# (c) change the missing-dir exit 2 into exit 0 -> error-contract assertion fails.
#     The only `exit 2` in the script is the missing-dir branch.
sed 's/^  exit 2$/  exit 0/' "$script" > "$fixture/tamper-exit0.sh"
if grep -qE '^[[:space:]]*exit 2$' "$fixture/tamper-exit0.sh"; then
  echo "FAIL: tamper-exit0.sh still has an exit 2 (expected only the missing-dir one)"
  fail=1
fi
assert_tamper_exit2_fails "missing-dir exit 2 -> exit 0" "$fixture/tamper-exit0.sh"

rm -rf "$fixture" "$fakeroot"

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/supermox-pin-packages.sh prints a sorted, deduplicated package list (a shared name in two control files collapses to one line, a multiple-space Package: line still yields its name via awk \$2, a debian/control.in template contributes its package, a .git-path control file is pruned), exits 2 with the ERROR line on a missing patched dir, is bash -n clean, and no-args with no build/patched exits 2 rather than emitting an empty list"
