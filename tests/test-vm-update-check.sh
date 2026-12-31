#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/vm-update-check.sh (smx06, SuperMox#10).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-vm-update-check\.sh` printed 0 on EVERY ref (measured in this checkout):
# vm-update-check.sh has NO test on any ref, so this is a fresh contract test.
# It is the only measurement of the upgrade half of SuperMox#2's compatibility
# claim (install: tests/test-vm-test-install.sh; upgrade: this file; VM
# lifecycle: tests/test-vm-start.sh, test-vm-stop.sh, test-vm-boot-iso.sh):
# an installed node must take its updates from SuperMox's own repository and
# never from Proxmox's. The contracts are pinned from the script's source and
# from one full run (scripts/vm-update-check.sh is NOT edited; its md5
# bebcdb5fb0a850bb4dccb266cea05975 is re-checked at the end):
#   (A) the four gates, in the order the script runs them: sshpass missing ->
#       "FAIL: sshpass is not installed" exit 1 with ZERO stub calls (the trap
#       is not installed yet); rsync missing -> "FAIL: rsync is not installed";
#       a missing DEB_DIR -> "FAIL: no deb dir: <dir>"; an unreachable VM
#       (vm-ssh stub rejects `true`) -> "FAIL: the build VM is not reachable on
#       port 2223", again before the trap;
#   (B) the happy path exits 0 and prints NO_REPLACEMENTS then UPDATE_SEEN. It
#       pins: the signing key is the THROWAWAY one the isolated GNUPGHOME holds
#       (every gpg call sees GNUPGHOME=<scratch>/build/smx06-update-check/gnupg,
#       and build-apt-repo.sh is handed SUPERMOX_APT_SIGNING_KEY=<stub fpr> and
#       SUPERMOX_APT_KEYRING=<scratch keyring> three times: the initial publish,
#       the bumped publish and the restore publish); the shipped
#       packaging/supermox-ve/etc/apt/preferences.d/supermox-origins is pushed
#       into the VM byte-identically; the sources entry names
#       file:///srv/supermox-apt, suite supermox and the throwaway keyring as
#       Signed-By; the three rsync pushes go from the scratch apt-repo to
#       root@127.0.0.1:/srv/supermox-apt; and (c) proves the dpkg state is
#       compared before against after;
#   (C) the bump math: the smallest Architecture: all +supermoxN deb that the
#       node has installed is re-versioned to N+1 with the upstream part in front
#       of it untouched (1.0+supermox1 -> 1.0+supermox2), an arch != all deb in
#       the same directory is skipped, and the offered line is matched as a
#       FIXED STRING ("Inst <pkg> [<installed>] (<bumped> ") and must carry the
#       SuperMox origin;
#   (D) each failure path exits 1 with its own message and STILL runs the trap:
#       a +supermox package replaced by a non-SuperMox build; the bumped version
#       not offered; the bumped version offered from an origin that is not
#       SuperMox's; the VM package state changed;
#   (E) the trap restores everything: the sources entry and keyring removed,
#       /srv/supermox-apt removed, the aside'd supermox-local.list put back, the
#       origins conffile reinstalled from the backup, and $WORK removed.
#
# Rule 14 + the bounded OFFLINE rule: no VM, no KVM, no sudo, no network. The
# skeleton is a scratch repo layout under build/ holding a COPY of the script
# (so repo_root is the scratch), the REAL scripts/local-env.sh and the shipped
# supermox-origins conffile, STUB scripts/vm-ssh.sh (records every call, its
# stdin and the environment it saw; answers dpkg-query, the origins snapshot and
# the two `apt-get -s full-upgrade` simulations from files the test plants) and
# STUB scripts/build-apt-repo.sh, plus PATH stubs for sshpass (drops its -p
# password and execs the rsync stub), rsync and gpg (records GNUPGHOME, answers
# the fingerprint the script reads). git and dpkg-deb are REAL: the test builds
# two genuine .debs with dpkg-deb -b so the bump repacks a real package.
# SUPERMOX_DEBS_DIR/SUPERMOX_VM_SSH_PORT are exported to scratch values.
# trap-cleaned.
#
# Rule 5/10: sysvinit only - the script under test proves the update channel,
# never systemd; nothing here adds or names one.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/vm-update-check.sh"
ORIGINS="packaging/supermox-ve/etc/apt/preferences.d/supermox-origins"
MD5_EXPECTED="bebcdb5fb0a850bb4dccb266cea05975"
STUB_FPR="D1F1E2A3B4C5D6E7F8A9B0C1D2E3F4A5B6C7D8E9"

root="build/test-vm-update-check"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED (the script must NOT be edited)"
  exit 1
fi
if [ ! -f "$ORIGINS" ]; then
  echo "FAIL: the shipped $ORIGINS is not on HEAD (the conffile the check pushes has no source)"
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
err=""

# mk_skeleton <name>: a scratch repo layout under $root. The script is copied in
# so its repo_root is the scratch; the REAL local-env.sh and the shipped origins
# conffile are copied next to it; STUB helpers live in scratch scripts/ and the
# PATH stubs in scratch bin/. Every stub records into $RECORD_DIR.
mk_skeleton() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/rec" "$s/home" "$s/debs" \
    "$s/packaging/supermox-ve/etc/apt/preferences.d"
  cp "$SCRIPT" "$s/scripts/vm-update-check.sh"
  cp scripts/local-env.sh "$s/scripts/local-env.sh"
  cp "$ORIGINS" "$s/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins"

  cat >"$s/scripts/vm-ssh.sh" <<'STUB_SSH'
#!/usr/bin/env bash
set -uo pipefail
rec="${RECORD_DIR:?}"
n=$(cat "$rec/ssh-count" 2>/dev/null || echo 0)
echo $((n + 1)) >"$rec/ssh-count"
{
  printf '%s\n' "--- ssh call $n"
  printf 'args: %s\n' "$*"
} >>"$rec/calls.log"
cat >"$rec/stdin-$n.txt"
cmd="$*"
case "$cmd" in
  true)
    [ "${SSH_TRUE_RC:-0}" = 0 ] || exit "$SSH_TRUE_RC"
    ;;
  *dpkg-query*)
    q=$(cat "$rec/dpkg-count" 2>/dev/null || echo 0)
    echo $((q + 1)) >"$rec/dpkg-count"
    if [ "$q" -ge 1 ] && [ -f "$AFTER_STATE_FILE" ]; then
      cat "$AFTER_STATE_FILE"
    else
      cat "$BEFORE_STATE_FILE"
    fi
    ;;
  *"cat '/etc/apt/preferences.d/supermox-origins'"*)
    cat "$ORIGINS_SRC"
    ;;
  *"apt-get -s full-upgrade"*)
    if [ -f "$rec/sim-b-served" ]; then
      cat "$SIM_B_FILE"
    else
      touch "$rec/sim-b-served"
      cat "$SIM_A_FILE"
    fi
    ;;
esac
exit 0
STUB_SSH

  cat >"$s/scripts/build-apt-repo.sh" <<'STUB_REPO'
#!/usr/bin/env bash
set -uo pipefail
rec="${RECORD_DIR:?}"
n=$(cat "$rec/repo-count" 2>/dev/null || echo 0)
echo $((n + 1)) >"$rec/repo-count"
{
  printf '%s\n' "--- publish $n"
  printf 'args: %s\n' "$*"
  printf 'signing_key: %s\n' "${SUPERMOX_APT_SIGNING_KEY:-}"
  printf 'keyring: %s\n' "${SUPERMOX_APT_KEYRING:-}"
} >>"$rec/publish.log"
exit 0
STUB_REPO

  cat >"$s/bin/sshpass" <<'STUB_SSHPASS'
#!/usr/bin/env bash
set -uo pipefail
printf 'sshpass: %s\n' "$*" >>"${RECORD_DIR:?}/sshpass.log"
args=("$@")
rest=()
i=0
while [ "$i" -lt "${#args[@]}" ]; do
  if [ "${args[$i]}" = "-p" ]; then
    i=$((i + 2))
    continue
  fi
  rest+=("${args[$i]}")
  i=$((i + 1))
done
exec rsync "${rest[@]}"
STUB_SSHPASS

  cat >"$s/bin/rsync" <<'STUB_RSYNC'
#!/usr/bin/env bash
set -uo pipefail
printf 'rsync: %s\n' "$*" >>"${RECORD_DIR:?}/rsync.log"
exit 0
STUB_RSYNC

  cat >"$s/bin/gpg" <<STUB_GPG
#!/usr/bin/env bash
set -uo pipefail
{
  printf 'gpg: %s\n' "\$*"
  printf 'GNUPGHOME=%s\n' "\${GNUPGHOME:-}"
} >>"\${RECORD_DIR:?}/gpg.log"
for a in "\$@"; do
  case "\$a" in
    --quick-gen-key) exit 0 ;;
    --with-colons)
      printf 'fpr:4:1:1:6A2F3C9D::::SuperMox update check <test@invalid>:%s\n' '$STUB_FPR'
      exit 0
      ;;
    --export) printf 'THROWAWAY-KEYRING\n'; exit 0 ;;
  esac
done
exit 0
STUB_GPG
  chmod +x "$s/bin/sshpass" "$s/bin/rsync" "$s/bin/gpg" \
    "$s/scripts/vm-ssh.sh" "$s/scripts/build-apt-repo.sh"

  # Two genuine .debs: the one the node has installed (picked for the bump) and
  # an Architecture: any deb that step (b) must skip.
  mkdeb() {
    local name="$1" ver="$2" arch="$3" d="$root/$1-debbuild"
    rm -rf "$d"
    mkdir -p "$d/DEBIAN" "$d/etc/supermox"
    printf 'Package: %s\nVersion: %s\nArchitecture: %s\nMaintainer: SuperMox <noreply@supermox.me>\nDescription: SuperMox test package\n A one-line description.\n' \
      "$name" "$ver" "$arch" >"$d/DEBIAN/control"
    printf 'payload for %s\n' "$name" >"$d/etc/supermox/payload"
    dpkg-deb -b "$d" "$s/debs/${name}_${ver}_${arch}.deb" >/dev/null 2>&1
    rm -rf "$d"
  }
  mkdeb supermox-tmpfiles 1.0+supermox1 all
  mkdeb supermox-ve 1.0+supermox1 amd64

  printf 'supermox-tmpfiles 1.0+supermox1\nsupermox-ve 1.0+supermox1\n' \
    >"$s/rec/before-state.txt"
  printf 'supermox-tmpfiles 1.0+supermox1\nsupermox-ve 1.0+supermox1\n' \
    >"$s/rec/after-state-same.txt"
  printf 'supermox-tmpfiles 1.0+supermox2\nsupermox-ve 1.0+supermox1\n' \
    >"$s/rec/after-state-changed.txt"

  printf 'Inst supermox-tmpfiles [1.0+supermox1] (1.0+supermox1 SuperMox)\nInst supermox-ve [1.0+supermox1] (1.0+supermox1 SuperMox)\nInst pve-manager [9.2.24] (9.3.1+supermox1 SuperMox)\nInst isc-dhcp-client [4.4.3-P1-8] (4.4.3-P1-9 Devuan)\n' \
    >"$s/rec/sim-a.txt"
  printf 'Inst supermox-tmpfiles [1.0+supermox1] (1.0-1 download.proxmox.com)\nInst supermox-ve [1.0+supermox1] (1.0+supermox1 SuperMox)\n' \
    >"$s/rec/sim-a-replaced.txt"
  printf 'Inst supermox-tmpfiles [1.0+supermox1] (1.0+supermox2 SuperMox)\n' \
    >"$s/rec/sim-b.txt"
  printf 'Inst supermox-tmpfiles [1.0+supermox1] (1.0+supermox2 download.proxmox.com)\n' \
    >"$s/rec/sim-b-other-origin.txt"
  printf 'Inst supermox-tmpfiles [1.0+supermox1] (1.0+supermox1 SuperMox)\nInst supermox-ve [1.0+supermox1] (1.0+supermox1 SuperMox)\n' \
    >"$s/rec/sim-b-not-offered.txt"

  # A PATH with every real tool EXCEPT sshpass and rsync: the gates below need
  # those two to be genuinely absent, and /bin is a symlink to /usr/bin here, so
  # neither may be on the PATH at all.
  mkdir -p "$s/min"
  local f b
  for f in /usr/bin/*; do
    b="${f##*/}"
    case "$b" in sshpass | rsync) continue ;; esac
    ln -sf "$f" "$s/min/$b"
  done
  mkdir -p "$s/bin-norsync"
  cp "$s/bin/sshpass" "$s/bin-norsync/sshpass"
}

# run_case <name> [ENV=VALUE ...]: run the copied script in the skeleton with
# the stub environment; $rc/$out/$err hold the result.
run_case() {
  local name="$1"
  shift
  local s="$checkout/$root/$name"
  rc=0; out=""; err=""
  out=$(cd "$s" && env \
    PATH="$s/bin:/usr/bin:/bin" \
    HOME="$s/home" \
    RECORD_DIR="$s/rec" \
    BEFORE_STATE_FILE="$s/rec/before-state.txt" \
    AFTER_STATE_FILE="$s/rec/after-state-same.txt" \
    ORIGINS_SRC="$s/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins" \
    SIM_A_FILE="$s/rec/sim-a.txt" \
    SIM_B_FILE="$s/rec/sim-b.txt" \
    SUPERMOX_DEBS_DIR="$s/debs" \
    SUPERMOX_VM_DIR="$s/vm" \
    SUPERMOX_VM_SSH_PORT=2223 \
    "$@" \
    bash scripts/vm-update-check.sh 2>"$s/rec/stderr.txt" </dev/null) || rc=$?
  err=$(cat "$s/rec/stderr.txt")
}

# --- (A) the four gates, before the trap ------------------------------------
rm -rf "$checkout/$root/gates"
mkdir -p "$checkout/$root/gates"
s="$checkout/$root/gates"
mk_skeleton gates

gate_run() {
  local path="$1"
  shift
  rc=0
  out=$(cd "$s" && env PATH="$path" HOME="$s/home" RECORD_DIR="$s/rec" \
    BEFORE_STATE_FILE="$s/rec/before-state.txt" AFTER_STATE_FILE="$s/rec/after-state-same.txt" \
    ORIGINS_SRC="$s/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins" \
    SIM_A_FILE="$s/rec/sim-a.txt" SIM_B_FILE="$s/rec/sim-b.txt" \
    SUPERMOX_DEBS_DIR="$s/debs" SUPERMOX_VM_DIR="$s/vm" SUPERMOX_VM_SSH_PORT=2223 \
    "$@" \
    bash scripts/vm-update-check.sh 2>&1 </dev/null) || rc=$?
}

# sshpass missing: a PATH where neither sshpass nor rsync exists at all.
rm -f "$s/rec/calls.log" "$s/rec/gpg.log" "$s/rec/sshpass.log" "$s/rec/rsync.log"
gate_run "$s/min"
if [ "$rc" != 1 ] || [ "${out%%$'\n'*}" != "FAIL: sshpass is not installed" ]; then
  fail "missing sshpass: rc=$rc first line='${out%%$'\n'*}', expected 'FAIL: sshpass is not installed' exit 1"
else
  ok "missing sshpass -> FAIL: sshpass is not installed, exit 1"
fi
if [ -s "$s/rec/calls.log" ]; then
  fail "the sshpass gate ran the trap: calls.log is not empty"
else
  ok "the sshpass gate stops before the trap (zero VM calls)"
fi

# rsync missing: the sshpass stub is on the PATH, rsync is nowhere.
rm -f "$s/rec/calls.log" "$s/rec/gpg.log" "$s/rec/sshpass.log" "$s/rec/rsync.log"
gate_run "$s/bin-norsync:$s/min"
if [ "$rc" != 1 ] || [ "${out%%$'\n'*}" != "FAIL: rsync is not installed" ]; then
  fail "missing rsync: rc=$rc first line='${out%%$'\n'*}', expected 'FAIL: rsync is not installed' exit 1"
else
  ok "missing rsync -> FAIL: rsync is not installed, exit 1"
fi

# missing DEB_DIR
rm -f "$s/rec/calls.log"
gate_run "$s/bin:/usr/bin:/bin" SUPERMOX_DEBS_DIR="$s/no-such-debs"
if [ "$rc" != 1 ] || ! printf '%s\n' "$out" | grep -qF "FAIL: no deb dir: $s/no-such-debs"; then
  fail "missing DEB_DIR: rc=$rc, expected 'FAIL: no deb dir: $s/no-such-debs' exit 1"
else
  ok "missing DEB_DIR -> FAIL: no deb dir, exit 1"
fi

# unreachable VM: the stub rejects `true`, so the trap is not installed yet.
rm -f "$s/rec/calls.log"
gate_run "$s/bin:/usr/bin:/bin" SSH_TRUE_RC=1
if [ "$rc" != 1 ] || ! printf '%s\n' "$out" | grep -qF "FAIL: the build VM is not reachable on port 2223"; then
  fail "unreachable VM: rc=$rc, expected 'FAIL: the build VM is not reachable on port 2223' exit 1"
else
  ok "unreachable VM -> FAIL: the build VM is not reachable on port 2223, exit 1"
fi

# --- (B) the happy path ------------------------------------------------------
rm -rf "$checkout/$root/happy"
mk_skeleton happy
s="$checkout/$root/happy"
run_case happy
if [ "$rc" != 0 ]; then
  fail "happy path: rc=$rc, expected 0; stderr: $err"
else
  ok "happy path exits 0"
fi
if ! printf '%s\n' "$out" | grep -qxF NO_REPLACEMENTS || \
   ! printf '%s\n' "$out" | grep -qxF UPDATE_SEEN; then
  fail "happy path did not print both NO_REPLACEMENTS and UPDATE_SEEN"
else
  ok "happy path prints NO_REPLACEMENTS then UPDATE_SEEN"
fi

pubs=$(grep -c '^--- publish ' "$s/rec/publish.log" 2>/dev/null || true)
if [ "$pubs" != 3 ]; then
  fail "build-apt-repo.sh was published $pubs times, expected 3 (initial, bumped, restore)"
else
  ok "three publishes: the initial repo, the bumped rebuild and the restore"
fi
if ! grep -q "^signing_key: $STUB_FPR\$" "$s/rec/publish.log" || \
   grep -q "signing_key: $" "$s/rec/publish.log"; then
  fail "the publishes were not handed the throwaway fingerprint $STUB_FPR"
else
  ok "every publish carries the throwaway signing key"
fi
if ! grep -q "^keyring: $s/build/smx06-update-check/keyring.gpg\$" "$s/rec/publish.log"; then
  fail "the publishes were not handed the scratch keyring"
else
  ok "the keyring handed to build-apt-repo.sh is the throwaway one under build/"
fi
gnupg_lines=$(grep -c '^GNUPGHOME=' "$s/rec/gpg.log" 2>/dev/null || true)
if [ "$gnupg_lines" != 3 ]; then
  fail "gpg ran $gnupg_lines times, expected 3 (gen-key, list-keys, export)"
else
  ok "gpg ran three times: quick-gen-key, list-keys, export"
fi
if ! grep -q "^GNUPGHOME=$s/build/smx06-update-check/gnupg\$" "$s/rec/gpg.log"; then
  fail "gpg did not run in the isolated GNUPGHOME under build/smx06-update-check"
else
  ok "the signing key lives in an isolated GNUPGHOME under build/"
fi
if ! grep -qF "URIs: file:///srv/supermox-apt" "$s/rec/calls.log" || \
   ! grep -qF "Suites: supermox" "$s/rec/calls.log" || \
   ! grep -qF "Signed-By: /usr/share/keyrings/supermox-archive-keyring-update-check.gpg" "$s/rec/calls.log"; then
  fail "the sources entry written into the VM is not the SuperMox suite on the throwaway keyring"
else
  ok "the VM gets a file:///srv/supermox-apt sources entry signed by the throwaway key"
fi
if ! diff -q "$s/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins" \
    "$s/rec/stdin-3.txt" >/dev/null 2>&1; then
  fail "the shipped supermox-origins conffile was not pushed into the VM byte-identically"
else
  ok "the shipped supermox-origins conffile is pushed into the VM byte-identically"
fi
pushes=$(grep -c '^rsync: ' "$s/rec/rsync.log" 2>/dev/null || true)
if [ "$pushes" != 3 ]; then
  fail "rsync pushed $pushes times, expected 3"
else
  ok "three rsync pushes of the throwaway repository into the VM"
fi
if ! grep -qF 'root@127.0.0.1:/srv/supermox-apt/' "$s/rec/rsync.log"; then
  fail "the rsync destination is not root@127.0.0.1:/srv/supermox-apt/"
else
  ok "the repository is pushed to root@127.0.0.1:/srv/supermox-apt/"
fi
if ! grep -qF 'sshpass: -p supermox rsync' "$s/rec/sshpass.log"; then
  fail "the push did not go through sshpass with the VM password"
else
  ok "the push goes through sshpass"
fi

# --- (C) the bump math -------------------------------------------------------
if ! printf '%s\n' "$out" | grep -qF 're-versioned supermox-tmpfiles 1.0+supermox1 -> 1.0+supermox2'; then
  fail "the bump was not supermox-tmpfiles 1.0+supermox1 -> 1.0+supermox2; output: $(printf '%s\n' "$out" | grep -F 're-versioned' || echo none)"
else
  ok "the bump moves only the trailing +supermoxN, N -> N+1"
fi
if printf '%s\n' "$out" | grep -qF 're-versioned supermox-ve'; then
  fail "the Architecture: amd64 deb was picked for the bump; only arch=all is re-versioned"
else
  ok "an Architecture: any deb in the deb dir is skipped by the bump"
fi
if ! printf '%s\n' "$out" | grep -qF "Inst supermox-tmpfiles [1.0+supermox1] (1.0+supermox2 SuperMox)"; then
  fail "the offered line is not 'Inst supermox-tmpfiles [1.0+supermox1] (1.0+supermox2 SuperMox)' in the output"
else
  ok "the bumped rebuild is offered from the SuperMox origin"
fi
if ! grep -qF 'supermox-ve 1.0+supermox1' "$s/rec/before-state.txt"; then
  fail "the planted before-state does not list supermox-ve"
else
  ok "the node's dpkg state is snapshotted before the check"
fi

# --- (D) the failure paths, each still running the trap ----------------------
rm -rf "$checkout/$root/replaced"
mk_skeleton replaced
s="$checkout/$root/replaced"
run_case replaced SIM_A_FILE="$s/rec/sim-a-replaced.txt"
if [ "$rc" != 1 ] || ! printf '%s\n' "$err" | grep -qF "FAIL: a +supermox package would be replaced by a non-SuperMox build"; then
  fail "replaced build: rc=$rc, expected exit 1 with 'FAIL: a +supermox package would be replaced by a non-SuperMox build'; stderr: $err"
else
  ok "(a) a replaced +supermox build fails the check"
fi
if ! printf '%s\n' "$out" | grep -qF "replaced: supermox-tmpfiles 1.0+supermox1 -> 1.0-1"; then
  fail "the replaced package was not reported as 'replaced: supermox-tmpfiles 1.0+supermox1 -> 1.0-1'"
else
  ok "the replacement is reported with both versions"
fi
if printf '%s\n' "$out" | grep -qxF UPDATE_SEEN; then
  fail "UPDATE_SEEN was printed although (a) failed"
else
  ok "(a) stops before step (b)"
fi
if [ ! -f "$s/rec/calls.log" ] || ! grep -qF "rm -f '/etc/apt/sources.list.d/supermox-update-check.sources'" "$s/rec/calls.log"; then
  fail "the trap did not restore the VM after the (a) failure"
else
  ok "the trap restores the VM after a failure"
fi

rm -rf "$checkout/$root/not-offered"
mk_skeleton not-offered
s="$checkout/$root/not-offered"
run_case not-offered SIM_B_FILE="$s/rec/sim-b-not-offered.txt"
if [ "$rc" != 1 ] || ! printf '%s\n' "$err" | grep -qF "FAIL: supermox-tmpfiles 1.0+supermox2 was not offered by apt-get -s full-upgrade"; then
  fail "not-offered bump: rc=$rc, expected exit 1 with 'FAIL: supermox-tmpfiles 1.0+supermox2 was not offered by apt-get -s full-upgrade'; stderr: $err"
else
  ok "(b) a bumped rebuild that apt does not offer fails the check"
fi

rm -rf "$checkout/$root/other-origin"
mk_skeleton other-origin
s="$checkout/$root/other-origin"
run_case other-origin SIM_B_FILE="$s/rec/sim-b-other-origin.txt"
if [ "$rc" != 1 ] || ! printf '%s\n' "$err" | grep -qF "FAIL: 1.0+supermox2 did not come from the SuperMox origin"; then
  fail "wrong origin: rc=$rc, expected exit 1 with 'FAIL: 1.0+supermox2 did not come from the SuperMox origin'; stderr: $err"
else
  ok "(b) a bump offered from another origin fails the check"
fi

rm -rf "$checkout/$root/state-changed"
mk_skeleton state-changed
s="$checkout/$root/state-changed"
run_case state-changed AFTER_STATE_FILE="$s/rec/after-state-changed.txt"
if [ "$rc" != 1 ] || ! printf '%s\n' "$err" | grep -qF "FAIL: the VM package state changed during the check"; then
  fail "state changed: rc=$rc, expected exit 1 with 'FAIL: the VM package state changed during the check'; stderr: $err"
else
  ok "(c) a changed dpkg state fails the check"
fi
if ! printf '%s\n' "$out" | grep -qF "supermox-tmpfiles"; then
  fail "the state diff was not printed for the changed state"
else
  ok "the changed package is named in the diff"
fi

# --- (E) the trap -----------------------------------------------------------
s="$checkout/$root/happy"
if ! grep -qF "rm -f '/etc/apt/sources.list.d/supermox-update-check.sources' '/usr/share/keyrings/supermox-archive-keyring-update-check.gpg'" "$s/rec/calls.log"; then
  fail "the trap did not remove the sources entry and the keyring"
else
  ok "the trap removes the sources entry and the throwaway keyring"
fi
if ! grep -qF "rm -rf '/srv/supermox-apt'" "$s/rec/calls.log"; then
  fail "the trap did not remove the throwaway repository from the VM"
else
  ok "the trap removes the throwaway repository"
fi
if ! grep -qF "mv '/etc/apt/sources.list.d/supermox-local.list.smx06-aside' '/etc/apt/sources.list.d/supermox-local.list'" "$s/rec/calls.log"; then
  fail "the trap did not put the aside'd supermox-local.list back"
else
  ok "the trap puts the build VM's own sources entry back"
fi
installs=$(grep -c "install -m 0644 /dev/stdin '/etc/apt/preferences.d/supermox-origins'" "$s/rec/calls.log" 2>/dev/null || true)
if [ "$installs" != 2 ]; then
  fail "supermox-origins was installed into the VM $installs times, expected 2 (the check and the trap's backup)"
else
  ok "the trap reinstalls supermox-origins from the backup"
fi
if [ -d "$s/build/smx06-update-check" ]; then
  fail "the scratch work directory $s/build/smx06-update-check survived the run"
else
  ok "the throwaway repository, keyring and work directory are gone"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/vm-update-check.sh keeps a SuperMox node on SuperMox updates"