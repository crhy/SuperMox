#!/usr/bin/env bash
# Build Proxmox's Rust crate Debian packages (librust-*-dev) in the build VM and
# drop them into the VM's local apt repository, in the order given.
#
# pve-rs 0.16.8's Build-Depends name debcargo's *versioned* crate packages
# (librust-proxmox-apt-1+cache-dev, librust-proxmox-apt-api-types-3+default-dev, ...).
# download.proxmox.com/debian/devel publishes those names only as `Provides:` of its
# current crate builds, and for some crates the version it ships is older than the one
# pve-rs needs, so exactly those crates are rebuilt here from proxmox.git with
# Proxmox's own tooling: proxmox.git's build.sh runs debcargo, which emits the
# versioned names, then dpkg-buildpackage.
#
# usage: scripts/vm-build-crate.sh <crate> [<crate> ...]
#   CRATES_GIT_URL / CRATES_GIT_REF pick the proxmox.git checkout (default: HEAD);
#   the clone lives in $SUPERMOX_CRATES_DIR (default build/crates/proxmox).
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$repo_root/scripts/local-env.sh"
vm_ssh="$repo_root/scripts/vm-ssh.sh"

CRATES_GIT_URL="${CRATES_GIT_URL:-https://git.proxmox.com/git/proxmox.git}"
CRATES_GIT_REF="${CRATES_GIT_REF:-}"
CRATES_DIR="${SUPERMOX_CRATES_DIR:-$repo_root/build/crates/proxmox}"
vm_parent=/root/build/crates-proxmox

if [ "$#" -lt 1 ]; then
  printf 'usage: %s <crate> [<crate> ...]\n' "${0##*/}" >&2
  exit 2
fi

# --- the host-side crate checkout ------------------------------------------------
if [ ! -d "$CRATES_DIR/.git" ]; then
  printf 'cloning %s into %s\n' "$CRATES_GIT_URL" "$CRATES_DIR"
  mkdir -p "$(dirname "$CRATES_DIR")"
  if ! git clone --depth 1 "$CRATES_GIT_URL" "$CRATES_DIR" >"$repo_root/build/crates-clone.log" 2>&1; then
    printf 'FAIL: clone %s (see build/crates-clone.log)\n' "$CRATES_GIT_URL" >&2
    exit 1
  fi
fi
if [ -n "$CRATES_GIT_REF" ]; then
  git -C "$CRATES_DIR" checkout --quiet "$CRATES_GIT_REF"
fi
printf 'crates: %s at %s\n' "$CRATES_DIR" "$(git -C "$CRATES_DIR" rev-parse --short HEAD)"

# --- the crate versions each build must produce ----------------------------------
for crate in "$@"; do
  if [ ! -f "$CRATES_DIR/$crate/debian/changelog" ]; then
    printf 'ERROR: no crate %s with a debian/changelog in %s\n' "$crate" "$CRATES_DIR" >&2
    exit 2
  fi
  printf '  %s -> %s\n' "$crate" "$(dpkg-parsechangelog -l "$CRATES_DIR/$crate/debian/changelog" -S Version)"
done

# --- copy the checkout into the VM once ------------------------------------------
bash "$repo_root/scripts/vm-check-initd.sh" save
tar -C "$(dirname "$CRATES_DIR")" --exclude=.git -cf - "$(basename "$CRATES_DIR")" |
  bash "$vm_ssh" "rm -rf $vm_parent && mkdir -p $vm_parent && tar -C $vm_parent -xf -"

# --- build each crate in dependency order ----------------------------------------
remote=$(cat <<'REMOTE'
set -e
export DEBIAN_FRONTEND=noninteractive DEBEMAIL='root@localhost' DEBFULLNAME='SuperMox'
# The crates' own tests run against the box they build on: proxmox-apt's
# `repositories` test aborts on Devuan's /etc/debian_version ("4.0 (freia ceres)"),
# which Proxmox's Debian-code-name table does not know. Upstream CI runs them on
# Debian, so the test failure is environmental, not a regression.
export DEB_BUILD_OPTIONS=nocheck
cd /root/build/crates-proxmox/proxmox
# Install the crate packages the local repo holds for <crate>: the next crate in the
# list resolves its dependencies through the *installed* /usr/share/cargo/registry
# sources, and an older crate package already on the box (debcargo's dependency lines
# from a workspace-inherited Cargo.toml carry no version constraint) would otherwise
# be compiled against.
install_local() {
  # The repo index has to know about the package before apt can pick its version.
  (cd /root/localrepo && dpkg-scanpackages . > Packages 2>/dev/null)
  apt-get update >/dev/null 2>&1 || true
  # compgen because the pattern arrives quoted: "$1" would make its *'s literal.
  while IFS= read -r deb; do
    lpkg="$(dpkg-deb -f "$deb" Package)"
    lver="$(dpkg-deb -f "$deb" Version)"
    echo "  installing $lpkg=$lver"
    apt-get install -y --no-install-recommends --allow-downgrades "$lpkg=$lver" 2>&1 | tail -3 || \
      echo "WARN: could not install $lpkg=$lver into the VM"
  done < <(compgen -G "/root/localrepo/$1" || true)
}
for crate in "$@"; do
  ver="$(dpkg-parsechangelog -l "$crate/debian/changelog" -S Version)"
  if compgen -G "/root/localrepo/librust-${crate}*_${ver}*.deb" > /dev/null; then
    echo "SKIP $crate $ver: already in the local repo"
    install_local "librust-${crate}*_${ver}*.deb"
    continue
  fi
  echo "=== $crate $ver: debcargo + build"
  # build.sh runs debcargo (which writes the versioned package names), then
  # dpkg-buildpackage. NOTEST=1 skips its extra `cargo test --all-features`.
  NOTEST=1 ./build.sh "$crate" || true
  dir="build/$crate"
  if [ ! -d "$dir/debian" ]; then
    echo "FAIL: $crate: debcargo produced no $dir"
    exit 1
  fi
  # build.sh's dpkg-buildpackage aborts on uninstalled build deps, so satisfy
  # them the way the SuperMox component builds do, then build.
  cd "$dir"
  mk-build-deps --install --remove --tool 'apt-get -y --no-install-recommends' debian/control
  if [ -f /root/build/initd-modes.txt ]; then
    while read -r imode ipath; do
      if [ ! -f "$ipath" ]; then echo "WARN: build deps removed $ipath"; continue; fi
      inow="$(stat -c "%a" "$ipath")"
      [ "$inow" = "$imode" ] && continue
      chmod "$imode" "$ipath"
      echo "FIXED: $ipath mode $inow -> $imode"
    done < /root/build/initd-modes.txt
  fi
  dpkg-buildpackage -b -us -uc
  cd ..
  cp ./*.deb /root/localrepo/ 2>/dev/null || true
  install_local "librust-${crate}*_${ver}*.deb"
  cd /root/build/crates-proxmox/proxmox
  echo "DONE $crate $ver: $(ls -1 /root/localrepo/librust-${crate}*_${ver}*.deb 2>/dev/null | tr '\n' ' ')"
done
echo "CRATES-DONE"
REMOTE
)

# A crate build is long, and a crate build that dies with a dropped ssh channel
# wastes the run: start it detached in the VM and poll its log. The script is
# idempotent (a crate already in /root/localrepo is skipped), so a host side that
# dies only means running it again.
printf '%s\n' "$remote" | bash "$vm_ssh" 'cat > /root/build/crate-build.sh'
launch="setsid nohup bash /root/build/crate-build.sh $(printf '%q ' "$@") \
  </dev/null >/root/build/crate-build.log 2>&1 & sleep 2; test -s /root/build/crate-build.log && echo started || echo started"
if ! bash "$vm_ssh" "$launch"; then
  printf 'FAIL: crate build did not start\n' >&2
  exit 1
fi

waited=0
while ! bash "$vm_ssh" 'grep -q "^CRATES-DONE" /root/build/crate-build.log 2>/dev/null'; do
  if [ "$waited" -ge 1500 ]; then
    printf 'STILL BUILDING after %ss: run %s again to keep waiting\n' "$waited" "$0" >&2
    exit 3
  fi
  sleep 20
  waited=$((waited + 20))
done

bash "$vm_ssh" 'cat /root/build/crate-build.log' >> "$repo_root/build/vm-build-crate.log"
if bash "$vm_ssh" 'grep -qE "^(FAIL|ERROR)" /root/build/crate-build.log'; then
  printf 'FAIL: crate build (see build/vm-build-crate.log)\n' >&2
  tail -n 30 "$repo_root/build/vm-build-crate.log" >&2
  exit 1
fi

bash "$repo_root/scripts/vm-check-initd.sh" check

for deb in $(bash "$vm_ssh" "ls -1 /root/localrepo/librust-*.deb"); do
  name="$(basename "$deb")"
  if [ ! -f "$SUPERMOX_VM_DIR/debs/$name" ]; then
    bash "$vm_ssh" "cat $deb" > "$SUPERMOX_VM_DIR/debs/$name"
  fi
done
printf 'OK: crates built: %s\n' "$*"
