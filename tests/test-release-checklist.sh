#!/usr/bin/env bash
# Guard docs/RELEASE-CHECKLIST.md (SuperMox#2's release program): the doc must
# exist, carry the six required sections (build, boot test, install test,
# update test, licence, notes), list every open issue (#2-#11, #13) and the
# three RELEASE BLOCKERs (#5, #8, #10) with a state, name the three proof
# tools, and stay sysvinit. Fails when the doc is missing, a section is gone,
# an issue drops out, or a blocker loses its state.
set -euo pipefail
cd "$(dirname "$0")/.."

doc=docs/RELEASE-CHECKLIST.md
bad=0
fail() { echo "FAIL: $1"; bad=1; }

if [ ! -s "$doc" ]; then
  fail "$doc is missing or empty"
  echo "FAIL: cannot check sections without the doc"
  exit 1
fi

for section in "## Build" "## Boot test" "## Install test" "## Update test" "## Licence" "## Notes"; do
  grep -q "^$section" "$doc" || fail "$doc has no '$section' section"
done

# Every open issue as of 2027-01-02 must appear; the number is matched as a
# whole token so #1 does not match #10/#11/#13.
for n in 2 3 4 5 6 7 8 9 10 11 13; do
  grep -qE "#$n([^0-9]|$)" "$doc" || fail "$doc does not list open issue #$n"
done

# The three RELEASE BLOCKERs (#5 licence, #8 PC ISO, #10 updates) each need a
# line carrying their number and a DONE/OPEN state.
grep -qi 'RELEASE BLOCKER' "$doc" || fail "$doc does not name the RELEASE BLOCKERs"
for n in 5 8 10; do
  grep -E "#$n([^0-9]|$)" "$doc" | grep -qE 'DONE|OPEN' \
    || fail "blocker #$n has no line with a DONE/OPEN state"
done

# The three proof tools must be named, so the checklist points at real commands.
for tool in "scripts/release-check.sh" "scripts/vm-update-check.sh" "scripts/iso-boot-test.sh"; do
  grep -qF "$tool" "$doc" || fail "$doc does not name $tool"
done

grep -qi sysvinit "$doc" || fail "$doc does not state the sysvinit-only rule"
grep -q 'RELEASE-CHECKLIST' docs/README.md || fail "docs/README.md does not index RELEASE-CHECKLIST.md"

[ "$bad" -eq 0 ] && echo "OK: the release checklist exists with all six sections, every open issue and blocker listed with a state, and the proof tools named"
exit "$bad"