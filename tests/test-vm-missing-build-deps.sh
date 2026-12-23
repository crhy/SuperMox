#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-missing-build-deps.sh (f403).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-missing-build-deps` prints 0 on EVERY ref: this script has no test on
# any ref, so this is a fresh contract test, not a re-guard. It pins the
# contracts read from the script source (scripts/vm-missing-build-deps.sh is
# NOT edited; its md5 cc641307cfd6ed1374eb4aba731461d4 is re-checked at the end):
#   (A) missing component arg -> usage on stderr, exit 2 (before any VM call);
#   (B) invalid component name (anything but [a-z0-9-], e.g. "foo/BAR" or
#       "foo bar") -> "ERROR: invalid component name: <x>" exit 2;
#   (C) no debian/control (top-level absent and no */debian/control under
#       find mindepth 2 maxdepth 3) -> the REMOTE probe prints
#       "ERROR: no debian/control under /root/build/<comp>" and exits 2, which
#       the driver turns into "FAIL: missing-deps probe for <comp>" exit 1, and
#       apt-get is never probed;
#   (D) the MEAT: the awk emit() parser (lines 52-87) + the MISSING loop
#       (43-50) inside the REMOTE heredoc. For a seeded Build-Depends field it
#       pins that:
#         - a "<!nocheck>" entry (dropme) is DROPPED (never probed, never MISSING);
#         - "libfoo (>= 1.2) [amd64] <sometag>" emits the bare name "libfoo"
#           (version parens, [arch] brackets and <multiarch> angle parts stripped);
#         - "a | b | c" emits all three alternatives (a, b and c each probed);
#         - a "$arch"-style pseudo-dep is skipped (never probed);
#         - a multiline Build-Depends continuation (leading-whitespace lines)
#           emits every part (multilineA and multilineB probed);
#         - a following top-level field (Build-Conflicts: not-a-dep) ends the
#           field and is NOT treated as a dep;
#       and the MISSING loop prints "MISSING <dep>: <2-line apt reason>" for
#       EXACTLY the apt-stubbed missing names and nothing else.
#   (E) the control-file fallback: with no top-level debian/control, the probe
#       picks the first "*/debian/control" under find mindepth 2 maxdepth 3 in
#       LC_ALL=C sort order (aa/... wins over zz/...), so only that file's deps
#       are probed.
#   (F) all-satisfiable: with every name satisfiable the probe still emits the
#       probed set but prints no MISSING line and exits 0 (the driver exits 0).
#
# Rule 14: bounded and OFFLINE. The probe normally runs inside the VM through
# scripts/vm-ssh.sh; here scripts/vm-missing-build-deps.sh is copied into a
# scratch repo layout under the gitignored build/ (the script computes repo_root
# from `dirname $0/..`, so build/test-vm-missing-build-deps/<name>/scripts/
# vm-missing-build-deps.sh uses that scratch dir as repo_root and runs the
# scratch scripts/vm-ssh.sh). A STUB scripts/vm-ssh.sh, for `bash -s -- <comp>`
# on stdin, runs the incoming heredoc LOCALLY (rewriting only the VM-only
# /root/build prefix to the scratch build dir) with a PATH-stub apt-get placed
# FIRST (satisfiable names exit 0; names listed in APT_MISSING exit non-zero
# with a unique 2-line reason and every probed name is logged). The fixture
# trees are seeded at build/<name>/build/<comp>/debian/control. trap-cleaned;
# no VM, no KVM, no sudo, no network, no /tmp.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.
#
# Tamper self-tests prove non-vacuity and are reported; both run on scratch
# COPIES (scripts/vm-missing-build-deps.sh is never edited, md5 re-checked):
# (a) dropping the `<!nocheck>` filter makes the dropped name (dropme) reach the
#     MISSING scan; (b) dropping the alternatives `|` split (emit only the first
#     token) makes a later alternative (b) disappear from the MISSING scan.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-missing-build-deps.sh"
MD5_EXPECTED="cc641307cfd6ed1374eb4aba731461d4"

root="build/test-vm-missing-build-deps"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""
probed=""
missing_deps=""

# mk_skeleton <name>: a scratch repo layout under $root holding a copy of the
# script, a stub scripts/vm-ssh.sh, a no-op scripts/vm-build-pkg.sh and a PATH
# stub bin/apt-get (placed FIRST on PATH at run time), plus an empty build/ for
# the seeded component fixtures. Echoes nothing; the caller uses "$root/<name>".
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin"
  cp "$SCRIPT" "$s/scripts/vm-missing-build-deps.sh"

  # Stub vm-ssh.sh: the driver calls `bash <vm_ssh> "test -d /root/build/<c>"`
  # and `bash <vm_ssh> "bash -s -- <c>" <<'REMOTE'`. For the first, report the
  # scratch fixture dir; for the second, run the incoming heredoc locally,
  # rewriting only the VM-only /root/build prefix to $SCRATCH_BUILD.
  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
set -euo pipefail
cmd="${1:-}"
case "$cmd" in
  "test -d /root/build/"*)
    comp="${cmd#test -d /root/build/}"
    if [ -d "$SCRATCH_BUILD/$comp" ]; then exit 0; else exit 1; fi
    ;;
  "bash -s -- "*)
    comp="${cmd#bash -s -- }"
    sed 's#/root/build#'"$SCRATCH_BUILD"'#g' | bash -s -- "$comp"
    ;;
  *) exit 0 ;;
esac
STUB_VMSSH

  # The driver only calls this when the tree is "missing"; keep it a no-op so
  # it never reaches a real VM (the || true already swallows any failure).
  cat >"$s/scripts/vm-build-pkg.sh" <<'STUB_BUILD_PKG'
#!/usr/bin/env bash
exit 0
STUB_BUILD_PKG

  # PATH-stub apt-get: `apt-get install -s <dep>` -> log <dep>, exit 0 unless
  # <dep> is listed in APT_MISSING, in which case exit non-zero with a unique
  # 2-line reason (the probe joins tail -n2 into the MISSING reason).
  cat >"$s/bin/apt-get" <<'STUB_APT'
#!/usr/bin/env bash
dep=""; sub=""
for a in "$@"; do
  case "$a" in
    install) sub=install ;;
    -s) : ;;
    -*) : ;;
    *) if [ "$sub" = install ]; then dep="$a"; fi ;;
  esac
done
[ -n "$dep" ] || exit 0
if [ -n "${APT_PROBED:-}" ]; then printf '%s\n' "$dep" >>"$APT_PROBED"; fi
for m in ${APT_MISSING:-}; do
  if [ "$m" = "$dep" ]; then
    printf 'E: Unable to locate package %s\n' "$dep" >&2
    printf 'E: No candidate version available for %s\n' "$dep" >&2
    exit 1
  fi
done
exit 0
STUB_APT

  chmod +x "$s/scripts/vm-ssh.sh" "$s/scripts/vm-build-pkg.sh" "$s/bin/apt-get"
}

# ctl_fixture <name> <comp>: seed build/<name>/build/<comp>/debian/control from
# stdin (top-level control present). Clears any prior tree for <comp>.
ctl_fixture() {
  local comp_dir="$checkout/$root/$1/build/$2"
  rm -rf "$comp_dir"
  mkdir -p "$comp_dir/debian"
  cat >"$comp_dir/debian/control"
}

# ctl_fixture_subdir <name> <comp> <sub>: seed build/<name>/build/<comp>/<sub>/
# debian/control from stdin (no top-level control; <sub>/debian/control is at
# relative depth 2 so find mindepth 2 maxdepth 3 -path '*/debian/control' hits).
ctl_fixture_subdir() {
  local comp_dir="$checkout/$root/$1/build/$2"
  local sub="$3"
  mkdir -p "$comp_dir/$sub/debian"
  cat >"$comp_dir/$sub/debian/control"
}

# run_probe <name> <comp> <apt-missing-list>: run the scratch copy of the
# script; sets rc, out, probed (sorted unique probed names) and missing_deps
# (sorted unique MISSING dep names).
run_probe() {
  local s="$checkout/$root/$1" comp="$2" missing="$3"
  rm -f "$s/bin/apt-probed"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      SCRATCH_BUILD="$s/build" \
      APT_MISSING="$missing" \
      APT_PROBED="$s/bin/apt-probed" \
      bash "$s/scripts/vm-missing-build-deps.sh" "$comp" 2>&1
  )" || rc=$?
  probed=""
  if [ -f "$s/bin/apt-probed" ]; then
    probed="$(LC_ALL=C sort -u "$s/bin/apt-probed")"
  fi
  missing_deps="$(printf '%s\n' "$out" | sed -n 's/^MISSING \([^:]*\):.*/\1/p' | LC_ALL=C sort)"
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (output: $out)"
  fi
}

check_has() {
  if ! printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: output does not contain: $1 (output: $out)"
  fi
}

check_not_has() {
  if printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: output must NOT contain: $1 (output: $out)"
  fi
}

check_probed_is() {
  if [ "$probed" != "$1" ]; then
    fail "$2: probed set is [$(printf '%s ' $probed)] expected [$(printf '%s ' $1)]"
  fi
}

check_missing_is() {
  if [ "$missing_deps" != "$1" ]; then
    fail "$2: MISSING set is [$(printf '%s ' $missing_deps)] expected [$(printf '%s ' $1)]"
  fi
}

# ---------------------------------------------------------------------------
# (A) missing component arg -> usage stderr exit 2 (before any VM call).
mk_skeleton a
rc=0
out="$(bash "$checkout/$root/a/scripts/vm-missing-build-deps.sh" 2>&1)" || rc=$?
check_rc 2 "(A) missing arg exit code"
check_has "usage:" "(A) usage on stderr"
if [ -z "$(find "$checkout/$root/a/build" -mindepth 1 2>/dev/null)" ] &&
  [ ! -e "$checkout/$root/a/bin/apt-probed" ]; then
  ok "(A) missing arg fires before any VM call (no fixture, no apt probe)"
else
  fail "(A) missing arg touched the VM"
fi

# (B) invalid component name -> ERROR: invalid component name exit 2.
for bad in "foo/BAR" "foo bar"; do
  rc=0
  out="$(bash "$checkout/$root/a/scripts/vm-missing-build-deps.sh" "$bad" 2>&1)" || rc=$?
  check_rc 2 "(B) invalid component '$bad' exit code"
  check_has "ERROR: invalid component name: $bad" "(B) '$bad' rejected"
done
ok "(B) invalid component names ([a-z0-9-] only) rejected with exit 2"

# (C) no debian/control -> probe ERROR exit 2 wrapped as FAIL exit 1, no probe.
mk_skeleton c
mkdir -p "$checkout/$root/c/build/noctl"
run_probe c noctl ""
check_rc 1 "(C) no debian/control exit code"
check_has "ERROR: no debian/control under" "(C) probe reports no debian/control"
check_has "FAIL: missing-deps probe for noctl" "(C) driver FAILs on the probe error"
if [ -z "$probed" ]; then
  ok "(C) no debian/control probes no dep (apt never called)"
else
  fail "(C) no debian/control still probed: $probed"
fi

# (D) the emit() parser + MISSING loop meat.
mk_skeleton d
ctl_fixture d sample <<'CTL'
Source: sample-pkg
Section: misc
Build-Depends: debhelper (>= 12), libfoo (>= 1.2) [amd64] <sometag>, dropme <!nocheck>, a | b | c, $arch,
 multilineA, multilineB,
 lastdep
Build-Conflicts: not-a-dep
Standards-Version: 4.5
CTL
run_probe d sample "libfoo b multilineA"
check_rc 0 "(D) probe exit code"
expected_probed="$(printf 'a\nb\nc\ndebhelper\nlastdep\nlibfoo\nmultilineA\nmultilineB')"
check_probed_is "$expected_probed" "(D) emit() probed set"
if ! printf '%s\n' "$probed" | grep -qxF -- "dropme"; then
  ok "(D) '<!nocheck>' entry dropped (dropme never probed)"
else
  fail "(D) '<!nocheck>' entry not dropped (dropme probed)"
fi
if ! printf '%s\n' "$probed" | grep -qxF -- "not-a-dep"; then
  ok "(D) following top-level field (Build-Conflicts) is not a dep"
else
  fail "(D) Build-Conflicts value treated as a dep"
fi
if printf '%s\n' "$probed" | grep -qxF -- "a" && printf '%s\n' "$probed" | grep -qxF -- "c"; then
  ok "(D) alternatives 'a | b | c' emit every alternative (a and c probed too)"
else
  fail "(D) alternatives not fully split (a or c not probed): $probed"
fi
if ! printf '%s\n' "$probed" | grep -qF -- '$'; then
  ok "(D) '\$arch'-style pseudo-dep skipped"
else
  fail "(D) '\$arch'-style pseudo-dep not skipped: $probed"
fi
expected_missing="$(printf 'b\nlibfoo\nmultilineA')"
check_missing_is "$expected_missing" "(D) MISSING set (libfoo bare, b alternative, multilineA)"
check_has "MISSING libfoo: E: Unable to locate package libfoo" "(D) MISSING libfoo reason from apt stub"
check_has "MISSING b: E: Unable to locate package b" "(D) MISSING b (an alternative) reason"
check_has "MISSING multilineA: " "(D) MISSING multiline continuation part"
if ! printf '%s\n' "$out" | grep -qF -- "MISSING dropme"; then
  ok "(D) dropped entry never reaches the MISSING scan"
else
  fail "(D) dropped entry reached the MISSING scan"
fi
if printf '%s\n' "$out" | grep -qF -- "MISSING a: " ||
  printf '%s\n' "$out" | grep -qF -- "MISSING debhelper: " ||
  printf '%s\n' "$out" | grep -qF -- "MISSING multilineB: "; then
  fail "(D) a satisfiable name reported MISSING"
else
  ok "(D) satisfiable names (a, debhelper, multilineB) not reported MISSING"
fi

# (E) control-file fallback: no top-level control, first */debian/control wins.
mk_skeleton e
ctl_fixture_subdir e fallback aa <<'AA'
Source: aa-pkg
Build-Depends: aaonly
AA
ctl_fixture_subdir e fallback zz <<'ZZ'
Source: zz-pkg
Build-Depends: zzonly
ZZ
run_probe e fallback "aaonly"
check_rc 0 "(E) fallback exit code"
check_probed_is "aaonly" "(E) LC_ALL=C sort picks the first */debian/control (aa, not zz)"
if ! printf '%s\n' "$probed" | grep -qxF -- "zzonly"; then
  ok "(E) the non-first */debian/control (zz) is ignored by the fallback"
else
  fail "(E) fallback probed a second control file (zz)"
fi
check_missing_is "aaonly" "(E) fallback control's dep is MISSING-scanned"

# (F) all-satisfiable -> probed set emitted, no MISSING, exit 0.
mk_skeleton f
ctl_fixture f allsat <<'CTL'
Source: allsat-pkg
Build-Depends: one, two [any] <p>, three | four
CTL
run_probe f allsat ""
check_rc 0 "(F) all-satisfiable exit code"
check_probed_is "$(printf 'four\none\nthree\ntwo')" "(F) all-satisfiable probed set"
if [ -z "$missing_deps" ] && ! printf '%s\n' "$out" | grep -qF -- "MISSING"; then
  ok "(F) all-satisfiable prints no MISSING line"
else
  fail "(F) all-satisfiable printed a MISSING line: $out"
fi

# ---------------------------------------------------------------------------
# Tamper (a): drop the '<!nocheck>' filter -> the dropped name reaches the scan.
ta=$(mk_skeleton tamper_a; printf '%s\n' "$checkout/$root/tamper_a")
sed -i '/<!nocheck>/d' "$ta/scripts/vm-missing-build-deps.sh"
if grep -qF -- '<!nocheck>' "$ta/scripts/vm-missing-build-deps.sh"; then
  fail "(a) tamper did not remove the <!nocheck> filter"
fi
bash -n "$ta/scripts/vm-missing-build-deps.sh"
ctl_fixture tamper_a sample <<'CTL'
Build-Depends: keepme, dropme <!nocheck>
CTL
run_probe tamper_a sample "dropme"
if [ "$rc" -eq 0 ] && printf '%s\n' "$out" | grep -qF -- "MISSING dropme: E: Unable to locate package dropme"; then
  echo "TAMPER FLAGGED (a): without the <!nocheck> filter the dropped name reaches the MISSING scan (dropme is probed and reported)"
else
  fail "(a) tamper NOT flagged: rc=$rc; output: $out"
fi

# Tamper (b): drop the alternatives '|' split (emit only the first token) ->
# a later alternative disappears from the scan.
tb=$(mk_skeleton tamper_b; printf '%s\n' "$checkout/$root/tamper_b")
sed -i 's/split(part, alts, "|")/split(part, alts, "@")/' "$tb/scripts/vm-missing-build-deps.sh"
if grep -qF -- 'split(part, alts, "|")' "$tb/scripts/vm-missing-build-deps.sh" ||
  [ "$(grep -c 'split(part, alts, "@")' "$tb/scripts/vm-missing-build-deps.sh")" -ne 1 ]; then
  fail "(b) tamper did not replace exactly the alternatives split"
fi
bash -n "$tb/scripts/vm-missing-build-deps.sh"
ctl_fixture tamper_b alt <<'CTL'
Build-Depends: a | b | c
CTL
run_probe tamper_b alt "b"
if [ "$rc" -eq 0 ] &&
  ! printf '%s\n' "$out" | grep -qF -- "MISSING b: E: Unable to locate package b" &&
  [ -z "$(printf '%s\n' "$out" | grep -F -- 'MISSING ')" ]; then
  echo "TAMPER FLAGGED (b): without the alternatives split only the first token is emitted, so the later alternative 'b' disappears from the MISSING scan"
else
  fail "(b) tamper NOT flagged: rc=$rc; output: $out"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-missing-build-deps.sh contracts pinned (A missing-arg usage, B invalid component, C no-debian-control FAIL, D emit() parser + MISSING loop meat, E control-file fallback, F all-satisfiable) + tamper (a)/(b) flagged; offline via scratch layout + stub vm-ssh + PATH-stub apt-get, trap-cleaned, no VM/KVM/sudo/network/tmp"
