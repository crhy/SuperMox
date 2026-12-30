#!/usr/bin/env bash
# Offline test for the pve-container DHCP client port (crhy/SuperMox#9).
#
# Devuan Ceres no longer ships isc-dhcp-client, so pve-container's host-managed
# container networking (PVE::LXC::manage_dhclient, which runs a DHCP client inside
# the container's network namespace) must work with a maintained client while
# keeping the ISC one as a fallback. This test
#   * applies patches/pve-container/0003-maintained-dhcp-client.patch to the
#     pinned-source excerpts under tests/fixtures/ and fails if it does not apply,
#   * checks the patched source keeps /sbin/dhclient and adds a udhcpc6/udhcpc
#     one-shot call, that debian/control no longer depends on isc-dhcp-client
#     alone, and that src/Makefile installs the adapter,
#   * extracts the adapter from the patch and runs it with a fixture udhcpc
#     environment and a stub dhclient-script, checking the whole dhclient-script
#     contract, the file placement, the no-address failure path and usage,
#   * runs it again with the environment busybox 1.38.0-3+b2 really exports for a
#     bound lease (no $reason, $mask a prefix length, $subnet the dotted netmask),
#   * and, when busybox/unshare/python3 exist, runs a LIVE udhcpc lease against a
#     real DHCP server over a veth pair in a network namespace and asserts what the
#     container's dhclient-script hook then receives,
#   * and, when upstream/ is present, that the fixtures still match the pinned
#     source byte-for-byte and that the patch applies in the real tree.
#
# Everything happens under build/ (never /tmp); no container, no network, no root.
set -euo pipefail

cd "$(dirname "$0")/.."
repo="$PWD"

patch_file="patches/pve-container/0003-maintained-dhcp-client.patch"
fix_lxc="tests/fixtures/pve-container-manage-dhclient.pl"
fix_control="tests/fixtures/pve-container-debian-control"
fix_make="tests/fixtures/pve-container-Makefile"
adapter_path="src/pve-dhcp-client"

fail=0

error() {
  echo "FAIL: $*"
  fail=1
}

for f in "$patch_file" "$fix_lxc" "$fix_control" "$fix_make"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: missing file: $f"
    exit 1
  fi
done

sandbox="$repo/build/test-dhcp-client"
rm -rf "$sandbox"
mkdir -p "$sandbox"

# --- 1. the patch applies to the pinned-source excerpts -----------------------
tree="$sandbox/tree"
mkdir -p "$tree/src/PVE" "$tree/debian"
cp "$fix_lxc" "$tree/src/PVE/LXC.pm"
cp "$fix_control" "$tree/debian/control"
cp "$fix_make" "$tree/src/Makefile"

rc=0
out="$( ( cd "$tree" && patch -p1 --forward --batch --fuzz=0 < "$repo/$patch_file" ) 2>&1 )" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $patch_file does not apply to the fixtures (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
printf '%s\n' "$out" > "$sandbox/patch-apply.log"
echo "OK: $patch_file applies to the pinned-source excerpts with --fuzz=0"

# --- 2. what the patched source must say --------------------------------------
lxc_pm="$tree/src/PVE/LXC.pm"
control="$tree/debian/control"
makefile="$tree/src/Makefile"

if ! grep -qF "'/sbin/dhclient'," "$lxc_pm"; then
  error "patched LXC.pm lost the /sbin/dhclient fallback"
fi
if ! grep -qF 'container_dhcp_client($vmid)' "$lxc_pm"; then
  error "patched LXC.pm does not probe for a DHCP client inside the container"
fi
if ! grep -qF 'udhcpc6' "$lxc_pm" || ! grep -qF '/sbin/udhcpc;' "$lxc_pm"; then
  error "patched LXC.pm does not probe for udhcpc6 and udhcpc"
fi

# the non-ISC branch: from the client check to its return
branch="$(awk -v m1="if (\$client ne '/sbin/dhclient')" -v m2='        return;' '
  !f && index($0, m1) { f = 1 }
  f { print }
  f && index($0, m2) { exit }
' "$lxc_pm")"
if [ -z "$branch" ]; then
  error "patched LXC.pm has no separate branch for a non-ISC client"
  exit 1
fi
for flag in "-i" "-p" "-q" "-n" "-s"; do
  if ! printf '%s\n' "$branch" | grep -qF -- "'$flag',"; then
    error "the udhcpc one-shot call is missing the '$flag' argument"
  fi
done
for needle in '$client,' '$eth,' '$pidfile,' '/usr/share/lxc/hooks/pve-dhcp-client'; do
  if ! printf '%s\n' "$branch" | grep -qF -- "$needle"; then
    error "the udhcpc one-shot call is missing: $needle"
  fi
done
if ! printf '%s\n' "$branch" | grep -qF 'local $ENV{ROOTFS} = $rootdir;'; then
  error "ROOTFS is not passed to the adapter through the environment"
fi

if grep -qE '^[[:space:]]*isc-dhcp-client,[[:space:]]*$' "$control"; then
  error "debian/control still depends on isc-dhcp-client alone"
fi
if ! grep -qE '^[[:space:]]*udhcpc \| dhcpcd-base \| isc-dhcp-client,[[:space:]]*$' "$control"; then
  error "debian/control has no maintained-client dependency with isc-dhcp-client as a fallback"
fi

if ! grep -qF 'install -m 0755 pve-dhcp-client $(LXC_HOOK_DIR)' "$makefile"; then
  error "src/Makefile does not install pve-dhcp-client next to the other hooks"
fi
if [ ! -f "$tree/$adapter_path" ]; then
  error "the patch did not create $adapter_path"
fi

# --- 3. the adapter, taken out of the patch itself ---------------------------
extract_new_file() {
  # $1 = patch file, $2 = new file path as it appears after "+++ b/"
  awk -v want="$2" '
    BEGIN { t = "+++ b/" want }
    f == 0 && index($0, t) == 1 {
      rest = substr($0, length(t) + 1)
      if (rest == "" || rest ~ /^\t/) { f = 1; next }
    }
    f == 1 && /^@@ / { b = 1; next }
    f == 1 && b == 1 {
      if (/^\+/) { print substr($0, 2); next }
      exit
    }
  ' "$1"
}

mkdir -p "$sandbox/extract"
extract_new_file "$repo/$patch_file" "$adapter_path" > "$sandbox/extract/pve-dhcp-client"
chmod +x "$sandbox/extract/pve-dhcp-client"

if [ ! -s "$sandbox/extract/pve-dhcp-client" ]; then
  echo "FAIL: could not extract $adapter_path from $patch_file"
  exit 1
fi
if ! cmp -s "$sandbox/extract/pve-dhcp-client" "$tree/$adapter_path"; then
  error "the adapter in the patch differs from the one the patch installs"
fi
if ! sh -n "$sandbox/extract/pve-dhcp-client"; then
  error "the adapter is not valid POSIX sh"
fi
if command -v shellcheck > /dev/null 2>&1; then
  if ! shellcheck -S warning -s sh "$sandbox/extract/pve-dhcp-client"; then
    error "shellcheck complains about the adapter"
  fi
fi
if grep -qE '\[\[|<<<|[^- ]\+=|&>|function [a-z_]+ *\(\)|\$\{[a-z_]+![^}]*\}' \
  "$sandbox/extract/pve-dhcp-client"; then
  error "the adapter uses bashisms"
fi
if grep -E '^\+' "$repo/$patch_file" | grep -qiE 'systemctl|libsystemd|sd_notify|\.service\b'; then
  error "the patch adds a systemd reference"
fi

# --- 4. run the adapter with a fixture udhcpc environment -------------------
rootfs="$sandbox/rootfs"
hookdir="$sandbox/var/lib/lxc/100/hook"
mkdir -p "$rootfs/usr/share/lxc/hooks" "$hookdir" "$sandbox/outside"

cat > "$rootfs/usr/share/lxc/hooks/dhclient-script" <<'EOF'
#!/bin/sh
# stub for LXC's dhclient-script: print the environment it was handed.
env
EOF
chmod +x "$rootfs/usr/share/lxc/hooks/dhclient-script"

lease="$hookdir/dhclient4-eth0.leases"
adapter_bin="$sandbox/extract/pve-dhcp-client"

touch "$sandbox/.marker"

rc=0
envout="$(env -i \
  PATH="/usr/bin:/bin" \
  ROOTFS="$rootfs" \
  LEASEFILE="$lease" \
  interface=eth0 \
  ip=10.0.2.77 \
  subnet_mask=255.255.255.0 \
  mask=255.255.255.0 \
  router=10.0.2.2 \
  router_list='10.0.2.2 fd00::2' \
  giaddr=10.0.2.2 \
  domain=example.test \
  dns_servers='ns1.example.test ns2.example.test' \
  lease_seconds=1200 \
  reason=bound \
  /bin/sh "$adapter_bin" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: the adapter exited $rc with a full lease"
  printf '%s\n' "$envout"
  exit 1
fi

check_env() {
  # $1 = NAME=value the stub hook must have received
  if ! printf '%s\n' "$envout" | grep -qxF -- "$1"; then
    error "the hook did not get exactly: $1"
  fi
}

check_env "reason=bind"
check_env "interface=eth0"
check_env "new_ip_address=10.0.2.77"
check_env "new_subnet_mask=255.255.255.0"
check_env "new_network_mask=255.255.255.0"
check_env "new_gateway=10.0.2.2"
check_env "new_domain_name=example.test"
check_env "new_dns_servers=ns1.example.test ns2.example.test"
check_env "new_domain_name_servers=ns1.example.test ns2.example.test"
check_env "new_lease_seconds=1200"
check_env "new_router_count=2"
check_env "new_router_1=10.0.2.2"
check_env "new_router_2=fd00::2"
check_env "ROOTFS=$rootfs"

router_lines="$(printf '%s\n' "$envout" | grep -cE '^new_router_[0-9]+=')"
if [ "$router_lines" != "2" ]; then
  error "new_router_1..N does not match the router list ($router_lines entries)"
fi
if [ "$(printf '%s\n' "$envout" | grep -E '^new_router_count=' | cut -d= -f2)" != "$router_lines" ]; then
  error "new_router_count does not match the router list"
fi

if [ ! -f "$lease" ] || [ ! -s "$lease" ]; then
  error "no lease record written in the container hook directory"
fi

# nothing may be created outside $ROOTFS and the container hook directory
stray=0
while IFS= read -r f; do
  case "$f" in
    "$rootfs"/* | "$hookdir"/*) continue ;;
  esac
  echo "FAIL: the adapter wrote outside ROOTFS and the hook dir: $f"
  stray=1
done < <(find "$sandbox" -type f -newer "$sandbox/.marker" -print)
if [ "$stray" -ne 0 ]; then
  fail=1
fi
if [ -n "$(find "$sandbox/outside" -mindepth 1 -print -quit)" ]; then
  error "the adapter wrote into the untouched directory"
fi

# --- 4b. the environment busybox 1.38.0-3+b2 really exports ------------------
# Measured on this machine with a real udhcpc lease over a veth pair: udhcpc
# exports NO $reason, and $mask is the prefix LENGTH (24) while $subnet carries
# the dotted netmask. The fixture above cannot show that - it sets reason=bound
# and a dotted $mask - so this leg pins the real one.
real_lease="$hookdir/dhclient4-veth0.leases"
rc=0
real_out="$(env -i \
  PATH="/usr/bin:/bin" \
  ROOTFS="$rootfs" \
  LEASEFILE="$real_lease" \
  interface=veth0 \
  ip=10.77.0.10 \
  mask=24 \
  subnet=255.255.255.0 \
  router=10.77.0.1 \
  dns=10.77.0.2 \
  lease=3600 \
  serverid=10.77.0.10 \
  siaddr=10.77.0.10 \
  opt53=05 \
  /bin/sh "$adapter_bin" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: the adapter exited $rc with the environment busybox 1.38.0-3+b2 exports for a bound lease"
  printf '%s\n' "$real_out"
  exit 1
fi

check_real_env() {
  if ! printf '%s\n' "$real_out" | grep -qxF -- "$1"; then
    error "with the real udhcpc environment the hook did not get exactly: $1"
  fi
}

check_real_env "reason=bind"
check_real_env "interface=veth0"
check_real_env "new_ip_address=10.77.0.10"
check_real_env "new_subnet_mask=255.255.255.0"
check_real_env "new_network_mask=255.255.255.0"
check_real_env "new_gateway=10.77.0.1"
check_real_env "new_dns_servers=10.77.0.2"
check_real_env "new_lease_seconds=3600"
check_real_env "new_router_count=1"
check_real_env "new_router_1=10.77.0.1"
if printf '%s\n' "$real_out" | grep -qxF 'new_subnet_mask=24'; then
  error "the hook got the prefix length 24 as new_subnet_mask instead of the dotted netmask"
fi
if ! grep -qxF '  subnet-mask 255.255.255.0;' "$real_lease"; then
  error "the lease record does not carry the dotted netmask"
fi

# --- 4c. a live udhcpc lease through the adapter -----------------------------
# crhy/SuperMox#9 asks for a live test of the host-managed container DHCP path.
# The container itself needs a VM (SUPERMOX_TEST_DIR); this leg runs the real
# client the patch chooses - busybox udhcpc - against a real DHCP server over a
# veth pair in a network namespace, with ROOTFS/LEASEFILE passed exactly the way
# manage_dhclient passes them, and asserts what the container's dhclient-script
# hook then receives. Offline: no host interface, no host route, no root.
live="$sandbox/live"
live_env="$live/hook-env.txt"
mkdir -p "$live/rootfs/usr/share/lxc/hooks" "$live/hook"

cat > "$live/rootfs/usr/share/lxc/hooks/dhclient-script" <<'EOF'
#!/bin/sh
# stub for LXC's dhclient-script: record the environment it was handed.
env > "$LIVE_ENV_FILE"
EOF
chmod +x "$live/rootfs/usr/share/lxc/hooks/dhclient-script"

cat > "$live/dhcp-server.py" <<'EOF'
"""A one-purpose DHCP server for the live udhcpc leg: answers DISCOVER and
REQUEST on one interface with a fixed lease. No dependencies beyond Python 3."""
import socket, struct, sys, time

IF = sys.argv[1]
SERVER_IP = "10.77.0.10"
GW = "10.77.0.1"
MASK = "255.255.255.0"
DNS = "10.77.0.2"
LEASE = 3600

s = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0003))
s.bind((IF, 0))
our_mac = s.getsockname()[4]


def ip4(a):
    return socket.inet_aton(a)


def csum(data):
    if len(data) % 2:
        data += b"\x00"
    total = sum(struct.unpack("!%dH" % (len(data) // 2), data))
    while total >> 16:
        total = (total & 0xFFFF) + (total >> 16)
    return ~total & 0xFFFF


def opt(code, val):
    return bytes([code, len(val)]) + val


def opt_find(boot, code):
    i = 240
    while i + 1 < len(boot):
        c = boot[i]
        if c == 255:
            break
        if c == 0:
            i += 1
            continue
        n = boot[i + 1]
        if c == code:
            return boot[i + 2:i + 2 + n]
        i += 2 + n
    return None


def bootp(msgtype, xid, chaddr, yiaddr):
    hdr = struct.pack("!BBBB4sHH4s4s4s4s16s64s128s4s",
                      2, 1, 6, 0, xid, 0, 0,
                      b"\x00" * 4, ip4(yiaddr), ip4(SERVER_IP), b"\x00" * 4,
                      chaddr, b"\x00" * 64, b"\x00" * 128, b"\x63\x82\x53\x63")
    return (hdr + opt(53, bytes([msgtype])) + opt(1, ip4(MASK)) + opt(3, ip4(GW))
            + opt(6, ip4(DNS)) + opt(51, struct.pack("!I", LEASE))
            + opt(54, ip4(SERVER_IP)) + b"\xff")


def send(dst_mac, src_mac, cli_ip, msgtype, xid, chaddr):
    body = bootp(msgtype, xid, chaddr, SERVER_IP)
    udp = struct.pack("!HHHH", 67, 68, 8 + len(body), 0) + body
    ip = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(udp), 0, 0x4000, 64, 17, 0,
                     ip4(SERVER_IP), cli_ip)
    ip = ip[:10] + struct.pack("!H", csum(ip)) + ip[12:]
    s.send(dst_mac + our_mac + struct.pack("!H", 0x0800) + ip + udp)


deadline = time.time() + 40
while time.time() < deadline:
    frame = s.recv(2048)
    if len(frame) < 60:
        continue
    if struct.unpack("!H", frame[12:14])[0] != 0x0800:
        continue
    p = frame[14:]
    if (p[0] & 0xF) != 5 or p[9] != 17:
        continue
    cli_ip = p[12:16]
    boot = p[28:]
    if len(boot) < 244 or boot[236:240] != b"\x63\x82\x53\x63":
        continue
    msgtype = opt_find(boot, 53)
    if not msgtype or msgtype[0] not in (1, 3):
        continue
    reply = 2 if msgtype[0] == 1 else 5
    send(frame[:6], frame[6:12], cli_ip, reply, boot[4:8], boot[28:44])
    if msgtype[0] == 3:
        break
EOF

live_rc=0
live_out=""
if ! command -v busybox >/dev/null 2>&1 || ! command -v unshare >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP: busybox/unshare/python3 absent; the live udhcpc leg is skipped"
elif ! unshare -rn true >/dev/null 2>&1; then
  echo "SKIP: unshare -rn unavailable; the live udhcpc leg is skipped"
else
  live_out="$(timeout 90 unshare -rn bash -c '
    ip link add veth0 type veth peer name veth1 || exit 1
    ip link set veth0 up && ip link set veth1 up || exit 1
    python3 "$1/dhcp-server.py" veth1 > "$1/server.log" 2>&1 &
    srv=$!
    sleep 1
    ROOTFS="$1/rootfs" LEASEFILE="$1/hook/dhclient4-veth0.leases" \
    LIVE_ENV_FILE="$1/hook-env.txt" \
    busybox udhcpc -i veth0 -q -n -t 3 -T 1 -p "$1/pid" -s "$2" > "$1/udhcpc.log" 2>&1
    rc=$?
    kill $srv 2>/dev/null
    cat "$1/udhcpc.log"
    exit $rc
  ' bash "$live" "$adapter_bin" 2>&1)" || live_rc=$?
  if [ "$live_rc" -ne 0 ]; then
    error "the live udhcpc lease failed (exit $live_rc)"
    printf '%s\n' "$live_out"
  elif [ ! -s "$live_env" ]; then
    error "the live udhcpc lease did not call the dhclient-script hook"
    printf '%s\n' "$live_out"
  else
    check_live_env() {
      if ! grep -qxF -- "$1" "$live_env"; then
        error "the live udhcpc lease did not hand the hook: $1"
      fi
    }
    check_live_env "reason=bind"
    check_live_env "interface=veth0"
    check_live_env "new_ip_address=10.77.0.10"
    check_live_env "new_subnet_mask=255.255.255.0"
    check_live_env "new_network_mask=255.255.255.0"
    check_live_env "new_gateway=10.77.0.1"
    check_live_env "new_dns_servers=10.77.0.2"
    check_live_env "new_lease_seconds=3600"
    check_live_env "new_router_count=1"
    check_live_env "new_router_1=10.77.0.1"
    if ! grep -qxF '  subnet-mask 255.255.255.0;' "$live/hook/dhclient4-veth0.leases"; then
      error "the live lease record does not carry the dotted netmask"
    fi
  fi
fi

# --- 5. the failure paths ----------------------------------------------------
rm -f "$lease"
rc=0
out="$(env -i PATH="/usr/bin:/bin" ROOTFS="$rootfs" LEASEFILE="$lease" \
  interface=eth0 reason=renew router=10.0.2.2 \
  /bin/sh "$adapter_bin" 2>&1)" || rc=$?
if [ "$rc" -eq 0 ]; then
  error "the adapter succeeded although the client produced no address"
fi
if [ -e "$lease" ]; then
  error "the adapter wrote a lease record for a lease it does not have"
fi
if printf '%s' "$out" | grep -q 'new_ip_address'; then
  error "the adapter called the hook without an address"
fi

rc=0
out="$(env -i /bin/sh "$adapter_bin" 2>&1)" || rc=$?
if [ "$rc" -ne 2 ]; then
  echo "FAIL: the adapter with no interface exited $rc, expected 2"
  printf '%s\n' "$out"
  exit 1
fi

# --- 6. the pinned source, when upstream/ is present ------------------------
up="upstream/pxvirt/packages/pve-container/pve-container"
if [ ! -d "$up" ]; then
  echo "SKIP: upstream/pxvirt/packages/pve-container/pve-container absent; fixture and real-tree checks skipped"
else
  fixture_body() {
    # everything after the "begins ---" marker line
    awk '/^# --- .* begins ---$/{f=1;next} f{print}' "$1"
  }

  if ! diff -q <(fixture_body "$fix_lxc") <(sed -n '1292,1400p' "$up/src/PVE/LXC.pm") > /dev/null; then
    error "$fix_lxc no longer matches src/PVE/LXC.pm lines 1292-1400 at the pinned commit"
  fi
  if ! diff -q <(fixture_body "$fix_control") "$up/debian/control" > /dev/null; then
    error "$fix_control no longer matches debian/control at the pinned commit"
  fi

  # src/Makefile as 0003 sees it: the pinned file with 0001-debian-sysvinit applied
  mkdir -p "$sandbox/up"
  rsync -a --exclude .git "$up/" "$sandbox/up/"
  rc=0
  ( cd "$sandbox/up" && patch -p1 --forward --batch < "$repo/patches/pve-container/0001-debian-sysvinit.patch" > /dev/null ) || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: could not apply 0001-debian-sysvinit.patch to the pinned src/Makefile"
    exit 1
  fi
  if ! diff -q <(fixture_body "$fix_make") <(sed -n '38,70p' "$sandbox/up/src/Makefile") > /dev/null; then
    error "$fix_make no longer matches src/Makefile lines 38-70 at the pinned commit with 0001 applied"
  fi

  rm -rf "$sandbox/patched"
  rc=0
  out="$(bash scripts/apply-patches.sh "$sandbox/patched" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: scripts/apply-patches.sh failed on the real upstream tree"
    printf '%s\n' "$out"
    exit 1
  fi
  if [ ! -f "$sandbox/patched/pve-container/pve-container/$adapter_path" ]; then
    error "apply-patches.sh did not create $adapter_path in the real tree"
  fi
  rc=0
  out="$(bash scripts/check-no-systemd.sh --source "$sandbox/patched" 2>&1)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: scripts/check-no-systemd.sh --source on the patched tree"
    printf '%s\n' "$out"
    exit 1
  fi
  echo "OK: fixtures match the pinned pve-container source; 0003 applies after 0001+0002; no new systemd"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: pve-container DHCP port: patch applies, ISC fallback kept, udhcpc one-shot added, adapter contract and file placement correct"
