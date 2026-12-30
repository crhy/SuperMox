#!/usr/bin/env bash
# Publish SuperMox packages into SuperMox's own signed apt repository.
#
# Our packages are published as their own suite `supermox` in SuperMox's own
# repository, crhy/supermox-apt (GitHub Pages: https://crhy.github.io/supermox-apt),
# signed with SuperMox's own archive key. This mirrors .strata/ref/build-apt-repo.sh
# and .strata/ref/publish-apt-package.sh: same index generator (apt-ftparchive),
# same Filename rewrite (relative to the repository root), same pinned key, same
# InRelease/Release.gpg signing. It touches nothing outside pool/main/ and
# dists/supermox/, so any other suite in the same clone stays byte-identical.
#
# Usage: bash scripts/build-apt-repo.sh DEB_DIR [APT_REPO_DIR]
#   DEB_DIR      the directory of built .deb files (SUPERMOX_DEBS_DIR / build/<vm>/debs)
#   APT_REPO_DIR defaults to ./supermox-apt and must be a clone of crhy/supermox-apt
#                (its dists/ and pool/ trees); a directory that is not a git clone
#                is refused before anything is written.
#
# Package selection follows the staging loop in scripts/build-iso.sh: newest
# version per package, skipping *-dbgsym_* and *-build-deps_*.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"

DEB_DIR="${1:?Usage: build-apt-repo.sh DEB_DIR [APT_REPO_DIR]}"
APT_REPO_DIR="${2:-${SUPERMOX_APT_REPO_DIR:-$repo_root/supermox-apt}}"

DIST=supermox
COMP=main
# The pinned SuperMox archive key and the keyring shipped in supermox-ve.
SIGNING_KEY=${SUPERMOX_APT_SIGNING_KEY:-D7FA64A80A5D7ABA007C701AF0D2E8CFC76CE6CF}
KEYRING=${SUPERMOX_APT_KEYRING:-$repo_root/packaging/supermox-ve/usr/share/keyrings/supermox-archive-keyring.gpg}

die() {
  printf 'build-apt-repo: %s\n' "$*" >&2
  exit 1
}

[ -d "$DEB_DIR" ] || die "no deb dir: $DEB_DIR"
[ -f "$KEYRING" ] || die "no keyring: $KEYRING"
[ -d "$APT_REPO_DIR" ] ||
  die "$APT_REPO_DIR is not a clone of crhy/supermox-apt: run 'git clone https://github.com/crhy/supermox-apt' there first"
APT_REPO_DIR=$(cd "$APT_REPO_DIR" && pwd)
# The repository directory itself must be the clone, not a directory inside some
# other repository: --show-toplevel names the clone's own root, and a directory
# that merely sits inside a repository resolves to that repository's root instead.
[ "$(git -C "$APT_REPO_DIR" rev-parse --show-toplevel 2>/dev/null)" = "$APT_REPO_DIR" ] ||
  die "$APT_REPO_DIR is not a clone of crhy/supermox-apt: run 'git clone https://github.com/crhy/supermox-apt' there first"

# Refuse a substituted signing identity before touching repository metadata.
key_fingerprint=$(gpg --batch --show-keys --with-colons "$KEYRING" \
  | awk -F: '$1 == "fpr" {print $10; exit}')
[ "$SIGNING_KEY" = "$key_fingerprint" ] ||
  die "signing key does not match the shipped archive key"
gpg --batch --list-secret-keys "$SIGNING_KEY" >/dev/null ||
  die "no secret key $SIGNING_KEY available for signing"

pool_root="$APT_REPO_DIR/pool/$COMP"
dist_root="$APT_REPO_DIR/dists/$DIST"
mkdir -p "$pool_root" "$dist_root"

work=$(mktemp -d "$repo_root/build/apt-repo.XXXXXX")
stage=""
cleanup() { rm -rf -- "$work"; [ -n "$stage" ] && rm -rf -- "$stage" || true; }
trap cleanup EXIT HUP INT TERM
mkdir -p "$work/verify-key"
chmod 0700 "$work/verify-key"
# Remove staging dirs left behind by a previous run killed before the switch.
shopt -s nullglob
for d in "$APT_REPO_DIR"/.supermox-stage.*; do rm -rf "$d"; done
shopt -u nullglob

# --- Select the newest version of each (package, architecture) -------------
# Each architecture is preserved on its own: foo 1.0 amd64 and foo 1.0 arm64
# are two candidates, not one. Keying the newest version by package name alone
# (the old rule) let an amd64 .deb shadow an arm64 .deb of the same package and
# version, so an arm64-only client resolved nothing.
declare -A best_ver=()
declare -A best_file=()
declare -A managed=()

shopt -s nullglob
for f in "$DEB_DIR"/*.deb; do
  base="${f##*/}"
  case "$base" in
    *-dbgsym_*.deb | *-build-deps_*.deb) continue ;;
  esac
  if [[ ! "$base" =~ ^(.*)_([0-9][^_]*)_(all|[^_]+)\.deb$ ]]; then
    printf 'WARN: skipping unparseable deb name: %s\n' "$base" >&2
    continue
  fi
  name="${BASH_REMATCH[1]}"
  ver="${BASH_REMATCH[2]}"
  arch_f="${BASH_REMATCH[3]}"
  # This repository publishes amd64, arm64 and all only.
  case "$arch_f" in
    amd64 | arm64 | all) ;;
    *)
      printf 'WARN: skipping %s (arch %s not published by this suite)\n' "$base" "$arch_f" >&2
      continue
      ;;
  esac
  managed["$name"]=1
  key="$name|$arch_f"
  if [ -z "${best_ver[$key]:-}" ] || dpkg --compare-versions "$ver" gt "${best_ver[$key]}"; then
    best_ver["$key"]="$ver"
    best_file["$key"]="$f"
  fi
done
shopt -u nullglob

if [ "${#managed[@]}" -eq 0 ]; then
  die "no SuperMox .debs found in $DEB_DIR"
fi

# --- Stage the newest .deb of each (package, architecture) into pool/main ---
# Copy without removing anything yet: the publication still on disk references
# its own .debs, so a run killed before the metadata switch must leave the old
# snapshot complete. Older versions of a (package, architecture) we republish
# are removed only after the switch (see below), so the old snapshot's files
# stay reachable until the new metadata is live.
for key in "${!best_file[@]}"; do
  name="${key%|*}"
  letter="${name:0:1}"
  pkg_dir="$pool_root/$letter/$name"
  mkdir -p "$pkg_dir"
  cp "${best_file[$key]}" "$pkg_dir/"
done

# --- Generate Packages indexes (Filename relative to the repository root) ---
# apt-ftparchive run from the repository root over pool/main already yields
# Filename: pool/main/... paths, which is what apt resolves downloads from.
# The pool now holds both the old and the new .deb of a republished
# (package, architecture) pair, so the combined index would list two versions;
# the filter below keeps exactly the newest .deb we copied for each such pair
# and leaves untouched pairs and unmanaged packages as they are.
(cd "$APT_REPO_DIR" && apt-ftparchive packages "pool/$COMP") > "$work/Packages.raw"

keep="$work/keep"
: >"$keep"
for key in "${!best_file[@]}"; do
  name="${key%|*}"
  letter="${name:0:1}"
  printf '%s\t%s\n' "$key" "pool/$COMP/$letter/$name/${best_file[$key]##*/}" >>"$keep"
done
awk -v keepfile="$keep" '
  BEGIN {
    ORS = "\n\n"
    RS = "\n"
    while ((getline line < keepfile) > 0) {
      split(line, a, "\t")
      keep[a[1]] = a[2]
    }
    close(keepfile)
    RS = ""
  }
  {
    pkg = ""; arch = ""; fn = ""
    n = split($0, lines, "\n")
    for (i = 1; i <= n; i++) {
      if (lines[i] ~ /^Package: /) pkg = substr(lines[i], 10)
      else if (lines[i] ~ /^Architecture: /) arch = substr(lines[i], 15)
      else if (lines[i] ~ /^Filename: /) fn = substr(lines[i], 11)
    }
    key = pkg "|" arch
    if ((key in keep) && fn != keep[key]) next
    print $0
  }
' "$work/Packages.raw" > "$work/Packages"

# Build the index in a clean metadata tree (like .strata/ref/build-apt-repo.sh):
# apt-ftparchive release must see only the component index files, so its
# checksums list main/binary-*/Packages and never a stale Release/InRelease.
metadata="$work/metadata"
mkdir -p "$metadata/$COMP/binary-amd64" "$metadata/$COMP/binary-arm64" "$metadata/$COMP/binary-all"

# Split the combined index by Architecture into the three binary-* dirs.
split_index() {
  local arch="$1"
  awk -v arch="$arch" '
    BEGIN { RS = ""; ORS = "\n\n" }
    { if ($0 ~ ("(^|\n)Architecture: " arch "(\n|$)")) print $0 }
  ' "$work/Packages" > "$metadata/$COMP/binary-$arch/Packages"
}

for arch in amd64 arm64 all; do
  split_index "$arch"
  gzip -n9c "$metadata/$COMP/binary-$arch/Packages" > \
    "$metadata/$COMP/binary-$arch/Packages.gz"
done

echo "Generating Release metadata…"
(cd "$metadata" && apt-ftparchive \
  -o APT::FTPArchive::Release::Origin="SuperMox" \
  -o APT::FTPArchive::Release::Label="SuperMox apt repository" \
  -o APT::FTPArchive::Release::Suite="$DIST" \
  -o APT::FTPArchive::Release::Codename="$DIST" \
  -o APT::FTPArchive::Release::Architectures="amd64 arm64 all" \
  -o APT::FTPArchive::Release::Components="$COMP" \
  release .) > "$work/Release"

gpg --batch --yes --local-user "$SIGNING_KEY" --digest-algo SHA256 \
  --clearsign --output "$work/InRelease" "$work/Release"
gpg --batch --yes --local-user "$SIGNING_KEY" --digest-algo SHA256 \
  --armor --detach-sign --output "$work/Release.gpg" "$work/Release"

# Prove the signature verifies against the keyring the package ships.
gpg --batch --homedir "$work/verify-key" --no-default-keyring \
  --keyring "$KEYRING" --verify "$work/InRelease" >/dev/null ||
  die "InRelease does not verify against the shipped keyring"

# --- Switch metadata atomically --------------------------------------------
# Stage the whole new suite tree, then swap it into dists/<suite> with two
# renames. A reader interrupted before the switch sees the complete old
# snapshot (old metadata + old .debs, both untouched); one interrupted after
# sees the complete new snapshot. The neither-window between the two renames is
# two syscalls wide.
stage="$APT_REPO_DIR/.supermox-stage.$$"
rm -rf "$stage" "$dist_root.old"
mkdir -p "$stage/$DIST/$COMP/binary-amd64" \
         "$stage/$DIST/$COMP/binary-arm64" \
         "$stage/$DIST/$COMP/binary-all"
for arch in amd64 arm64 all; do
  cp "$metadata/$COMP/binary-$arch/Packages" \
     "$metadata/$COMP/binary-$arch/Packages.gz" \
     "$stage/$DIST/$COMP/binary-$arch/"
done
cp "$work/Release" "$work/Release.gpg" "$work/InRelease" "$stage/$DIST/"

if [ -n "${SUPERMOX_APT_REPO_PRE_SWITCH_CMD:-}" ]; then
  bash -c "$SUPERMOX_APT_REPO_PRE_SWITCH_CMD"
fi

mv "$dist_root" "$dist_root.old"
mv "$stage/$DIST" "$dist_root"
rm -rf "$stage" "$dist_root.old"

# --- Remove older versions of each republished (package, architecture) ------
# The new metadata is now live, so the pool's old .debs of a republished
# (package, architecture) are unreferenced; drop them so the pool holds exactly
# one version per (package, architecture) we publish. Architectures we did not
# republish keep their .deb.
for key in "${!best_file[@]}"; do
  name="${key%|*}"
  arch="${key#*|}"
  letter="${name:0:1}"
  pkg_dir="$pool_root/$letter/$name"
  newbase="${best_file[$key]##*/}"
  shopt -s nullglob
  for f in "$pkg_dir/${name}_"*"_${arch}.deb"; do
    [ "${f##*/}" = "$newbase" ] && continue
    rm -f "$f"
  done
  shopt -u nullglob
done

echo "Published ${#managed[@]} package(s) from $DEB_DIR into $dist_root"
