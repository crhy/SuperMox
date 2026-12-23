#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

# Guard scripts/inventory-systemd.sh, the systemd-inventory scanner that writes
# docs/systemd-inventory.md - the audit table backing the "SuperMox is
# sysvinit-only" release claim. It had zero test refs until now. Fully offline:
# the component list comes from `fetch-upstream.sh --list` (repo config), the
# upstream/pxvirt/packages/<c>/<c> trees are in the checkout, and nothing here
# needs network, sudo or a VM. This test pins:
#   * determinism: two consecutive runs produce byte-identical markdown, and
#     the "Totals: units=N, code references=N, control lines=N" header equals
#     the real row counts of the three tables;
#   * unit-file discovery: a planted .service appears with Type=/ExecStart=
#     (first match wins) and Requires/After= joined on one line;
#   * cell(): ExecStart truncated to 80 chars with every literal | rendered \|,
#     a long code match truncated to 100;
#   * Code-reference exclusions: matches inside */debian/changelog and inside
#     .service/.socket/.timer/.target files are ABSENT from that table;
#   * package dependencies: a planted debian/control line shows up whitespace-
#     trimmed;
#   * state restore: after removing the fixtures a re-run reproduces the doc
#     byte-for-byte, the trap removes build/inventory-*.tsv, and git sees no
#     repo changes.
# Note: the COMMITTED docs/systemd-inventory.md was generated from an older
# upstream checkout than the current pins (fresh runs here say units=29,
# code references=117; the committed copy says 30/96 - see notes-f491), so the
# "byte-identical after fixture removal" baseline is this test's own first
# fresh run, and the committed doc is restored via git checkout at exit so the
# checkout ends exactly as it started.

fail=0

tmp="$(mktemp -d)"

doc="docs/systemd-inventory.md"
c="pve-container"
base="upstream/pxvirt/packages/$c/$c"
fx="$base/f491-fixtures-tmp"
ctrl="$base/debian/control"

cleanup() {
  rm -rf "$fx"
  [ -f "$tmp/control.orig" ] && cp "$tmp/control.orig" "$ctrl"
  git checkout -- "$doc" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

if [ ! -d "$base" ] || [ ! -f "$ctrl" ]; then
  echo "FAIL: $base (with debian/control) missing - run scripts/fetch-upstream.sh first"
  exit 1
fi
cp "$ctrl" "$tmp/control.orig"

sec_units() { awk '/^## Code references/{exit} f{print} /^## Units/{f=1}' "$1"; }
sec_code()  { awk '/^## Package dependencies/{exit} f{print} /^## Code references/{f=1}' "$1"; }
sec_ctrl()  { awk 'f{print} /^## Package dependencies/{f=1}' "$1"; }
rows()      { grep -cE '^\| [a-z]' || true; }

# 1. Determinism + Totals-vs-table integrity (no fixtures).
bash scripts/inventory-systemd.sh >"$tmp/run.out" || { echo "FAIL: run 1 exited non-zero"; exit 1; }
cp "$doc" "$tmp/base1.md"
bash scripts/inventory-systemd.sh >"$tmp/run.out" || { echo "FAIL: run 2 exited non-zero"; exit 1; }
cp "$doc" "$tmp/base2.md"
if ! cmp -s "$tmp/base1.md" "$tmp/base2.md"; then
  echo "FAIL: two consecutive no-fixture runs produced different docs"
  diff "$tmp/base1.md" "$tmp/base2.md" | head -20
  fail=1
fi
baseline="$tmp/base1.md"

read -r t_units t_code t_ctrl <<<"$(sed -n 's/^Totals: units=\([0-9]*\), code references=\([0-9]*\), control lines=\([0-9]*\)$/\1 \2 \3/p' "$baseline")"
a_units="$(sec_units "$baseline" | rows)"
a_code="$(sec_code "$baseline" | rows)"
a_ctrl="$(sec_ctrl "$baseline" | rows)"
if [ "${t_units:-x}" != "$a_units" ] || [ "${t_code:-x}" != "$a_code" ] || [ "${t_ctrl:-x}" != "$a_ctrl" ]; then
  echo "FAIL: Totals line (units=$t_units, code=$t_code, ctrl=$t_ctrl) != table rows ($a_units, $a_code, $a_ctrl)"
  fail=1
fi
if ! grep -qF "Wrote $doc (units=$a_units, code references=$a_code, control lines=$a_ctrl)" "$tmp/run.out"; then
  echo "FAIL: script's own Wrote line disagrees with the table row counts"
  fail=1
fi
if [ -e build/inventory-units.tsv ] || [ -e build/inventory-code.tsv ] || [ -e build/inventory-ctrl.tsv ]; then
  echo "FAIL: trap left build/inventory-*.tsv behind"
  fail=1
fi

# 2. Plant fixtures in the pve-container tree: a .service with a >80-char
#    ExecStart containing a literal |, Requires=/After= lines, a line matching
#    PAT inside the unit file (must NOT become a Code reference), a long code
#    match (>100 chars), and a changelog match (must NOT become a Code
#    reference). Also append a whitespace-padded systemd line to debian/control.
mkdir -p "$fx/debian"
exec_val='/bin/sh -c "echo f491 | a guard-fixture command line that runs well past eighty characters 123456789"'
cat >"$fx/guard-test.service" <<EOF
[Unit]
Description=f491 guard fixture
After=pve-phase1.service
Requires=pve-phase2.service
# systemctl inside a unit file must be excluded from Code references
[Service]
Type=oneshot
ExecStart=$exec_val
EOF
cat >"$fx/debian/changelog" <<'EOF'
f491 (1.0) unstable; urgency=low
  * switched everything over to systemctl in the changelog (must be excluded)
EOF
pad="$(printf 'x%.0s' $(seq 1 120))"
code_line="    # f491 guard code reference systemctl $pad"
printf '%s\n' "$code_line" >"$fx/guard-code.pl"
printf '  systemd,  \n' >>"$ctrl"

bash scripts/inventory-systemd.sh >"$tmp/run.out" || { echo "FAIL: fixture run exited non-zero"; fail=1; }

# Unit row: first Type=/ExecStart= wins; Requires+After joined on one line;
# ExecStart cell is exactly the first 80 chars with | escaped to \|.
want_exec="${exec_val:0:80}"
want_exec="${want_exec//|/\\|}"
if ! sec_units "$doc" | grep -qF -- "| $c | f491-fixtures-tmp/guard-test.service | oneshot | $want_exec | pve-phase1.service pve-phase2.service |"; then
  echo "FAIL: planted .service row missing or wrong (Type/ExecStart/Requires-After join/80-char+pipe cell)"
  fail=1
fi
if sec_units "$doc" | grep -qF -- "$exec_val"; then
  echo "FAIL: ExecStart was not truncated at 80 chars"
  fail=1
fi

# Code row: trimmed match truncated at 100 chars.
want_code="${code_line#"${code_line%%[![:space:]]*}"}"
want_code="${want_code:0:100}"
if ! sec_code "$doc" | grep -qF -- "| $c | f491-fixtures-tmp/guard-code.pl | 1 | $want_code |"; then
  echo "FAIL: planted code-match row missing (trim/100-char truncation)"
  fail=1
fi
if sec_code "$doc" | grep -qF -- "$code_line"; then
  echo "FAIL: code match was not truncated at 100 chars"
  fail=1
fi

# Exclusions: changelog and unit-file matches absent from Code references.
if sec_code "$doc" | grep -qF -- "f491-fixtures-tmp/debian/changelog"; then
  echo "FAIL: */debian/changelog match leaked into Code references"
  fail=1
fi
if sec_code "$doc" | grep -qF -- "guard-test.service"; then
  echo "FAIL: .service-internal match leaked into Code references"
  fail=1
fi

# Package dependency: planted control line appears trimmed.
if ! sec_ctrl "$doc" | grep -qF -- "| $c | systemd, |"; then
  echo "FAIL: planted debian/control line missing or not whitespace-trimmed"
  fail=1
fi

# 3. Remove fixtures, re-run: doc byte-identical to the fresh baseline, TSVs
#    cleaned by the trap, and the checkout unchanged for tracked files.
rm -rf "$fx"
cp "$tmp/control.orig" "$ctrl"
bash scripts/inventory-systemd.sh >"$tmp/run.out" || { echo "FAIL: restore run exited non-zero"; fail=1; }
if ! cmp -s "$baseline" "$doc"; then
  echo "FAIL: after fixture removal the doc is not byte-identical to the pre-fixture run"
  diff "$baseline" "$doc" | head -20
  fail=1
fi
if [ -e build/inventory-units.tsv ] || [ -e build/inventory-code.tsv ] || [ -e build/inventory-ctrl.tsv ]; then
  echo "FAIL: build/inventory-*.tsv not removed by the trap"
  fail=1
fi
git checkout -- "$doc"
# -uno: this test's own file is untracked before commit; assert no TRACKED file changed.
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "FAIL: the test left a tracked file changed:"
  git status --porcelain | head
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: inventory-systemd.sh guards are green: deterministic docs, Totals match tables, unit discovery with Type/ExecStart/Requires join, 80/100-char cell truncation with pipe escaping, changelog + unit-file exclusions, trimmed control lines, TSV cleanup and full state restore"
