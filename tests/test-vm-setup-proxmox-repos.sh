#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-setup-proxmox-repos.sh (f404).
# `git ls-tree -r --name-only HEAD | grep -c test-vm-setup-proxmox-repos`
# prints 0: this script has no test on any ref, so this is a fresh contract
# test, not a re-guard. It pins the contracts read from the script source
# (scripts/vm-setup-proxmox-repos.sh is NOT edited; its md5
# df79e044baebf01706c9191e3c1c8e19 is re-checked at the end):
#   (A) missing sshpass -> "ERROR: sshpass is not installed" exit 1, fires
#       BEFORE the ssh wait loop (the stub is never reached);
#   (B) missing pin_file (packaging/supermox-ve/etc/apt/preferences.d/
#       supermox-origins) -> "ERROR: missing <pin_file>: the build VM needs
#       the SuperMox origin pins" exit 1; the wait ran but no pin push, no
#       version-pins removal and no remote setup ran;
#   (C) the payloads: the script reaches the VM only through remote() =
#       scripts/vm-ssh.sh, so a stub vm-ssh RECORDS every payload instead of
#       touching a real /etc: the supermox-origins stdin is byte-identical to
#       the shipped conffile, the script REMOVES any leftover
#       /etc/apt/preferences.d/supermox-vm-version-pins (SuperMox ships no
#       version holds - docs/notes/supermox-track-current-proxmox.md), and the
#       captured remote setup (the lines 29-76 heredoc, also left at
#       build/vm-setup-proxmox-repos.remote.sh) carries
#       the proxmox.list signed-by pve + devel trixie lines, the pve.list rm,
#       the supermox-rust-excalibur stanzas (Pin-Priority 50 / 990 / 995,
#       Pin: release n=excalibur, Pin: origin download.proxmox.com) and the
#       excalibur-rust.list; the remote commands run in contract order;
#   (D) the PASS/FAIL block (lines 106-147) driven by canned stub answers:
#       all-good -> four PASS pairs + success banner, exit 1 on any FAIL;
#       flip ONE at a time: systemd candidate not (none); pve-qemu-kvm/lxc-pve
#       apt-get -s fails; librust-proxmox-log-dev apt-get -s fails;
#       libpve-network-perl candidate older than 1.6.11 (api-perl stays
#       >= 1.6.11 PASS); the remote
#       setup script itself fails -> "FAIL: apt repository setup" exit 1
#       before any probe line; a failing systemd probe (remote error) is
#       caught by `|| true`, reported as FAIL and the aggregate still runs.
#
# Rule 14: bounded and OFFLINE. The script computes repo_root from
# `dirname $0/..`, so it is copied into a scratch repo layout under the
# gitignored build/ (build/test-vm-setup-proxmox-repos/<name>/) and runs the
# scratch STUB scripts/vm-ssh.sh: it never dials a VM, only records payloads
# and emits canned apt-cache / apt-get -s answers chosen by env toggles. A
# PATH-stub sshpass (present) and a coreutils-only PATH without sshpass
# (absent) toggle the gate. trap-cleaned; no VM, no KVM, no sudo, no network,
# no /tmp.
#
# Rule 5/10: sysvinit only - the guard only greps the candidate lines the
# script already probes; it never installs or names systemd for anything.
#
# Tamper self-tests prove non-vacuity and are reported; both run on scratch
# COPIES (scripts/vm-setup-proxmox-repos.sh is never edited, md5 re-checked):
# (a) dropping the systemd probe's `|| true` makes a failing remote probe
#     abort the run BEFORE the aggregate (no later PASS line, exit 7);
# (b) dropping the dpkg --compare-versions >= 1.6.11 check (any non-empty
#     Candidate matches) wrongly PASSes an older candidate and exits 0.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-setup-proxmox-repos.sh"
PINFILE="packaging/supermox-ve/etc/apt/preferences.d/supermox-origins"
MD5_EXPECTED="df79e044baebf01706c9191e3c1c8e19"

root="build/test-vm-setup-proxmox-repos"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED"
  exit 1
fi
if [ ! -f "$PINFILE" ]; then
  echo "FAIL: the shipped origin-pins conffile $PINFILE is not on HEAD"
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

# mk_skeleton <name>: a scratch repo layout holding a copy of the script, the
# shipped pin conffile under packaging/, a stub scripts/vm-ssh.sh (records
# every remote payload under <scratch>/stub/ and answers apt-cache /
# apt-get -s from canned env values) and a PATH stub bin/sshpass.
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/packaging/supermox-ve/etc/apt/preferences.d"
  cp "$SCRIPT" "$s/scripts/vm-setup-proxmox-repos.sh"
  cp "$PINFILE" "$s/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins"

  cat >"$s/scripts/vm-ssh.sh" <<'STUB_VMSSH'
#!/usr/bin/env bash
set -euo pipefail
# Records every remote() payload; emits canned answers chosen by env toggles.
cmd="${1:-}"
printf '=== %s\n' "$cmd" >>"$STUB_LOG"
case "$cmd" in
  true)
    exit 0
    ;;
  "install -d /etc/apt/preferences.d && install -m 0644 /dev/stdin /etc/apt/preferences.d/supermox-origins")
    cat >"$STUB_DIR/payload-supermox-origins"
    exit 0
    ;;
  "rm -f /etc/apt/preferences.d/supermox-vm-version-pins")
    exit 0
    ;;
  "bash -s")
    cat >"$STUB_DIR/payload-remote-setup"
    exit "${STUB_SETUP_RC:-0}"
    ;;
  dpkg\ --compare-versions\ *)
    # The real dpkg answers, so the fake behaves exactly like the VM's.
    eval "$cmd"
    exit $?
    ;;
  "apt-cache policy systemd")
    if [ -n "${STUB_SYSTEMD_PROBE_RC:-}" ]; then
      exit "$STUB_SYSTEMD_PROBE_RC"
    fi
    printf 'systemd:\n  Installed: none\n  Candidate: %s\n' "${STUB_SYSTEMD_CANDIDATE:-1 257.13-1~deb13u1}"
    exit 0
    ;;
  "apt-cache policy libpve-network-perl")
    printf 'libpve-network-perl:\n  Installed: none\n  Candidate: %s\n' "${STUB_NETWORK_PERL_CANDIDATE:-1.6.15-1}"
    exit 0
    ;;
  "apt-cache policy libpve-network-api-perl")
    printf 'libpve-network-api-perl:\n  Installed: none\n  Candidate: %s\n' "${STUB_NETWORK_API_CANDIDATE:-1.6.15-1}"
    exit 0
    ;;
  "apt-get -s install pve-qemu-kvm lxc-pve")
    exit "${STUB_PVE_QEMU_RC:-0}"
    ;;
  "apt-get -s install librust-proxmox-log-dev")
    exit "${STUB_RUST_LOG_RC:-0}"
    ;;
  *)
    exit 0
    ;;
esac
STUB_VMSSH

  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
exit 0
STUB_SSHPASS

  chmod +x "$s/scripts/vm-ssh.sh" "$s/bin/sshpass"
}

# run_case <name> [ENV=val ...]: run the scratch copy with the stub-first
# PATH; sets rc and out.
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
      "$@" \
      bash "$s/scripts/vm-setup-proxmox-repos.sh" 2>&1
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
# (A) missing sshpass -> ERROR exit 1 BEFORE the ssh wait loop.
mk_skeleton a
mkdir -p "$checkout/$root/a/nobin"
ln -sf /usr/bin/dirname "$checkout/$root/a/nobin/dirname"
ln -sf /usr/bin/pwd "$checkout/$root/a/nobin/pwd"
rc=0
out="$(
  env PATH="$checkout/$root/a/nobin" \
    STUB_DIR="$checkout/$root/a/stub" \
    STUB_LOG="$checkout/$root/a/stub/remote.log" \
    /bin/bash "$checkout/$root/a/scripts/vm-setup-proxmox-repos.sh" 2>&1
)" || rc=$?
check_rc 1 "(A) missing sshpass exit code"
check_has "ERROR: sshpass is not installed" "(A) missing sshpass reported"
if [ ! -e "$checkout/$root/a/stub/remote.log" ]; then
  ok "(A) missing sshpass exits before the ssh wait loop (stub never reached)"
else
  fail "(A) missing sshpass still reached the VM stub: $(cat "$checkout/$root/a/stub/remote.log")"
fi

# (B) missing pin_file -> ERROR exit 1 after the wait, before any pin push.
mk_skeleton b
rm "$checkout/$root/b/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins"
run_case b
check_rc 1 "(B) missing pin_file exit code"
check_has "ERROR: missing $checkout/$root/b/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins: the build VM needs the SuperMox origin pins" "(B) missing pin_file reported"
if printf '%s\n' "$out" | grep -qF -- "=== install" ||
  [ -e "$checkout/$root/b/stub/payload-supermox-origins" ] ||
  [ -e "$checkout/$root/b/stub/payload-remote-setup" ]; then
  fail "(B) missing pin_file still pushed pins or ran the remote setup"
else
  ok "(B) missing pin_file exits before any pin push or remote setup"
fi

# ---------------------------------------------------------------------------
# (C) all-good run: payloads captured verbatim, contract order, exit 0.
mk_skeleton c
run_case c "STUB_SYSTEMD_CANDIDATE=(none)"
check_rc 0 "(C) all-good exit code"
check_has "PASS: apt-cache policy systemd candidate is (none)" "(C) systemd blocked PASS"
check_has "PASS: apt-get -s install pve-qemu-kvm lxc-pve" "(C) pve-qemu-kvm/lxc-pve PASS"
check_has "PASS: apt-get -s install librust-proxmox-log-dev" "(C) librust-proxmox-log-dev PASS"
check_has "PASS: apt-cache policy libpve-network-perl candidate 1.6.15-1 is new enough (>= 1.6.11)" "(C) libpve-network-perl >= 1.6.11 PASS"
check_has "PASS: apt-cache policy libpve-network-api-perl candidate 1.6.15-1 is new enough (>= 1.6.11)" "(C) libpve-network-api-perl >= 1.6.11 PASS"
check_has "Proxmox repos configured (pve + devel trixie); Devuan/local win, systemd blocked." "(C) success banner"
check_not_has "FAIL:" "(C) all-good prints no FAIL"

stubc="$checkout/$root/c/stub"
pin_md5=$(md5sum "$PINFILE" | awk '{print $1}')
push_md5=$(md5sum "$stubc/payload-supermox-origins" | awk '{print $1}')
if [ "$pin_md5" = "$push_md5" ]; then
  ok "(C) supermox-origins pushed byte-identical to the shipped conffile"
else
  fail "(C) supermox-origins payload drifted from $PINFILE"
fi
if [ -e "$stubc/payload-vm-version-pins" ]; then
  fail "(C) the script still pushes a version-pins payload (SuperMox ships no version holds)"
else
  ok "(C) no version-pins payload is pushed (no version holds shipped)"
fi
for want in \
  "KEY_URL='https://enterprise.proxmox.com/debian/proxmox-archive-keyring-trixie.gpg'" \
  "KEY_PATH='/usr/share/keyrings/proxmox-archive-keyring.gpg'" \
  "deb [signed-by=%s] http://download.proxmox.com/debian/pve trixie pve-no-subscription" \
  "deb [signed-by=%s] http://download.proxmox.com/debian/devel trixie main" \
  "> /etc/apt/sources.list.d/proxmox.list" \
  "rm -f /etc/apt/sources.list.d/pve.list" \
  "cat > /etc/apt/preferences.d/supermox-rust-excalibur" \
  "Pin: release n=excalibur" \
  "Pin-Priority: 50" \
  "Package: librust-* dh-cargo" \
  "Pin-Priority: 990" \
  "Pin: origin download.proxmox.com" \
  "Pin-Priority: 995" \
  "printf 'deb http://deb.devuan.org/merged excalibur main\\n' > /etc/apt/sources.list.d/excalibur-rust.list" \
  "apt-get update"; do
  if ! grep -qF -- "$want" "$stubc/payload-remote-setup"; then
    fail "(C) remote setup payload misses: $want"
  fi
done
ok "(C) proxmox.list signed-by + excalibur-rust.list + rust excalibur pins (50/990/995) captured, not executed on real /etc"
if [ -s "$checkout/$root/c/build/vm-setup-proxmox-repos.remote.sh" ] &&
  cmp -s "$checkout/$root/c/build/vm-setup-proxmox-repos.remote.sh" "$stubc/payload-remote-setup"; then
  ok "(C) the remote setup heredoc is staged at build/vm-setup-proxmox-repos.remote.sh and fed to bash -s"
else
  fail "(C) remote setup heredoc not staged/fed verbatim"
fi
logc="$stubc/remote.log"
n_true=$(line_of "$logc" "=== true")
n_origins=$(line_of "$logc" "=== install -d /etc/apt/preferences.d && install -m 0644 /dev/stdin /etc/apt/preferences.d/supermox-origins")
n_verpins=$(line_of "$logc" "=== rm -f /etc/apt/preferences.d/supermox-vm-version-pins")
n_setup=$(line_of "$logc" "=== bash -s")
n_pol=$(line_of "$logc" "=== apt-cache policy systemd")
n_qemu=$(line_of "$logc" "=== apt-get -s install pve-qemu-kvm lxc-pve")
n_rust=$(line_of "$logc" "=== apt-get -s install librust-proxmox-log-dev")
n_perl=$(line_of "$logc" "=== apt-cache policy libpve-network-perl")
n_api=$(line_of "$logc" "=== apt-cache policy libpve-network-api-perl")
if [ -n "$n_true" ] && [ "$n_true" -eq 1 ] &&
  [ -n "$n_origins" ] && [ -n "$n_verpins" ] && [ -n "$n_setup" ] &&
  [ -n "$n_pol" ] && [ -n "$n_qemu" ] && [ -n "$n_rust" ] &&
  [ -n "$n_perl" ] && [ -n "$n_api" ] &&
  [ "$n_true" -lt "$n_origins" ] && [ "$n_origins" -lt "$n_verpins" ] &&
  [ "$n_verpins" -lt "$n_setup" ] && [ "$n_setup" -lt "$n_pol" ] &&
  [ "$n_pol" -lt "$n_qemu" ] && [ "$n_qemu" -lt "$n_rust" ] &&
  [ "$n_rust" -lt "$n_perl" ] && [ "$n_perl" -lt "$n_api" ]; then
  ok "(C) remote commands run in contract order (wait, origins pin, version-pins rm, setup, four probes)"
else
  fail "(C) remote command order wrong: $logc"
fi

# ---------------------------------------------------------------------------
# (D) flip ONE canned answer at a time -> the matching FAIL line + exit 1.
mk_skeleton d
run_case d "STUB_SYSTEMD_CANDIDATE=257.13-1~deb13u1"
check_rc 1 "(D1) systemd candidate not (none) exit code"
check_has "FAIL: apt-cache policy systemd candidate is not (none)" "(D1) systemd FAIL line"
check_has "PASS: apt-get -s install pve-qemu-kvm lxc-pve" "(D1) other probes keep PASSing"
check_has "PASS: apt-cache policy libpve-network-perl candidate 1.6.15-1 is new enough (>= 1.6.11)" "(D1) network-perl >= 1.6.11 PASS survives"
check_not_has "PASS: apt-cache policy systemd candidate is (none)" "(D1) no systemd PASS line"
check_not_has "Proxmox repos configured" "(D1) aggregate FAIL prints no success banner"

mk_skeleton e
run_case e "STUB_SYSTEMD_CANDIDATE=(none)" "STUB_PVE_QEMU_RC=100"
check_rc 1 "(D2) pve-qemu-kvm/lxc-pve apt-get -s fails exit code"
check_has "FAIL: apt-get -s install pve-qemu-kvm lxc-pve" "(D2) pve-qemu-kvm FAIL line"
check_has "PASS: apt-cache policy systemd candidate is (none)" "(D2) systemd PASS survives"
check_has "PASS: apt-get -s install librust-proxmox-log-dev" "(D2) librust PASS survives"

mk_skeleton f
run_case f "STUB_SYSTEMD_CANDIDATE=(none)" "STUB_RUST_LOG_RC=100"
check_rc 1 "(D3) librust-proxmox-log-dev apt-get -s fails exit code"
check_has "FAIL: apt-get -s install librust-proxmox-log-dev" "(D3) librust FAIL line"
check_has "PASS: apt-get -s install pve-qemu-kvm lxc-pve" "(D3) pve-qemu-kvm PASS survives"

mk_skeleton g
run_case g "STUB_SYSTEMD_CANDIDATE=(none)" "STUB_NETWORK_PERL_CANDIDATE=1.6.8-1"
check_rc 1 "(D4) libpve-network-perl candidate 1.6.8 exit code"
check_has "FAIL: apt-cache policy libpve-network-perl candidate (1.6.8-1) is older than 1.6.11" "(D4) libpve-network-perl FAIL line"
check_has "PASS: apt-cache policy libpve-network-api-perl candidate 1.6.15-1 is new enough (>= 1.6.11)" "(D4) api-perl 1.6.15 PASS survives"
check_not_has "PASS: apt-cache policy libpve-network-perl" "(D4) no PASS line for the older candidate"

mk_skeleton h
run_case h "STUB_SETUP_RC=1"
check_rc 1 "(D5) remote setup fails exit code"
check_has "FAIL: apt repository setup (keyring, sources, pins, apt-get update)" "(D5) setup FAIL line"
check_not_has "apt-cache policy systemd" "(D5) setup failure skips every probe"
check_not_has "Proxmox repos configured" "(D5) setup failure prints no success banner"

mk_skeleton i
run_case i "STUB_SYSTEMD_PROBE_RC=7"
check_rc 1 "(D6) failing systemd probe exit code"
check_has "FAIL: apt-cache policy systemd candidate is not (none)" "(D6) probe error reported as FAIL"
check_has "PASS: apt-get -s install pve-qemu-kvm lxc-pve" "(D6) \`|| true\` keeps the aggregate running"

# ---------------------------------------------------------------------------
# Tamper (a): drop the systemd probe's `|| true` -> a failing remote probe
# aborts before the aggregate.
ta="$checkout/$root/tamper_a"
mk_skeleton tamper_a
sed -i "s#'apt-cache policy systemd' 2>/dev/null || true#'apt-cache policy systemd' 2>/dev/null#" "$ta/scripts/vm-setup-proxmox-repos.sh"
if grep -qF -- "'apt-cache policy systemd' 2>/dev/null || true" "$ta/scripts/vm-setup-proxmox-repos.sh" ||
  [ "$(grep -cF -- ' || true' "$ta/scripts/vm-setup-proxmox-repos.sh")" -ne 1 ]; then
  fail "(a) tamper did not remove exactly the systemd probe's || true"
fi
bash -n "$ta/scripts/vm-setup-proxmox-repos.sh"
run_case tamper_a "STUB_SYSTEMD_PROBE_RC=7"
if [ "$rc" -eq 7 ] &&
  ! printf '%s\n' "$out" | grep -qF -- "FAIL: apt-cache policy systemd candidate is not (none)" &&
  ! printf '%s\n' "$out" | grep -qF -- "PASS: apt-get -s install pve-qemu-kvm lxc-pve" &&
  ! printf '%s\n' "$out" | grep -qF -- "Proxmox repos configured"; then
  echo "TAMPER FLAGGED (a): without the systemd probe's || true a failing remote probe aborts the run before the aggregate (exit 7, no later PASS)"
else
  fail "(a) tamper NOT flagged: rc=$rc; output: $out"
fi

# Tamper (b): drop the dpkg --compare-versions >= 1.6.11 check (any non-empty
# Candidate matches) -> an older 1.6.8-1 candidate is wrongly PASSed.
tb="$checkout/$root/tamper_b"
mk_skeleton tamper_b
sed -i -e '/remote "dpkg --compare-versions/d' \
  -e 's/!= "(none)" \] && \\$/!= "(none)" ]; then/' "$tb/scripts/vm-setup-proxmox-repos.sh"
if grep -qF -- 'dpkg --compare-versions' "$tb/scripts/vm-setup-proxmox-repos.sh"; then
  fail "(b) tamper left a dpkg --compare-versions clause"
fi
if ! grep -qF -- '[ "$cand" != "(none)" ]; then' "$tb/scripts/vm-setup-proxmox-repos.sh"; then
  fail "(b) tamper did not close the if condition with '; then'"
fi
bash -n "$tb/scripts/vm-setup-proxmox-repos.sh"
run_case tamper_b "STUB_SYSTEMD_CANDIDATE=(none)" "STUB_NETWORK_PERL_CANDIDATE=1.6.8-1" "STUB_NETWORK_API_CANDIDATE=1.6.8-1"
if [ "$rc" -eq 0 ] &&
  printf '%s\n' "$out" | grep -qF -- "PASS: apt-cache policy libpve-network-perl candidate 1.6.8-1 is new enough (>= 1.6.11)" &&
  printf '%s\n' "$out" | grep -qF -- "PASS: apt-cache policy libpve-network-api-perl candidate 1.6.8-1 is new enough (>= 1.6.11)" &&
  printf '%s\n' "$out" | grep -qF -- "Proxmox repos configured"; then
  echo "TAMPER FLAGGED (b): without the dpkg --compare-versions >= 1.6.11 check an older 1.6.8-1 candidate is wrongly PASSed and the run exits 0 with the success banner"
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
echo "OK: scripts/vm-setup-proxmox-repos.sh contracts pinned (A missing-sshpass exit before the wait, B missing pin_file exit, C captured proxmox.list signed-by + excalibur-rust + 50/990/995 rust pins, version-pins leftover removed + command order, D all-good PASS/banner + one-flip-at-a-time FAIL + exit 1) + tamper (a)/(b) flagged; offline via scratch layout + stub vm-ssh recording payloads with canned apt answers, trap-cleaned, no VM/KVM/sudo/network/tmp"
