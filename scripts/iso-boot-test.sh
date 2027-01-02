#!/usr/bin/env bash
# Boot the built PC-edition ISO headless in QEMU (BIOS and UEFI), install it onto a
# qcow2 disk from the live system's serial console, boot the installed disk and prove
# the SuperMox web UI answers on 8006. No root anywhere: qemu, qemu-img, sshpass-free
# curl checks and python3 only.
#
# BIOS boot uses scripts/vm-boot-iso.sh's proven trick: take live/vmlinuz* and
# live/initrd.img* out of the ISO and hand them to QEMU with the ISO's own grub
# command line (plus console=ttyS0 loglevel=6), because the ISO's grub passes
# host-side file paths that -cdrom alone cannot satisfy. The serial line is a unix
# socket chardev, so the driver below logs into the live system over the serial
# console (the live inittab carries a getty on ttyS0) and runs the installer there.
#
# UEFI boot attaches the ISO to OVMF (-cdrom, the ISO's grub-efi finds the kernel on
# the medium) and takes evidence with QMP screendumps, because the live menu writes
# to the video console.
#
# Install (serial console, live root, the live-only password "spaced"): partition the
# attached qcow2 (MBR: bootable FAT32 + ext4 root), copy the live root filesystem
# onto it, write fstab/hostname/machine-id, set root/user passwords, install GRUB for
# the booted firmware, power off. The installed disk then boots and pveproxy must
# answer on 8006 (HTTP 200/301/302/401 over the hostfwd).
#
# Prints PASS/FAIL lines (BIOS_BOOT_OK, UEFI_BOOT_OK, INSTALL_OK, WEBUI_OK); rc 0
# only when every requested check passes. Everything a run writes lives under
# build/iso-boot-test/ unless SUPERMOX_ISO_BOOT_TEST_WORK moves it (the test points
# it at its own directory). Every qemu this script starts is stopped on the way out
# (QMP quit, then TERM, then KILL), and a running SuperMox VM is stopped first: two
# guests at once push this PC into swap.
#
# Knobs: SUPERMOX_ISO_BOOT_TEST_WORK, SUPERMOX_BOOT_TEST_RAM (3072),
# SUPERMOX_BOOT_TEST_BOOT_TIMEOUT (300, the serial login wait),
# SUPERMOX_BOOT_TEST_INSTALL_TIMEOUT (1200, the rootfs copy),
# SUPERMOX_BOOT_TEST_WEBUI_TIMEOUT (300, ssh + :8006 on the installed system),
# SUPERMOX_BOOT_TEST_DISK_GB (20), SUPERMOX_BOOT_TEST_SSH_PORT (2224),
# SUPERMOX_BOOT_TEST_WEBUI_PORT (8443), SUPERMOX_BOOT_TEST_NO_SSH (skip the ssh wait,
# for the offline test).
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
source "$repo_root/scripts/arch.sh"
source "$repo_root/scripts/local-env.sh"
source "$repo_root/scripts/vm-pid.sh"

ISO=""
dry_run=0
timeout_s="${SUPERMOX_ISO_BOOT_TEST_BOOT_TIMEOUT:-300}"
firmware="both"
args=("$@")
i=0
while [ "$i" -lt "${#args[@]}" ]; do
  arg="${args[i]}"
  case "$arg" in
    --dry-run) dry_run=1 ;;
    --timeout)
      if [ "$((i + 1))" -ge "${#args[@]}" ]; then
        printf 'ERROR: --timeout wants a value: --timeout SECONDS\n' >&2
        exit 2
      fi
      timeout_s="${args[i + 1]}"
      i=$((i + 2))
      continue
      ;;
    --timeout=*) timeout_s="${arg#--timeout=}" ;;
    --firmware)
      if [ "$((i + 1))" -ge "${#args[@]}" ]; then
        printf 'ERROR: --firmware wants a value: bios, uefi or both\n' >&2
        exit 2
      fi
      firmware="${args[i + 1]}"
      i=$((i + 2))
      continue
      ;;
    --firmware=*) firmware="${arg#--firmware=}" ;;
    -h | --help)
      printf 'usage: %s [ISO] [--dry-run] [--timeout SECONDS] [--firmware bios|uefi|both]\n' "$(basename "$0")"
      printf '  ISO defaults to the newest build/iso/supermox-*.iso\n'
      printf '  --dry-run prints the qemu commands without booting\n'
      exit 0
      ;;
    *)
      if [ -n "$ISO" ]; then
        printf 'ERROR: more than one ISO argument: %s and %s\n' "$ISO" "$arg" >&2
        exit 2
      fi
      ISO="$arg"
      ;;
  esac
  i=$((i + 1))
done
case "$timeout_s" in
  '' | *[!0-9]*)
    printf 'ERROR: boot timeout is not a number of seconds: %s\n' "$timeout_s" >&2
    exit 2
    ;;
esac
if [ "$timeout_s" -lt 60 ]; then
  printf 'ERROR: boot timeout too small to boot: %s s\n' "$timeout_s" >&2
  exit 2
fi
case "$firmware" in
  bios | uefi | both) ;;
  *)
    printf 'ERROR: --firmware must be bios, uefi or both: %s\n' "$firmware" >&2
    exit 2
    ;;
esac

# The ISO to boot: the newest build/iso/supermox-*.iso when none was given.
if [ -z "$ISO" ]; then
  ISO="$(find "$repo_root/build/iso" -maxdepth 1 -type f -name 'supermox-*.iso' -printf '%T@ %p\n' 2>/dev/null |
    sort -nr | head -n1 | cut -d' ' -f2-)"
  if [ -z "$ISO" ]; then
    printf 'ERROR: no ISO given and none found under %s (build one with scripts/build-iso.sh)\n' "$repo_root/build/iso" >&2
    exit 1
  fi
fi
if [ ! -f "$ISO" ]; then
  printf 'ERROR: no such ISO: %s\n' "$ISO" >&2
  exit 1
fi

WORK="$(supermox_canon_path "${SUPERMOX_ISO_BOOT_TEST_WORK:-$repo_root/build/iso-boot-test}")"
RAM="${SUPERMOX_BOOT_TEST_RAM:-3072}"
VM_CPUS="${SUPERMOX_VM_CPUS:-4}"
INSTALL_TIMEOUT="${SUPERMOX_BOOT_TEST_INSTALL_TIMEOUT:-1200}"
WEBUI_TIMEOUT="${SUPERMOX_BOOT_TEST_WEBUI_TIMEOUT:-300}"
DISK_GB="${SUPERMOX_BOOT_TEST_DISK_GB:-20}"
SSH_PORT="${SUPERMOX_BOOT_TEST_SSH_PORT:-2224}"
WEBUI_PORT="${SUPERMOX_BOOT_TEST_WEBUI_PORT:-8443}"
NO_SSH="${SUPERMOX_BOOT_TEST_NO_SSH:-0}"

KERN="$WORK/vmlinuz"
INITRD="$WORK/initrd.img"
BIOS_SERIAL_LOG="$WORK/bios-serial.log"
BIOS_SERIAL_SOCK="$WORK/bios-serial.sock"
BIOS_QMP="$WORK/bios-qmp.sock"
BIOS_PIDFILE="$WORK/bios-qemu.pid"
UEFI_SERIAL_LOG="$WORK/uefi-serial.log"
UEFI_QMP="$WORK/uefi-qmp.sock"
UEFI_PIDFILE="$WORK/uefi-qemu.pid"
INSTALLED_SERIAL_LOG="$WORK/installed-serial.log"
INSTALLED_QMP="$WORK/installed-qmp.sock"
INSTALLED_PIDFILE="$WORK/installed-qemu.pid"
DISK="$WORK/install.qcow2"
GUEST_INSTALL="$WORK/guest-install.sh"
mkdir -p "$WORK"

# --- ISO readers (same tools and fallbacks as scripts/vm-boot-iso.sh) --------------
iso_list() { # $1 iso, $2 fixed string to match in member paths; prints matches
  local iso="$1" want="$2"
  if command -v 7z >/dev/null 2>&1; then
    7z l -- "$iso" 2>/dev/null | awk '{ print $NF }' | grep -F -- "$want" || true
  elif command -v xorriso >/dev/null 2>&1; then
    xorriso -indev "$iso" -find / -print 2>/dev/null | grep -F -- "$want" || true
  else
    printf 'ERROR: need 7z or xorriso to read the ISO\n' >&2
    return 2
  fi
}

iso_extract() { # $1 iso, $2 member path, $3 destination file
  local iso="$1" path="$2" dest="$3" tmp
  tmp="$dest.part"
  if command -v 7z >/dev/null 2>&1; then
    7z e -y "-o$WORK" -- "$iso" "$path" >/dev/null 2>&1 || true
    if [ -f "$WORK/$(basename "$path")" ]; then
      mv -f "$WORK/$(basename "$path")" "$tmp"
    fi
  elif command -v xorriso >/dev/null 2>&1; then
    xorriso -indev "$iso" -osirrox:on -extract "$path" "$tmp" >/dev/null 2>&1 || true
  else
    printf 'ERROR: need 7z or xorriso to read the ISO\n' >&2
    return 2
  fi
  if [ ! -s "$tmp" ]; then
    printf 'ERROR: could not extract %s from %s\n' "$path" "$iso" >&2
    rm -f "$tmp"
    return 1
  fi
  mv -f "$tmp" "$dest"
}

# The kernel command line the ISO's own grub would use, with console= appended
# (same derivation as scripts/vm-boot-iso.sh: grub.cfg's default entry, findiso
# dropped because it is a grub variable, not a kernel argument).
live_append() { # $1 iso; prints the -append string
  local iso="$1" cfg line n
  cfg="$WORK/grub.cfg"
  iso_extract "$iso" "boot/grub/grub.cfg" "$cfg" || return 1
  n="$(sed -n 's/^[[:space:]]*set[[:space:]]\+default=\([0-9][0-9]*\).*/\1/p' "$cfg" | head -n1)"
  : "${n:=0}"
  line="$(grep -E '^[[:space:]]*linux[[:space:]]' "$cfg" | sed -n "$((n + 1))p")"
  if [ -z "$line" ]; then
    printf 'ERROR: no linux line for default=%s in %s/boot/grub/grub.cfg\n' "$n" "$iso" >&2
    return 1
  fi
  line="${line#*linux }"
  line="${line#* }"
  line="$(printf '%s\n' "$line" | sed -E 's/[[:space:]]*findiso=\$\{iso_path\}//g')"
  printf '%s console=%s loglevel=6\n' "$line" "$(supermox_console)"
}

# The ISO's own root filesystem says what /sbin/init is without booting anything.
iso_init_is_sysvinit() { # $1 iso; prints the evidence, rc 1 when it cannot be had
  local iso="$1" member sq hits initline sysdline
  member="$(iso_list "$iso" 'filesystem.squashfs' | head -n1)"
  [ -n "$member" ] || return 1
  sq="$WORK/filesystem.squashfs"
  if [ ! -f "$sq" ] || [ "$iso" -nt "$sq" ]; then
    iso_extract "$iso" "$member" "$sq" || return 1
  fi
  [ -f "$sq" ] || return 1
  hits="$(unsquashfs -ll "$sq" 2>/dev/null |
    grep -E '(^|/)(usr/)?sbin/init([[:space:]]|$| ->)|(^|/)(usr/)?lib/systemd/systemd([[:space:]]|$| ->)' || true)"
  initline="$(printf '%s\n' "$hits" | grep -m1 -E '(^|/)(usr/)?sbin/init' || true)"
  sysdline="$(printf '%s\n' "$hits" | grep -m1 -E '(^|/)(usr/)?lib/systemd/systemd' || true)"
  [ -n "$initline" ] || return 1
  case "$initline" in
  l*) return 1 ;;
  *systemd*) return 1 ;;
  esac
  [ -z "$sysdline" ] || return 1
  printf '%s; no lib/systemd/systemd in the ISO root filesystem\n' "$initline"
}

# --- QMP ----------------------------------------------------------------------
qmp_cmd() { # $1 socket path, rest: JSON commands, in order
  local sock="$1"
  shift
  python3 - "$sock" "$@" <<'PY'
import json, socket, sys, time

path, *cmds = sys.argv[1:]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(20)
deadline = time.time() + 10
while True:
    try:
        s.connect(path)
        break
    except OSError:
        if time.time() > deadline:
            raise
        time.sleep(0.5)
buf = ''
dec = json.JSONDecoder()

def recv():
    global buf
    while True:
        buf = buf.lstrip()
        if buf:
            try:
                obj, idx = dec.raw_decode(buf)
                buf = buf[idx:]
                return obj
            except json.JSONDecodeError:
                pass
        chunk = s.recv(4096)
        if not chunk:
            raise SystemExit('qmp: connection closed')
        buf += chunk.decode(errors='replace')

recv()
s.sendall(b'{"execute":"qmp_capabilities"}\n')
recv()
for c in cmds:
    s.sendall(c.encode() + b'\n')
    print(json.dumps(recv()))
s.close()
PY
}

dump_screen() { # $1 qmp sock, $2 tag; prints the png path
  local n ppm png
  n="$(date +%s)"
  ppm="$WORK/screen-$2-$n.ppm"
  png="$WORK/screen-$2-$n.png"
  if ! qmp_cmd "$1" "{\"execute\":\"screendump\",\"arguments\":{\"filename\":\"$ppm\"}}" >/dev/null; then
    printf 'WARN: QMP screendump failed\n' >&2
    return 1
  fi
  [ -f "$ppm" ] || { printf 'WARN: QMP screendump wrote no %s\n' "$ppm" >&2; return 1; }
  if command -v convert >/dev/null 2>&1; then
    convert "$ppm" "$png" && rm -f "$ppm"
  elif ! python3 - "$ppm" "$png" <<'PY'
from PIL import Image
Image.open(sys.argv[1]).save(sys.argv[2])
PY
  then
    printf 'WARN: no convert or PIL to turn %s into a PNG\n' "$ppm" >&2
    rm -f "$ppm"
    return 1
  fi
  rm -f "$ppm"
  printf '%s\n' "$png"
}

image_colour_count() { # $1 png; prints a count, "many", or "unreadable"
  local png="$1" n
  [ -f "$png" ] || { printf 'unreadable\n'; return 0; }
  if n="$(python3 - "$png" <<'PY' 2>/dev/null
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB')
colors = im.getcolors(maxcolors=1 << 24)
print(len(colors) if colors else -1)
PY
)"; then
    printf '%s\n' "$n"
    return 0
  fi
  if [ "$(wc -c < "$png")" -lt 2048 ]; then
    printf '1\n'
  else
    printf 'many\n'
  fi
}

# --- stopping the qemus this script started ---------------------------------------
# QMP quit first (clean, flushes the serial logs), TERM if still there, KILL after
# 10 s of that. Every phase's qemu goes through here on the way out: an ISO-boot
# qemu nobody stops holds its RAM for the whole host.
qemu_alive() { [ -d "/proc/${1:-}" ]; }

stop_qemu() { # $1 pidfile, $2 qmp sock; idempotent
  local pidfile="$1" sock="$2" pid n
  [ -f "$pidfile" ] || return 0
  pid="$(cat "$pidfile" 2>/dev/null || true)"
  [ -n "$pid" ] || return 0
  qemu_alive "$pid" || return 0
  if [ -S "$sock" ]; then
    qmp_cmd "$sock" '{"execute":"quit"}' >/dev/null 2>&1 || true
    for n in $(seq 1 10); do
      qemu_alive "$pid" || return 0
      sleep 1
    done
  fi
  kill -TERM "$pid" 2>/dev/null || true
  for n in $(seq 1 10); do
    qemu_alive "$pid" || return 0
    sleep 1
  done
  printf 'WARN: qemu pid %s survived QMP quit and TERM; sending KILL\n' "$pid" >&2
  kill -KILL "$pid" 2>/dev/null || true
  return 0
}

cleanup() {
  trap - EXIT INT TERM
  stop_qemu "$INSTALLED_PIDFILE" "$INSTALLED_QMP"
  stop_qemu "$UEFI_PIDFILE" "$UEFI_QMP"
  stop_qemu "$BIOS_PIDFILE" "$BIOS_QMP"
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT
trap 'cleanup; exit 143' TERM

# --- shared qemu setup -----------------------------------------------------------
qemu_bin="$(supermox_qemu_bin)"
if ! command -v "$qemu_bin" >/dev/null 2>&1; then
  printf 'ERROR: %s is not installed\n' "$qemu_bin" >&2
  exit 1
fi
mapfile -t mach_opts < <(supermox_machine_opts_words)
host_arch="$(dpkg --print-architecture)"
if [ "$SUPERMOX_ARCH" = "$host_arch" ] && [ -e /dev/kvm ]; then
  kvm_opts=(-enable-kvm -cpu host)
else
  printf 'NOTE: no native KVM for arch %s on this %s host: using -cpu max (slow).\n' "$SUPERMOX_ARCH" "$host_arch" >&2
  kvm_opts=(-cpu max)
fi

print_cmd() {
  local line="" a
  for a in "$@"; do
    case "$a" in
      *[[:space:]]*) line+="\"$a\" " ;;
      *) line+="$a " ;;
    esac
  done
  printf '%s\n' "$line"
}

# Stop a leftover from a previous run of this script and any running SuperMox VM:
# two guests at once push this PC into swap (the vm-boot-iso.sh rule).
expected_comm="$(supermox_qemu_comm)"
own_pid="$(supermox_find_qemu_pid "$BIOS_PIDFILE" "$expected_comm" || true)"
if [ -n "$own_pid" ]; then
  printf 'a previous iso-boot-test qemu is still running (pid %s); stopping it\n' "$own_pid" >&2
  kill -TERM "$own_pid" 2>/dev/null || true
fi
if [ "$dry_run" -eq 0 ]; then
  vm_pid="$(supermox_find_qemu_pid "$(supermox_canon_path "$SUPERMOX_VM_DIR")/qemu.pid" "$expected_comm" || true)"
  if [ -n "$vm_pid" ]; then
    printf 'A SuperMox VM is running (pid %s); stopping it before the boot test.\n' "$vm_pid"
    bash "$repo_root/scripts/vm-stop.sh" || true
  fi
fi

fail=0
report() { # $1 check name, $2 rc (0 pass), $3 evidence
  if [ "$2" -eq 0 ]; then
    printf 'PASS: %s (%s)\n' "$1" "$3"
  else
    printf 'FAIL: %s (%s)\n' "$1" "$3"
    fail=1
  fi
}

# --- the guest install script (runs inside the live session) ----------------------
write_guest_install() { # $1 firmware (bios|uefi)
  cat > "$GUEST_INSTALL" <<GUEST
#!/bin/sh
# SuperMox PC edition: install the running live system onto /dev/vda.
set -e
set -x
DISK=/dev/vda
sfdisk --force "\$DISK" <<'PARTS'
label: dos
start=2048, size=1048576, type=0c, bootable
size=100%, type=83
PARTS
mkfs.vfat -F 32 "\${DISK}1"
mkfs.ext4 -q -F "\${DISK}2"
mkdir -p /mnt/boot/efi
mount "\${DISK}2" /mnt
mount "\${DISK}1" /mnt/boot/efi
tar -C / --one-file-system --exclude=./mnt -cf - . | tar -C /mnt -xf -
rm -f /mnt/etc/machine-id
od -An -tx1 -N16 /dev/urandom | tr -d ' \n' > /mnt/etc/machine-id
echo supermox-pc > /mnt/etc/hostname
printf '127.0.0.1\tlocalhost\n::1\tlocalhost ip6-localhost ip6-loopback\n127.0.1.1\tsupermox-pc\n' > /mnt/etc/hosts
uuid_root="\$(blkid -s UUID -o value "\${DISK}2")"
uuid_efi="\$(blkid -s UUID -o value "\${DISK}1")"
printf 'UUID=%s\t/\text4\tdefaults\t0 1\nUUID=%s\t/boot/efi\tvfat\tumask=0077\t0 0\n' "\$uuid_root" "\$uuid_efi" > /mnt/etc/fstab
chroot /mnt sh -c 'echo root:supermox | chpasswd; echo user:supermox | chpasswd'
chroot /mnt sh -c 'sed -i "/^S0:.*ttyS0/d" /etc/inittab'
if [ "$1" = uefi ]; then
  chroot /mnt grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=SuperMox --no-nvram
else
  chroot /mnt grub-install --target=i386-pc "\$DISK"
fi
chroot /mnt update-grub
sync
GUEST
  chmod +x "$GUEST_INSTALL"
}

# --- the serial driver ------------------------------------------------------------
# Connects to the BIOS phase's serial chardev, tees everything the guest writes to
# the serial log, logs in as the live root, pushes the guest install script through
# the tty and waits for the completion marker. Canonical-mode ttys cap a line at
# 4095 bytes, so the script travels as many short lines, never one long one.
serial_install() { # $1 sock, $2 log, $3 boot_wait, $4 install_wait
  python3 - "$BIOS_SERIAL_SOCK" "$BIOS_SERIAL_LOG" "$timeout_s" "$INSTALL_TIMEOUT" "$GUEST_INSTALL" <<'PY'
import socket, sys, time

sock_path, log_path, boot_wait, install_wait, script_path = sys.argv[1:6]
boot_wait = int(boot_wait)
install_wait = int(install_wait)

deadline = time.time() + 30
while True:
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.connect(sock_path)
        break
    except OSError:
        if time.time() > deadline:
            sys.exit('serial socket never appeared: %s' % sock_path)
        time.sleep(0.5)
s.settimeout(5)
log = open(log_path, 'wb')
buf = b''

def pump(deadline, until=None):
    global buf
    while time.time() < deadline:
        try:
            chunk = s.recv(4096)
        except socket.timeout:
            continue
        if not chunk:
            return False
        log.write(chunk)
        log.flush()
        buf += chunk
        if until is not None and until in buf:
            return True
    return until is None

if not pump(time.time() + boot_wait, b'login:'):
    sys.exit('no login prompt on the serial console within %ss' % boot_wait)
s.sendall(b'root\n')
if not pump(time.time() + 30, b'Password:'):
    sys.exit('no password prompt on the serial console')
s.sendall(b'spaced\n')
if not pump(time.time() + 60, b'# '):
    sys.exit('no root prompt on the serial console')

lines = ["cat > /root/supermox-install.sh <<'EOS'"]
lines += open(script_path, encoding='utf-8').read().splitlines()
lines += [
    'EOS',
    'bash /root/supermox-install.sh > /root/install-console.log 2>&1',
    'echo SUPERMOX_INSTALL_DONE rc=$?',
    'poweroff -f',
]
for ln in lines:
    s.sendall(ln.encode('utf-8') + b'\n')
if not pump(time.time() + install_wait, b'SUPERMOX_INSTALL_DONE'):
    sys.exit('the install did not finish within %ss' % install_wait)
pump(time.time() + 30)
sys.exit(0)
PY
}

# --- dry-run ----------------------------------------------------------------------
if [ "$dry_run" -eq 1 ]; then
  printf 'ISO: %s\n' "$ISO"
  printf '# firmware: %s; BIOS boot extracts live/vmlinuz* and live/initrd.img* at run time\n' "$firmware"
  printf '# install: serial console login (root/spaced, live-only), MBR FAT32+ext4 on %s, rootfs copy, GRUB, poweroff; completion marker SUPERMOX_INSTALL_DONE\n' "$DISK"
  printf '# then boot %s and check https://127.0.0.1:%s (hostfwd to the guest 8006)\n' "$DISK" "$WEBUI_PORT"
  printf '# timeouts: boot %s s, install %s s, webui %s s\n' "$timeout_s" "$INSTALL_TIMEOUT" "$WEBUI_TIMEOUT"
  bios_cmd=(
    "$qemu_bin" "${mach_opts[@]}" "${kvm_opts[@]}"
    -m "$RAM" -smp "$VM_CPUS" -no-reboot
    -cdrom "$ISO" -kernel "$KERN" -initrd "$INITRD" -append "<from $ISO boot/grub/grub.cfg, console=ttyS0 loglevel=6>"
    -drive "file=$DISK,if=virtio,format=qcow2"
    -nic "user,model=virtio-net-pci"
    -display none -serial "unix:$BIOS_SERIAL_SOCK,server,nowait"
    -qmp "unix:$BIOS_QMP,server,nowait" -daemonize -pidfile "$BIOS_PIDFILE"
  )
  printf '# BIOS:\n  %s\n' "$(print_cmd "${bios_cmd[@]}")"
  ovmf_hint="/usr/share/OVMF/OVMF_CODE_4M.fd"
  if [ "$firmware" = bios ] || [ "$firmware" = both ]; then
    uefi_cmd=(
      "$qemu_bin" "${mach_opts[@]}" "${kvm_opts[@]}"
      -m "$RAM" -smp "$VM_CPUS" -no-reboot
      -bios "$ovmf_hint" -cdrom "$ISO" -boot d
      -display none -serial "file:$UEFI_SERIAL_LOG"
      -nic "user,model=virtio-net-pci"
      -qmp "unix:$UEFI_QMP,server,nowait" -daemonize -pidfile "$UEFI_PIDFILE"
    )
    printf '# UEFI (OVMF, evidence by QMP screendump):\n  %s\n' "$(print_cmd "${uefi_cmd[@]}")"
  fi
  installed_cmd=(
    "$qemu_bin" "${mach_opts[@]}" "${kvm_opts[@]}"
    -m "$RAM" -smp "$VM_CPUS" -no-reboot
    -drive "file=$DISK,if=virtio,format=qcow2" -boot c
    -display none -serial "file:$INSTALLED_SERIAL_LOG"
    -nic "user,hostfwd=tcp::${SSH_PORT}-:22,hostfwd=tcp::${WEBUI_PORT}-:8006"
    -qmp "unix:$INSTALLED_QMP,server,nowait" -daemonize -pidfile "$INSTALLED_PIDFILE"
  )
  printf '# installed disk:\n  %s\n' "$(print_cmd "${installed_cmd[@]}")"
  exit 0
fi

# --- phase 1: UEFI boot proof ------------------------------------------------------
if [ "$firmware" = uefi ] || [ "$firmware" = both ]; then
  ovmf=""
  for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/ovmf/OVMF_CODE.fd; do
    if [ -r "$c" ]; then
      ovmf="$c"
      break
    fi
  done
  if [ -z "$ovmf" ]; then
    report UEFI_BOOT_OK 1 "no OVMF firmware found (install the ovmf package)"
  else
    rm -f "$UEFI_QMP" "$UEFI_PIDFILE"
    "$qemu_bin" "${mach_opts[@]}" "${kvm_opts[@]}" \
      -m "$RAM" -smp "$VM_CPUS" -no-reboot \
      -bios "$ovmf" -cdrom "$ISO" -boot d \
      -display none -serial "file:$UEFI_SERIAL_LOG" \
      -nic "user,model=virtio-net-pci" \
      -qmp "unix:$UEFI_QMP,server,nowait" -daemonize -pidfile "$UEFI_PIDFILE"
    printf 'UEFI boot started (firmware %s, timeout %s s, serial log %s)\n' "$ovmf" "$timeout_s" "$UEFI_SERIAL_LOG"
    waited=0
    while [ "$waited" -lt "$timeout_s" ]; do
      upid="$(cat "$UEFI_PIDFILE" 2>/dev/null || true)"
      [ -n "$upid" ] && qemu_alive "$upid" && break
      sleep 5
      waited=$((waited + 5))
    done
    upid="$(cat "$UEFI_PIDFILE" 2>/dev/null || true)"
    png="$(dump_screen "$UEFI_QMP" uefi || true)"
    colours="unreadable"
    [ -n "$png" ] && colours="$(image_colour_count "$png")"
    serial_bytes=0
    [ -s "$UEFI_SERIAL_LOG" ] && serial_bytes="$(wc -c < "$UEFI_SERIAL_LOG")"
    if [ -n "$upid" ] && qemu_alive "$upid"; then
      if { [ -n "$png" ] && [ "$colours" != 1 ] && [ "$colours" != unreadable ]; } || [ "$serial_bytes" -gt 0 ]; then
        report UEFI_BOOT_OK 0 "qemu alive after ${waited}s; screen ${png:-none} (${colours} colours); serial bytes $serial_bytes"
      else
        report UEFI_BOOT_OK 1 "qemu alive but the screen is blank and the serial log is empty"
      fi
    else
      report UEFI_BOOT_OK 1 "qemu died within ${waited}s (serial log $UEFI_SERIAL_LOG)"
    fi
    stop_qemu "$UEFI_PIDFILE" "$UEFI_QMP"
  fi
fi

# --- phase 2: BIOS boot + serial install -------------------------------------------
kern_member="$(iso_list "$ISO" "live/vmlinuz" | head -n1)"
initrd_member="$(iso_list "$ISO" "live/initrd.img" | head -n1)"
if [ -z "$kern_member" ] || [ -z "$initrd_member" ]; then
  printf 'ERROR: the ISO has no live/vmlinuz or live/initrd.img: %s\n' "$ISO" >&2
  exit 1
fi
# Cache the extraction per ISO (path, size, mtime in a stamp), like vm-boot-iso.sh:
# the ISO is ~2 GB, so re-extracting for every run is worth avoiding.
stamp="$WORK/extract.stamp"
stamp_now="$ISO $(stat -c '%s %Y' "$ISO")"
if [ ! -s "$KERN" ] || [ ! -s "$INITRD" ] || [ ! -f "$stamp" ] || [ "$(cat "$stamp")" != "$stamp_now" ]; then
  iso_extract "$ISO" "$kern_member" "$KERN" || exit 1
  iso_extract "$ISO" "$initrd_member" "$INITRD" || exit 1
  printf '%s\n' "$stamp_now" > "$stamp"
fi
append="$(live_append "$ISO")"
# The install target exists before the BIOS boot: the guest installs onto it and
# phase 3 boots the same disk.
avail_gb="$(df -BG --output=avail "$(dirname "$WORK")" | tail -1 | tr -dc '0-9')"
if [ -z "$avail_gb" ] || [ "$avail_gb" -lt 12 ]; then
  printf 'ERROR: %s GB free under %s; the install disk needs at least 12 GB (free space, delete old run leftovers)\n' "${avail_gb:-?}" "$WORK" >&2
  report WEBUI_OK 1 "not enough free disk for the install disk"
  exit 1
fi
rm -f "$DISK"
qemu-img create -f qcow2 "$DISK" "${DISK_GB}G" >/dev/null
rm -f "$BIOS_QMP" "$BIOS_PIDFILE" "$BIOS_SERIAL_SOCK"
"$qemu_bin" "${mach_opts[@]}" "${kvm_opts[@]}" \
  -m "$RAM" -smp "$VM_CPUS" -no-reboot \
  -cdrom "$ISO" -kernel "$KERN" -initrd "$INITRD" -append "$append" \
  -drive "file=$DISK,if=virtio,format=qcow2" \
  -nic "user,model=virtio-net-pci" \
  -display none -serial "unix:$BIOS_SERIAL_SOCK,server,nowait" \
  -qmp "unix:$BIOS_QMP,server,nowait" -daemonize -pidfile "$BIOS_PIDFILE"
printf 'BIOS boot started (timeout %s s, serial log %s)\n' "$timeout_s" "$BIOS_SERIAL_LOG"

iso_proof=""
iso_proof_rc=1
iso_proof="$(iso_init_is_sysvinit "$ISO")" && iso_proof_rc=0
if [ "$iso_proof_rc" -eq 0 ]; then
  report BIOS_BOOT_OK 0 "ISO root filesystem: $iso_proof"
else
  report BIOS_BOOT_OK 1 "could not prove the ISO root filesystem is sysvinit (serial log $BIOS_SERIAL_LOG)"
fi

write_guest_install bios
if serial_install "$BIOS_SERIAL_SOCK" "$BIOS_SERIAL_LOG" "$timeout_s" "$INSTALL_TIMEOUT"; then
  if grep -q 'SUPERMOX_INSTALL_DONE' "$BIOS_SERIAL_LOG" && [ -s "$DISK" ]; then
    report INSTALL_OK 0 "serial log $BIOS_SERIAL_LOG carries SUPERMOX_INSTALL_DONE; disk $DISK"
  else
    report INSTALL_OK 1 "no SUPERMOX_INSTALL_DONE in $BIOS_SERIAL_LOG or $DISK is empty"
  fi
else
  report INSTALL_OK 1 "the serial install session failed (serial log $BIOS_SERIAL_LOG)"
fi
stop_qemu "$BIOS_PIDFILE" "$BIOS_QMP"

# --- phase 3: boot the installed disk, web UI on 8006 ------------------------------
# The install ran in the BIOS serial session and wrote i386-pc GRUB, so the
# installed disk always boots through SeaBIOS here; --firmware uefi only adds the
# UEFI proof of the ISO itself (phase 1).
if [ ! -s "$DISK" ]; then
  report WEBUI_OK 1 "no installed disk at $DISK (the install phase failed)"
  exit 1
fi

rm -f "$INSTALLED_QMP" "$INSTALLED_PIDFILE"
"$qemu_bin" "${mach_opts[@]}" "${kvm_opts[@]}" \
  -m "$RAM" -smp "$VM_CPUS" -no-reboot \
  -display none -serial "file:$INSTALLED_SERIAL_LOG" \
  -qmp "unix:$INSTALLED_QMP,server,nowait" -daemonize -pidfile "$INSTALLED_PIDFILE" \
  -drive "file=$DISK,if=virtio,format=qcow2" -boot c \
  -nic "user,hostfwd=tcp::${SSH_PORT}-:22,hostfwd=tcp::${WEBUI_PORT}-:8006"
printf 'Installed disk booting (ssh hostfwd %s, webui hostfwd %s -> guest 8006)\n' "$SSH_PORT" "$WEBUI_PORT"

deadline=$((SECONDS + WEBUI_TIMEOUT))
ssh_ready=0
if [ "$NO_SSH" != 1 ]; then
  while [ "$SECONDS" -lt "$deadline" ]; do
    if exec 3<>"/dev/tcp/127.0.0.1/$SSH_PORT" 2>/dev/null; then
      IFS= read -r -t 3 banner <&3 || true
      exec 3<&-
      exec 3>&-
      if [ "${banner#SSH-}" != "$banner" ]; then
        ssh_ready=1
        break
      fi
    fi
    sleep 5
  done
fi
webui_code=""
while [ "$SECONDS" -lt "$deadline" ]; do
  webui_code="$(curl -ksS -m 10 -o /dev/null -w '%{http_code}' "https://127.0.0.1:$WEBUI_PORT/" 2>/dev/null || true)"
  if [ -z "$webui_code" ] || [ "$webui_code" = 000 ]; then
    webui_code="$(curl -sS -m 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$WEBUI_PORT/" 2>/dev/null || true)"
  fi
  case "$webui_code" in
    200 | 301 | 302 | 401) break ;;
  esac
  sleep 5
done
if [ "$ssh_ready" = 1 ]; then
  printf 'ssh answered on hostfwd %s\n' "$SSH_PORT"
fi
if case "$webui_code" in
  200 | 301 | 302 | 401) true ;;
  *) false ;;
esac; then
  report WEBUI_OK 0 "the web UI answered on hostfwd $WEBUI_PORT with HTTP $webui_code (guest :8006); serial log $INSTALLED_SERIAL_LOG"
else
  report WEBUI_OK 1 "the web UI did not answer within ${WEBUI_TIMEOUT}s (last HTTP ${webui_code:-none}; serial log $INSTALLED_SERIAL_LOG)"
fi
stop_qemu "$INSTALLED_PIDFILE" "$INSTALLED_QMP"

printf 'Artifacts: %s\n' "$WORK"
[ "$fail" -eq 0 ] || exit 1
printf 'All boot-test checks passed.\n'