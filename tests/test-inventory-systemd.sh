#!/usr/bin/env bash
set -euo pipefail

# Offline guard for scripts/inventory-systemd.sh (f336): the script regenerates
# docs/systemd-inventory.md, the audit every release blocker about systemd usage
# reads, and ships with NO test (git grep -n inventory-systemd matched only the
# script itself). Its output doc is the one thing a component bump silently
# falsifies, and the committed doc was stale (units 30, code refs 96) until this
# task regenerated it (units 29, code refs 122). This test pins the script's
# whole generation contract against a planted FAKE component tree, and pins the
# committed doc to the real tree byte-for-byte so it can never drift again.
#
# Rule 5/10: sysvinit only. This test NEVER adds or names a new systemd unit,
# service or systemctl call — it only GREPS the audit the script already prints.
# The word "systemd" appears here only as the audit's literal scan target, which
# the script's own PAT already contains. Nothing here is wired into
# scripts/monthly-build.sh (that registry's test-monthly-build.sh cannot run on
# this machine — rule 14), and this gate must NOT invoke it.
#
# What it pins:
#   1. the generation stage against a planted fake tree (build/inventory-test/):
#      a planted .service shows with its Type=/ExecStart=/After= cells and a
#      planted .timer is counted; planted code refs (systemctl, sd_notify,
#      journalctl, dh_installsystemd) appear as file:line rows; a planted
#      debian/changelog mention and a planted systemctl inside a UNIT file are
#      SKIPPED (never appear); and the Totals line counts exactly the planted set.
#   2. the committed-doc contract against the REAL tree: a fresh run of the script
#      reproduces docs/systemd-inventory.md byte-for-byte (cmp), so the committed
#      doc cannot drift from the tree, and the Totals line keeps the documented
#      format "Totals: units=N, code references=M, control lines=K".
#
# Scratch lives under the gitignored build/ and is trap-cleaned; the tamper
# self-tests at the end patch scratch COPIES of the generated doc (never the
# committed one) to break one pin each and prove the matching assertion actually
# fails, so the guards are not vacuous.

cd "$(dirname "$0")/.."

SCRIPT="scripts/inventory-systemd.sh"
DOC="docs/systemd-inventory.md"
fake="build/inventory-test"
realrun="build/inventory-realrun"
f318root="build/inventory-f318"
eroot="build/inventory-empty"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
if [ ! -f "$DOC" ]; then
  echo "FAIL: $DOC is not committed (regenerate it with scripts/inventory-systemd.sh)"
  exit 1
fi

rm -rf "$fake" "$realrun"
mkdir -p "$fake" "$realrun"
cleanup() { rm -rf "$fake" "$realrun" "$f318root" "$eroot"; }
trap cleanup EXIT

fail=0

# ===========================================================================
# 1. Generation stage against a planted FAKE component tree.
# ===========================================================================
# The script does `cd "$(dirname "$0")/.."` and scans
# upstream/pxvirt/packages/<c>/<c>, reading the component list from
# `bash scripts/fetch-upstream.sh --list`. We mirror that layout under build/:
# copy the REAL inventory script into a fake root, stub fetch-upstream.sh --list
# to name the planted component, and plant the fake tree. The real script's scan
# and emit logic runs untouched.
mkdir -p "$fake/scripts"
cp -a "$SCRIPT" "$fake/scripts/inventory-systemd.sh"
cat >"$fake/scripts/fetch-upstream.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--list" ]; then echo fakecomp; fi
STUB

base="$fake/upstream/pxvirt/packages/fakecomp/fakecomp"
mkdir -p "$base/src" "$base/debian"

# --- planted unit files (must appear, with their Type/ExecStart/After cells) ---
# svc-a.service: a unit with Type=, ExecStart= and an After= (Requires/After col).
# Its comment line "# UNITONLYREF systemctl" is a systemctl reference INSIDE a
# unit file: it must be SKIPPED from Code references (the script skips *.service)
# and must not surface in the Units cells (it is not a Type/ExecStart/After line).
cat >"$base/svc-a.service" <<'UNIT'
[Unit]
Description=fake daemon unit
# UNITONLYREF systemctl daemon-reload
After=network.target

[Service]
Type=notify
ExecStart=/usr/bin/fake-a-daemon --run
Restart=on-failure
UNIT
# svc-b.timer: a second planted unit (a timer) with no Type/ExecStart.
cat >"$base/svc-b.timer" <<'UNIT'
[Unit]
Description=fake timer
OnCalendar=daily

[Timer]
Persistent=true
UNIT

# --- planted code references (must appear as file:line rows) ---
cat >"$base/src/daemon.pl" <<'CODE'
systemctl restart fake-a-daemon
sd_notify 1
journalctl -u fake-a-daemon -f
dh_installsystemd --name fakecomp
CODE

# --- planted debian/changelog mention (must be SKIPPED) ---
printf 'CHANGELOGONLYREF systemctl restart fake\n' >"$base/debian/changelog"

# --- planted package dependency lines (control lines; bare "systemd" word so
#     they count as control lines but do NOT match the code PAT) ---
cat >"$base/debian/control" <<'CTRL'
Build-Depends: debhelper-compat (= 13), systemd-compat-helpers
# note: this build also touches systemd packaging helpers
CTRL

# run the generation stage in the fake root
if ! fake_out="$(cd "$fake" && bash scripts/inventory-systemd.sh 2>&1)"; then
  echo "FAIL: $SCRIPT generation against the fake tree exited non-zero"
  printf '%s\n' "$fake_out"
  exit 1
fi
fake_doc="$fake/docs/systemd-inventory.md"
if [ ! -f "$fake_doc" ]; then
  echo "FAIL: the fake run did not write docs/systemd-inventory.md"
  exit 1
fi

# --- assertion helpers (return 0 = pin holds, 1 = pin broken) ---------------

# check_unit_row <doc> <file> <type> <exec> <after>: a planted unit appears with
# its Type=, ExecStart= and Requires/After cells.
check_unit_row() {
  local doc="$1" file="$2" type="$3" exec="$4" after="$5" row rc=0
  row="$(grep -E "^\| fakecomp \| ${file//./\\.} \|" "$doc" || true)"
  if [ -z "$row" ]; then
    echo "   unit row for $file missing"
    return 1
  fi
  for cell in "$type" "$exec" "$after"; do
    if ! printf '%s\n' "$row" | grep -qF -- "$cell"; then
      echo "   unit row for $file missing cell: $cell"
      rc=1
    fi
  done
  return "$rc"
}

# check_unit_counted <doc> <file>: a planted unit file has a row at all.
check_unit_counted() {
  if ! grep -qE "^\| fakecomp \| ${2//./\\.} \|" "$1"; then
    echo "   unit $2 not counted in the Units table"
    return 1
  fi
  return 0
}

# check_code_row <doc> <file> <lineno> <content>: a planted code ref appears as a
# file:line row whose Match cell holds the expected content.
check_code_row() {
  local doc="$1" file="$2" line="$3" content="$4" row
  row="$(grep -E "^\| fakecomp \| ${file//./\\.} \| ${line} \|" "$doc" || true)"
  if [ -z "$row" ]; then
    echo "   code-ref row for $file:$line missing"
    return 1
  fi
  if ! printf '%s\n' "$row" | grep -qF -- "$content"; then
    echo "   code-ref row for $file:$line missing match: $content"
    return 1
  fi
  return 0
}

# check_skipped <doc> <needle>: a planted reference that must be SKIPPED is
# absent from the whole doc.
check_skipped() {
  if grep -qF -- "$2" "$1"; then
    echo "   skipped reference leaked into the doc: $2"
    return 1
  fi
  if printf '%s\n' "$1" | grep -qF -- "| fakecomp | $2"; then
    echo "   skipped file leaked into a table: $2"
    return 1
  fi
  return 0
}

# check_totals <doc> <units> <code> <ctrl>: the Totals line counts exactly.
check_totals() {
  local line
  line="$(grep -E '^Totals: ' "$1" || true)"
  if [ "$line" != "Totals: units=$2, code references=$3, control lines=$4" ]; then
    echo "   Totals line != 'Totals: units=$2, code references=$3, control lines=$4' (got: ${line:-<none>})"
    return 1
  fi
  return 0
}

# check_totals_format <doc>: the Totals line keeps the documented format.
check_totals_format() {
  if ! grep -qE '^Totals: units=[0-9]+, code references=[0-9]+, control lines=[0-9]+$' "$1"; then
    echo "   Totals line does not match 'Totals: units=N, code references=M, control lines=K'"
    return 1
  fi
  return 0
}

# --- 1a. planted units appear with their cells ---
if ! check_unit_row "$fake_doc" "svc-a.service" "notify" "/usr/bin/fake-a-daemon --run" "network.target"; then
  echo "FAIL: planted svc-a.service unit cells not pinned"
  fail=1
fi
if ! check_unit_counted "$fake_doc" "svc-b.timer"; then
  echo "FAIL: planted svc-b.timer not counted"
  fail=1
fi

# --- 1b. planted code refs appear as file:line rows ---
if ! check_code_row "$fake_doc" "src/daemon.pl" 1 "systemctl restart"; then
  echo "FAIL: planted systemctl code ref not pinned"
  fail=1
fi
if ! check_code_row "$fake_doc" "src/daemon.pl" 2 "sd_notify"; then
  echo "FAIL: planted sd_notify code ref not pinned"
  fail=1
fi
if ! check_code_row "$fake_doc" "src/daemon.pl" 3 "journalctl"; then
  echo "FAIL: planted journalctl code ref not pinned"
  fail=1
fi
if ! check_code_row "$fake_doc" "src/daemon.pl" 4 "dh_installsystemd"; then
  echo "FAIL: planted dh_installsystemd code ref not pinned"
  fail=1
fi

# --- 1c. planted changelog + unit-file references are SKIPPED ---
if ! check_skipped "$fake_doc" "CHANGELOGONLYREF"; then
  echo "FAIL: debian/changelog reference was not skipped"
  fail=1
fi
if ! check_skipped "$fake_doc" "UNITONLYREF"; then
  echo "FAIL: unit-file internal reference was not skipped"
  fail=1
fi
if grep -qE '^\| fakecomp \| debian/changelog \|' "$fake_doc"; then
  echo "FAIL: debian/changelog appears as a code-ref file"
  fail=1
fi
if grep -qE '^\| fakecomp \| svc-a\.service \| [0-9]+ \|' "$fake_doc"; then
  echo "FAIL: a unit file appears as a code-ref row (unit files must be skipped)"
  fail=1
fi

# --- 1d. Totals counts exactly the planted set (2 units, 4 code refs, 2 control) ---
if ! check_totals "$fake_doc" 2 4 2; then
  echo "FAIL: fake-tree Totals do not count the planted set"
  fail=1
fi

# ===========================================================================
# 2. Committed-doc contract against the REAL tree.
# ===========================================================================
# Run the real script against the real upstream tree, but emit to a throwaway
# path (a fake root whose upstream/ is a symlink to the real one), then cmp with
# the committed doc — the committed doc must equal a fresh run byte-for-byte.
mkdir -p "$realrun/scripts"
cp -a "$SCRIPT" "$realrun/scripts/inventory-systemd.sh"
cp -a scripts/fetch-upstream.sh "$realrun/scripts/fetch-upstream.sh"
ln -s "$(pwd)/upstream" "$realrun/upstream"
if ! real_out="$(cd "$realrun" && bash scripts/inventory-systemd.sh 2>&1)"; then
  echo "FAIL: $SCRIPT generation against the real tree exited non-zero"
  printf '%s\n' "$real_out"
  exit 1
fi
if [ ! -f "$realrun/docs/systemd-inventory.md" ]; then
  echo "FAIL: the real run did not write docs/systemd-inventory.md"
  exit 1
fi
if ! cmp -s "$realrun/docs/systemd-inventory.md" "$DOC"; then
  echo "FAIL: a fresh run of $SCRIPT does not reproduce $DOC byte-for-byte (the committed doc has drifted from the tree; run scripts/inventory-systemd.sh and commit)"
  diff -u "$DOC" "$realrun/docs/systemd-inventory.md" | head -40 || true
  fail=1
fi
if ! check_totals_format "$DOC"; then
  echo "FAIL: committed $DOC Totals line does not match the documented format"
  fail=1
fi

# ===========================================================================
# 3. Tamper self-tests: each pin must actually catch its own drift.
# ===========================================================================
# Scratch COPIES of the generated fake doc (never the committed one), patched to
# break one pin each, then re-checked with the SAME assertion used above. A pin
# that still PASSES the tampered copy would be vacuous; these prove they are not.

# (a) delete a planted unit row from a copy of the doc -> check_unit_row fails.
ta="$fake/tamper-dropunit.md"
cp -a "$fake_doc" "$ta"
grep -vE '^\| fakecomp \| svc-a\.service \|' "$ta" >"$ta.tmp" && mv "$ta.tmp" "$ta"
if check_unit_row "$ta" "svc-a.service" "notify" "/usr/bin/fake-a-daemon --run" "network.target" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_unit_row missed a deleted unit row"
  fail=1
else
  echo "tamper self-test: check_unit_row flagged the deleted unit row (expected)"
fi

# (b) change one Totals digit in a copy -> check_totals fails.
tb="$fake/tamper-totals.md"
cp -a "$fake_doc" "$tb"
sed -i 's/^Totals: units=2, code references=4, control lines=2$/Totals: units=3, code references=4, control lines=2/' "$tb"
if check_totals "$tb" 2 4 2 >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_totals missed a changed Totals digit"
  fail=1
else
  echo "tamper self-test: check_totals flagged the changed Totals digit (expected)"
fi

# (c) drop a code reference line from a copy -> check_code_row fails.
tc="$fake/tamper-dropcode.md"
cp -a "$fake_doc" "$tc"
grep -vE '^\| fakecomp \| src/daemon\.pl \| 2 \|' "$tc" >"$tc.tmp" && mv "$tc.tmp" "$tc"
if check_code_row "$tc" "src/daemon.pl" 2 "sd_notify" >/dev/null 2>&1; then
  echo "FAIL: tamper self-test inconclusive - check_code_row missed a dropped code-ref row"
  fail=1
else
  echo "tamper self-test: check_code_row flagged the dropped code-ref row (expected)"
fi

# ===========================================================================
# 4. f318 folded pins: cell() truncation (Type/ExecStart 80, code Match 100,
#    Requires/After 200), LC_ALL=C row order, '|' escaping, and the empty
#    component-list ERROR. The f397 guard above does not pin these; they are
#    kept from the f318 branch so neither side's test is dropped.
# ===========================================================================
mkdir -p "$f318root/scripts"
cp -a "$SCRIPT" "$f318root/scripts/inventory-systemd.sh"
cat >"$f318root/scripts/fetch-upstream.sh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--list" ]; then echo fakecomp; fi
STUB
fb="$f318root/upstream/pxvirt/packages/fakecomp/fakecomp"
mkdir -p "$fb/src" "$fb/debian"
exec105="/usr/bin/fake-a-daemon --$(printf 'a%.0s' $(seq 1 90))"
req210="$(printf 'r%.0s' $(seq 1 210))"
code105="systemctl restart $(printf 'x%.0s' $(seq 1 90))"
cat >"$fb/svc-a.service" <<UNIT
[Unit]
Description=a
Requires=$req210

[Service]
Type=notify
ExecStart=$exec105
UNIT
cat >"$fb/svc-b.service" <<UNIT
[Unit]
Description=b
Requires=aa.target

[Service]
Type=simple
ExecStart=/usr/bin/fake-b
UNIT
printf '%s\n' "$code105" >"$fb/src/long.pl"
printf 'my $x = systemctl|journalctl;\n' >"$fb/src/pipe.pl"
if ! f318out="$(cd "$f318root" && bash scripts/inventory-systemd.sh 2>&1)"; then
  echo "FAIL: f318 folded-tree run exited non-zero"
  printf '%s\n' "$f318out"
  exit 1
fi
fdoc="$f318root/docs/systemd-inventory.md"
if [ ! -f "$fdoc" ]; then
  echo "FAIL: the f318 folded run wrote no doc"
  fail=1
else
  # ExecStart cell truncated at 80, the raw 115-char string never appears.
  if ! grep -qF "| ${exec105:0:80} |" "$fdoc"; then
    echo "FAIL: ExecStart cell is not truncated at 80"; fail=1
  fi
  if grep -qF "| $exec105 |" "$fdoc"; then
    echo "FAIL: raw 115-char ExecStart leaked untruncated"; fail=1
  fi
  # Requires/After cell truncated at 200.
  if ! grep -qF "| ${req210:0:200} |" "$fdoc"; then
    echo "FAIL: Requires/After cell is not truncated at 200"; fail=1
  fi
  if grep -qF "| $req210 |" "$fdoc"; then
    echo "FAIL: raw 210-char Requires leaked untruncated"; fail=1
  fi
  # code Match cell truncated at 100.
  if ! grep -qF "| ${code105:0:100} |" "$fdoc"; then
    echo "FAIL: code Match cell is not truncated at 100"; fail=1
  fi
  if grep -qF "| $code105 |" "$fdoc"; then
    echo "FAIL: raw 108-char code Match leaked untruncated"; fail=1
  fi
  # a '|' inside a match is escaped as '\|'.
  if ! grep -qF 'systemctl\|journalctl' "$fdoc"; then
    echo "FAIL: pipe in a code Match was not escaped"; fail=1
  fi
  # LC_ALL=C order across the Units table: svc-a.service before svc-b.service.
  order="$(grep -E '^\| fakecomp \|' "$fdoc" | awk -F'|' '{ gsub(/ /, "", $3); print $3 }')"
  a_line="$(printf '%s\n' "$order" | grep -n 'svc-a\.service' | cut -d: -f1)"
  b_line="$(printf '%s\n' "$order" | grep -n 'svc-b\.service' | cut -d: -f1)"
  if [ -z "$a_line" ] || [ -z "$b_line" ] || [ "$a_line" -ge "$b_line" ]; then
    echo "FAIL: Units rows are not in LC_ALL=C order (svc-a.service must precede svc-b.service)"
    printf '%s\n' "$order"
    fail=1
  fi
fi

# An empty component list from fetch-upstream.sh --list makes the script ERROR
# and exit 1 (it never writes a doc for an empty set).
mkdir -p "$eroot/scripts"
cp -a "$SCRIPT" "$eroot/scripts/inventory-systemd.sh"
cat >"$eroot/scripts/fetch-upstream.sh" <<'STUB2'
#!/usr/bin/env bash
exit 0
STUB2
erc=0
eout="$(cd "$eroot" && bash scripts/inventory-systemd.sh 2>&1)" || erc=$?
if [ "$erc" -eq 0 ]; then
  echo "FAIL: an empty component list did not exit non-zero"; fail=1
fi
if ! printf '%s\n' "$eout" | grep -qF 'no components'; then
  echo "FAIL: the empty-list ERROR message is missing"; fail=1
fi
if [ -e "$eroot/docs/systemd-inventory.md" ]; then
  echo "FAIL: the empty component list still wrote a doc"; fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: inventory-systemd.sh generates the planted fake tree with pinned unit cells, file:line code refs, skipped changelog/unit refs, and exact Totals; the committed docs/systemd-inventory.md reproduces byte-for-byte from the real tree; unit-row/Totals/code-row guards are proven non-vacuous by tamper self-tests; and the f318 folded pins (80/100/200 cell truncation, LC_ALL=C row order, pipe escaping, empty-list ERROR) hold"
