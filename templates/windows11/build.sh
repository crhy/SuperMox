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
# The stock Microsoft ISO is UDF-only; OVMF has no UDF driver, so it sees an
# empty ISO9660 tree and never boots. Repacked once with xorriso
# (-boot_image any replay) into an ISO9660+UDF image whose \EFI\BOOT\
# BOOTX64.EFI is a GRUB loader chainloading bootmgr.efi -> BCD -> setup;
# build.sh picks the filesystem CD boot from the OVMF menu over serial.
WIN_ISO="${WIN_ISO:-$VM_DIR/win11-ltsc-eval-en-us-efi.iso}"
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

# --- swtpm >= 0.11. qemu 11's tpm-emulator speaks the swtpm ctrl protocol on
# its chardev: it sends CMD_SET_DATAFD and receives the TPM data fd via
# SCM_RIGHTS. swtpm must start with no --server socket (its data fd stays -1)
# or it rejects CMD_SET_DATAFD; pointing qemu at --server gives a raw-TPM
# socket that never answers the ctrl handshake and the VM deadlocks at init.
# The ceres 0.10.2 package never answers either. Prefer the system binary when
# new enough, else build master from source into build/.
SWTPM_BIN=""
SWTPM_LD=""
swtpm_version_ok() { # $1 = swtpm binary
    local v
    v=$("$1" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -1)
    [ -n "$v" ] && [ "$(printf '%s\n0.11\n%s\n' "$v" 0.11 | sort -V | head -1)" = "0.11" ]
}
build_swtpm() {
    local root="$REPO_ROOT/build/swtpm-new"
    [ -x "$root/prefix/bin/swtpm" ] && return 0
    mkdir -p "$root"
    (cd "$root" && apt-get download libtool libtpms-dev libtasn1-6-dev libjson-glib-dev \
        libjson-glib-1.0-0 libgmp-dev gawk socat >/dev/null 2>&1) || true
    shopt -s nullglob
    for d in "$root"/*.deb; do dpkg-deb -x "$d" "$root/root"; done
    shopt -u nullglob
    rm -f "$root/root/usr/lib/x86_64-linux-gnu/libtpms.a" "$root/root/usr/lib/x86_64-linux-gnu/libtpms.so"*
    (cd "$root" && curl -sL -o libtpms.tar.gz "https://github.com/stefanberger/libtpms/archive/refs/heads/master.tar.gz" && tar xzf libtpms.tar.gz)
    (cd "$root" && curl -sL -o swtpm.tar.gz "https://github.com/stefanberger/swtpm/archive/refs/heads/master.tar.gz" && tar xzf swtpm.tar.gz)
    local pkgr="$root/root/usr/lib/x86_64-linux-gnu/pkgconfig"
    local inc="$root/root/usr/include:$root/root/usr/include/json-glib-1.0:$root/root/usr/include/x86_64-linux-gnu"
    (cd "$root/libtpms-master" && PKG_CONFIG_PATH="$pkgr" PATH="$root/root/usr/bin:$PATH" \
        ACLOCAL_PATH="$root/root/usr/share/aclocal" \
        ./autogen.sh --prefix="$root/prefix" >/dev/null 2>&1 && make -j16 >/dev/null 2>&1 && make install >/dev/null 2>&1)
    (cd "$root/swtpm-master" && autoreconf -i >/dev/null 2>&1; \
        PKG_CONFIG_PATH="$root/prefix/lib/pkgconfig:$pkgr" \
        CPATH="$root/prefix/include:$inc" PATH="$root/root/usr/bin:$PATH" \
        ACLOCAL_PATH="$root/root/usr/share/aclocal" \
        LD_LIBRARY_PATH="$root/prefix/lib:$root/root/usr/lib/x86_64-linux-gnu" \
        LIBRARY_PATH="$root/prefix/lib:$root/root/usr/lib/x86_64-linux-gnu" \
        LDFLAGS="-L$root/root/usr/lib/x86_64-linux-gnu -L$root/prefix/lib" \
        ./configure --prefix="$root/prefix" >/dev/null 2>&1 && make -j16 >/dev/null 2>&1 && make install >/dev/null 2>&1)
    [ -x "$root/prefix/bin/swtpm" ] || { echo "ERROR: swtpm build failed" >&2; exit 1; }
}
if command -v swtpm >/dev/null 2>&1 && swtpm_version_ok "$(command -v swtpm)"; then
    SWTPM_BIN="$(command -v swtpm)"
else
    build_swtpm
    SWTPM_BIN="$REPO_ROOT/build/swtpm-new/prefix/bin/swtpm"
    SWTPM_LD="$REPO_ROOT/build/swtpm-new/prefix/lib:$REPO_ROOT/build/swtpm-new/root/usr/lib/x86_64-linux-gnu"
fi

# --- OVMF vars copy (writable per VM) ---
cp -f "$OVMF_VARS_SRC" "$BUILD/OVMF_VARS.fd"

# --- unattend USB stick (autounattend.xml + lean toolkit) ---
rm -rf "$BUILD/usbstick"; mkdir -p "$BUILD/usbstick"
cp "$SCRIPT_DIR/autounattend.xml" "$BUILD/usbstick/"
cp "$SCRIPT_DIR/debloat.ps1" "$SCRIPT_DIR/install-apps.ps1" "$SCRIPT_DIR/apps.txt" "$BUILD/usbstick/"
# WinPE cannot see the VirtIO-SCSI CD until viostor loads, so the storage and
# net drivers ride on the USB stick (which WinPE does see); the unattend's
# C..H scan finds %D:\amd64\2k25\viostor.inf and %D:\NetKVM\w11\amd64\netkvm.inf
# there.
7z x -y "$VIRTIO_ISO" "amd64/2k25" "NetKVM/w11/amd64" -o"$BUILD/usbstick" >/dev/null 2>&1
if [ -n "${WIN11_PRODUCT_KEY:-}" ]; then
    sed -i "s/__WIN11_PRODUCT_KEY__/$WIN11_PRODUCT_KEY/" "$BUILD/usbstick/autounattend.xml"
else
    # no product key: drop the ProductKey block, stay on the 90-day evaluation
    sed -i '/<ProductKey>/,/<\/ProductKey>/d' "$BUILD/usbstick/autounattend.xml"
fi
sed -i "s/__WIN11_ADMIN_PASSWORD__/$ADMIN_PASSWORD/g" "$BUILD/usbstick/autounattend.xml"

# --- swtpm daemon ---
rm -f "$BUILD/swtpm.ctrl"
rm -rf "$BUILD/swtpm-state"; mkdir -p "$BUILD/swtpm-state"
if [ -n "$SWTPM_LD" ]; then export LD_LIBRARY_PATH="$SWTPM_LD${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"; fi
"$SWTPM_BIN" socket --tpm2 --tpmstate "dir=$BUILD/swtpm-state" \
    --ctrl type=unixio,path="$BUILD/swtpm.ctrl" -d
sleep 1
[ -S "$BUILD/swtpm.ctrl" ] || { echo "ERROR: swtpm did not start" >&2; exit 1; }

start_qemu() {
    local disk="$1"
    qemu-system-x86_64 \
        -name win11-lean -machine q35 -enable-kvm -cpu host -m 8192 -smp 4 -boot order=c \
        -drive if=pflash,format=raw,unit=0,file="$OVMF_CODE",readonly=on \
        -drive if=pflash,format=raw,unit=1,file="$BUILD/OVMF_VARS.fd" \
        -drive file="$disk",if=none,id=disk0,format=qcow2 \
        -device virtio-scsi-pci,id=scsi0 \
        -device ahci,id=ahci0 \
        -device ide-hd,drive=disk0,bus=ahci0.1,bootindex=1 \
        -drive file="$WIN_ISO",if=none,id=cd0,media=cdrom \
        -device ide-cd,drive=cd0,bus=ahci0.0,bootindex=2 \
        -device scsi-cd,drive=cd1,bus=scsi0.0,lun=1 \
        -drive file="$VIRTIO_ISO",if=none,id=cd1,format=raw,media=cdrom \
        -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 \
        -device virtio-net-pci,netdev=net0 \
        -chardev socket,id=chrtpm,path="$BUILD/swtpm.ctrl" \
        -tpmdev emulator,id=tpm0,chardev=chrtpm \
        -device tpm-tis,tpmdev=tpm0 \
        -usb -device usb-storage,drive=stick,removable=on \
        -drive file=fat:rw:"$BUILD/usbstick",if=none,id=stick,format=raw \
        -chardev socket,id=qga0,path="$BUILD/qga.sock",server=on,wait=off \
        -device virtio-serial-pci,id=ser0 \
        -device virtserialport,chardev=qga0,name=org.qemu.guest_agent.0 \
        -qmp unix:"$BUILD/qmp.sock",server,nowait \
        -chardev socket,id=ser0,path="$BUILD/serial.sock",server=on,wait=off,logfile="$BUILD/serial.log" \
        -serial chardev:ser0 \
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
s.sendall(b'{"execute":"qmp_capabilities"}\n')
s.recv(65536)  # capabilities reply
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

# The Windows DVD boot loader waits a few seconds for "press any key" on the
# console. Headless, that times out and the boot is aborted, so feed a key
# through the serial chardev (OVMF ConIn includes the serial port) while the
# prompt is up.
press_key() {
    python3 - "$BUILD/serial.sock" <<'EOF'
import socket, sys
try:
    s = socket.socket(socket.AF_UNIX)
    s.connect(sys.argv[1])
    s.sendall(b"x")
    s.close()
except Exception:
    pass
EOF
}

press_menu_cd() {
    # Auto boot runs the El Torito raw image (Microsoft cdboot.efi, which
    # prompts and times out headless). The OVMF boot menu then offers
    # "UEFI QEMU QEMU CD-ROM" — the filesystem boot of \EFI\BOOT\BOOTX64.EFI,
    # which is our GRUB loader (chainloads bootmgr.efi -> BCD -> setup).
    python3 - "$BUILD/serial.sock" <<'EOF'
import socket, sys, time
try:
    s = socket.socket(socket.AF_UNIX)
    s.connect(sys.argv[1])
    for _ in range(3):          # HARDDISK -> DVD-ROM -> Firmware Setup -> CD-ROM
        s.sendall(b"\x1b[B")
        time.sleep(1)
    s.sendall(b"\r")
except Exception:
    pass
EOF
}

schedule_keypress() {
    # GRUB's embedded cfg auto-chainloads efisys_noprompt from the UDF ISO, so
    # no keypress is needed for the happy path. press_menu_cd is a fallback:
    # if auto-boot fails, steer the OVMF boot menu at the CD-ROM (GRUB again).
    ( sleep 20; press_menu_cd ) &
}

wait_ssh() {
    local deadline=$((SECONDS + INSTALL_TIMEOUT_S))
    while [ $SECONDS -lt $deadline ]; do
        if ! kill -0 "$QEMU_PID" 2>/dev/null; then
            echo "ERROR: qemu exited during install; tail of qemu.log:" >&2
            tail -20 "$BUILD/qemu.log" >&2
            return 1
        fi
        # SLIRP accepts the hostfwd TCP immediately; only the SSH banner proves
        # the guest is up and sshd (the last FirstLogonCommand) is running.
        local banner
        banner=$(timeout 5 bash -c 'exec 3<>/dev/tcp/127.0.0.1/2222; head -c 64 <&3' 2>/dev/null || true)
        case "$banner" in
            SSH-*) echo "ssh banner at $(date -u +%H:%M:%S): $banner - first-logon chain done"; return 0;;
        esac
        sleep 15
    done
    echo "ERROR: timeout waiting for ssh banner" >&2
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
    schedule_keypress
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
    schedule_keypress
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