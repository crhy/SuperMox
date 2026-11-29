#!/usr/bin/env bash
# f318: guard scripts/inventory-systemd.sh and pin the committed systemd
# inventory (docs/systemd-inventory.md).
#
# The auditor is the evidence behind "ZERO systemd is a hard requirement": it lists
# every unit file, every systemd-typed code reference and every debian/control
# systemd dependency in the upstream Proxmox tree. Nothing guarded it and nothing
# regenerated its committed output, so the committed doc drifted (measured here:
# totals units=30, code references=96, control lines=4 -> units=29, code
# references=122, control lines=4). This test is that guard:
#
#   (a) scratch contract: the script's counting, column cells, LC_ALL=C table
#       order, cell() truncation (80/100/200) and '|' escaping are pinned against
#       controlled fixtures, with debian/changelog and unit files themselves
#       excluded from the code references;
#   (b) an empty component list from fetch-upstream.sh --list -> ERROR + exit 1;
#   (c) drift pin: the real script, run into a scratch tree, must reproduce the
#       committed docs/systemd-inventory.md byte for byte.
#
# Offline: no network, no sudo, no VM, no audio. Every scratch tree lives under
# build/test-inventory-systemd/ and is trap-cleaned. The committed doc is never
# written or deleted by this test: the drift case runs the script through
# symlinks inside a scratch tree, so its docs/ and build/ are scratch too. A
# checkout without upstream/ fails the drift case loudly; it never skips it.
set -euo pipefail

cd "$(dirname "$0")/.."

script="scripts/inventory-systemd.sh"
doc="docs/systemd-inventory.md"
root="build/test-inventory-systemd"
fail=0
out=""
rc=0

for f in "$script" "$doc"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: $f does not exist"
    exit 1
  fi
done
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
trap 'rm -rf "$root"' EXIT

run() {
  rc=0
  out="$(bash "$@" 2>&1)" || rc=$?
}

assert_rc() {
  local want="$1"
  if [ "$rc" -ne "$want" ]; then
    echo "FAIL: exit code $rc, expected $want"
    printf '%s\n' "$out"
    fail=1
  fi
}

assert_has() {
  local needle="$1"
  if ! printf '%s\n' "$out" | grep -qF -- "$needle"; then
    echo "FAIL: output missing: $needle"
    printf '%s\n' "$out"
    fail=1
  fi
}

assert_doc_has() {
  local f="$1" needle="$2"
  if ! grep -qF -- "$needle" "$f"; then
    echo "FAIL: $f missing: $needle"
    fail=1
  fi
}

assert_doc_lacks() {
  local f="$1" needle="$2"
  if grep -qF -- "$needle" "$f"; then
    echo "FAIL: $f contains: $needle"
    fail=1
  fi
}

# The script cd's to its own dir's parent, so a copy anywhere runs against the
# tree next to that copy.
section() {
  local name="$1" f="$2"
  sed -n "/^## ${name}/,/^## [^#]/p" "$f" | grep -E '^\| [a-z]' || true
}

# ---------------------------------------------------------------------------
# (a) scratch contract: two controlled components, controlled fixtures.
# ---------------------------------------------------------------------------
croot="$root/contract"
mkdir -p "$croot/scripts"
cp "$script" "$croot/scripts/inventory-systemd.sh"

cat > "$croot/scripts/fetch-upstream.sh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "--list" ]; then
  printf 'alpha-pkg\nzeta-pkg\n'
  exit 0
fi
printf 'ERROR: stub fetch-upstream.sh called with: %s\n' "${*:-}" >&2
exit 9
STUB

alpha="$croot/upstream/pxvirt/packages/alpha-pkg/alpha-pkg"
zeta="$croot/upstream/pxvirt/packages/zeta-pkg/zeta-pkg"
mkdir -p "$alpha/src" "$alpha/debian" "$zeta/src" "$zeta/debian"

# Fixture strings at the script's cell() limits: 80 (Type/ExecStart),
# 100 (code Match) and 200 (Requires/After and control Field line).
exec100="/usr/bin/$(printf 'x%.0s' {1..91})"
code105="libsystemd$(printf 'y%.0s' {1..95})"
req210="$(printf 'z%.0s' {1..210})"

# a .service with Type=, ExecStart= and BOTH Requires= and After=
cat > "$alpha/src/alpha.service" <<'EOF'
[Unit]
Description=alpha service
Requires=zz-after.target
After=aa-before.target

[Service]
Type=notify
ExecStart=/usr/bin/alpha-daemon --verbose

[Install]
WantedBy=multi-user.target
EOF

# .socket, .timer and .target are scanned as units too. src/Bb.socket and
# src/aa.service pin the LC_ALL=C order: 'B' (0x42) sorts before 'a' (0x61),
# which a locale collation would reverse.
: > "$alpha/src/Bb.socket"
: > "$alpha/src/alpha.timer"
printf '[Unit]\nDescription=big target\nRequires=%s\n' "$req210" > "$alpha/src/big.target"

# ExecStart longer than the 80-char cell limit
printf 'Type=simple\nExecStart=%s\n' "$exec100" > "$alpha/src/aa.service"

# A unit file whose own name matches PAT: listed as a unit, never as a code
# reference (the unit files themselves are excluded from the code scan).
cat > "$alpha/src/systemd-run.service" <<'EOF'
[Unit]
Description=a unit whose name matches the code-reference pattern

[Service]
Type=oneshot
ExecStart=/usr/bin/systemctl is-active alpha.target
EOF

# Code file hitting PAT: a short match, a match containing a '|', a match
# longer than the 100-char cell limit, and a match with leading whitespace.
printf 'systemctl restart alpha\nmy $x = systemctl|journalctl;\n%s\n    sd_notify(0, "READY=1");\n' \
  "$code105" > "$alpha/src/run.pl"

# debian/changelog MUST be excluded from the code references
cat > "$alpha/debian/changelog" <<'EOF'
alpha-pkg (1.0) unstable; urgency=medium

  * fixed a helper that called systemctl
EOF

# debian/control: the systemd dependency line becomes a control row
cat > "$alpha/debian/control" <<'EOF'
Source: alpha-pkg
Section: admin

Package: alpha-pkg
Architecture: all
Depends: ${shlibs:Depends}, libsystemd-dev
EOF

# second component: one unit, one code reference, one control line with a '|'
cat > "$zeta/src/zeta.service" <<'EOF'
[Unit]
Description=zeta service
Requires=zz.target

[Service]
Type=simple
ExecStart=/usr/bin/zeta
EOF
printf '# uses PVE::Systemd to enumerate unit files\n' > "$zeta/src/zeta.pl"
cat > "$zeta/debian/control" <<'EOF'
Source: zeta-pkg

Package: zeta-pkg
Depends: systemd | libsystemd-dev
EOF

contract_doc="$croot/docs/systemd-inventory.md"
run "$croot/scripts/inventory-systemd.sh"
assert_rc 0
assert_has "Wrote docs/systemd-inventory.md (units=7, code references=7, control lines=2)"

if [ ! -f "$contract_doc" ]; then
  echo "FAIL: the scratch run wrote no doc"
  fail=1
fi

# The debian/control lines hit the code PAT as well (libsystemd), so they are
# counted twice: once as a code reference, once as a package dependency.
cat > "$root/expected-contract.md" <<EOF
# systemd inventory

Totals: units=7, code references=7, control lines=2

## Units

| Component | Unit file | Type= | ExecStart= | Requires/After= |
| --- | --- | --- | --- | --- |
| alpha-pkg | src/Bb.socket |  |  |  |
| alpha-pkg | src/aa.service | simple | ${exec100:0:80} |  |
| alpha-pkg | src/alpha.service | notify | /usr/bin/alpha-daemon --verbose | zz-after.target aa-before.target |
| alpha-pkg | src/alpha.timer |  |  |  |
| alpha-pkg | src/big.target |  |  | ${req210:0:200} |
| alpha-pkg | src/systemd-run.service | oneshot | /usr/bin/systemctl is-active alpha.target |  |
| zeta-pkg | src/zeta.service | simple | /usr/bin/zeta | zz.target |

## Code references

| Component | File | Line | Match |
| --- | --- | --- | --- |
| alpha-pkg | debian/control | 6 | Depends: \${shlibs:Depends}, libsystemd-dev |
| alpha-pkg | src/run.pl | 1 | systemctl restart alpha |
| alpha-pkg | src/run.pl | 2 | my \$x = systemctl\|journalctl; |
| alpha-pkg | src/run.pl | 3 | ${code105:0:100} |
| alpha-pkg | src/run.pl | 4 | sd_notify(0, "READY=1"); |
| zeta-pkg | debian/control | 4 | Depends: systemd \| libsystemd-dev |
| zeta-pkg | src/zeta.pl | 1 | # uses PVE::Systemd to enumerate unit files |

## Package dependencies

| Component | Field line |
| --- | --- |
| alpha-pkg | Depends: \${shlibs:Depends}, libsystemd-dev |
| zeta-pkg | Depends: systemd \| libsystemd-dev |
EOF

if ! cmp -s "$root/expected-contract.md" "$contract_doc"; then
  echo "FAIL: the scratch contract output drifted from the pinned markdown"
  diff -u "$root/expected-contract.md" "$contract_doc" || true
  fail=1
fi

# Targeted pins, so a tamper names the assertion it breaks.
assert_doc_has "$contract_doc" "Totals: units=7, code references=7, control lines=2"
# Requires=/After= joined in file order, exactly
assert_doc_has "$contract_doc" "| zz-after.target aa-before.target |"
# cell() truncation at the 80/100/200-char limits, and no longer raw strings
assert_doc_has "$contract_doc" "| ${exec100:0:80} |"
assert_doc_lacks "$contract_doc" "| $exec100 |"
assert_doc_has "$contract_doc" "| ${req210:0:200} |"
assert_doc_lacks "$contract_doc" "| $req210 |"
assert_doc_has "$contract_doc" "| ${code105:0:100} |"
assert_doc_lacks "$contract_doc" "| $code105 |"
# a '|' inside a match comes out escaped as '\|'
assert_doc_has "$contract_doc" 'my $x = systemctl\|journalctl;'
assert_doc_has "$contract_doc" 'Depends: systemd \| libsystemd-dev'
# debian/changelog and the unit files themselves are excluded from code refs,
# while systemd-run.service is still listed as a unit
assert_doc_lacks "$contract_doc" "debian/changelog"
assert_doc_lacks "$contract_doc" "src/run.pl | 5"
units_sec="$(section Units "$contract_doc")"
code_sec="$(section "Code references" "$contract_doc")"
if ! printf '%s\n' "$units_sec" | grep -qF 'src/systemd-run.service'; then
  echo "FAIL: src/systemd-run.service is not listed as a unit"
  fail=1
fi
if printf '%s\n' "$code_sec" | grep -qF 'systemd-run.service'; then
  echo "FAIL: a unit file was counted as a code reference"
  fail=1
fi
# LC_ALL=C row order across the whole Units table
expected_order='src/Bb.socket
src/aa.service
src/alpha.service
src/alpha.timer
src/big.target
src/systemd-run.service
src/zeta.service'
got_order="$(printf '%s\n' "$units_sec" | awk -F'|' '{ gsub(/ /, "", $3); print $3 }')"
if [ "$got_order" != "$expected_order" ]; then
  echo "FAIL: Units rows are not in the pinned LC_ALL=C order"
  printf 'expected:\n%s\nactual:\n%s\n' "$expected_order" "$got_order"
  fail=1
fi

# ---------------------------------------------------------------------------
# (b) an empty component list makes the script ERROR and exit 1
# ---------------------------------------------------------------------------
eroot="$root/empty"
mkdir -p "$eroot/scripts"
cp "$script" "$eroot/scripts/inventory-systemd.sh"
cat > "$eroot/scripts/fetch-upstream.sh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = "--list" ]; then
  exit 0
fi
exit 9
STUB
run "$eroot/scripts/inventory-systemd.sh"
assert_rc 1
assert_has "ERROR: fetch-upstream.sh --list returned no components"
if [ -e "$eroot/docs/systemd-inventory.md" ]; then
  echo "FAIL: the empty component list still wrote a doc"
  fail=1
fi

# ---------------------------------------------------------------------------
# (c) drift pin: the REAL script, run through symlinks into a scratch tree
#     (never the committed doc), must reproduce docs/systemd-inventory.md
# ---------------------------------------------------------------------------
if [ ! -d upstream/pxvirt/packages ]; then
  echo "FAIL: no upstream/pxvirt/packages here: the drift case cannot run"
  echo "FAIL: install the upstream tree (scripts/fetch-upstream.sh), never skip this case"
  fail=1
else
  droot="$root/drift"
  mkdir -p "$droot/scripts"
  ln -s "$PWD/scripts/inventory-systemd.sh" "$droot/scripts/inventory-systemd.sh"
  ln -s "$PWD/scripts/fetch-upstream.sh" "$droot/scripts/fetch-upstream.sh"
  ln -s "$PWD/upstream" "$droot/upstream"
  run "$droot/scripts/inventory-systemd.sh"
  assert_rc 0
  gen="$droot/docs/systemd-inventory.md"
  if [ ! -f "$gen" ]; then
    echo "FAIL: the drift run wrote no scratch doc"
    fail=1
  elif cmp -s "$gen" "$doc"; then
    echo "PASS: committed inventory matches scripts/inventory-systemd.sh"
  else
    echo "FAIL: committed $doc has drifted from what scripts/inventory-systemd.sh writes"
    diff -u "$doc" "$gen" || true
    fail=1
  fi
fi

# ---------------------------------------------------------------------------
# 5. tamper self-tests: each tamper must make the matching assertion fail, so
#    the guard above is not vacuous. Scratch copies only; nothing committed.
# ---------------------------------------------------------------------------
if [ -n "${gen:-}" ] && [ -f "${gen:-}" ]; then
  # D1: one row deleted from a scratch copy of the committed doc
  d1="$root/tamper-row.md"
  awk '!del && /qmeventd/ { del = 1; next } { print }' "$doc" > "$d1"
  if cmp -s "$doc" "$d1"; then
    echo "FAIL: tamper D1 deleted no row"
    fail=1
  elif cmp -s "$gen" "$d1"; then
    echo "FAIL: tamper D1 (one deleted doc row) was not detected"
    fail=1
  else
    echo "OK: tamper D1 - a deleted inventory row fails the drift pin"
  fi

  # D2: a Totals: number changed in a scratch copy of the committed doc
  d2="$root/tamper-totals.md"
  sed -E 's/^(Totals: units=[0-9]+, code references=)[0-9]+/\10/' "$doc" > "$d2"
  if cmp -s "$doc" "$d2"; then
    echo "FAIL: tamper D2 changed no Totals: number"
    fail=1
  elif cmp -s "$gen" "$d2"; then
    echo "FAIL: tamper D2 (a changed Totals: number) was not detected"
    fail=1
  else
    echo "OK: tamper D2 - a wrong Totals: line fails the drift pin"
  fi
else
  echo "FAIL: no generated scratch doc to tamper against"
  fail=1
fi

# S1: the debian/changelog exclusion removed from a scratch copy of the script
s1="$root/tamper-changelog"
cp -r "$croot" "$s1"
python3 - "$s1/scripts/inventory-systemd.sh" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = '*/debian/changelog) continue ;;'
assert old in s, 'changelog exclusion not found in the script'
open(p, 'w').write(s.replace(old, '*) : ;;'))
PY
run "$s1/scripts/inventory-systemd.sh"
assert_rc 0
if ! grep -qF '| alpha-pkg | debian/changelog | 3 | * fixed a helper that called systemctl |' \
  "$s1/docs/systemd-inventory.md"; then
  echo "FAIL: tamper S1 had no effect: the changelog row is missing from the tampered run"
  fail=1
else
  echo "OK: tamper S1 - without the changelog exclusion the pin fails (row present)"
fi

# S2: the cell() escaping dropped from a scratch copy of the script
s2="$root/tamper-escaping"
cp -r "$croot" "$s2"
python3 - "$s2/scripts/inventory-systemd.sh" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
old = "printf '%s' \"${s:0:n}\" | sed 's/|/\\\\|/g'"
assert old in s, 'cell() escaping not found in the script'
open(p, 'w').write(s.replace(old, "printf '%s' \"${s:0:n}\" | cat"))
PY
run "$s2/scripts/inventory-systemd.sh"
assert_rc 0
if grep -qF 'my $x = systemctl\|journalctl;' "$s2/docs/systemd-inventory.md"; then
  echo "FAIL: tamper S2 (cell() escaping dropped) still escaped the pipe"
  fail=1
elif ! grep -qF 'my $x = systemctl|journalctl;' "$s2/docs/systemd-inventory.md"; then
  echo "FAIL: tamper S2 had no effect: the bare pipe never reached the tampered run"
  fail=1
else
  echo "OK: tamper S2 - without the cell() escaping the pipe pin fails (bare | out)"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: scripts/inventory-systemd.sh is guarded and docs/systemd-inventory.md is pinned to it"
