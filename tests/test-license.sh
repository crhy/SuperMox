#!/usr/bin/env bash
# Guard for crhy/SuperMox#5: the licence identity the repo ships. rhY settled it
# on 2026-12-24: files written for SuperMox alone are the rhY License 1.0
# (LicenseRef-rhY-1.0 OR GPL-3.0-or-later), files derived from PXVIRT/Proxmox VE
# keep AGPL-3.0-or-later and their notices. Pins that split everywhere it is
# stated, so a later edit cannot quietly put the repo back on one licence.
#
# Pins: LICENSE is the exact rhY License 1.0 text (sha256, first and last line);
# the AGPL text lives in LICENSES/agpl-3.0.txt; README and AGENTS name the same
# split; our own packages' debian/copyright say LicenseRef-rhY-1.0 while the
# derived ones (supermox-ve, supermox-dhcp-client, librust crate, supermox-ui
# themes) say AGPL; the manager's shipped COPYING equals LICENSE; the About
# dialog shows the rhY text; website/package.json carries the identifier;
# tests/test-repo-layout.sh allows LICENSES/. One tamper on a scratch copy of
# LICENSE proves the hash pin is load-bearing. Nothing is edited.
set -euo pipefail

cd "$(dirname "$0")/.."

RH_Y_SHA=1b723f321230615994e5859330989684156f89cf816b2f1b5526b99613abaa51
ID='LicenseRef-rhY-1.0 OR GPL-3.0-or-later'
root="build/test-license"
rm -rf "$root"
mkdir -p "$root"
trap 'rm -rf "$root"' EXIT

fail=0

sha() { sha256sum "$1" | cut -d' ' -f1; }

# 1. LICENSE is the exact rhY License 1.0 text, first line and last line included.
if [ ! -f LICENSE ]; then
  echo "FAIL: LICENSE does not exist"
  exit 1
fi
got="$(sha LICENSE)"
if [ "$got" != "$RH_Y_SHA" ]; then
  echo "FAIL: LICENSE sha256 $got, expected $RH_Y_SHA (rhY License 1.0)"
  fail=1
fi
if [ "$(head -1 LICENSE)" != "rhY License 1.0" ]; then
  echo "FAIL: LICENSE does not start with 'rhY License 1.0'"
  fail=1
fi
if [ "$(tail -1 LICENSE)" != "   if you use lawyers you're gay" ]; then
  echo "FAIL: LICENSE does not end with the last line of the rhY text"
  fail=1
fi

# 2. The AGPL text stays in the repo for the derived files.
if [ ! -f LICENSES/agpl-3.0.txt ]; then
  echo "FAIL: LICENSES/agpl-3.0.txt does not exist"
  fail=1
else
  for pat in 'GNU AFFERO GENERAL PUBLIC LICENSE' 'Version 3, 19 November 2007'; do
    if ! grep -qF "$pat" LICENSES/agpl-3.0.txt; then
      echo "FAIL: LICENSES/agpl-3.0.txt is missing '$pat'"
      fail=1
    fi
  done
fi

# 3. README names the same split and points at both texts.
if ! grep -qx '## License' README.md; then
  echo "FAIL: README.md has no '## License' section"
  fail=1
fi
section="$(awk '/^## License$/ { f=1; next } f && /^## / { exit } f' README.md)"
for pat in 'rhY License 1.0' "$ID" 'LICENSE)' 'LICENSES/agpl-3.0.txt' 'AGPL-3.0-or-later'; do
  if ! printf '%s\n' "$section" | grep -qF "$pat"; then
    echo "FAIL: README License section is missing '$pat'"
    fail=1
  fi
done

# 4. AGENTS.md states the same rule for agents.
agents="$(awk '/^## Licensing$/ { f=1; next } f && /^## / { exit } f' AGENTS.md)"
for pat in 'rhY License 1.0' 'AGPLv3' 'LICENSES/agpl-3.0.txt'; do
  if ! printf '%s\n' "$agents" | grep -qF "$pat"; then
    echo "FAIL: AGENTS.md Licensing section is missing '$pat'"
    fail=1
  fi
done

# 5. Our own packages say the rhY identifier; the derived ones keep AGPL.
for pkg in supermox-manager supermox-tmpfiles supermox-android; do
  if ! grep -q "^License: $ID\$" "packaging/$pkg/debian/copyright"; then
    echo "FAIL: packaging/$pkg/debian/copyright does not say '$ID'"
    fail=1
  fi
  if ! grep -qx "License: $ID" "packaging/$pkg/debian/control"; then
    echo "FAIL: packaging/$pkg/debian/control has no License: $ID"
    fail=1
  fi
done
if ! grep -q "^License: $ID\$" packaging/supermox-ui/debian/copyright; then
  echo "FAIL: packaging/supermox-ui/debian/copyright (debian/*) does not say '$ID'"
  fail=1
fi
if ! grep -qx "License: $ID" packaging/supermox-ui/debian/control; then
  echo "FAIL: packaging/supermox-ui/debian/control has no License: $ID"
  fail=1
fi
if ! grep -q '^Files: themes/\*$' packaging/supermox-ui/debian/copyright; then
  echo "FAIL: supermox-ui copyright no longer splits the derived theme CSS"
  fail=1
fi
for pkg in supermox-ve supermox-dhcp-client librust-proxmox-systemd-dev; do
  if ! grep -q '^License: AGPL' "packaging/$pkg/debian/copyright"; then
    echo "FAIL: packaging/$pkg/debian/copyright no longer says AGPL"
    fail=1
  fi
done

# 6. The manager ships the same text as its COPYING.
if [ ! -f src/supermox_manager/COPYING ]; then
  echo "FAIL: src/supermox_manager/COPYING does not exist"
  fail=1
elif [ "$(sha src/supermox_manager/COPYING)" != "$RH_Y_SHA" ]; then
  echo "FAIL: src/supermox_manager/COPYING is not the rhY License 1.0 text"
  fail=1
fi

# 7. The About dialog shows the rhY text, not a fixed AGPL type.
if ! grep -q 'license_type=Gtk.License.CUSTOM' src/supermox_manager/app.py; then
  echo "FAIL: the About dialog does not use Gtk.License.CUSTOM"
  fail=1
fi
if ! grep -q '^RH_Y_LICENSE = """rhY License 1.0$' src/supermox_manager/app.py; then
  echo "FAIL: app.py has no RH_Y_LICENSE constant holding the rhY text"
  fail=1
fi
if ! grep -q 'license=RH_Y_LICENSE' src/supermox_manager/app.py; then
  echo "FAIL: the About dialog does not pass license=RH_Y_LICENSE"
  fail=1
fi
# The manager's own modules name the licence they ship under, not the upstream one.
if grep -rn 'independent AGPL-3.0 client' src/supermox_manager/; then
  echo "FAIL: a manager module still calls itself an AGPL-3.0 client"
  fail=1
fi

# 8. The website metadata carries the identifier.
if ! grep -q "\"license\": \"$ID\"" website/package.json; then
  echo "FAIL: website/package.json has no \"$ID\" license field"
  fail=1
fi

# 9. The layout test knows the new top-level directory.
if ! grep -q ' LICENSES ' tests/test-repo-layout.sh; then
  echo "FAIL: tests/test-repo-layout.sh does not allow LICENSES/"
  fail=1
fi

# 10. Tamper: one changed line in a scratch copy breaks the hash pin, so the
#     pin above is not vacuous. The shipped LICENSE is never touched.
cp LICENSE "$root/tampered"
printf '9. Spirit. Talk to us before you talk to a lawyer.\n' >> "$root/tampered"
if [ "$(sha "$root/tampered")" = "$RH_Y_SHA" ]; then
  echo "FAIL: tampered LICENSE still matches the pinned hash (pin is vacuous)"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: LICENSE is the rhY License 1.0 text, LICENSES/agpl-3.0.txt keeps the AGPL text, and README/AGENTS/packaging/COPYING/About/website all state the same split"