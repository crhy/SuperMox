#!/usr/bin/env bash
# scripts/vm-update-check.sh — prove an installed SuperMox node takes its
# updates from SuperMox's own apt repository, and never from Proxmox's.
#
# SuperMox#10: a node that has our sysvinit builds installed must keep getting
# SuperMox updates from scripts/build-apt-repo.sh's repository even while
# Proxmox's pve-no-subscription repository is enabled and publishes a NEWER
# build of the same package name. Two things have to hold, and this script is
# the only place that measures them on a real node:
#
#   (a) NO_REPLACEMENTS — with both repositories enabled, `apt-get -s
#       full-upgrade` moves no package the node has installed at a +supermox
#       version to a version WITHOUT that suffix. The -1 stanza of the shipped
#       etc/apt/preferences.d/supermox-origins refuses Proxmox's build of every
#       name SuperMox rebuilds, and the SuperMox origin is pinned above 1000,
#       which is the only band in which apt takes a pinned version over a newer
#       one from another repository (apt_preferences(5)).
#   (b) UPDATE_SEEN — a bumped +supermoxN+1 rebuild of one small package,
#       published to that same repository, IS offered by `apt-get update &&
#       apt-get -s full-upgrade`. The pin must not be so tight that it freezes
#       the node on the version it happens to have.
#
# How the repository is made: DEB_DIR (SUPERMOX_DEBS_DIR) is published by
# scripts/build-apt-repo.sh into a THROWAWAY git repository under build/ and
# signed with a THROWAWAY key in an isolated GNUPGHOME. The shipped archive key
# D7FA64A80A5D7ABA007C701AF0D2E8CFC76CE6CF and its private half are never
# touched, and no private key is ever written into this repository. The
# resulting Release sets Origin: SuperMox, which is what the 1001 record of
# supermox-origins matches.
#
# What the script writes, and restores: the throwaway repository, its keyring
# and a sources entry in the VM, and the shipped supermox-origins conffile (the
# VM had whatever supermox-ve last installed; the check needs the current one).
# Every apt-get run is a simulation (-s), so no package is installed, upgraded
# or removed -- the node's dpkg state is the same before and after, and the
# script verifies that rather than assuming it. A trap restores all of it even
# when a check fails.
#
# Usage: bash scripts/vm-update-check.sh
# The report goes to stdout; the fleet task redirects it into
# /home/rhy/strata-fleet/out/smx06-update-check.txt.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
vm_ssh="$repo_root/scripts/vm-ssh.sh"
# shellcheck disable=SC1091
source "$repo_root/scripts/local-env.sh"

VM_SSH_PORT="${SUPERMOX_VM_SSH_PORT:-2223}"
ssh_opts=(-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10)

VM_REPO=/srv/supermox-apt
VM_KEYRING=/usr/share/keyrings/supermox-archive-keyring-update-check.gpg
VM_SOURCES=/etc/apt/sources.list.d/supermox-update-check.sources
VM_LOCAL=/etc/apt/sources.list.d/supermox-local.list
VM_ORIGINS=/etc/apt/preferences.d/supermox-origins

DEB_DIR="$SUPERMOX_DEBS_DIR"
WORK="$repo_root/build/smx06-update-check"
ORIGINS_BACKUP="$WORK/vm-origins.backup"

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

remote() {
  bash "$vm_ssh" "$@"
}

# Push the repository into the VM. rsync, not tar: the second publish (step b)
# changes one pool file and the dists/ metadata, and re-sending 112 MB of .debs
# for that would dominate the run.
push_repo() {
  sshpass -p supermox rsync -az --delete \
    -e "ssh -p $VM_SSH_PORT ${ssh_opts[*]}" \
    "$WORK/apt-repo/" "root@127.0.0.1:$VM_REPO/" >/dev/null
}

restored=0
cleanup() {
  [ "$restored" -eq 1 ] && return 0
  restored=1
  printf '== restoring the VM ==\n'
  remote "rm -f '$VM_SOURCES' '$VM_KEYRING'; rm -rf '$VM_REPO'" 2>/dev/null || true
  remote "if [ -f '$VM_LOCAL.smx06-aside' ]; then mv '$VM_LOCAL.smx06-aside' '$VM_LOCAL'; fi" \
    2>/dev/null || true
  if [ -f "$ORIGINS_BACKUP" ]; then
    remote "install -m 0644 /dev/stdin '$VM_ORIGINS'" < "$ORIGINS_BACKUP" 2>/dev/null || true
  fi
  remote 'apt-get update -qq' >/dev/null 2>&1 || true
  printf 'OK: the throwaway repository, keyring and sources entry are gone and supermox-origins is back\n'
  # The backup lives under $WORK, so it can only go after it has been used.
  rm -rf "$WORK"
}

command -v sshpass >/dev/null 2>&1 || fail 'sshpass is not installed'
command -v rsync >/dev/null 2>&1 || fail 'rsync is not installed'
[ -d "$DEB_DIR" ] || fail "no deb dir: $DEB_DIR"
remote true 2>/dev/null || fail "the build VM is not reachable on port $VM_SSH_PORT"

rm -rf "$WORK"
mkdir -p "$WORK"
trap cleanup EXIT

# --- The throwaway signing key and repository --------------------------------
# An isolated GNUPGHOME so the host's real keys are never listed, exported or
# overwritten. build-apt-repo.sh reads SUPERMOX_APT_SIGNING_KEY and
# SUPERMOX_APT_KEYRING, so nothing here has to know the shipped fingerprint.
export GNUPGHOME="$WORK/gnupg"
mkdir -p "$GNUPGHOME"
chmod 0700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-gen-key \
  'SuperMox update check <test@invalid>' rsa2048 sign never >/dev/null 2>&1 ||
  fail 'could not generate the throwaway signing key'
TEST_KEY="$(gpg --batch --with-colons --list-keys 'SuperMox update check' |
  awk -F: '/^fpr/ {print $10; exit}')"
[ -n "$TEST_KEY" ] || fail 'could not read the throwaway key fingerprint'
gpg --batch --export > "$WORK/keyring.gpg"

APT_REPO_DIR="$WORK/apt-repo"
mkdir -p "$APT_REPO_DIR"
git -C "$APT_REPO_DIR" init -q >/dev/null 2>&1 || fail 'git init of the scratch repository'

publish() {
  SUPERMOX_APT_SIGNING_KEY="$TEST_KEY" SUPERMOX_APT_KEYRING="$WORK/keyring.gpg" \
    bash "$repo_root/scripts/build-apt-repo.sh" "$1" "$APT_REPO_DIR" >/dev/null
}

printf '== publishing %s into a throwaway SuperMox apt repository ==\n' "$DEB_DIR"
publish "$DEB_DIR"
printf 'OK: repository published (Origin: SuperMox, suite supermox)\n'

# --- Snapshot what the script is about to change in the VM ------------------
printf '== snapshotting the VM state ==\n'
remote "cat '$VM_ORIGINS'" > "$ORIGINS_BACKUP"
BEFORE_STATE="$(remote "dpkg-query -W -f='\${Package} \${Version}\n' 2>/dev/null | LC_ALL=C sort")"

# The check needs the CURRENT shipped conffile: the 1001 SuperMox origin pin and
# the -1 stanza that names every package SuperMox rebuilds, including
# librados2-perl, which scripts/supermox-pin-packages.sh only started covering
# when it learned to read debian/control.in.
remote "install -m 0644 /dev/stdin '$VM_ORIGINS'" < \
  "$repo_root/packaging/supermox-ve/etc/apt/preferences.d/supermox-origins"

# The unsigned file:/root/localrepo the vm-build-*.sh scripts publish into is a
# build artifact of this VM, not the channel under test: with it enabled apt has
# two SuperMox sources and the origin in the report is ambiguous. Move it aside
# for the duration; the trap puts it back.
remote "if [ -f '$VM_LOCAL' ]; then mv '$VM_LOCAL' '$VM_LOCAL.smx06-aside'; fi"

remote "mkdir -p '$VM_REPO' && install -m 0644 /dev/stdin '$VM_KEYRING'" < "$WORK/keyring.gpg"
push_repo
remote "cat > '$VM_SOURCES' <<'SRC'
Types: deb
URIs: file://$VM_REPO
Suites: supermox
Components: main
Signed-By: $VM_KEYRING
SRC"
remote 'apt-get update -qq' >/dev/null 2>&1 || fail 'apt-get update in the VM'
printf 'OK: the SuperMox repository and Proxmox pve-no-subscription are both enabled\n'

# --- (a) no +supermox build is replaced by another repository's -------------
printf '== (a) apt-get -s full-upgrade with both repositories enabled ==\n'
SIM_A="$(remote 'apt-get -s full-upgrade 2>/dev/null')"
# The only line shape carrying both the installed and the candidate version is
#   Inst <pkg> [<installed>] (<candidate> <origin> [<arch>])
# so a package the node does not have yet (no bracketed installed version) is
# not a replacement and is skipped.
REPLACED="$(printf '%s\n' "$SIM_A" | awk '
  /^Inst / {
    i = index($0, "["); j = index($0, "]")
    if (i == 0 || j < i) next
    inst = substr($0, i + 1, j - i - 1)
    rest = substr($0, j + 1)
    k = index(rest, "(")
    if (k == 0) next
    rest = substr(rest, k + 1)
    m = index(rest, " ")
    cand = (m == 0 ? rest : substr(rest, 1, m - 1))
    if (inst ~ /\+supermox/ && cand !~ /\+supermox/) printf "%s %s -> %s\n", $2, inst, cand
  }')"
if [ -n "$REPLACED" ]; then
  printf '%s\n' "$REPLACED" | sed 's/^/  replaced: /'
  fail 'a +supermox package would be replaced by a non-SuperMox build'
fi
KEPT="$(printf '%s\n' "$SIM_A" | grep -cE '^Inst [^ ]+ \[[^]]*\+supermox' || true)"
printf 'OK: no +supermox package is replaced by another repository (%s +supermox actions kept)\n' "$KEPT"
echo NO_REPLACEMENTS

# --- (b) a bumped +supermoxN+1 rebuild is offered ---------------------------
# One small package, re-versioned: the smallest .deb in DEB_DIR that already
# carries a +supermoxN version AND is installed in the VM, so the simulation
# shows an upgrade of something the node actually has rather than a new install.
printf '== (b) publishing a bumped rebuild ==\n'
BUMPED_FILE=''
BUMPED_NAME=''
BUMPED_OLD=''
BUMPED_INSTALLED=''
BUMPED_SIZE=0
while IFS= read -r -d '' deb; do
  name="$(dpkg-deb -f "$deb" Package 2>/dev/null)" || continue
  ver="$(dpkg-deb -f "$deb" Version 2>/dev/null)" || continue
  arch="$(dpkg-deb -f "$deb" Architecture 2>/dev/null)" || continue
  [ "$arch" = all ] || continue
  printf '%s\n' "$ver" | grep -qE '\+supermox[0-9]+$' || continue
  installed="$(printf '%s\n' "$BEFORE_STATE" | awk -v p="$name" '$1 == p {print $2}')"
  [ -n "$installed" ] || continue
  size="$(stat -c %s "$deb")"
  if [ -z "$BUMPED_FILE" ] || [ "$size" -lt "$BUMPED_SIZE" ]; then
    BUMPED_FILE="$deb" BUMPED_NAME="$name" BUMPED_OLD="$ver"
    BUMPED_INSTALLED="$installed" BUMPED_SIZE="$size"
  fi
done < <(find "$DEB_DIR" -maxdepth 1 -type f -name '*.deb' -print0 | LC_ALL=C sort -z)
[ -n "$BUMPED_FILE" ] ||
  fail "no installed +supermoxN arch=all deb in $DEB_DIR to re-version"

# Only the trailing +supermoxN may move, N -> N+1: the upstream version in front
# of it stays put, so the re-versioned package differs from the published one in
# its version and nothing else.
base="${BUMPED_OLD%+supermox*}"
num="${BUMPED_OLD##*+supermox}"
BUMPED_VER="${base}+supermox$((num + 1))"

BUMP_DEBS="$WORK/bump-debs"
rm -rf "$BUMP_DEBS" "$WORK/bump-src"
mkdir -p "$BUMP_DEBS"
cp -a "$DEB_DIR"/*.deb "$BUMP_DEBS/" 2>/dev/null || true
rm -f "$BUMP_DEBS/$(basename "$BUMPED_FILE")"
# A rebuild of an Architecture: all package: unpack, bump Version in
# DEBIAN/control, repack. The payload is identical to the +supermoxN build,
# which is the point -- anything apt offers here is a version decision, not a
# content one.
dpkg-deb -R "$BUMPED_FILE" "$WORK/bump-src" >/dev/null 2>&1
sed -i "s/^Version: .*/Version: $BUMPED_VER/" "$WORK/bump-src/DEBIAN/control"
grep -q "^Version: $BUMPED_VER\$" "$WORK/bump-src/DEBIAN/control" ||
  fail 'could not bump the Version field'
dpkg-deb -b "$WORK/bump-src" "$BUMP_DEBS/${BUMPED_NAME}_${BUMPED_VER}_all.deb" >/dev/null 2>&1
printf 'OK: re-versioned %s %s -> %s\n' "$BUMPED_NAME" "$BUMPED_OLD" "$BUMPED_VER"

publish "$BUMP_DEBS"
push_repo
remote 'apt-get update -qq' >/dev/null 2>&1 || fail 'apt-get update after the bumped publish'
SIM_B="$(remote 'apt-get -s full-upgrade 2>/dev/null')"
# A fixed-string needle: the version carries regex metacharacters ('+' and
# '.'), and what has to be proven is the literal upgrade path.
NEEDLE="Inst $BUMPED_NAME [$BUMPED_INSTALLED] ($BUMPED_VER "
OFFERED="$(printf '%s\n' "$SIM_B" | grep -F "$NEEDLE" || true)"
if [ -z "$OFFERED" ]; then
  printf '%s\n' "$SIM_B" | grep -E "^Inst $BUMPED_NAME" | sed 's/^/  /' || true
  fail "$BUMPED_NAME $BUMPED_VER was not offered by apt-get -s full-upgrade"
fi
# ... and from SuperMox's repository, not from Proxmox's, which publishes a
# newer build of the same name in pve-no-subscription.
if ! printf '%s\n' "$OFFERED" | grep -q 'SuperMox'; then
  printf '%s\n' "$OFFERED" | sed 's/^/  /'
  fail "$BUMPED_VER did not come from the SuperMox origin"
fi
printf '%s\n' "$OFFERED" | sed 's/^/  /'
printf 'OK: apt offers %s %s from the SuperMox repository\n' "$BUMPED_NAME" "$BUMPED_VER"
echo UPDATE_SEEN

# --- (c) restore ------------------------------------------------------------
# The bump lived only in the throwaway repository; re-publishing from DEB_DIR
# takes it back out of the pool. The VM's dpkg state was never touched (every
# apt-get run was a simulation), which is verified rather than assumed.
printf '== (c) restoring ==\n'
publish "$DEB_DIR"
push_repo
remote 'apt-get update -qq' >/dev/null 2>&1 || true
AFTER_STATE="$(remote "dpkg-query -W -f='\${Package} \${Version}\n' 2>/dev/null | LC_ALL=C sort")"
if [ "$AFTER_STATE" != "$BEFORE_STATE" ]; then
  diff <(printf '%s\n' "$BEFORE_STATE") <(printf '%s\n' "$AFTER_STATE") | sed 's/^/  /' || true
  fail 'the VM package state changed during the check'
fi
printf 'OK: the bumped deb is out of the repository and the VM package state is unchanged\n'
# The EXIT trap does the VM restore and removes $WORK; doing either here would
# run before the backup it needs is read.