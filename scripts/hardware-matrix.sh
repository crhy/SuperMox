#!/usr/bin/env bash
# hardware-matrix.sh — the SuperMox hardware matrix (SuperMox#3: "testing
# against replicated base hardware of all common platforms", "representative
# CPU/firmware/storage/network profiles").
#
# One line per target profile SuperMox names in AGENTS.md (amd64 first, then
# arm64, armhf, riscv64, loong64), each with what that profile needs and what
# this host can actually do with it:
#
#   profile=            the Debian architecture name
#   kernel=             the kernel package that profile's rootfs installs
#   qemu=               the QEMU binary that runs a guest of that architecture
#   console=            the guest's serial console
#   machine=            the QEMU machine options ('-' for the default machine)
#   binfmt=             the binfmt_misc entry name for that emulator
#   qemu_present=       yes|no  the QEMU binary is on PATH on this host
#   binfmt_registered=  yes|no  foreign-arch execution is registered here
#   native=             yes|no  the profile is this host's own architecture
#   rootfs=             ok|fail the profile's rootfs build dry-runs here
#
# plus one `host` line with this node's own capability probe (scripts/
# supermox-node-caps.sh): arch, kvm, lxc, cpus, mem_mb.
#
# The run fails when a targeted profile has no QEMU binary on this host: that
# platform cannot be reproduced here at all, and a monthly run must record that
# instead of reporting a green matrix. A profile whose binfmt entry is missing
# is recorded, not failed: the host simply cannot build that foreign rootfs.
#
#   usage: bash scripts/hardware-matrix.sh [--json]
#
# Offline: no VM is started, no network is used, mmdebstrap is only dry-run.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=./arch.sh
source "$repo_root/scripts/arch.sh"

json=0
for arg in "$@"; do
  case "$arg" in
    --json) json=1 ;;
    -h | --help)
      printf 'usage: %s [--json]\n' "${0##*/}"
      exit 0
      ;;
    *)
      printf 'ERROR: unknown argument: %s\n' "$arg" >&2
      printf 'usage: %s [--json]\n' "${0##*/}" >&2
      exit 2
      ;;
  esac
done

PROFILES=(amd64 arm64 armhf riscv64 loong64)

host_arch="$(dpkg --print-architecture 2>/dev/null || printf unknown)"

# The host's own capability line, straight from the shipped probe.
host_caps="$(bash "$repo_root/scripts/supermox-node-caps.sh")"
caps_get() {
  printf '%s\n' "$host_caps" | sed -n "s/^$1=//p"
}

missing=0
profile_lines=()
json_profiles=()

for profile in "${PROFILES[@]}"; do
  # The sourced arch.sh helpers read this at call time, so shellcheck cannot see
  # the use; it is not exported because nothing outside this script needs it.
  # shellcheck disable=SC2034
  SUPERMOX_ARCH="$profile"

  kernel="$(supermox_kernel_pkg)"
  qemu="$(supermox_qemu_bin)"
  console="$(supermox_console)"
  machine="$(supermox_machine_opts)"
  [ -n "$machine" ] || machine="-"
  binfmt="$(supermox_binfmt_name)"

  qemu_present=no
  command -v "$qemu" >/dev/null 2>&1 && qemu_present=yes

  binfmt_registered=no
  [ -e "/proc/sys/fs/binfmt_misc/qemu-$binfmt" ] && binfmt_registered=yes

  native=no
  [ "$profile" = "$host_arch" ] && native=yes

  rootfs=ok
  if ! SUPERMOX_ARCH="$profile" bash "$repo_root/scripts/build-rootfs.sh" --dry-run >/dev/null 2>&1; then
    rootfs=fail
  fi

  if [ "$qemu_present" != yes ]; then
    missing=$((missing + 1))
  fi

  line="profile=$profile kernel=$kernel qemu=$qemu console=$console machine=$machine"
  line="$line binfmt=$binfmt qemu_present=$qemu_present binfmt_registered=$binfmt_registered"
  line="$line native=$native rootfs=$rootfs"
  profile_lines+=("$line")
  json_profiles+=("$(printf '{"profile": "%s", "kernel": "%s", "qemu": "%s", "console": "%s", "machine": "%s", "binfmt": "%s", "qemu_present": "%s", "binfmt_registered": "%s", "native": "%s", "rootfs": "%s"}' \
    "$profile" "$kernel" "$qemu" "$console" "$machine" "$binfmt" \
    "$qemu_present" "$binfmt_registered" "$native" "$rootfs")")
done

host_line="host arch=$(caps_get arch) kvm=$(caps_get kvm) lxc=$(caps_get lxc)"
host_line="$host_line cpus=$(caps_get cpus) mem_mb=$(caps_get mem_mb)"

if [ "$json" -eq 1 ]; then
  printf '{\n'
  printf '  "host": {'
  printf '"arch": "%s", "kvm": "%s", "lxc": "%s", "cpus": %s, "mem_mb": %s' \
    "$(caps_get arch)" "$(caps_get kvm)" "$(caps_get lxc)" "$(caps_get cpus)" "$(caps_get mem_mb)"
  printf '},\n'
  printf '  "profiles": ['
  first=1
  for p in "${json_profiles[@]}"; do
    if [ "$first" -eq 1 ]; then
      first=0
      printf '\n    %s' "$p"
    else
      printf ',\n    %s' "$p"
    fi
  done
  printf '\n  ]\n'
  printf '}\n'
else
  for l in "${profile_lines[@]}"; do
    printf '%s\n' "$l"
  done
  printf '%s\n' "$host_line"
  if [ "$missing" -gt 0 ]; then
    printf 'FAIL: %s targeted profile(s) have no QEMU binary on this host (%s): that platform cannot be reproduced here\n' \
      "$missing" "$host_arch"
    exit 1
  fi
fi

exit 0