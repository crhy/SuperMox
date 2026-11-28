#!/usr/bin/env bash
# Guard the build VM's /etc/init.d against build-dependency installs.
#
# apt pulling a Proxmox runtime package into the build VM (smx04, 2026-11-28) left 18
# /etc/init.d scripts mode 0644: the boot then prints "Permission denied" for every
# SuperMox/pve service, eth0 never comes up and ssh stops answering, which kills the VM
# for the rest of a task. `save` snapshots the init scripts and their modes, `check`
# restores any mode a build changed and fails if a script that existed before is gone.
#
# usage: scripts/vm-check-initd.sh save | check
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
vm_ssh="$repo_root/scripts/vm-ssh.sh"

mode="${1:-}"

case "$mode" in
  save)
    bash "$vm_ssh" 'mkdir -p /root/build
      stat -c "%a %n" /etc/init.d/* 2>/dev/null > /root/build/initd-modes.txt'
    ;;
  check)
    bash "$vm_ssh" 'bash -s' <<'REMOTE'
set -e
snap=/root/build/initd-modes.txt
if [ ! -f "$snap" ]; then
  echo "WARN: no init.d snapshot (/root/build/initd-modes.txt); run vm-check-initd.sh save first"
  exit 0
fi
lost=""
fixed=""
while read -r want path; do
  [ -f "$path" ] || { lost="$lost $path"; continue; }
  now="$(stat -c "%a" "$path")"
  [ "$now" = "$want" ] && continue
  chmod "$want" "$path"
  fixed="$fixed $path($now->$want)"
done < "$snap"
if [ -n "$fixed" ]; then
  echo "FIXED: init.d modes restored:$fixed"
fi
if [ -n "$lost" ]; then
  echo "LOST: init.d scripts removed:$lost"
  exit 1
fi
REMOTE
    ;;
  *)
    printf 'usage: %s save | check\n' "${0##*/}" >&2
    exit 2
    ;;
esac
