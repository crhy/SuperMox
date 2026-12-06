#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
vm_ssh="$repo_root/scripts/vm-ssh.sh"
# Paths: environment > config/local.env > build/ default (see docs/development.md).
source "$repo_root/scripts/local-env.sh"

VM_DIR="$SUPERMOX_VM_DIR"
VM_SSH_PORT="${SUPERMOX_VM_SSH_PORT:-2223}"
INIT_SCRIPTS="${INIT_SCRIPTS:-$repo_root/config/init-scripts.txt}"
SHIPPED_SCRIPTS="${SHIPPED_SCRIPTS:-$repo_root/config/shipped-scripts.txt}"

ssh_opts=(
  -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null
  -o ConnectTimeout=10
)

dry_run=0
component=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=1 ;;
    *) component="$arg" ;;
  esac
done

if [ -z "$component" ]; then
  printf 'usage: %s [--dry-run] <component|packaging-name>\n' "${0##*/}" >&2
  exit 2
fi

remote() {
  bash "$vm_ssh" "$@"
}

read_subdirs() {
  local comp="$1"
  local file="$repo_root/config/build-subdirs.txt"
  local line rest
  local -a words
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%%#*}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || continue
    if [ "${line%% *}" = "$comp" ]; then
      rest="${line#* }"
      [ "$rest" = "$line" ] && continue
      read -ra words <<< "$rest"
      for _w in "${words[@]}"; do
        printf '%s\n' "$_w"
      done
    fi
  done < "$file"
}

# Classify the name: an upstream component (from fetch-upstream.sh --list) or
# one of our own Debian source packages under packaging/<name>/debian/control.
packaging_dir="$repo_root/packaging/$component"
is_packaging=0
[ -f "$packaging_dir/debian/control" ] && is_packaging=1

is_component=0
while IFS= read -r _c; do
  [ "$_c" = "$component" ] && is_component=1
done < <(bash "$repo_root/scripts/fetch-upstream.sh" --list)

if [ "$is_packaging" -eq 1 ] && [ "$is_component" -eq 1 ]; then
  printf 'ERROR: %s exists both as an upstream component and under packaging/\n' "$component" >&2
  exit 2
fi

# Subdirs only apply to upstream components; packaging/<name>/ is a single source dir.
subdirs=()
if [ "$is_packaging" -eq 0 ]; then
  while IFS= read -r _s; do
    [ -n "$_s" ] && subdirs+=("$_s")
  done < <(read_subdirs "$component")
fi

# Remote build base under /root/build, the local dir to tar, the VM copy target,
# the per-build cd dirs (relative to /root/build) and the log file.
if [ "$is_packaging" -eq 1 ]; then
  remote_base="pkg-$component"
  src_local="$repo_root/build/pkg-stage/$component"
  copy_target="/root/build/pkg-$component/$component"
  build_dirs=("$remote_base/$component")
  log="$repo_root/build/logs/pkg-$component.log"
else
  remote_base="$component"
  src_local="$repo_root/build/patched/$component/$component"
  copy_target="/root/build/$component"
  if [ "${#subdirs[@]}" -gt 0 ]; then
    build_dirs=()
    for _s in "${subdirs[@]}"; do
      build_dirs+=("$component/$_s")
    done
  else
    build_dirs=("$component")
  fi
  log="$repo_root/build/logs/$component.log"
fi

copy_debs_back() {
  mkdir -p "$VM_DIR/debs"
  while IFS= read -r deb; do
    [ -n "$deb" ] || continue
    sshpass -p supermox scp -P "$VM_SSH_PORT" "${ssh_opts[@]}" \
      "root@127.0.0.1:$deb" "$VM_DIR/debs/"
  done < <(remote "find /root/localrepo -maxdepth 1 -type f -name '*.deb'")
}

if [ "$dry_run" -eq 1 ]; then
  if [ "$is_packaging" -eq 1 ]; then
    printf 'DRY-RUN: build pkg-%s (own packaging dir, no VM changes)\n' "$component"
    printf '  rm -rf build/pkg-stage/%s && rsync -a packaging/%s/ build/pkg-stage/%s/ && copy init.d service scripts into build/pkg-stage/%s/debian/\n' "$component" "$component" "$component" "$component"
    printf '  tar -C build/pkg-stage/%s -cf - . | scripts/vm-ssh.sh "rm -rf /root/build/pkg-%s/%s && mkdir -p /root/build/pkg-%s/%s && tar -C /root/build/pkg-%s/%s -xf -"\n' "$component" "$component" "$component" "$component" "$component" "$component" "$component"
    printf '  in VM /root/build/pkg-%s/%s: apt-get update\n' "$component" "$component"
    printf '  in VM /root/build/pkg-%s/%s: mk-build-deps --build-profiles=nocheck --install --remove --tool "apt-get -y --no-install-recommends" debian/control\n' "$component" "$component"
    printf '  in VM /root/build/pkg-%s/%s: dpkg-buildpackage -b -us -uc\n' "$component" "$component"
    printf '  copy *.deb to /root/localrepo, dpkg-scanpackages . > Packages, apt-get update\n'
    printf '  scp new *.deb from /root/localrepo to %s/debs/\n' "$VM_DIR"
    printf '  prune superseded debs in %s/debs/ (scripts/prune-debs.sh)\n' "$VM_DIR"
    printf '  log to build/logs/pkg-%s.log\n' "$component"
    exit 0
  fi
  printf 'DRY-RUN: build %s (no VM changes)\n' "$component"
  printf '  rm -rf build/patched && scripts/apply-patches.sh build/patched\n'
  printf '  tar -C build/patched/%s/%s -cf - . | scripts/vm-ssh.sh "rm -rf /root/build/%s && mkdir -p /root/build/%s && tar -C /root/build/%s -xf -"\n' "$component" "$component" "$component" "$component" "$component"
  if [ "${#subdirs[@]}" -gt 0 ]; then
    for _s in "${subdirs[@]}"; do
      printf '  in VM /root/build/%s/%s: apt-get update\n' "$component" "$_s"
      printf '  in VM /root/build/%s/%s: mk-build-deps --build-profiles=nocheck --install --remove --tool "apt-get -y --no-install-recommends" debian/control\n' "$component" "$_s"
      printf '  in VM /root/build/%s/%s: make deb (if Makefile has deb: target) else dpkg-buildpackage -b -us -uc\n' "$component" "$_s"
      printf '  copy *.deb to /root/localrepo, dpkg-scanpackages . > Packages, apt-get update\n'
    done
  else
    printf '  in VM /root/build/%s: apt-get update\n' "$component"
    printf '  in VM /root/build/%s: mk-build-deps --build-profiles=nocheck --install --remove --tool "apt-get -y --no-install-recommends" debian/control\n' "$component"
    printf '  in VM /root/build/%s: make deb (if Makefile has deb: target) else dpkg-buildpackage -b -us -uc\n' "$component"
    printf '  copy *.deb to /root/localrepo and run dpkg-scanpackages . > Packages\n'
  fi
  printf '  scp new *.deb from /root/localrepo to %s/debs/\n' "$VM_DIR"
  printf '  prune superseded debs in %s/debs/ (scripts/prune-debs.sh)\n' "$VM_DIR"
  printf '  log to build/logs/%s.log\n' "$component"
  exit 0
fi

if ! command -v sshpass >/dev/null 2>&1; then
  printf 'ERROR: sshpass is not installed\n' >&2
  exit 1
fi

mkdir -p "$repo_root/build/logs"

if [ "$is_packaging" -eq 0 ]; then
  rm -rf "$repo_root/build/patched"
  if ! "$repo_root/scripts/apply-patches.sh" "$repo_root/build/patched" >"$log" 2>&1; then
    printf 'FAIL: apply-patches.sh\n' >&2
    tail -n 30 "$log" >&2
    exit 1
  fi
  if [ ! -d "$src_local" ]; then
    printf 'ERROR: no patched source for component: %s\n' "$component" >&2
    exit 1
  fi
fi

if [ "$is_packaging" -eq 1 ]; then
  # init.d/<svc> is the single source of truth; stage the packaging dir under build/
  # and copy the service scripts into its debian/ so the repo copy stays the only one.
  rm -rf "$src_local"
  mkdir -p "$src_local"
  rsync -a --exclude .git "$packaging_dir/" "$src_local/"
  if [ -f "$INIT_SCRIPTS" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%%#*}"
      line="${line#"${line%%[![:space:]]*}"}"
      line="${line%"${line##*[![:space:]]}"}"
      [ -n "$line" ] || continue
      read -r comp pkg svc <<< "$line"
      [ "$comp" = "$component" ] || continue
      [ -f "$repo_root/init.d/$svc" ] || continue
      mkdir -p "$src_local/debian"
      install -m 0755 "$repo_root/init.d/$svc" "$src_local/debian/$pkg.$svc.init"
    done < "$INIT_SCRIPTS"
  fi
  # Extra scripts shipped by a package: the repo copy (scripts/) is the only
  # one; it is staged into the packaging copy at its install path.
  if [ -f "$SHIPPED_SCRIPTS" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%%#*}"
      line="${line#"${line%%[![:space:]]*}"}"
      line="${line%"${line##*[![:space:]]}"}"
      [ -n "$line" ] || continue
      read -r pkg src dest <<< "$line"
      [ "$pkg" = "$component" ] || continue
      [ -f "$repo_root/$src" ] || continue
      mkdir -p "$src_local/$(dirname "$dest")"
      install -m 0755 "$repo_root/$src" "$src_local/$dest"
    done < "$SHIPPED_SCRIPTS"
  fi
fi

# Snapshot the VM's init scripts first: mk-build-deps below installs build
# dependencies from Proxmox's repositories, which is what broke them once.
bash "$repo_root/scripts/vm-check-initd.sh" save

if ! {
  printf '\n=== copy source to VM ===\n'
  tar -C "$src_local" -cf - . |
    bash "$vm_ssh" "rm -rf $copy_target && mkdir -p $copy_target && tar -C $copy_target -xf -"

  printf '\n=== build in VM ===\n'
  {
    printf 'dirs=('
    for _d in "${build_dirs[@]}"; do
      printf '%q ' "$_d"
    done
    printf ')\n'
    cat <<'REMOTE'
set -e
export DEBIAN_FRONTEND=noninteractive DEBEMAIL='root@localhost' DEBFULLNAME='SuperMox'
export DEB_BUILD_PROFILES=nocheck DEB_BUILD_OPTIONS=nocheck
# mk-build-deps builds the dummy package maintainer email from `hostname -f`;
# make the VM hostname resolvable so that does not fail with "Name or service not known".
hn="$(hostname)"; grep -qE "[[:space:]]${hn}$" /etc/hosts || printf '127.0.0.1 %s\n' "$hn" >> /etc/hosts
# bindgen 0.71 mis-parses headers with libclang 22 (nettle-sys got opaque RSA structs); use libclang 21 when present.
if [ -d /usr/lib/llvm-21/lib ]; then export LIBCLANG_PATH=/usr/lib/llvm-21/lib; fi
for p in $(dpkg -l '*-build-deps' 2>/dev/null | awk '/^i/{print $2}'); do
  dpkg --remove --force-remove-reinstreq "$p" 2>/dev/null || true
done
apt-get -y -f install >/dev/null 2>&1 || true
for d in "${dirs[@]}"; do
  apt-get update >/dev/null 2>&1 || true
  cd "/root/build/$d"
  # Some packages (librados2-perl) generate debian/control from control.in at build time.
  if [ ! -f debian/control ] && [ -f debian/control.in ]; then
    sed -e "s|@PERLAPI@|perlapi-$(perl -MConfig -e 'print $Config{debian_abi}//$Config{version};')|g" debian/control.in > debian/control
  fi
  mk-build-deps --build-profiles=nocheck --install --remove --tool 'apt-get -y --no-install-recommends' debian/control
  # A build-dependency install must never leave an /etc/init.d script non-executable
  # (smx04 2026-11-28: 18 scripts went 0644 and the VM stopped booting): restore every
  # mode the snapshot recorded and warn about scripts apt removed.
  if [ -f /root/build/initd-modes.txt ]; then
    while read -r imode ipath; do
      if [ ! -f "$ipath" ]; then echo "WARN: build deps removed $ipath"; continue; fi
      inow="$(stat -c "%a" "$ipath")"
      [ "$inow" = "$imode" ] && continue
      chmod "$imode" "$ipath"
      echo "FIXED: $ipath mode $inow -> $imode"
    done < /root/build/initd-modes.txt
  fi
  # "make deb" can fail after the debs are built (lintian) or before (compile);
  # a failed build must not pass on debs an earlier component left in the parent
  # dir, so gate on a deb carrying this tree's version, which is removed first.
  ver=$(dpkg-parsechangelog -l debian/changelog -S Version)
  rm -f "./*_${ver}"*.deb "../*_${ver}"*.deb 2>/dev/null || true
  if grep -qE '^deb[[:space:]:]' Makefile; then
    make deb || true
  else
    dpkg-buildpackage -b -us -uc
  fi
  if ! ls ./*"_${ver}"*.deb ../*"_${ver}"*.deb 2>/dev/null | grep -q .; then
    echo "ERROR: build failed in $d: no .deb for version $ver" >&2
    exit 1
  fi
  cp ./*.deb /root/localrepo/ 2>/dev/null || true
  cp .././*.deb /root/localrepo/ 2>/dev/null || true
  cd /root/localrepo && dpkg-scanpackages . > Packages 2>/dev/null
  apt-get update >/dev/null 2>&1 || true
done
chmod o+x /root 2>/dev/null || true
chmod 644 /root/localrepo/*.deb 2>/dev/null || true
chmod 644 /root/localrepo/Packages 2>/dev/null || true
REMOTE
  } | bash "$vm_ssh" "bash -s"
} >>"$log" 2>&1; then
  printf 'FAIL: build %s\n' "$component" >&2
  tail -n 30 "$log" >&2
  exit 1
fi

if ! copy_debs_back; then
  printf 'FAIL: copy debs back for %s\n' "$component" >&2
  tail -n 30 "$log" >&2
  exit 1
fi

# Second guard after the debs are in the repo: apt-get update ran on it, and a
# script that vanished entirely cannot be restored by mode alone.
if ! bash "$repo_root/scripts/vm-check-initd.sh" check; then
  printf 'FAIL: %s: an /etc/init.d script was lost during the build\n' "$component" >&2
  tail -n 10 "$log" >&2
  exit 1
fi

# Drop superseded debs so $VM_DIR/debs holds only the newest version of each
# package/arch (see scripts/prune-debs.sh).
bash "$repo_root/scripts/prune-debs.sh" "$VM_DIR/debs"

printf 'OK: built %s; debs in %s/debs/ and /root/localrepo\n' "$component" "$VM_DIR"
