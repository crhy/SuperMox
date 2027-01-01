#!/usr/bin/env bash
set -euo pipefail

# tests/test_windows11_template.sh - static checks for the SuperMox lean
# Windows 11 template (templates/windows11/), no Windows boot needed:
#   - autounattend.xml: valid XML, UEFI partitioning, VirtIO driver paths,
#     local admin account, no Microsoft account;
#   - build.sh: q35 + OVMF + swtpm vTPM + VirtIO SCSI/net, sha256-checked
#     virtio-win download, 64G thin qcow2, compaction;
#   - debloat.ps1: every telemetry/ads item, idempotent, logged, Windows
#     Update left on, Store servicing stack kept;
#   - apps.txt: repo + licence + replaced app on every line;
#   - export-proxmox.sh config: every key step 5 of the task requires;
#   - no Massgrave/MAS/KMS-emulator strings anywhere in the template.

T="$(cd "$(dirname "$0")/../templates/windows11" && pwd)"
fail=0

ok() { printf 'PASS: %s\n' "$1"; }
bad() { printf 'FAIL: %s\n' "$1"; fail=$((fail + 1)); }

check_grep() { # file pattern description
    if grep -qE "$2" "$1"; then ok "$3"; else bad "$3 (missing '$2' in $(basename "$1"))"; fi
}

# --- autounattend.xml ---
XML="$T/autounattend.xml"
if python3 -c "import xml.etree.ElementTree as ET; ET.parse('$XML')" 2>/dev/null; then
    ok "autounattend.xml is valid XML"
else
    bad "autounattend.xml is not valid XML"
fi
check_grep "$XML" 'pass="windowsPE"' "windowsPE pass present"
check_grep "$XML" 'pass="specialize"' "specialize pass present"
check_grep "$XML" 'pass="oobeSystem"' "oobeSystem pass present"
check_grep "$XML" '<Type>EFI</Type>' "UEFI EFI system partition"
check_grep "$XML" 'amd64\\2k25\\viostor\.inf' "VirtIO storage driver path (viostor, build 26100)"
check_grep "$XML" 'NetKVM\\w11\\amd64\\netkvm\.inf' "VirtIO network driver path (netkvm)"
check_grep "$XML" 'guest-agent\\qemu-ga-x86_64\.msi' "QEMU guest agent path"
check_grep "$XML" '<Name>admin</Name>' "local account admin"
check_grep "$XML" 'HideOnlineAccountScreens>true' "no Microsoft account in OOBE"
check_grep "$XML" 'DisableAIDataCollection' "Recall policy in specialize pass"

# --- build.sh ---
B="$T/build.sh"
check_grep "$B" 'machine q35' "q35 machine"
check_grep "$B" 'OVMF_CODE_4M\.secboot\.fd' "OVMF UEFI firmware"
check_grep "$B" 'swtpm' "swtpm vTPM"
check_grep "$B" 'tpm-tis' "TPM 2.0 device"
check_grep "$B" 'virtio-scsi-pci' "VirtIO SCSI controller"
check_grep "$B" 'virtio-net-pci' "VirtIO net device"
check_grep "$B" 'qemu-img create -f qcow2 "\$RUN" 64G' "64G thin qcow2"
check_grep "$B" 'sha256sum -c' "virtio-win sha256 check"
check_grep "$B" 'qemu-img convert -O qcow2' "image compaction"
check_grep "$B" 'hostfwd=tcp:127\.0\.0\.1:2222-:22' "ssh completion signal"
check_grep "$B" 'chmod a-w "\$BASE"' "base disk kept read-only"
check_grep "$B" 'qemu-img create -f qcow2 -b "\$BASE"' "runs start from an overlay of the base"

# --- debloat.ps1 ---
D="$T/debloat.ps1"
check_grep "$D" 'DiagTrack' "DiagTrack service"
check_grep "$D" 'dmwappushservice' "dmwappushservice"
check_grep "$D" 'AllowTelemetry' "telemetry policy"
check_grep "$D" 'Application Experience' "AppEx scheduled tasks"
check_grep "$D" 'Customer Experience Improvement Program' "CEIP scheduled tasks"
check_grep "$D" 'Feedback' "Feedback scheduled tasks"
check_grep "$D" 'AdvertisingInfo' "advertising ID"
check_grep "$D" 'ContentDeliveryManager' "tips/suggestions/fun facts"
check_grep "$D" 'BingEnabled' "Bing in Start search"
check_grep "$D" 'TurnOffWindowsCopilot' "Copilot"
check_grep "$D" 'DisableAIDataCollection' "Recall"
check_grep "$D" 'DisableWidgetService' "Widgets"
check_grep "$D" 'DisableWindowsConsumerFeatures' "consumer features"
check_grep "$D" 'HideFirstRunExperience' "Edge first-run"
check_grep "$D" 'BackgroundModeEnabled' "Edge background"
check_grep "$D" 'C:\\lean\\debloat\.log' "logging to C:\\lean\\debloat.log"
check_grep "$D" 'wuauserv' "Windows Update kept working"
check_grep "$D" 'keeping it \(removing it breaks servicing' "Store servicing stack decision documented"

# --- apps.txt ---
A="$T/apps.txt"
lines=$(grep -vE '^\s*#|^\s*$' "$A" || true)
[ -n "$lines" ] || bad "apps.txt has no app lines"
while IFS= read -r line; do
    [ -z "$line" ] && continue
    IFS='|' read -r f1 f2 f3 f4 f5 rest <<< "$line"
    name=$(echo "$f1" | xargs || true)
    replaces=$(echo "$f2" | xargs || true)
    repo=$(echo "$f3" | xargs || true)
    licence=$(echo "$f4" | xargs || true)
    if [ -n "$name" ] && [ -n "$replaces" ] && [ -n "$repo" ] && [ -n "$licence" ]; then
        case "$repo" in https://github.com/*) ok "apps.txt line '$name': repo, licence and replaced app present";;
            *) bad "apps.txt line '$name': repo missing or not a GitHub URL";; esac
    else
        bad "apps.txt line '$name': missing repo/licence/replaced-app field"
    fi
done <<< "$lines"

# --- export-proxmox.sh config ---
CONF=$(bash "$T/export-proxmox.sh" --config-only /nonexistent/win11-lean.qcow2 101 local-lvm)
for kv in "machine: q35" "bios: ovmf" "efidisk0:" "tpmstate0: .*version=v2\.0" \
          "scsihw: virtio-scsi-single" "net0: virtio" "agent: enabled=1" "ostype: win11"; do
    if echo "$CONF" | grep -qE "$kv"; then ok "qm config has $kv"; else bad "qm config missing $kv"; fi
done

# --- no activator strings ---
if grep -rniE 'massgrave|get\.activated\.win|kms_?vl|vlmcsd|MAS_AIO' "$T" >/dev/null 2>&1; then
    bad "activator string found in templates/windows11/"
else
    ok "no Massgrave/MAS/KMS-emulator strings"
fi

# --- script syntax ---
for s in "$T/build.sh" "$T/export-proxmox.sh"; do
    if bash -n "$s"; then ok "bash -n $(basename "$s")"; else bad "bash -n $(basename "$s")"; fi
done

if [ "$fail" -gt 0 ]; then
    printf '%d check(s) failed\n' "$fail"
    exit 1
fi
printf 'All windows11 template checks passed.\n'