#!/usr/bin/env bash
# templates/windows11/export-proxmox.sh - produce what Proxmox/SuperMox needs:
# the qcow2 plus a ready qm config and the exact import commands.
# Usage: export-proxmox.sh <image.qcow2> [vmid] [storage]
#        export-proxmox.sh --config-only <image.qcow2> [vmid] [storage]
set -euo pipefail

config_only=0
if [ "${1:-}" = "--config-only" ]; then config_only=1; shift; fi
IMG="${1:?usage: export-proxmox.sh [--config-only] <image.qcow2> [vmid] [storage]}"
VMID="${2:-101}"
STORAGE="${3:-local-lvm}"
NAME="win11-lean"

CONF="$(mktemp)"
cat > "$CONF" <<EOF
agent: enabled=1
bios: ovmf
boot: order=scsi0
cores: 4
cpu: host
efidisk0: $STORAGE:1,format=raw
machine: q35
memory: 8192
name: $NAME
net0: virtio,bridge=vmbr0
ostype: win11
scsi0: $STORAGE:vm-$VMID-disk-0
scsihw: virtio-scsi-single
tpmstate0: $STORAGE:1,version=v2.0
EOF

if [ "$config_only" = "1" ]; then
    cat "$CONF"
    rm -f "$CONF"
    exit 0
fi

OUT="$(dirname "$IMG")/$NAME-$VMID.conf"
cp "$CONF" "$OUT"
cat <<EOF
# Proxmox/SuperMox import for $IMG (vmid $VMID, storage $STORAGE)
# Config written to $OUT

qm create $VMID --name $NAME --machine q35 --bios ovmf \\
  --efidisk0 $STORAGE:1,format=raw --tpmstate0 $STORAGE:1,version=v2.0 \\
  --memory 8192 --cores 4 --cpu host --scsihw virtio-scsi-single \\
  --net0 virtio,bridge=vmbr0 --ostype win11 --agent enabled=1

qm importdisk $VMID "$IMG" $STORAGE

qm set $VMID --scsi0 $STORAGE:vm-$VMID-disk-0 --boot order=scsi0

# The QEMU guest agent is installed inside the image at first logon
# (virtio-win ISO guest-agent/qemu-ga-x86_64.msi), so agent=1 works after boot.
EOF
rm -f "$CONF"