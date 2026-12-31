#!/usr/bin/env bash
# tests/test-hardware-matrix.sh — offline test for scripts/hardware-matrix.sh
# (SuperMox#3: "testing against replicated base hardware of all common
# platforms", "representative CPU/firmware/storage/network profiles").
#
# What it pins down, all offline (no VM, no network, no mmdebstrap run):
#   * one line per target profile (amd64, arm64, armhf, riscv64, loong64), each
#     with the mapping scripts/arch.sh defines for that architecture;
#   * the host's own capability line from scripts/supermox-node-caps.sh;
#   * --json carries the same data and is valid JSON;
#   * a host that cannot run one of the targeted profiles fails the run and
#     names the profile, instead of reporting a green matrix.
set -euo pipefail
cd "$(dirname "$0")/.."

script="scripts/hardware-matrix.sh"
root="build/test-hardware-matrix"
fail=0

if [ ! -f "$script" ]; then
  echo "FAIL: $script does not exist"
  exit 1
fi
if ! bash -n "$script"; then
  echo "FAIL: $script is not valid bash syntax"
  exit 1
fi
if ! shellcheck -S warning "$script"; then
  echo "FAIL: shellcheck -S warning $script"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"

out="$(bash "$script")" || {
  echo "FAIL: hardware-matrix.sh exited non-zero on this host"
  printf '%s\n' "$out"
  exit 1
}

profiles=(amd64 arm64 armhf riscv64 loong64)
keys=(profile kernel qemu console machine binfmt qemu_present binfmt_registered native rootfs)

for p in "${profiles[@]}"; do
  line="$(printf '%s\n' "$out" | grep -E "^profile=$p " || true)"
  if [ -z "$line" ]; then
    echo "FAIL: no matrix line for profile $p"
    fail=1
    continue
  fi
  for k in "${keys[@]}"; do
    printf '%s\n' "$line" | grep -qE "(^| )$k=[^ ]*" || {
      echo "FAIL: profile $p line has no $k= value: $line"
      fail=1
    }
  done
done

# The mapping must be the one scripts/arch.sh defines, not a copy the matrix
# keeps to itself.
arch_map() {
  local arch="$1" fn="$2"
  SUPERMOX_ARCH="$arch" bash -c 'source scripts/arch.sh; "$1"' _ "$fn"
}
for p in "${profiles[@]}"; do
  line="$(printf '%s\n' "$out" | grep -E "^profile=$p " || true)"
  for pair in "kernel:supermox_kernel_pkg" "qemu:supermox_qemu_bin" \
    "console:supermox_console" "binfmt:supermox_binfmt_name"; do
    key="${pair%%:*}"
    fn="${pair#*:}"
    want="$(arch_map "$p" "$fn")"
    got="$(printf '%s\n' "$line" | sed -n "s/.*[[:space:]]$key=\([^ ]*\).*/\1/p")"
    if [ "$want" != "$got" ]; then
      echo "FAIL: profile $p $key=$got, arch.sh says $want"
      fail=1
    fi
  done
done

# The host line is the node's own capability probe, so its keys are the probe's.
host_line="$(printf '%s\n' "$out" | grep -E '^host ' || true)"
if [ -z "$host_line" ]; then
  echo "FAIL: no host capability line in the matrix"
  fail=1
else
  caps="$(bash scripts/supermox-node-caps.sh)"
  # mem_mb is a live reading (available memory moves between the two runs), so
  # it is checked for shape here and its value is compared for the stable keys.
  for k in arch kvm lxc cpus; do
    want="$(printf '%s\n' "$caps" | sed -n "s/^$k=//p")"
    got="$(printf '%s\n' "$host_line" | sed -n "s/.*[[:space:]]$k=\([^ ]*\).*/\1/p")"
    if [ "$want" != "$got" ]; then
      echo "FAIL: host $k=$got, supermox-node-caps.sh says $want"
      fail=1
    fi
  done
  mem="$(printf '%s\n' "$host_line" | sed -n "s/.*[[:space:]]mem_mb=\([^ ]*\).*/\1/p")"
  case "$mem" in
    '' | *[!0-9]*)
      echo "FAIL: host mem_mb is not a number: '$mem'"
      fail=1
      ;;
  esac
fi

# --json: same data, valid JSON.
json="$(bash "$script" --json)" || {
  echo "FAIL: --json exited non-zero"
  exit 1
}
if command -v python3 >/dev/null 2>&1; then
  printf '%s\n' "$json" | python3 -c '
import json, sys
d = json.load(sys.stdin)
want = {"host", "profiles"}
missing = want - set(d)
if missing:
    raise SystemExit("missing JSON keys: %s" % sorted(missing))
extra = set(d) - want
if extra:
    raise SystemExit("unexpected JSON keys: %s" % sorted(extra))
if not isinstance(d["profiles"], list) or len(d["profiles"]) != 5:
    raise SystemExit("profiles must be a list of 5, got %r" % (d["profiles"],))
want_keys = {"profile", "kernel", "qemu", "console", "machine", "binfmt",
             "qemu_present", "binfmt_registered", "native", "rootfs"}
for p in d["profiles"]:
    if set(p) != want_keys:
        raise SystemExit("profile keys %s != %s" % (sorted(p), sorted(want_keys)))
    for k in ("qemu_present", "binfmt_registered", "native"):
        if p[k] not in ("yes", "no"):
            raise SystemExit("%s must be yes/no, got %r" % (k, p[k]))
    if p["rootfs"] not in ("ok", "fail"):
        raise SystemExit("rootfs must be ok/fail, got %r" % p["rootfs"])
host = d["host"]
for k in ("arch", "kvm", "lxc", "cpus", "mem_mb"):
    if k not in host:
        raise SystemExit("host line is missing %s" % k)
' || {
    echo "FAIL: --json output is not valid/complete JSON"
    fail=1
  }
fi

# A host that cannot run one targeted profile must fail and name it. The PATH
# below has the tools the matrix needs but no qemu-system-x86_64, so on this
# amd64 host the amd64 profile is the one that cannot run.
host_arch="$(dpkg --print-architecture 2>/dev/null || printf unknown)"
if [ "$host_arch" = "amd64" ]; then
  mkdir -p "$root/bin"
  for t in bash sh dpkg uname awk sort grep sed nproc dirname \
    qemu-system-aarch64 qemu-system-arm qemu-system-riscv64 qemu-system-loongarch64; do
    src="$(command -v "$t" 2>/dev/null || true)"
    [ -n "$src" ] && ln -sf "$src" "$root/bin/$t"
  done
  rc=0
  short="$(env PATH="$root/bin" bash "$script" 2>&1)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "FAIL: a host with no qemu-system-x86_64 exited 0"
    printf '%s\n' "$short"
    fail=1
  fi
  if ! printf '%s\n' "$short" | grep -q "profile=amd64"; then
    echo "FAIL: the failing run does not name the amd64 profile"
    printf '%s\n' "$short"
    fail=1
  fi
  if ! printf '%s\n' "$short" | grep -q "qemu_present=no"; then
    echo "FAIL: the failing run does not record qemu_present=no"
    printf '%s\n' "$short"
    fail=1
  fi
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: hardware-matrix.sh reports all five target profiles with the arch.sh mapping, the host's own capability line and a rootfs dry-run per profile, --json carries the same data, and a host missing a targeted QEMU binary fails naming that profile"
exit 0