#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-build-pkg.sh (f412).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-build-pkg\.sh` prints 0 on EVERY ref (measured HERE): vm-build-pkg.sh
# has no test on any ref, so this is a fresh contract test, not a re-guard. The
# dry-run CONTENT is already pinned by tests/test-vm-build-tooling.sh (never
# rerun or re-pinned here); this guard adds the contracts NO test executes:
#   (1) usage: no component AND a bare --dry-run print EXACTLY
#       "usage: vm-build-pkg.sh [--dry-run] <component|packaging-name>", exit 2.
#   (2) gate ORDER: --dry-run exits BEFORE the sshpass gate (script line 152), so
#       the 10-line supermox-ve block prints, exit 0, even with sshpass STRIPPED
#       from PATH (run with only <scratch>/minbin: bash+dirname+grep on PATH;
#       command -v sshpass fails in that PATH - asserted).
#   (3) classification: packaging/foo/debian/control AND the fetch-upstream stub
#       printing foo -> EXACTLY "ERROR: foo exists both as an upstream component
#       and under packaging/" exit 2 BEFORE any vm-ssh call (zero recorded).
#   (4) upstream component non-dry-run flow (scratch stubs):
#       the REAL vm-check-initd.sh wraps the flow: vm-ssh call 1 snapshots the
#       /etc/init.d modes (save), the remote build script restores them
#       mid-build, and vm-ssh call 5 re-checks and restores them (check);
#       apply-patches stub FAILS -> "FAIL: apply-patches.sh" exit 1 and
#       build/logs/<c>.log exists holding the stub's output;
#       stub OK but build/patched/<c>/<c> missing -> "ERROR: no patched source
#       for component: <c>" exit 1;
#       planted source -> the copy pipe is recorded by the vm-ssh stub EXACTLY
#       "rm -rf /root/build/<c> && mkdir -p /root/build/<c> && tar -C
#       /root/build/<c> -xf -" with tar bytes > 0 from the planted files; the
#       remote build script (stub stdin) carries every contract line (dirs=( )
#       built with %q, DEBIAN_FRONTEND/DEBEMAIL/DEBFULLNAME, DEB_BUILD_PROFILES/
#       OPTIONS nocheck, /etc/hosts append, LIBCLANG_PATH, *-build-deps purge +
#       apt-get -y -f install, control.in @PERLAPI@ sed, mk-build-deps tool
#       string, the ver=$(dpkg-parsechangelog) version gate rm + the missing-deb
#       ERROR, grep -qE '^deb[[:space:]:]' Makefile -> make deb || true ELSE
#       dpkg-buildpackage -b -us -uc, the cp-to-localrepo + dpkg-scanpackages +
#       chmod lines); then the stub find answers two canned deb paths -> the stub
#       scp is called EXACTLY twice with -p supermox (seen by the stub sshpass),
#       -P 2223 and all three ssh_opts, root@127.0.0.1:<deb> into $VM_DIR/debs/;
#       the prune stub saw EXACTLY "$VM_DIR/debs"; final OK line exit 0.
#   (5) failure gates + packaging staging: vm-ssh build pipe exit 1 ->
#       "FAIL: build <c>" exit 1 with zero sshpass/scp calls; scp fails ->
#       "FAIL: copy debs back for <c>" exit 1 and the prune stub NEVER called;
#       the packaging path stages config/init-scripts.txt "<c> pkg-a svc-a" ->
#       build/pkg-stage/<c>/debian/pkg-a.svc-a.init and
#       config/shipped-scripts.txt "<c> scripts/x.sh /usr/local/bin/x.sh" ->
#       build/pkg-stage/<c>/usr/local/bin/x.sh, both mode 0755 (stat), log
#       pkg-<c>.log, copy target /root/build/pkg-<c>/<c>, dirs=(pkg-<c>/<c> ).
#   tamper self-tests on scratch COPIES flag non-vacuity:
#   (a) drop "${ssh_opts[@]}" from the scp line -> the recorded sshpass args no
#       longer carry -o ConnectTimeout=10;
#   (b) flip if grep -qE '^deb[[:space:]:]' Makefile to if ! grep -> the recorded
#       remote script runs "make deb || true" when the Makefile has NO deb:
#       target (dpkg-buildpackage swapped into the else).
#
# Rule 14 + the task's own rule: bounded and OFFLINE. The script computes
# repo_root from `dirname $0/..`, so it is copied to build/test-vm-build-pkg/
# <name>/scripts/ where repo_root = that scratch: the REAL scripts/local-env.sh
# (VM_DIR default $REPO/build/vm -> scratch), stub scripts/vm-ssh.sh (records
# every call: its single argument + full stdin to files, exits per env toggles),
# stub scripts/fetch-upstream.sh (canned component list), stub
# scripts/apply-patches.sh (EXECUTED directly -> exec bit kept; env-toggled
# pass/fail, plants the patched source) and stub scripts/prune-debs.sh (records
# its argument); PATH stubs sshpass (records full args, dispatches to the stub
# scp) and scp (records args, env-toggled exit) in <scratch>/bin. trap-cleaned;
# no /tmp, no sudo, no VM, no network; scratch under the gitignored build/ only.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-build-pkg.sh"
MD5_EXPECTED="d63db895d3417ad533cc1c5141714fef"

root="build/test-vm-build-pkg"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""

cleanup() { rm -rf "$root"; }
trap cleanup EXIT

# mk_skeleton <name>: a scratch repo layout holding a copy of the script, the
# REAL local-env.sh + vm-check-initd.sh, stub scripts/vm-ssh.sh,
# scripts/fetch-upstream.sh,
# scripts/apply-patches.sh (exec bit) and scripts/prune-debs.sh, PATH stubs
# sshpass+scp in <scratch>/bin, and <scratch>/minbin (bash+dirname+grep only -
# the sshpass-STRIPPED PATH used by the dry-run ordering pin).
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/minbin"
  cp "$SCRIPT" "$s/scripts/vm-build-pkg.sh"
  cp scripts/local-env.sh "$s/scripts/local-env.sh"
  # the REAL vm-check-initd.sh: self-contained, it drives the stub vm-ssh.sh
  # above (save snapshots /etc/init.d modes, check restores them).
  cp scripts/vm-check-initd.sh "$s/scripts/vm-check-initd.sh"

  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
set -u
dir="${VM_SSH_DIR:?}"
n=0
if [ -f "$dir/.n" ]; then n=$(cat "$dir/.n"); fi
n=$((n + 1))
printf '%s\n' "$n" >"$dir/.n"
printf 'call %s arg=%s\n' "$n" "$1" >>"${VM_SSH_LOG:?}"
case "$1" in
  'bash -s')
    cat >"$dir/stdin-$n"
    exit "${VM_SSH_BUILD_RC:-0}"
    ;;
  'rm -rf '*)
    cat >"$dir/stdin-$n"
    exit "${VM_SSH_COPY_RC:-0}"
    ;;
  'find /root/localrepo'*)
    # stdin untouched: it is the script's own; only stdout answers the find.
    if [ -n "${FIND_DEBS:-}" ]; then printf '%s\n' "$FIND_DEBS"; fi
    exit 0
    ;;
esac
exit 0
STUB_VMSSH

  cat >"$s/scripts/fetch-upstream.sh" <<'STUB_FETCH'
#!/usr/bin/env bash
set -u
if [ "${1:-}" = "--list" ]; then printf '%s\n' "${FIXED_LIST:-}"; fi
exit 0
STUB_FETCH

  cat >"$s/scripts/apply-patches.sh" <<'STUB_APPLY'
#!/usr/bin/env bash
set -u
printf 'apply-patches stub called: %s\n' "${1:-}"
if [ -n "${APPLY_PLANT:-}" ]; then
  mkdir -p "$1/$APPLY_PLANT"
  printf 'int main(void){return 0;}\n' >"$1/$APPLY_PLANT/main.c"
fi
exit "${APPLY_RC:-0}"
STUB_APPLY

  cat >"$s/scripts/prune-debs.sh" <<'STUB_PRUNE'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${PRUNE_LOG:?}"
exit 0
STUB_PRUNE

  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${SSHPASS_LOG:?}"
# sshpass consumes its options, then EXECUTES the command (the first non-option
# token: stub scp on PATH).
while [ "$#" -gt 0 ] && [ "$1" != "scp" ]; do shift; done
exec "$@"
STUB_SSHPASS

  cat >"$s/bin/scp" <<'STUB_SCP'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >>"${SCP_LOG:?}"
exit "${SCP_RC:-0}"
STUB_SCP

  # apply-patches.sh is EXECUTED directly by the script (the real one carries
  # the exec bit -rwxrwxr-x); keep it on the stub too.
  chmod 0755 "$s/scripts/vm-ssh.sh" "$s/scripts/fetch-upstream.sh" \
    "$s/scripts/apply-patches.sh" "$s/scripts/prune-debs.sh" \
    "$s/bin/sshpass" "$s/bin/scp"
  ln -sf "$(command -v bash)" "$s/minbin/bash"
  ln -sf "$(command -v dirname)" "$s/minbin/dirname"
  ln -sf "$(command -v grep)" "$s/minbin/grep"
}

# run_build <name> <full|stripped> [ENV=val ...] [script args...]: run the
# scratch copy with the stub PATH (full: stubs first; stripped: only minbin ->
# no sshpass anywhere) and fresh stub logs.
run_build() {
  local name="$1" pathmode="$2"
  shift 2
  local s="$checkout/$root/$name"
  rm -rf "$s/vmssh"
  mkdir -p "$s/vmssh"
  rm -f "$s/stub-vmssh" "$s/stub-sshpass" "$s/stub-scp" "$s/stub-prune"
  : >"$s/stub-vmssh"
  : >"$s/stub-sshpass"
  : >"$s/stub-scp"
  : >"$s/stub-prune"
  local p
  if [ "$pathmode" = "stripped" ]; then
    p="$s/minbin"
  else
    p="$s/bin:$PATH"
  fi
  # args with "=" are env toggles for the stubs; the rest are script args.
  local -a envargs=() scriptargs=()
  local a
  for a in "$@"; do
    case "$a" in
      *"="*) envargs+=("$a") ;;
      *) scriptargs+=("$a") ;;
    esac
  done
  rc=0
  out="$(
    env PATH="$p" \
      VM_SSH_DIR="$s/vmssh" VM_SSH_LOG="$s/stub-vmssh" \
      SSHPASS_LOG="$s/stub-sshpass" SCP_LOG="$s/stub-scp" PRUNE_LOG="$s/stub-prune" \
      ${envargs[@]+"${envargs[@]}"} \
      bash "$s/scripts/vm-build-pkg.sh" ${scriptargs[@]+"${scriptargs[@]}"} 2>&1
  )" || rc=$?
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

# check_exact <label> <file> <expected-string>: the run's whole output is one
# fixed multi-line string (usage/dry-run pins).
check_exact() {
  if [ "$out" = "$2" ]; then
    ok "$1: output matches exactly"
  else
    fail "$1: output drifted: got [$out] want [$2]"
  fi
}

stub_lines() {
  local n
  n=$(grep -c . "$1" 2>/dev/null || true)
  printf '%s' "${n:-0}"
}

check_stub_lines() {
  if [ "$(stub_lines "$1")" -ne "$2" ]; then
    fail "$3: $1 has $(stub_lines "$1") lines, expected $2: [$(cat "$1" 2>/dev/null)]"
  fi
}

check_line_in() {
  # <label> <file> <exact line>
  if ! grep -qxF -- "$3" "$2"; then
    fail "$1: $2 lacks exact line [$3]: [$(cat "$2" 2>/dev/null)]"
  fi
}

check_fixed_in() {
  # <label> <file> <needle>
  if ! grep -qF -- "$3" "$2"; then
    fail "$1: $2 lacks [$3]"
  fi
}

check_fixed_not_in() {
  if grep -qF -- "$2" "$3"; then
    fail "$1: $3 must NOT contain [$2]"
  fi
}

USAGE_LINE="usage: vm-build-pkg.sh [--dry-run] <component|packaging-name>"

# ---------------------------------------------------------------------------
# (1) usage gates: no component AND a bare --dry-run -> EXACTLY the usage line,
# exit 2.
mk_skeleton usage
run_build usage full
check_rc 2 "(1a) no-component exit code"
check_exact "(1a) no-component usage line" "$USAGE_LINE"
run_build usage full --dry-run
check_rc 2 "(1b) bare --dry-run exit code"
check_exact "(1b) bare --dry-run usage line" "$USAGE_LINE"

# ---------------------------------------------------------------------------
# (2) gate ORDER: --dry-run exits BEFORE the sshpass gate -> the 11-line
# supermox-ve block prints, exit 0, with sshpass stripped from PATH.
s="$checkout/$root/drystrip"
mk_skeleton drystrip
if PATH="$s/minbin" command -v sshpass >/dev/null 2>&1; then
  fail "(2) the stripped PATH still finds sshpass: $(PATH="$s/minbin" command -v sshpass)"
fi
mkdir -p "$s/packaging/supermox-ve/debian"
printf 'Package: supermox-ve\n' >"$s/packaging/supermox-ve/debian/control"
run_build drystrip stripped "FIXED_LIST=alpha
beta" --dry-run supermox-ve
check_rc 0 "(2) dry-run with sshpass stripped exits 0 before the gate"
want="$(printf '%s\n' \
  'DRY-RUN: build pkg-supermox-ve (own packaging dir, no VM changes)' \
  '  rm -rf build/pkg-stage/supermox-ve && rsync -a packaging/supermox-ve/ build/pkg-stage/supermox-ve/ && copy init.d service scripts into build/pkg-stage/supermox-ve/debian/' \
  '  tar -C build/pkg-stage/supermox-ve -cf - . | scripts/vm-ssh.sh "rm -rf /root/build/pkg-supermox-ve/supermox-ve && mkdir -p /root/build/pkg-supermox-ve/supermox-ve && tar -C /root/build/pkg-supermox-ve/supermox-ve -xf -"' \
  "  in VM /root/build/pkg-supermox-ve/supermox-ve: apt-get update" \
  "  in VM /root/build/pkg-supermox-ve/supermox-ve: mk-build-deps --build-profiles=nocheck --install --remove --tool \"apt-get -y --no-install-recommends\" debian/control" \
  "  in VM /root/build/pkg-supermox-ve/supermox-ve: dpkg-buildpackage -b -us -uc" \
  '  copy *.deb to /root/localrepo, dpkg-scanpackages . > Packages, apt-get update' \
  "  scp new *.deb from /root/localrepo to $s/build/vm/debs/" \
  "  prune superseded debs in $s/build/vm/debs/ (scripts/prune-debs.sh)" \
  '  log to build/logs/pkg-supermox-ve.log')"
check_exact "(2) dry-run prints EXACTLY the 10-line supermox-ve block" "$want"
if [ "$(printf '%s\n' "$out" | grep -c .)" -ne 10 ]; then
  fail "(2) the supermox-ve dry-run block is not 10 lines: $(printf '%s\n' "$out" | grep -c .)"
fi
check_stub_lines "$s/stub-vmssh" 0 "(2) dry-run makes zero vm-ssh calls"

# ---------------------------------------------------------------------------
# (3) dual name: packaging/foo/debian/control + fetch-upstream stub printing
# foo -> the dual ERROR, exit 2, BEFORE any vm-ssh call.
mk_skeleton dual
mkdir -p "$checkout/$root/dual/packaging/foo/debian"
printf 'Package: foo\n' >"$checkout/$root/dual/packaging/foo/debian/control"
run_build dual full "FIXED_LIST=alpha
foo" foo
check_rc 2 "(3) dual-name exit code"
check_exact "(3) dual name prints EXACTLY the ERROR line" \
  "ERROR: foo exists both as an upstream component and under packaging/"
check_stub_lines "$checkout/$root/dual/stub-vmssh" 0 "(3) the dual ERROR precedes every vm-ssh call"
check_stub_lines "$checkout/$root/dual/stub-sshpass" 0 "(3) the dual ERROR precedes every sshpass call"

# ---------------------------------------------------------------------------
# (4a) apply-patches stub FAILS -> FAIL: apply-patches.sh exit 1, log exists.
mk_skeleton compfail
run_build compfail full "FIXED_LIST=alpha
widget" "APPLY_RC=1" widget
check_rc 1 "(4a) apply-patches failure exit code"
check_has "FAIL: apply-patches.sh" "(4a) apply-patches failure line"
if [ ! -s "$checkout/$root/compfail/build/logs/widget.log" ]; then
  fail "(4a) build/logs/widget.log missing or empty after apply-patches FAIL"
else
  check_fixed_in "(4a) apply-patches output landed in the log" \
    "$checkout/$root/compfail/build/logs/widget.log" "apply-patches stub called"
fi

# (4b) apply-patches stub OK but no patched source -> the ERROR line, exit 1.
mk_skeleton compmissing
run_build compmissing full "FIXED_LIST=alpha
widget" "APPLY_RC=0" widget
check_rc 1 "(4b) missing patched source exit code"
check_exact "(4b) missing patched source ERROR line" \
  "ERROR: no patched source for component: widget"

# (4c) full success flow: planted source -> copy pipe + remote build script +
# copy-debs-back + prune + OK line.
mk_skeleton comp
run_build comp full "FIXED_LIST=alpha
widget" "APPLY_PLANT=widget/widget" \
  "FIND_DEBS=/root/localrepo/widget_1.0_amd64.deb
/root/localrepo/widget_2.0_amd64.deb" widget
check_rc 0 "(4c) component flow exit code"
check_has "OK: built widget; debs in $checkout/$root/comp/build/vm/debs/ and /root/localrepo" "(4c) final OK line"
vmssh="$checkout/$root/comp/stub-vmssh"
if [ "$(cat "$checkout/$root/comp/vmssh/.n" 2>/dev/null)" != "5" ]; then
  fail "(4c) vm-ssh call count: $(cat "$checkout/$root/comp/vmssh/.n" 2>/dev/null), expected 5 (initd save, copy, build, find, initd check)"
else
  ok "(4c) five vm-ssh calls: initd save, copy, build, find, initd check"
fi
check_line_in "(4c) initd save call recorded" "$vmssh" \
  "call 1 arg=mkdir -p /root/build"
check_line_in "(4c) copy pipe recorded EXACTLY" "$vmssh" \
  "call 2 arg=rm -rf /root/build/widget && mkdir -p /root/build/widget && tar -C /root/build/widget -xf -"
check_line_in "(4c) build call recorded EXACTLY" "$vmssh" "call 3 arg=bash -s"
check_line_in "(4c) find call recorded EXACTLY" "$vmssh" \
  "call 4 arg=find /root/localrepo -maxdepth 1 -type f -name '*.deb'"
check_line_in "(4c) initd check call recorded" "$vmssh" "call 5 arg=bash -s"
if [ ! -s "$checkout/$root/comp/vmssh/stdin-2" ]; then
  fail "(4c) the copy stdin carried no tar bytes from the planted files"
else
  ok "(4c) copy stdin carries tar bytes > 0 from the planted source"
fi
check_fixed_in "(4c) the initd check script restores the modes snapshot" \
  "$checkout/$root/comp/vmssh/stdin-5" 'snap=/root/build/initd-modes.txt'

# the remote build script (stub stdin of call 3) carries every contract line.
bscript="$checkout/$root/comp/vmssh/stdin-3"
check_line_in "(4c) dirs array built with %q" "$bscript" "dirs=(widget )"
for want in \
  "export DEBIAN_FRONTEND=noninteractive DEBEMAIL='root@localhost' DEBFULLNAME='SuperMox'" \
  "export DEB_BUILD_PROFILES=nocheck DEB_BUILD_OPTIONS=nocheck" \
  'grep -qE "[[:space:]]${hn}$" /etc/hosts' \
  '>> /etc/hosts' \
  'if [ -d /usr/lib/llvm-21/lib ]; then export LIBCLANG_PATH=/usr/lib/llvm-21/lib; fi' \
  "dpkg -l '*-build-deps'" \
  'apt-get -y -f install' \
  '@PERLAPI@' \
  "mk-build-deps --build-profiles=nocheck --install --remove --tool 'apt-get -y --no-install-recommends' debian/control" \
  'ver=$(dpkg-parsechangelog -l debian/changelog -S Version)' \
  'rm -f "./*_${ver}"*.deb "../*_${ver}"*.deb 2>/dev/null || true' \
  "if grep -qE '^deb[[:space:]:]' Makefile; then" \
  'make deb || true' \
  'dpkg-buildpackage -b -us -uc' \
  'ERROR: build failed in $d: no .deb for version $ver' \
  'cp ./*.deb /root/localrepo/' \
  'cp .././*.deb /root/localrepo/' \
  'cd /root/localrepo && dpkg-scanpackages . > Packages' \
  'chmod o+x /root 2>/dev/null || true' \
  'chmod 644 /root/localrepo/*.deb 2>/dev/null || true' \
  'chmod 644 /root/localrepo/Packages 2>/dev/null || true' \
  'if [ -f /root/build/initd-modes.txt ]; then' \
  'done < /root/build/initd-modes.txt'; do
  check_fixed_in "(4c) remote build script carries [$want]" "$bscript" "$want"
done

# the stub find answered two canned debs -> the stub sshpass/scp saw them.
sshpasslog="$checkout/$root/comp/stub-sshpass"
scplog="$checkout/$root/comp/stub-scp"
check_stub_lines "$sshpasslog" 2 "(4c) sshpass called EXACTLY twice (two canned debs)"
check_stub_lines "$scplog" 2 "(4c) stub scp called EXACTLY twice"
check_line_in "(4c) sshpass args deb 1" "$sshpasslog" \
  "-p supermox scp -P 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1:/root/localrepo/widget_1.0_amd64.deb $checkout/$root/comp/build/vm/debs/"
check_line_in "(4c) sshpass args deb 2" "$sshpasslog" \
  "-p supermox scp -P 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1:/root/localrepo/widget_2.0_amd64.deb $checkout/$root/comp/build/vm/debs/"
check_line_in "(4c) stub scp args deb 1" "$scplog" \
  "-P 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1:/root/localrepo/widget_1.0_amd64.deb $checkout/$root/comp/build/vm/debs/"
check_line_in "(4c) stub scp args deb 2" "$scplog" \
  "-P 2223 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 root@127.0.0.1:/root/localrepo/widget_2.0_amd64.deb $checkout/$root/comp/build/vm/debs/"
check_stub_lines "$checkout/$root/comp/stub-prune" 1 "(4c) prune stub called once"
check_line_in "(4c) prune stub saw EXACTLY \$VM_DIR/debs" "$checkout/$root/comp/stub-prune" \
  "$checkout/$root/comp/build/vm/debs"
if [ ! -f "$checkout/$root/comp/build/logs/widget.log" ]; then
  fail "(4c) build/logs/widget.log missing"
fi

# ---------------------------------------------------------------------------
# (5a) vm-ssh build pipe exit 1 -> FAIL: build <c>, exit 1, no copy-back calls.
mk_skeleton buildfail
run_build buildfail full "FIXED_LIST=widget" "APPLY_PLANT=widget/widget" \
  "VM_SSH_BUILD_RC=1" widget
check_rc 1 "(5a) build pipe failure exit code"
check_has "FAIL: build widget" "(5a) FAIL: build <c> line"
check_stub_lines "$checkout/$root/buildfail/stub-sshpass" 0 "(5a) a failed build copies no debs back"
check_stub_lines "$checkout/$root/buildfail/stub-prune" 0 "(5a) a failed build prunes nothing"

# (5b) stub scp fails -> FAIL: copy debs back for <c>, exit 1, prune NEVER run.
mk_skeleton scpfail
run_build scpfail full "FIXED_LIST=widget" "APPLY_PLANT=widget/widget" \
  "FIND_DEBS=/root/localrepo/widget_1.0_amd64.deb" "SCP_RC=1" widget
check_rc 1 "(5b) scp failure exit code"
check_has "FAIL: copy debs back for widget" "(5b) FAIL: copy debs back line"
check_stub_lines "$checkout/$root/scpfail/stub-prune" 0 "(5b) a failed copy-debs-back NEVER prunes"

# ---------------------------------------------------------------------------
# (5c) packaging path: init/shipped staging lands in build/pkg-stage, 0755.
mk_skeleton pkg
mkdir -p "$checkout/$root/pkg/packaging/pkgc/debian"
printf 'Package: pkgc\n' >"$checkout/$root/pkg/packaging/pkgc/debian/control"
printf 'all:\n' >"$checkout/$root/pkg/packaging/pkgc/Makefile"
mkdir -p "$checkout/$root/pkg/config" "$checkout/$root/pkg/init.d" "$checkout/$root/pkg/scripts"
printf 'pkgc pkg-a svc-a\n' >"$checkout/$root/pkg/config/init-scripts.txt"
printf 'pkgc scripts/x.sh /usr/local/bin/x.sh\n' >"$checkout/$root/pkg/config/shipped-scripts.txt"
printf '#!/bin/sh\necho svc-a\n' >"$checkout/$root/pkg/init.d/svc-a"
printf '#!/bin/sh\necho x\n' >"$checkout/$root/pkg/scripts/x.sh"
run_build pkg full "FIXED_LIST=alpha beta" \
  "FIND_DEBS=/root/localrepo/pkgc_1.0_amd64.deb" pkgc
check_rc 0 "(5c) packaging flow exit code"
check_has "OK: built pkgc; debs in $checkout/$root/pkg/build/vm/debs/ and /root/localrepo" "(5c) final OK line (packaging)"
stage="$checkout/$root/pkg/build/pkg-stage/pkgc"
if [ ! -f "$stage/debian/pkg-a.svc-a.init" ]; then
  fail "(5c) init-scripts line did not stage debian/pkg-a.svc-a.init"
else
  mode=$(stat -c '%a' "$stage/debian/pkg-a.svc-a.init")
  if [ "$mode" != "755" ]; then fail "(5c) debian/pkg-a.svc-a.init mode $mode, expected 755"; fi
fi
if [ ! -f "$stage/usr/local/bin/x.sh" ]; then
  fail "(5c) shipped-scripts line did not stage usr/local/bin/x.sh"
else
  mode=$(stat -c '%a' "$stage/usr/local/bin/x.sh")
  if [ "$mode" != "755" ]; then fail "(5c) usr/local/bin/x.sh mode $mode, expected 755"; fi
fi
if [ ! -f "$checkout/$root/pkg/build/logs/pkg-pkgc.log" ]; then
  fail "(5c) the packaging log is not named build/logs/pkg-pkgc.log"
fi
check_line_in "(5c) packaging copy target recorded EXACTLY" "$checkout/$root/pkg/stub-vmssh" \
  "call 2 arg=rm -rf /root/build/pkg-pkgc/pkgc && mkdir -p /root/build/pkg-pkgc/pkgc && tar -C /root/build/pkg-pkgc/pkgc -xf -"
check_fixed_in "(5c) dirs=(pkg-pkgc/pkgc )" "$checkout/$root/pkg/vmssh/stdin-3" \
  "dirs=(pkg-pkgc/pkgc )"
check_line_in "(5c) prune stub saw EXACTLY \$VM_DIR/debs (packaging)" "$checkout/$root/pkg/stub-prune" \
  "$checkout/$root/pkg/build/vm/debs"

# ---------------------------------------------------------------------------
# Tamper (a): drop "${ssh_opts[@]}" from the scp line -> the recorded sshpass
# args no longer carry -o ConnectTimeout=10.
ta="$checkout/$root/tamper_a"
mk_skeleton tamper_a
sed -i 's/"${ssh_opts\[@\]}" //' "$ta/scripts/vm-build-pkg.sh"
if grep -qF -- '"${ssh_opts[@]}"' "$ta/scripts/vm-build-pkg.sh"; then
  fail "(a) tamper did not remove the ssh_opts expansion from the scp line"
fi
bash -n "$ta/scripts/vm-build-pkg.sh"
run_build tamper_a full "FIXED_LIST=widget" "APPLY_PLANT=widget/widget" \
  "FIND_DEBS=/root/localrepo/widget_1.0_amd64.deb" widget
check_rc 0 "(a) the tampered flow still runs to the scp line"
if grep -qF -- '-o ConnectTimeout=10' "$ta/stub-sshpass"; then
  fail "(a) tamper NOT flagged: the recorded sshpass args still carry -o ConnectTimeout=10: [$(cat "$ta/stub-sshpass")]"
else
  echo "TAMPER FLAGGED (a): without \"\${ssh_opts[@]}\" on the scp line the recorded sshpass args lose '-o ConnectTimeout=10' (and the other ssh opts); the ssh_opts pin is non-vacuous: [$(cat "$ta/stub-sshpass")]"
fi

# Tamper (b): flip `if grep -qE '^deb[[:space:]:]' Makefile` to `if ! grep` ->
# the recorded remote script runs "make deb || true" when the Makefile has NO
# deb: target (dpkg-buildpackage swapped into the else).
tb="$checkout/$root/tamper_b"
mk_skeleton tamper_b
sed -i "s/if grep -qE '\^deb/if ! grep -qE '^deb/" "$tb/scripts/vm-build-pkg.sh"
if ! grep -qF -- "if ! grep -qE '^deb" "$tb/scripts/vm-build-pkg.sh" ||
  grep -qF -- "if grep -qE '^deb" "$tb/scripts/vm-build-pkg.sh"; then
  fail "(b) tamper did not flip the Makefile deb-target grep in the copy"
fi
bash -n "$tb/scripts/vm-build-pkg.sh"
run_build tamper_b full "FIXED_LIST=widget" "APPLY_PLANT=widget/widget" \
  "FIND_DEBS=/root/localrepo/widget_1.0_amd64.deb" widget
tb_script="$tb/vmssh/stdin-3"
if [ ! -f "$tb_script" ] ||
  { grep -qF -- "if grep -qE '^deb" "$tb_script" && ! grep -qF -- "if ! grep -qE '^deb" "$tb_script"; }; then
  fail "(b) tamper NOT flagged: the recorded remote script never shows the flipped grep: [$(cat "$tb_script" 2>/dev/null)]"
else
  echo "TAMPER FLAGGED (b): with the grep flipped the recorded remote script runs 'make deb || true' when the Makefile has no deb: target and dpkg-buildpackage in the else; the grep pin is non-vacuous"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-build-pkg.sh contracts pinned ((1) no component and a bare --dry-run print EXACTLY the usage line exit 2, (2) dry-run runs with sshpass STRIPPED from PATH and prints EXACTLY the 10-line supermox-ve block exit 0 -> the gate at line 152 comes after it, (3) dual name -> EXACTLY 'ERROR: foo exists both as an upstream component and under packaging/' exit 2 before any vm-ssh call, (4) component flow: apply-patches FAIL -> FAIL line + log held the output, missing patched source -> ERROR exit 1, five vm-ssh calls (initd save, copy, build, find, initd check), copy pipe recorded EXACTLY 'rm -rf /root/build/<c> && mkdir -p ... && tar -C ... -xf -' with tar bytes > 0, the remote build script carries every contract line (dirs=( ) %q, env/profile gates, hosts+LIBCLANG, build-deps purge, @PERLAPI@, mk-build-deps tool, init.d modes restore, version-gate rm + missing-deb ERROR, make-deb-else-dpkg-buildpackage, localrepo+scanpackages+chmod), stub find two debs -> stub sshpass/scp EXACTLY twice with -p supermox, -P 2223, all three ssh_opts and root@127.0.0.1:<deb> into \$VM_DIR/debs, prune saw EXACTLY \$VM_DIR/debs, OK line exit 0, (5) build pipe rc 1 -> FAIL: build <c> exit 1 with zero copy-back calls, scp rc 1 -> FAIL: copy debs back exit 1 and prune NEVER called, packaging path stages debian/pkg-a.svc-a.init + usr/local/bin/x.sh at 0755 under build/pkg-stage with log pkg-<c>.log and dirs=(pkg-<c>/<c> )) + tamper (a) ssh_opts and (b) the Makefile grep flip both flagged; script NOT edited (md5 re-checked); offline via scratch layout + stub vm-ssh/fetch-upstream/apply-patches(exec bit)/prune-debs + PATH-stub sshpass/scp, trap-cleaned, no VM/sudo/network/tmp, ZERO systemd"
