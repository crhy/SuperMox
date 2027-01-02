#!/usr/bin/env bash
# Guard the licence identity of crhy/SuperMox#5: LICENSE must carry the full
# AGPL-3.0 text, NOTICE must list every upstream project with its licence and
# what SuperMox changed, and README, packaging and the layout allow-list must
# state the same. Fails when LICENSE or NOTICE is missing.
set -euo pipefail
cd "$(dirname "$0")/.."

bad=0
fail() { echo "FAIL: $1"; bad=1; }

if [ ! -f LICENSE ]; then
  fail "LICENSE is missing (issue #5: AGPLv3-derived code ships without the text)"
else
  if [ -f /usr/share/common-licenses/AGPL-3.0 ]; then
    cmp -s LICENSE /usr/share/common-licenses/AGPL-3.0 \
      || fail "LICENSE is not the canonical AGPL-3.0 text"
  fi
  head -1 LICENSE | grep -q "GNU AFFERO GENERAL PUBLIC LICENSE" \
    || fail "LICENSE does not start with the AGPL heading"
  grep -q "Version 3, 19 November 2007" LICENSE \
    || fail "LICENSE does not name version 3"
  [ "$(wc -l < LICENSE)" -ge 600 ] || fail "LICENSE looks truncated"
fi

if [ ! -f NOTICE ]; then
  fail "NOTICE is missing (upstream projects, licences and changes are not listed)"
else
  for want in "PXVIRT" "AGPL-3.0-or-later" "librust-proxmox-systemd-dev" "rrdtool" \
              "LGPL-2.1-or-later" "ISC DHCP" "ISC licence" "Syncthing" "MPL-2.0" \
              "LineageOS" "Apache-2.0" "Devuan Ceres" "Spaced Linux"; do
    grep -q "$want" NOTICE || fail "NOTICE does not mention $want"
  done
fi

grep -q '^## License' README.md || fail "README has no ## License section"
grep -q 'AGPL-3.0-or-later' README.md || fail "README does not name the SPDX licence"
grep -q 'LICENSE](LICENSE)' README.md || fail "README does not link LICENSE"
grep -q 'NOTICE](NOTICE)' README.md || fail "README does not link NOTICE"

while IFS= read -r f; do
  grep -q '^License: AGPL-3.0-or-later' "$f" \
    || fail "$f does not say License: AGPL-3.0-or-later"
done < <(find packaging -name copyright -path '*/debian/*')

grep -q ' LICENSE ' tests/test-repo-layout.sh \
  || fail "test-repo-layout.sh does not allow LICENSE at the top level"
grep -q ' NOTICE ' tests/test-repo-layout.sh \
  || fail "test-repo-layout.sh does not allow NOTICE at the top level"

[ "$bad" -eq 0 ] && echo "OK: LICENSE is the full AGPL-3.0 text, NOTICE lists every upstream project, and README/packaging/layout state the same licence"
exit "$bad"