#!/usr/bin/env bash
# tests/test-apt-repo-multilib.sh — client-POV test for scripts/build-apt-repo.sh (xx13).
#
# Issue #13: preserve each architecture when selecting and publishing apt packages.
# Builds a mixed-architecture fixture (foo amd64 + foo arm64 + allpkg all), publishes
# it, then resolves it from two disposable APT state dirs pointed only at the test
# repo (one arch=amd64, one arch=arm64). Publishes an amd64-only update (foo 1.1
# amd64 + allpkg all), refreshes both clients, and repeats with empty caches. The
# arm64 client must still resolve and fetch its original foo (1.0 arm64); both must
# resolve allpkg (all). Then an interrupted publication (killed before the metadata
# switch) must leave readers a complete old snapshot — every referenced file present,
# fetch succeeds — and completing it leaves a complete new snapshot.
#
# Offline: throwaway gpg key, dpkg-deb-built placeholder .debs, file:// apt source,
# scratch git clone. No network, no sudo, no /tmp. trap-cleaned.
set -euo pipefail

cd "$(dirname "$0")/.."
target="scripts/build-apt-repo.sh"
[ -f "$target" ] || { echo "FAIL: $target missing"; exit 1; }

work="$PWD/build/test-apt-repo-multilib"
rm -rf "$work"; mkdir -p "$work"
cleanup() { rm -rf "$work" "$PWD"/build/apt-repo.*; }
trap cleanup EXIT

export GNUPGHOME="$work/gnupg"; mkdir -p "$GNUPGHOME"; chmod 700 "$GNUPGHOME"
timeout 60 gpg --batch --passphrase '' --quick-gen-key 'SuperMox test <test@invalid>' rsa2048 sign never >/dev/null 2>&1
KEY="$(timeout 60 gpg --batch --with-colons --list-keys 'SuperMox test' | awk -F: '/^fpr/{print $10; exit}')"
[ -n "$KEY" ] || { echo "FAIL: no throwaway key"; exit 1; }
KEYRING="$work/keyring.gpg"
timeout 60 gpg --batch --export > "$KEYRING"

debs1="$work/debs1"; debs2="$work/debs2"; debs3="$work/debs3"
src="$work/src"
mk_deb() {
  local dir="$1" name="$2" ver="$3" arch="$4"
  mkdir -p "$dir"
  rm -rf "$src"; mkdir -p "$src/DEBIAN"
  { printf 'Package: %s\n' "$name"; printf 'Version: %s\n' "$ver"
    printf 'Architecture: %s\n' "$arch"; printf 'Maintainer: t <t@invalid>\n'
    printf 'Description: multilib test\n'; } > "$src/DEBIAN/control"
  dpkg-deb --build --root-owner-group "$src" "$dir/${name}_${ver}_${arch}.deb" >/dev/null
}
mk_deb "$debs1" foo 1.0 amd64
mk_deb "$debs1" foo 1.0 arm64
mk_deb "$debs1" allpkg 2.0 all
mk_deb "$debs2" foo 1.1 amd64
mk_deb "$debs2" allpkg 2.0 all
mk_deb "$debs3" foo 1.2 amd64
mk_deb "$debs3" allpkg 2.0 all

repo="$work/repo"; mkdir -p "$repo/dists" "$repo/pool/main"; git init -q "$repo"

publish() {
  local debdir="$1"; shift
  SUPERMOX_APT_SIGNING_KEY="$KEY" SUPERMOX_APT_KEYRING="$KEYRING" \
    timeout 120 bash "$target" "$debdir" "$repo" "$@" >/dev/null 2>&1
}

# --- disposable APT client state dirs --------------------------------------
mk_client() {
  local state="$1" arch="$2"
  rm -rf "$state"; mkdir -p "$state/noparts"
  printf 'deb [arch=%s trusted=yes] file://%s supermox main\n' "$arch" "$repo" > "$state/sources.list"
  cp "$KEYRING" "$state/trusted.gpg"
}
copts() {
  local state="$1"
  printf '%s\n' -o Dir::State="$state" -o Dir::Cache="$state/cache" \
    -o Dir::Etc::SourceList="$state/sources.list" -o Dir::Etc::SourceParts="$state/noparts" \
    -o Dir::Etc::Trusted="$state/trusted.gpg"
}
update() { local s="$1"; mapfile -t o < <(copts "$s"); apt-get "${o[@]}" update >/dev/null 2>&1 || true; }
candidate() {
  local s="$1" pkg="$2"; mapfile -t o < <(copts "$s")
  apt-cache "${o[@]}" policy "$pkg" 2>/dev/null | awk '/Candidate:/{print $2; exit}'
}
resolved_file() {
  local s="$1" pkg="$2"; mapfile -t o < <(copts "$s")
  apt-get "${o[@]}" download --print-uris "$pkg" 2>/dev/null | awk '{gsub(/'"'"'/,"",$1); n=split($1,a,"/"); print a[n]; exit}' || true
}
fetch() {
  local s="$1" pkg="$2"; mapfile -t o < <(copts "$s")
  mkdir -p "$s/cache/archives"
  ( cd "$s/cache/archives" && apt-get "${o[@]}" download "$pkg" >/dev/null 2>&1 ) || true
}

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

# --- publish 1: mixed-architecture fixture ---------------------------------
publish "$debs1"
# amd64 client
amd="$work/c-amd64"; mk_client "$amd" amd64; update "$amd"
c_amd=$(candidate "$amd" foo); f_amd=$(resolved_file "$amd" foo)
c_all_amd=$(candidate "$amd" allpkg)
[ "$c_amd" = "1.0" ] && [ "$f_amd" = "foo_1.0_amd64.deb" ] \
  && ok "publish 1: amd64 client resolves foo 1.0 -> foo_1.0_amd64.deb" \
  || fail "publish 1: amd64 client foo candidate=$c_amd file=$f_amd (want 1.0 / foo_1.0_amd64.deb)"
[ "$c_all_amd" = "2.0" ] && ok "publish 1: amd64 client resolves allpkg 2.0" \
  || fail "publish 1: amd64 client allpkg candidate=$c_all_amd (want 2.0)"
# arm64 client
arm="$work/c-arm64"; mk_client "$arm" arm64; update "$arm"
c_arm=$(candidate "$arm" foo); f_arm=$(resolved_file "$arm" foo)
c_all_arm=$(candidate "$arm" allpkg)
[ "$c_arm" = "1.0" ] && [ "$f_arm" = "foo_1.0_arm64.deb" ] \
  && ok "publish 1: arm64 client resolves foo 1.0 -> foo_1.0_arm64.deb (architecture preserved)" \
  || fail "publish 1: arm64 client foo candidate=$c_arm file=$f_arm (want 1.0 / foo_1.0_arm64.deb)"
[ "$c_all_arm" = "2.0" ] && ok "publish 1: arm64 client resolves allpkg 2.0" \
  || fail "publish 1: arm64 client allpkg candidate=$c_all_arm (want 2.0)"
fetch "$amd" foo && [ -f "$amd/cache/archives/foo_1.0_amd64.deb" ] \
  && ok "publish 1: amd64 client fetches foo_1.0_amd64.deb" \
  || fail "publish 1: amd64 client could not fetch foo_1.0_amd64.deb"
fetch "$arm" foo && [ -f "$arm/cache/archives/foo_1.0_arm64.deb" ] \
  && ok "publish 1: arm64 client fetches foo_1.0_arm64.deb" \
  || fail "publish 1: arm64 client could not fetch foo_1.0_arm64.deb"

# --- publish 2: amd64-only update ------------------------------------------
publish "$debs2"
# refresh both clients (same state dirs)
update "$amd"; update "$arm"
c_amd=$(candidate "$amd" foo); f_amd=$(resolved_file "$amd" foo)
c_arm=$(candidate "$arm" foo); f_arm=$(resolved_file "$arm" foo)
c_all_amd=$(candidate "$amd" allpkg); c_all_arm=$(candidate "$arm" allpkg)
[ "$c_amd" = "1.1" ] && [ "$f_amd" = "foo_1.1_amd64.deb" ] \
  && ok "publish 2: amd64 client resolves foo 1.1 -> foo_1.1_amd64.deb" \
  || fail "publish 2: amd64 client foo candidate=$c_amd file=$f_amd (want 1.1 / foo_1.1_amd64.deb)"
[ "$c_arm" = "1.0" ] && [ "$f_arm" = "foo_1.0_arm64.deb" ] \
  && ok "publish 2: arm64 client still resolves foo 1.0 -> foo_1.0_arm64.deb (original preserved)" \
  || fail "publish 2: arm64 client foo candidate=$c_arm file=$f_arm (want 1.0 / foo_1.0_arm64.deb)"
[ "$c_all_amd" = "2.0" ] && [ "$c_all_arm" = "2.0" ] \
  && ok "publish 2: both clients resolve allpkg 2.0" \
  || fail "publish 2: allpkg amd64=$c_all_amd arm64=$c_all_arm (want 2.0 / 2.0)"
# arm64 client fetches its original package after the amd64-only update
rm -f "$arm/cache/archives/"*.deb
fetch "$arm" foo && [ -f "$arm/cache/archives/foo_1.0_arm64.deb" ] \
  && ok "publish 2: arm64 client fetches foo_1.0_arm64.deb after amd64-only update" \
  || fail "publish 2: arm64 client could not fetch foo_1.0_arm64.deb"

# --- repeat with empty caches (fresh state dirs) ---------------------------
amd2="$work/c-amd64-fresh"; arm2="$work/c-arm64-fresh"
mk_client "$amd2" amd64; update "$amd2"
mk_client "$arm2" arm64; update "$arm2"
c_amd=$(candidate "$amd2" foo); f_amd=$(resolved_file "$amd2" foo)
c_arm=$(candidate "$arm2" foo); f_arm=$(resolved_file "$arm2" foo)
[ "$c_amd" = "1.1" ] && [ "$f_amd" = "foo_1.1_amd64.deb" ] \
  && ok "empty caches: amd64 client resolves foo 1.1 -> foo_1.1_amd64.deb" \
  || fail "empty caches: amd64 foo candidate=$c_amd file=$f_amd (want 1.1 / foo_1.1_amd64.deb)"
[ "$c_arm" = "1.0" ] && [ "$f_arm" = "foo_1.0_arm64.deb" ] \
  && ok "empty caches: arm64 client resolves foo 1.0 -> foo_1.0_arm64.deb" \
  || fail "empty caches: arm64 foo candidate=$c_arm file=$f_arm (want 1.0 / foo_1.0_arm64.deb)"
[ "$(candidate "$amd2" allpkg)" = "2.0" ] && [ "$(candidate "$arm2" allpkg)" = "2.0" ] \
  && ok "empty caches: both resolve allpkg 2.0" \
  || fail "empty caches: allpkg amd64=$(candidate "$amd2" allpkg) arm64=$(candidate "$arm2" allpkg)"

# --- interrupted publication before the metadata switch --------------------
# Publish snapshot 3 (foo 1.2 amd64 + allpkg) with a pre-switch hook that blocks;
# kill the publisher before the switch. Readers must see a complete OLD snapshot
# (snapshot 2: foo 1.1 amd64, foo 1.0 arm64, allpkg 2.0) with every file present.
rm -f "$work/switch-marker"
SUPERMOX_APT_SIGNING_KEY="$KEY" SUPERMOX_APT_KEYRING="$KEYRING" \
  SUPERMOX_APT_REPO_PRE_SWITCH_CMD="touch $work/switch-marker; sleep 300" \
  bash "$target" "$debs3" "$repo" >/dev/null 2>&1 &
pub_pid=$!
for ((i = 0; i < 60; i++)); do [ -e "$work/switch-marker" ] && break; sleep 0.5; done
if [ ! -e "$work/switch-marker" ]; then fail "interrupted: pre-switch hook never fired"; kill -9 "$pub_pid" 2>/dev/null; wait "$pub_pid" 2>/dev/null; fi
kill -9 "$pub_pid" 2>/dev/null; wait "$pub_pid" 2>/dev/null || true
# Old snapshot must be complete and resolvable.
old_amd="$work/c-old-amd"; old_arm="$work/c-old-arm"
mk_client "$old_amd" amd64; update "$old_amd"
mk_client "$old_arm" arm64; update "$old_arm"
c_amd=$(candidate "$old_amd" foo); f_amd=$(resolved_file "$old_amd" foo)
c_arm=$(candidate "$old_arm" foo); f_arm=$(resolved_file "$old_arm" foo)
[ "$c_amd" = "1.1" ] && [ "$f_amd" = "foo_1.1_amd64.deb" ] \
  && ok "interrupted: old snapshot amd64 client resolves foo 1.1 -> foo_1.1_amd64.deb" \
  || fail "interrupted: old snapshot amd64 foo candidate=$c_amd file=$f_amd (want 1.1 / foo_1.1_amd64.deb)"
[ "$c_arm" = "1.0" ] && [ "$f_arm" = "foo_1.0_arm64.deb" ] \
  && ok "interrupted: old snapshot arm64 client resolves foo 1.0 -> foo_1.0_arm64.deb" \
  || fail "interrupted: old snapshot arm64 foo candidate=$c_arm file=$f_arm (want 1.0 / foo_1.0_arm64.deb)"
rm -f "$old_amd/cache/archives/"*.deb "$old_arm/cache/archives/"*.deb
fetch "$old_amd" foo && [ -f "$old_amd/cache/archives/foo_1.1_amd64.deb" ] \
  && ok "interrupted: old snapshot amd64 client fetches foo_1.1_amd64.deb (referenced file present)" \
  || fail "interrupted: old snapshot amd64 fetch of foo_1.1_amd64.deb failed"
fetch "$old_arm" foo && [ -f "$old_arm/cache/archives/foo_1.0_arm64.deb" ] \
  && ok "interrupted: old snapshot arm64 client fetches foo_1.0_arm64.deb (referenced file present)" \
  || fail "interrupted: old snapshot arm64 fetch of foo_1.0_arm64.deb failed"

# --- complete the publication: new snapshot --------------------------------
publish "$debs3"
new_amd="$work/c-new-amd"; new_arm="$work/c-new-arm"
mk_client "$new_amd" amd64; update "$new_amd"
mk_client "$new_arm" arm64; update "$new_arm"
c_amd=$(candidate "$new_amd" foo); f_amd=$(resolved_file "$new_amd" foo)
c_arm=$(candidate "$new_arm" foo); f_arm=$(resolved_file "$new_arm" foo)
[ "$c_amd" = "1.2" ] && [ "$f_amd" = "foo_1.2_amd64.deb" ] \
  && ok "completed: new snapshot amd64 client resolves foo 1.2 -> foo_1.2_amd64.deb" \
  || fail "completed: new snapshot amd64 foo candidate=$c_amd file=$f_amd (want 1.2 / foo_1.2_amd64.deb)"
[ "$c_arm" = "1.0" ] && [ "$f_arm" = "foo_1.0_arm64.deb" ] \
  && ok "completed: new snapshot arm64 client still resolves foo 1.0 -> foo_1.0_arm64.deb" \
  || fail "completed: new snapshot arm64 foo candidate=$c_arm file=$f_arm (want 1.0 / foo_1.0_arm64.deb)"
[ "$(candidate "$new_amd" allpkg)" = "2.0" ] && [ "$(candidate "$new_arm" allpkg)" = "2.0" ] \
  && ok "completed: both resolve allpkg 2.0" \
  || fail "completed: allpkg amd64=$(candidate "$new_amd" allpkg) arm64=$(candidate "$new_arm" allpkg)"
# Pool holds exactly one version per published (package, architecture).
[ -f "$repo/pool/main/f/foo/foo_1.2_amd64.deb" ] && [ -f "$repo/pool/main/f/foo/foo_1.0_arm64.deb" ] \
  && [ ! -f "$repo/pool/main/f/foo/foo_1.1_amd64.deb" ] \
  && ok "completed: pool holds foo_1.2_amd64 + foo_1.0_arm64, old foo_1.1_amd64 wiped" \
  || fail "completed: pool foo dir: $(ls "$repo/pool/main/f/foo" 2>/dev/null | tr '\n' ' ')"

if [ "$failed" -ne 0 ]; then exit 1; fi
echo "OK: mixed-architecture fixture preserved per architecture across two publishes (amd64 client foo 1.0->1.1, arm64 client foo 1.0 kept, both allpkg 2.0), with empty caches; interrupted publication before the metadata switch leaves a complete old snapshot (all referenced files fetchable), completing it leaves a complete new snapshot"