#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

# Guard scripts/build-manager.sh: it builds the architecture-neutral desktop
# package with dpkg-deb (never a server). The behaviour it must pin:
#   * missing-tool guard for python3/dpkg-deb/rsvg-convert;
#   * the deb name build/supermox-manager_<version>_all.deb, <version> from the
#     changelog's first (...) token, final stdout line "Built <path>";
#   * DEBIAN/control: Package supermox-manager, Architecture all, Version,
#     Maintainer, and no literal ${misc:Depends} (the script strips it);
#   * the shipped-scripts.txt supermox-manager layout at their destinations,
#     bin/supermox-manager mode 0755, every other file mode 0644, plus the
#     desktop and copyright files;
#   * the scalable svg rendered by rsvg-convert into 8 hicolor PNG sizes.
# Fully offline: dpkg-deb and rsvg-convert run here; no sudo/network/VM.

fail=0

# Read <version> from the changelog so the assertions never hardcode it.
version="$(sed -n 's/^[^(]*(\([^)]*\)).*/\1/p' \
  packaging/supermox-manager/debian/changelog | head -n1)"
[ -n "$version" ] || { echo "FAIL: could not read version from changelog"; exit 1; }
deb="build/supermox-manager_${version}_all.deb"

# 1. Missing-tool guard: run with a PATH that hides rsvg-convert but keeps
#    python3 and dpkg-deb (checked first) and dirname (used by the cd), so the
#    guard must report rsvg-convert and exit non-zero.
tmpbin="$(mktemp -d)"
trap 'rm -rf "$tmpbin"' EXIT
for t in python3 dpkg-deb dirname; do
  ln -s "$(command -v "$t")" "$tmpbin/$t"
done
rc=0
env PATH="$tmpbin" "${BASH:-/bin/bash}" scripts/build-manager.sh \
  >/dev/null 2>"$tmpbin/guard.err" || rc=$?
if [ "$rc" -eq 0 ]; then
  echo "FAIL: build-manager.sh exited 0 with rsvg-convert hidden from PATH"
  fail=1
fi
if ! grep -qF 'Missing build tool: rsvg-convert' "$tmpbin/guard.err"; then
  echo "FAIL: missing-tool guard did not report 'Missing build tool: rsvg-convert'"
  fail=1
fi

# 2. Normal offline build: final stdout line is "Built <repo>/build/<name>".
stdout="$(bash scripts/build-manager.sh 2>/dev/null)"
final_line="$(printf '%s\n' "$stdout" | tail -n1)"
if [ "$final_line" != "Built $PWD/build/supermox-manager_${version}_all.deb" ]; then
  echo "FAIL: final stdout line is '$final_line', expected 'Built $PWD/build/supermox-manager_${version}_all.deb'"
  fail=1
fi
if [ ! -f "$deb" ]; then
  echo "FAIL: expected deb not found: $deb"
  fail=1
fi

# 3. DEBIAN/control (dpkg-deb -I): package/arch/version/maintainer, no misc:Depends.
control="$(dpkg-deb -I "$deb" 2>/dev/null)"
for want in 'Package: supermox-manager' 'Architecture: all' "Version: ${version}" 'Maintainer: SuperMox'; do
  if ! printf '%s\n' "$control" | grep -qF -- "$want"; then
    echo "FAIL: control missing '$want'"
    fail=1
  fi
done
# literal single quotes: we want the literal "${misc:Depends}" token, not a shell expansion.
# shellcheck disable=SC2016
if printf '%s\n' "$control" | grep -qF -- '${misc:Depends}'; then
  echo "FAIL: control still contains the literal \${misc:Depends}"
  fail=1
fi

# 4. File layout (dpkg-deb -c): modes and required rows.
list="$(dpkg-deb -c "$deb" 2>/dev/null)"
mode_of() { printf '%s\n' "$list" | awk -v p="$1" '$NF==p {print $1; exit}'; }
present() { printf '%s\n' "$list" | grep -qF -- "$1"; }

# bin/supermox-manager -> ./usr/bin/supermox-manager, mode 0755.
if [ "$(mode_of './usr/bin/supermox-manager')" != '-rwxr-xr-x' ]; then
  echo "FAIL: ./usr/bin/supermox-manager missing or not mode 0755"
  fail=1
fi
# Two other shipped-scripts destinations, mode 0644.
for f in './usr/lib/python3/dist-packages/supermox_manager/logic.py' \
         './usr/share/doc/supermox-manager/COPYING'; do
  if [ "$(mode_of "$f")" != '-rw-r--r--' ]; then
    echo "FAIL: $f missing or not mode 0644"
    fail=1
  fi
done
# Desktop and copyright rows present.
for f in './usr/share/applications/supermox-manager.desktop' \
         './usr/share/doc/supermox-manager/copyright'; do
  if ! present "$f"; then
    echo "FAIL: required row missing: $f"
    fail=1
  fi
done
# 8 rendered icon sizes (rsvg-convert), plus the scalable svg they come from.
for size in 16 24 32 48 64 128 256 512; do
  if ! present "./usr/share/icons/hicolor/${size}x${size}/apps/supermox-manager.png"; then
    echo "FAIL: missing rendered icon: hicolor/${size}x${size}/apps/supermox-manager.png"
    fail=1
  fi
done
if ! present './usr/share/icons/hicolor/scalable/apps/supermox-manager.svg'; then
  echo "FAIL: missing scalable svg source"
  fail=1
fi

rm -f "$deb"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: build-manager.sh guards its tools and builds the arch-neutral supermox-manager deb correctly"
