#!/usr/bin/env bash
# templates/windows11/build.sh - build the SuperMox lean Windows 11 template.
# Downloads virtio-win (sha256-pinned), creates a 64 GB thin qcow2, runs the
# unattended install headless (OVMF + swtpm vTPM 2.0, q35, VirtIO SCSI/net),
# waits for the first-logon scripts (sshd marker + QGA), shuts down cleanly,
# keeps the installed disk as a read-only base and compacts the artifact.
#
# Env: WIN11_VM_DIR (default /home/rhy/spaced-vm-tests/win11),
#      WIN11_ADMIN_PASSWORD (default "lean-vm-admin", documented in PROXMOX.md),
#      WIN11_PRODUCT_KEY (optional; unset -> 90-day evaluation).
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
BUILD="$REPO_ROOT/build/windows11"
VM_DIR="${WIN11_VM_DIR:-/home/rhy/spaced-vm-tests/win11}"
WIN_ISO="$VM_DIR/win11-ltsc-eval-en-us.iso"
VIRTIO_ISO="$VM_DIR/virtio-win.iso"
VIRTIO_SHA256="303f7ae40dad495d6ae474fdc571df58958a4dbc5c37a522d80f9a203867949d"
ADMIN_PASSWORD="${WIN11_ADMIN_PASSWORD:-lean-vm-admin}"
BASE="$VM_DIR/win11-lean-base.qcow2"
RUN="$BUILD/run.qcow2"
ARTIFACT="$VM_DIR/win11-lean.qcow2"
PROOF="$VM_DIR/boot-proof.ppm"
OVMF_CODE="/usr/share/OVMF/OVMF_CODE_4M.secboot.fd"
OVMF_VARS_SRC="/usr/share/OVMF/OVMF_VARS_4M.fd"
INSTALL_TIMEOUT_S=3600   # 60 min for the unattended install + first logon
SHUTDOWN_TIMEOUT_S=300

mkdir -p "$BUILD" "$VM_DIR"
[ -f "$WIN_ISO" ] || { echo "ERROR: missing base ISO $WIN_ISO" >&2; exit 1; }
[ -f "$OVMF_CODE" ] || { echo "ERROR: missing OVMF firmware" >&2; exit 1; }

# --- virtio-win ISO, sha256-checked ---
if [ ! -f "$VIRTIO_ISO" ]; then
    echo "downloading virtio-win.iso"
    curl -sL -o "$VIRTIO_ISO.tmp" "https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso"
    mv "$VIRTIO_ISO.tmp" "$VIRTIO_ISO"
fi
echo "checking virtio-win.iso sha256"
echo "$VIRTIO_SHA256  $VIRTIO_ISO" | sha256sum -c -

# --- swtpm: system binary, else the deb-extracted copy (no root needed) ---
SWTPM_BIN=""
SWTPM_LD=""
if command -v swtpm >/dev/null 2>&1; then
    SWTPM_BIN="$(command -v swtpm)"
else
    SWTPM_ROOT="$BUILD/swtpm"
    if [ ! -x "$SWTPM_ROOT/root/usr/bin/swtpm" ]; then
        mkdir -p "$SWTPM_ROOT"
        (cd "$SWTPM_ROOT" && apt-get download swtpm swtpm-libs >/dev/null 2>&1)
        for d in "$SWTPM_ROOT"/*.deb; do dpkg-deb -x "$d" "$SWTPM_ROOT/root"; done
    fi
    [ -x "$SWTPM_ROOT/root/usr/bin/swtpm" ] || { echo "ERROR: no swtpm available" >&2; exit 1; }
    SWTPM_BIN="$SWTPM_ROOT/root/usr/bin/swtpm"
    SWTPM_LD="$SWTPM_ROOT/root/usr/lib/x86_64-linux-gnu/swtpm"
fi

# --- OVMF vars copy (writable per VM) ---
cp -f "$OVMF_VARS_SRC" "$BUILD/OVMF_VARS.fd"

# --- unattend USB stick (autounattend.xml + lean toolkit) ---
rm -rf "$BUILD/usbstick"; mkdir -p "$BUILD/usbstick"
cp "$SCRIPT_DIR/autounattend.xml" "$BUILD/usbstick/"
cp "$SCRIPT_DIR/debloat.ps1" "$SCRIPT_DIR/install-apps.ps1" "$SCRIPT_DIR/apps.txt" "$BUILD/usbstick/"
if [ -n "${WIN11_PRODUCT_KEY:-}" ]; then
    sed -i "s/__WIN11_PRODUCT_KEY__/$WIN11_PRODUCT_KEY/" "$BUILD/usbstick/autounattend.xml"
else
    # no product key: drop the ProductKey block, stay on the 90-day evaluation
    sed -i '/<ProductKey>/,/<\/ProductKey>/d' "$BUILD/usbstick/autounattend.xml"
fi
sed -i "s/__WIN11_ADMIN_PASSWORD__/$ADMIN_PASSWORD/g" "$BUILD/usbstick/autounattend.xml"

# --- swtpm daemon ---
rm -f "$BUILD/swtpm.sock" "$BUILD/swtpm.ctrl"
if [ -n "$SWTPM_LD" ]; then export LD_LIBRARY_PATH="$SWTPM_LD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"; fi
"$SWTPM_BIN" socket --tpm2 --ctrl type=unixio,path="$BUILD/swtpm.ctrl" \
    --server type=unixio,path="$BUILD/swtpm.sock" -d
sleep 1
[ -S "$BUILD/swtpm.sock" ] || { echo "ERROR: swtpm did not start" >&2; exit 1; }

start_qemu() {
    local disk="$1"
    qemu-system-x86_64 \
        -name win11-lean -machine q35 -enable-kvm -cpu host -m 8192 -smp 4 \
        -bios "$OVMF_CODE" \
        -drive if=pflash,format=raw,unit=1,file="$BUILD/OVMF_VARS.fd" \
        -drive file="$disk",if=none,id=disk0,format=qcow2 \
        -device virtio-scsi-pci,id=scsi0 \
        -device scsi-hd,drive=disk0,bus=scsi0,bootindex=1 \
        -cdrom "$WIN_ISO" -cdrom "$VIRTIO_ISO" \
        -nic user,hostfwd=tcp:127.0.0.1:2222-:22 \
        -device virtio-net-pci,net0 \
        -chardev socket,id=chrtpm,path="$BUILD/swtpm.sock" \
        -tpmdev emulator,id=tpm0,chardev=chrtpm \
        -device tpm-tis,tpmdev=tpm0 \
        -usb -device usb-storage,drive=stick,removable=on \
        -drive file=fat:rw:"$BUILD/usbstick",if=none,id=stick,format=raw \
        -chardev socket,id=qga0,path="$BUILD/qga.sock",server=on,wait=off \
        -device virtio-serial-pci,id=ser0 \
        -device virtserialport,chardev=qga0,name=org.qemu.guest_agent.0 \
        -qmp unix:"$BUILD/qmp.sock",server,nowait \
        -display none -monitor none \
        >> "$BUILD/qemu.log" 2>&1 &
    QEMU_PID=$!
}

qmp_cmd() {
    python3 - "$BUILD/qmp.sock" "$1" <<'EOF'
import json, socket, sys
path, cmd = sys.argv[1], sys.argv[2]
s = socket.socket(socket.AF_UNIX)
s.connect(path)
s.recv(65536)  # greeting
s.sendall((json.dumps(cmd) + "\n").encode())
data = b""
s.settimeout(10)
try:
    while True:
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
        if b'"return"' in data or b'"error"' in data:
            break
except socket.timeout:
    pass
print(data.decode(errors="replace")[:400])
EOF
}

wait_ssh() {
    local deadline=$((SECONDS + INSTALL_TIMEOUT_S))
    while [ $SECONDS -lt $deadline ]; do
        if ! kill -0 "$QEMU_PID" 2>/dev/null; then
            echo "ERROR: qemu exited during install; tail of qemu.log:" >&2
            tail -20 "$BUILD/qemu.log" >&2
            return 1
        fi
        if (exec 3<>/dev/tcp/127.0.0.1/2222) 2>/dev/null; then
            exec 3<&- 3>&-
            echo "ssh port up at $(date -u +%H:%M:%S) - first-logon chain reached sshd"
            return 0
        fi
        sleep 15
    done
    echo "ERROR: timeout waiting for ssh marker" >&2
    return 1
}

qga_ping() {
    python3 - "$BUILD/qga.sock" <<'EOF' || true
import json, socket, struct, sys
path = sys.argv[1]
s = socket.socket(socket.AF_UNIX)
s.settimeout(5)
try:
    s.connect(path)
    msg = json.dumps({"execute": "guest-ping"}).encode()
    # QGA over a socket chardev speaks raw JSON; over virtio-serial it is
    # length-prefixed. Try raw first, then framed.
    s.sendall(msg + b"\n")
    data = s.recv(65536)
    if b"return" not in data:
        s.sendall(struct.pack("<I", len(msg)) + msg)
        data = s.recv(65536)
    print("qga: " + data.decode(errors="replace")[:200])
except Exception as e:
    print("qga unavailable: %s" % e)
EOF
}

if [ ! -f "$BASE" ]; then
    echo "creating 64G thin qcow2 and running the unattended install"
    rm -f "$RUN"
    qemu-img create -f qcow2 "$RUN" 64G >/dev/null
    start_qemu "$RUN"
    wait_ssh
    qga_ping
    qmp_cmd '{"execute": "screendump", "arguments": {"filename": "'"$PROOF"'"}}'
    echo "boot proof written to $PROOF"
    qmp_cmd '{"execute": "system_powerdown"}'
    deadline=$((SECONDS + SHUTDOWN_TIMEOUT_S))
    while kill -0 "$QEMU_PID" 2>/dev/null && [ $SECONDS -lt $deadline ]; do sleep 5; done
    kill -0 "$QEMU_PID" 2>/dev/null && { echo "ERROR: qemu did not shut down" >&2; tail -5 "$BUILD/qemu.log" >&2; exit 1; }
    wait "$QEMU_PID" 2>/dev/null || true
    mv "$RUN" "$BASE"
    chmod a-w "$BASE"
    echo "base disk: $BASE"
else
    echo "base exists ($BASE); booting an overlay to verify"
    rm -f "$RUN"
    qemu-img create -f qcow2 -b "$BASE" -F qcow2 "$RUN" >/dev/null
    start_qemu "$RUN"
    wait_ssh
    qga_ping
    qmp_cmd '{"execute": "screendump", "arguments": {"filename": "'"$PROOF"'"}}'
    qmp_cmd '{"execute": "system_powerdown"}'
    deadline=$((SECONDS + SHUTDOWN_TIMEOUT_S))
    while kill -0 "$QEMU_PID" 2>/dev/null && [ $SECONDS -lt $deadline ]; do sleep 5; done
    rm -f "$RUN"
fi

echo "compacting artifact"
qemu-img convert -O qcow2 "$BASE" "$ARTIFACT"
ls -la "$ARTIFACT" "$BASE"
echo "BUILD_DONE"