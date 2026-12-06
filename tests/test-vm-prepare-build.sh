#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-prepare-build.sh (f406).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-prepare-build` prints 0 on EVERY ref: this script has no test on any
# ref, so this is a fresh contract test, not a re-guard. It pins the contracts
# read from the script source (scripts/vm-prepare-build.sh is NOT edited; its
# md5 cd235c4a4c82124707f9790187287740 is re-checked at the end):
#   (A) the ssh wait loop (lines 11-19): a never-reachable VM is caught only by
#       the budget. For a deterministic run the scratch copy has its budget
#       `-ge 180` sed-reduced to `-ge 1` (one 5 s sleep), and the real script is
#       grepped to prove the budget really is 180 and the sleep step really is 5.
#       The never-reachable run prints EXACTLY "FAIL: ssh not reachable within
#       180s" and exits 1 BEFORE any staging call is recorded (the stub log
#       holds only the wait attempts); a single 5 s sleep is measured (>= 4 s).
#   (B) the seven staging calls run in contract order with payloads captured
#       verbatim (never executed on a real /etc):
#         cat > /etc/init.d/networking        <- init.d/networking        (md5 cmp)
#         chmod 755 /etc/init.d/networking
#         update-rc.d networking defaults
#         grep -q networking /etc/init.d/.depend.boot
#         cat > /etc/network/interfaces       <- config/network/interfaces (md5 cmp)
#         mkdir -p /etc/modules-load.d
#         cat > /etc/modules-load.d/supermox.conf <- config/modules-load.d/supermox.conf (md5 cmp)
#       then the lines 41-54 heredoc block (policy-rc.d stub #!/bin/sh + exit 101
#       + chmod 755, mkdir -p /root/build /root/localrepo, chmod o+x /root, chmod
#       755 /root/localrepo, deb [trusted=yes] file:/root/localrepo ./ into
#       supermox-local.list, dpkg-scanpackages . > Packages 2>/dev/null || true,
#       chmod 644 ... Packages ... || true, apt-get update, the EXACT nine-package
#       --no-install-recommends list in order, trailing apt-get update), then the
#       success banner "VM build environment ready (/root/build, /root/localrepo)."
#       and exit 0.
#
# Rule 14: bounded and OFFLINE. The script computes repo_root from
# `dirname $0/..`, so it is copied into a scratch repo layout under the
# gitignored build/ (build/test-vm-prepare-build/<name>/) and runs a STUB
# scripts/vm-ssh.sh: it never dials a VM, only RECORDS every remote() payload
# (args + stdin) under <scratch>/stub/ and answers canned results chosen by env
# toggles. trap-cleaned; no VM, no KVM, no sudo, no network, no /tmp.
#
# Rule 5/10: sysvinit only - the guard only replays what the script already
# does; the update-rc.d defaults and .depend.boot grep steps stay sysvinit. The
# stub never installs or names systemd for anything.
#
# Tamper self-tests prove non-vacuity and are reported; both run on scratch
# COPIES (scripts/vm-prepare-build.sh is never edited, md5 re-checked):
# (a) the .depend.boot grep is a load-bearing gate under `set -e`: with the
#     stubbed .depend.boot grep failing (STUB_DEPEND_RC=1) the real scratch copy
#     aborts (exit != 0, banner suppressed) before the heredoc block runs;
#     dropping the `grep -q networking /etc/init.d/.depend.boot` step makes the
#     copy wrongly reach the success banner (exit 0) despite the missing
#     .depend.boot;
# (b) the `|| true` on dpkg-scanpackages keeps a failing localrepo scan from
#     aborting the block: run with the block EXECUTED in a sandbox (absolute
#     /root /etc /usr rewritten under the scratch dir, PATH-stub dpkg-scanpackages
#     forced to fail, PATH-stub apt-get recording the reached install line), the
#     real block reaches the nine-package install and prints the banner; dropping
#     the `|| true` from dpkg-scanpackages aborts the block BEFORE the install
#     line (no banner).

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-prepare-build.sh"
IF_NETWORKING="init.d/networking"
IF_INTERFACES="config/network/interfaces"
IF_MODULES="config/modules-load.d/supermox.conf"
MD5_EXPECTED="cd235c4a4c82124707f9790187287740"

root="build/test-vm-prepare-build"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED"
  exit 1
fi
for f in "$IF_NETWORKING" "$IF_INTERFACES" "$IF_MODULES"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: shipped config $f is not on HEAD"
    exit 1
  fi
done

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""

# mk_skeleton <name>: a scratch repo layout holding a copy of the script, a copy
# of each shipped config the script cats into the VM (so repo_root resolves to
# the scratch dir), and a STUB scripts/vm-ssh.sh that records every remote()
# payload (args + stdin) under <scratch>/stub/ and answers canned results from
# env toggles. bin/ holds the optional PATH stubs installed on demand.
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/config/network" "$s/config/modules-load.d" \
    "$s/init.d" "$s/bin"
  cp "$SCRIPT" "$s/scripts/vm-prepare-build.sh"
  cp "$IF_NETWORKING" "$s/init.d/networking"
  cp "$IF_INTERFACES" "$s/config/network/interfaces"
  cp "$IF_MODULES" "$s/config/modules-load.d/supermox.conf"

  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
set -euo pipefail
# Records every remote() payload; emits canned answers chosen by env toggles.
cmd="${1:-}"
firstline="${cmd%%$'\n'*}"
printf '=== %s\n' "$firstline" >>"$STUB_LOG"
case "$cmd" in
  true)
    # wait-loop reachability: reachable by default, never reachable if
    # STUB_TRUE_RC is set non-zero.
    exit "${STUB_TRUE_RC:-0}"
    ;;
  "cat > /etc/init.d/networking")
    cat >"$STUB_DIR/payload-networking"
    exit 0
    ;;
  "chmod 755 /etc/init.d/networking")
    exit 0
    ;;
  "update-rc.d networking defaults")
    exit 0
    ;;
  "grep -q networking /etc/init.d/.depend.boot")
    exit "${STUB_DEPEND_RC:-0}"
    ;;
  "cat > /etc/network/interfaces")
    cat >"$STUB_DIR/payload-interfaces"
    exit 0
    ;;
  "mkdir -p /etc/modules-load.d")
    exit 0
    ;;
  "cat > /etc/modules-load.d/supermox.conf")
    cat >"$STUB_DIR/payload-modules"
    exit 0
    ;;
  "set -e"*)
    # the lines 41-54 heredoc block, passed as one command string.
    if [ -n "${STUB_EXEC_BLOCK:-}" ]; then
      # TAMPER (b): run the block in a sandbox, rewriting only the VM-only
      # absolute prefixes (/root /etc /usr) under $STUB_SANDBOX; dpkg-scanpackages
      # and apt-get are PATH stubs. This mirrors the VM's `bash -s`.
      sb="$STUB_SANDBOX"
      mkdir -p "$sb/root" "$sb/usr/sbin" "$sb/etc/apt/sources.list.d"
      printf '%s\n' "$cmd" \
        | sed -e "s#^/root#\/$sb/root#" -e "s#/root#/$sb/root#g" \
              -e "s#/etc#/$sb/etc#g" -e "s#/usr#/$sb/usr#g" \
        >"$STUB_DIR/block.rewritten"
      bash -c "$(cat "$STUB_DIR/block.rewritten")"
      exit $?
    fi
    printf '%s\n' "$cmd" >"$STUB_DIR/payload-block"
    exit 0
    ;;
  *)
    exit 0
    ;;
esac
STUB_VMSSH

  chmod +x "$s/scripts/vm-ssh.sh"
}

# run_case <name> [ENV=val ...]: run the scratch copy with the stub-first PATH;
# sets rc and out.
run_case() {
  local s="$checkout/$root/$1"
  shift
  rm -rf "$s/stub"
  mkdir -p "$s/stub"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      STUB_DIR="$s/stub" \
      STUB_LOG="$s/stub/remote.log" \
      STUB_SANDBOX="$s/sandbox" \
      "$@" \
      bash "$s/scripts/vm-prepare-build.sh" 2>&1
  )" || rc=$?
}

# line_of <file> <fixed string>: line number of the first match (empty if none).
line_of() {
  grep -n -F -m1 -- "$2" "$1" 2>/dev/null | cut -d: -f1
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (output: $out)"
  fi
}

check_rc_nonzero() {
  if [ "$rc" -eq 0 ]; then
    fail "$2: exit code 0, expected non-zero (output: $out)"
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

# ---------------------------------------------------------------------------
# (A1) the budget is 180 and the sleep step is 5 in the real (unedited) script.
if grep -qF -- '-ge 180' "$SCRIPT" && grep -qF -- 'FAIL: ssh not reachable within 180s' "$SCRIPT"; then
  ok "(A1) real script budgets the ssh wait at 180s"
else
  fail "(A1) real script does not budget the ssh wait at 180s"
fi
if grep -qF -- 'sleep 5' "$SCRIPT"; then
  ok "(A1) real script sleeps 5s between ssh attempts"
else
  fail "(A1) real script does not sleep 5s between ssh attempts"
fi

# (A2) never-reachable VM, budget reduced to -ge 1 for a deterministic (one-sleep)
# run: exact FAIL + exit 1 BEFORE any staging call is recorded.
mk_skeleton a
sed -i 's#-ge 180#-ge 1#' "$checkout/$root/a/scripts/vm-prepare-build.sh"
if grep -qF -- '-ge 180' "$checkout/$root/a/scripts/vm-prepare-build.sh" ||
  [ "$(grep -cF -- '-ge 1' "$checkout/$root/a/scripts/vm-prepare-build.sh")" -ne 1 ]; then
  fail "(A2) tamper did not reduce exactly the wait-loop budget to -ge 1"
fi
bash -n "$checkout/$root/a/scripts/vm-prepare-build.sh"
t0=$SECONDS
run_case a "STUB_TRUE_RC=1"
sleep_s=$((SECONDS - t0))
check_rc 1 "(A2) never-reachable exit code"
check_has "FAIL: ssh not reachable within 180s" "(A2) wait-loop FAIL line"
check_not_has "VM build environment ready" "(A2) never-reachable prints no success banner"
loga="$checkout/$root/a/stub/remote.log"
if [ -f "$loga" ] &&
  [ "$(grep -c '^=== true$' "$loga")" -ge 1 ] &&
  ! grep -E -q '^=== (cat|chmod|update-rc\.d|grep|mkdir|set)' "$loga"; then
  ok "(A2) never-reachable aborts before any staging call (stub log holds only wait attempts)"
else
  fail "(A2) never-reachable reached a staging call: $(cat "$loga" 2>/dev/null)"
fi
if [ "$sleep_s" -ge 4 ]; then
  ok "(A2) the wait loop slept a real 5s step (measured ${sleep_s}s before giving up)"
else
  fail "(A2) the wait loop did not sleep a 5s step (measured ${sleep_s}s)"
fi

# ---------------------------------------------------------------------------
# (B) all-good run: staging in contract order, payloads captured verbatim, the
# heredoc block, and the success banner exit 0.
mk_skeleton b
run_case b
check_rc 0 "(B) all-good exit code"
check_has "VM build environment ready (/root/build, /root/localrepo)." "(B) success banner"
check_not_has "FAIL:" "(B) all-good prints no FAIL"

stubb="$checkout/$root/b/stub"
for pair in "payload-networking:$IF_NETWORKING" \
  "payload-interfaces:$IF_INTERFACES" \
  "payload-modules:$IF_MODULES"; do
  pl="${pair%%:*}"; src="${pair#*:}"
  if [ ! -f "$stubb/$pl" ]; then
    fail "(B) $pl payload was not captured"
    continue
  fi
  src_md5=$(md5sum "$src" | awk '{print $1}')
  pl_md5=$(md5sum "$stubb/$pl" | awk '{print $1}')
  if [ "$src_md5" = "$pl_md5" ]; then
    ok "(B) $pl captured byte-identically from the shipped $src"
  else
    fail "(B) $pl payload drifted from $src ($src_md5 != $pl_md5)"
  fi
done

if grep -qF -- 'virtio_net' "$stubb/payload-modules"; then
  ok "(B) modules-load payload carries the virtio_net kmod"
else
  fail "(B) modules-load payload misses the virtio_net kmod"
fi

# heredoc block payload text assertions.
for want in \
  "export DEBIAN_FRONTEND=noninteractive" \
  'printf "#!/bin/sh\nexit 101\n" > /usr/sbin/policy-rc.d' \
  "chmod 755 /usr/sbin/policy-rc.d" \
  "mkdir -p /root/build /root/localrepo" \
  "chmod o+x /root" \
  "chmod 755 /root/localrepo" \
  'printf "deb [trusted=yes] file:/root/localrepo ./\n" > /etc/apt/sources.list.d/supermox-local.list' \
  "cd /root/localrepo && dpkg-scanpackages . > Packages 2>/dev/null || true" \
  "chmod 644 /root/localrepo/Packages 2>/dev/null || true" \
  "apt-get -y --no-install-recommends install build-essential libcrypt-dev devscripts equivs debhelper dpkg-dev git rsync lintian"; do
  if ! grep -qF -- "$want" "$stubb/payload-block"; then
    fail "(B) heredoc block payload misses: $want"
  fi
done
ok "(B) heredoc block: policy-rc.d exit 101 + build/localrepo modes + trusted=yes source + scanpackages || true + nine-package list captured"

# the exact nine-package install command appears verbatim (exact list + order).
if grep -qF -- 'apt-get -y --no-install-recommends install build-essential libcrypt-dev devscripts equivs debhelper dpkg-dev git rsync lintian' "$stubb/payload-block"; then
  ok "(B) nine --no-install-recommends packages named in exact order"
else
  fail "(B) nine-package install list not pinned verbatim"
fi

# trailing apt-get update: the LAST line of the block.
if tail -n1 "$stubb/payload-block" | grep -qxF -- 'apt-get update'; then
  ok "(B) trailing apt-get update is the last block line"
else
  fail "(B) block does not end with apt-get update"
fi

# policy-rc.d stub contents.
if grep -qF -- '#!/bin/sh' "$stubb/payload-block" && grep -qF -- 'exit 101' "$stubb/payload-block"; then
  ok "(B) policy-rc.d stub is #!/bin/sh + exit 101"
else
  fail "(B) policy-rc.d stub missing #!/bin/sh or exit 101"
fi

# contract order: wait, then the seven staging calls, then the block.
logb="$stubb/remote.log"
n_true=$(line_of "$logb" "=== true")
n_net=$(line_of "$logb" "=== cat > /etc/init.d/networking")
n_chmod=$(line_of "$logb" "=== chmod 755 /etc/init.d/networking")
n_urcd=$(line_of "$logb" "=== update-rc.d networking defaults")
n_dep=$(line_of "$logb" "=== grep -q networking /etc/init.d/.depend.boot")
n_ifaces=$(line_of "$logb" "=== cat > /etc/network/interfaces")
n_mkdir=$(line_of "$logb" "=== mkdir -p /etc/modules-load.d")
n_modules=$(line_of "$logb" "=== cat > /etc/modules-load.d/supermox.conf")
n_block=$(line_of "$logb" "=== set -e")
if [ -n "$n_true" ] && [ "$n_true" -eq 1 ] &&
  [ -n "$n_net" ] && [ -n "$n_chmod" ] && [ -n "$n_urcd" ] &&
  [ -n "$n_dep" ] && [ -n "$n_ifaces" ] && [ -n "$n_mkdir" ] &&
  [ -n "$n_modules" ] && [ -n "$n_block" ] &&
  [ "$n_net" -lt "$n_chmod" ] && [ "$n_chmod" -lt "$n_urcd" ] &&
  [ "$n_urcd" -lt "$n_dep" ] && [ "$n_dep" -lt "$n_ifaces" ] &&
  [ "$n_ifaces" -lt "$n_mkdir" ] && [ "$n_mkdir" -lt "$n_modules" ] &&
  [ "$n_modules" -lt "$n_block" ]; then
  ok "(B) staging runs in contract order (networking init, chmod, update-rc.d, depend.boot grep, interfaces, mkdir, modules-load, heredoc block)"
else
  fail "(B) staging command order wrong: $(tr '\n' '|' <"$logb")"
fi

# ---------------------------------------------------------------------------
# Tamper (a): the .depend.boot grep is a load-bearing gate under set -e.
# (1) real scratch copy + STUB_DEPEND_RC=1 -> aborts before the block/banner.
mk_skeleton tamper_a
run_case tamper_a "STUB_DEPEND_RC=1"
if [ "$rc" -ne 0 ] &&
  ! printf '%s\n' "$out" | grep -qF -- "VM build environment ready" &&
  [ ! -f "$checkout/$root/tamper_a/stub/payload-block" ]; then
  ok "tamper (a) baseline: the real copy aborts on a failing .depend.boot grep before the heredoc block"
else
  fail "tamper (a) baseline NOT holding: rc=$rc; output: $out"
fi
# (2) dropping the .depend.boot grep step makes the copy wrongly reach the banner.
ta="$checkout/$root/tamper_a/scripts/vm-prepare-build.sh"
sed -i "/grep -q networking \/etc\/init.d\/\.depend\.boot/d" "$ta"
if grep -qF -- 'grep -q networking /etc/init.d/.depend.boot' "$ta" ||
  [ "$(grep -cF -- 'grep -q networking' "$ta")" -ne 0 ]; then
  fail "(a) tamper did not remove exactly the .depend.boot grep step"
fi
bash -n "$ta"
run_case tamper_a "STUB_DEPEND_RC=1"
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qF -- "VM build environment ready (/root/build, /root/localrepo)."; then
  echo "TAMPER FLAGGED (a): without the .depend.boot grep step a missing /etc/init.d/.depend.boot no longer aborts set -e, and the copy wrongly reaches the success banner (exit 0)"
else
  fail "(a) tamper NOT flagged: rc=$rc; output: $out"
fi

# ---------------------------------------------------------------------------
# Tamper (b): the `|| true` on dpkg-scanpackages keeps a failing localrepo scan
# from aborting the block. The block is EXECUTED in a sandbox (absolute
# /root /etc /usr rewritten under scratch; PATH-stub dpkg-scanpackages forced to
# fail; PATH-stub apt-get recording whether the install line was reached).
# Install-stub and scanpackages-stub (installed at runtime on PATH).
mk_path_stubs() {
  local s="$checkout/$root/$1"
  cat >"$s/bin/dpkg-scanpackages" <<'STUB_SCAN'
#!/usr/bin/env bash
# force a failing localrepo scan; still create Packages so the redirect is real
printf 'Package: fake\n' >Packages
exit 1
STUB_SCAN
  cat >"$s/bin/apt-get" <<'STUB_APT'
#!/usr/bin/env bash
for a in "$@"; do
  if [ "$a" = install ]; then printf 'reached\n' >>"$APT_INSTALL_LOG"; fi
done
exit 0
STUB_APT
  chmod +x "$s/bin/dpkg-scanpackages" "$s/bin/apt-get"
}

# (1) real scratch copy + executed block + failing scanpackages -> reaches the
# install line and prints the banner (the `|| true` swallows the scan failure).
mk_skeleton tamper_b
mk_path_stubs tamper_b
run_case tamper_b "STUB_EXEC_BLOCK=1" "APT_INSTALL_LOG=$checkout/$root/tamper_b/stub/install.log"
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qF -- "VM build environment ready (/root/build, /root/localrepo)." &&
  [ -f "$checkout/$root/tamper_b/stub/install.log" ] &&
  [ "$(grep -c reached "$checkout/$root/tamper_b/stub/install.log")" -ge 1 ]; then
  ok "tamper (b) baseline: with the scanpackages \`|| true\`, the executed block survives the failing scan and reaches the nine-package install + banner"
else
  fail "tamper (b) baseline NOT holding: rc=$rc; output: $out"
fi
# (2) dropping the `|| true` from dpkg-scanpackages aborts before the install line.
tb="$checkout/$root/tamper_b/scripts/vm-prepare-build.sh"
sed -i 's#cd /root/localrepo && dpkg-scanpackages \. > Packages 2>/dev/null || true#cd /root/localrepo \&\& dpkg-scanpackages . > Packages 2>/dev/null#' "$tb"
if [ "$(grep -cF -- 'dpkg-scanpackages . > Packages 2>/dev/null || true' "$tb")" -ne 0 ] ||
  [ "$(grep -cF -- '|| true' "$tb")" -ne 1 ]; then
  fail "(b) tamper did not remove exactly the dpkg-scanpackages || true"
fi
bash -n "$tb"
run_case tamper_b "STUB_EXEC_BLOCK=1" "APT_INSTALL_LOG=$checkout/$root/tamper_b/stub/install.log"
if [ "$rc" -ne 0 ] &&
  ! printf '%s\n' "$out" | grep -qF -- "VM build environment ready" &&
  [ ! -f "$checkout/$root/tamper_b/stub/install.log" ]; then
  echo "TAMPER FLAGGED (b): without the dpkg-scanpackages \`|| true\`, a failing localrepo scan aborts the executed block before the apt-get install line (no banner)"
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
echo "OK: scripts/vm-prepare-build.sh contracts pinned (A wait loop budget 180 + sleep 5 + never-reachable FAIL exit 1 before staging, B seven staging calls in contract order + byte-identical init.d/networking, interfaces and modules-load payloads + heredoc block policy-rc.d exit 101 / build+localrepo modes / trusted=yes source / scanpackages || true / nine-package --no-install-recommends / trailing apt-get update + success banner exit 0) + tamper (a) .depend.boot grep is a load-bearing set -e gate, (b) scanpackages || true keeps the executed block reaching the install line; offline via scratch layout + stub vm-ssh recording payloads, trap-cleaned, no VM/KVM/sudo/network/tmp"
