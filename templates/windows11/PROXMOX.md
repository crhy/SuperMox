# SuperMox lean Windows 11 - moving the template to Proxmox

The build produces `/home/rhy/spaced-vm-tests/win11/win11-lean.qcow2` (64 GB thin,
installed, debloated, Rust apps in) and keeps `win11-lean-base.qcow2` as the
read-only base. Import it on any Proxmox/SuperMox host:

```sh
templates/windows11/export-proxmox.sh /path/to/win11-lean.qcow2 101 local-lvm
```

That writes `win11-lean-101.conf` and prints the exact commands:

```sh
qm create 101 --name win11-lean --machine q35 --bios ovmf \
  --efidisk0 local-lvm:1,format=raw --tpmstate0 local-lvm:1,version=v2.0 \
  --memory 8192 --cores 4 --cpu host --scsihw virtio-scsi-single \
  --net0 virtio,bridge=vmbr0 --ostype win11 --agent enabled=1

qm importdisk 101 /path/to/win11-lean.qcow2 local-lvm

qm set 101 --scsi0 local-lvm:vm-101-disk-0 --boot order=scsi0
```

The config matches the build VM exactly: q35, OVMF (UEFI), efidisk0, vTPM 2.0
(tpmstate0 version=v2.0), VirtIO SCSI single, VirtIO net, guest agent enabled,
ostype win11. The QEMU guest agent is installed inside the image at first logon
from the virtio-win ISO (`guest-agent/qemu-ga-x86_64.msi`), so `agent=1` works
as soon as the VM boots.

## Activation

No unofficial activators. Set `WIN11_PRODUCT_KEY` (the owner's own retail/KMS
key) when running `build.sh`; without it the template stays on the 90-day
evaluation. The admin account is `admin` with the password from
`WIN11_ADMIN_PASSWORD` (default `lean-vm-admin` - change it for anything that
leaves the build host).