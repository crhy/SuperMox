#!/usr/bin/env bash
# f452: guard for config/build-subdirs.txt, the shipped config saying WHICH
# upstream component builds WHICH Debian source subdirs in WHICH order
# (consumed by scripts/vm-build-pkg.sh read_subdirs and by the same parser +
# credit logic in scripts/build-deps-report.sh). Pins the md5, the seven
# header lines VERBATIM (format '<component> <subdir> [<subdir> ...]',
# built-in-listed-order semantics, inline-# rule) and the EXACTLY ONE active
# line 'proxmox-perl-rs common/pkg pve-rs'. Drives a copy of the real
# build-deps-report.sh offline in a scratch repo (repo_root from the script's
# own location: stub scripts/fetch-upstream.sh --list = proxmox-perl-rs, stub
# config carrying the SHIPPED content, fixture debian/control files, empty
# SUPERMOX_POLICY_CACHE so no vm-ssh call) and pins the credit contract:
# libpve-rs-perl and libanyevent-perl credited to proxmox-perl-rs, but NOT
# libpmg-rs-perl (pmg-rs/ is not a built subdir). Two tamper self-tests on
# scratch COPIES of the config (target untouched, md5 re-checked after each)
# measure that the pins FAIL when pve-rs is dropped or pmg-rs is added.
# The shipped file and both consumer scripts are never edited.
set -euo pipefail

cd "$(dirname "$0")/.."

target="config/build-subdirs.txt"
md5="38f7af217d30a54da63fe8e94d7b4356"
root="$(pwd)/build/test-build-subdirs-contract"
repo="$root/repo"
produced="$repo/build/t21-build-order/produced.tsv"

rm -rf "$root"
mkdir -p "$repo/scripts" "$repo/config" "$repo/docs"

fail=0
out=""
rc=0

check_md5() {
  if ! md5sum "$target" | grep -q "$md5"; then
    echo "FAIL: $target md5 changed (expected $md5)"
    fail=1
  fi
}

assert_rc() {
  local want="$1"
  if [ "$rc" -ne "$want" ]; then
    echo "FAIL: exit code $rc, expected $want"
    printf '%s\n' "$out"
    fail=1
  fi
}

assert_present() {
  local pat="$1"
  if ! grep -qP -- "$pat" "$produced"; then
    echo "FAIL: produced.tsv missing: $pat"
    fail=1
  fi
}

assert_absent() {
  local pat="$1"
  if grep -qP -- "$pat" "$produced"; then
    echo "FAIL: produced.tsv carries: $pat"
    fail=1
  fi
}

run_report() {
  rc=0
  out="$(SUPERMOX_POLICY_CACHE="$root/empty-policy.out" bash "$repo/scripts/build-deps-report.sh" 2>&1)" || rc=$?
}

# 1: md5-pin the shipped file; re-checked after every tamper
check_md5

# 2: content contract. Eight lines: seven header lines VERBATIM, then the
# format contract, the built-in-listed-order semantics and the inline-# rule.
if [ "$(wc -l < "$target")" -ne 8 ]; then
  echo "FAIL: $target must carry exactly eight lines"
  fail=1
fi
hdr=(
  "# Components that build several Debian source packages from subdirectories."
  "# Format (one line per component):"
  "#   <component> <subdir> [<subdir> ...]"
  "# Subdirs are relative to the component source root and are built in the order"
  "# listed, each with its own mk-build-deps + build, refreshing the local repo"
  "# between them so a later subdir can build-depend on an earlier one."
  "# Full-line and inline \"#\" comments are ignored."
)
n=1
for want in "${hdr[@]}"; do
  got="$(sed -n "${n}p" "$target")"
  if [ "$got" != "$want" ]; then
    echo "FAIL: $target line $n must be verbatim: $want"
    fail=1
  fi
  n=$((n + 1))
done
if [ "$(sed -n '8p' "$target")" != "proxmox-perl-rs common/pkg pve-rs" ]; then
  echo "FAIL: $target line 8 must be verbatim: proxmox-perl-rs common/pkg pve-rs"
  fail=1
fi
# The file's OWN comment stripping must leave EXACTLY ONE active line, and it
# must be VERBATIM (a renamed component, a dropped subdir or swapped order all
# change this string). Same stripping as the consumers.
active=0
activeline=""
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -n "$line" ] || continue
  active=$((active + 1))
  activeline="$line"
done < "$target"
if [ "$active" -ne 1 ]; then
  echo "FAIL: $target must hold exactly one active line, found $active"
  fail=1
fi
if [ "$activeline" != "proxmox-perl-rs common/pkg pve-rs" ]; then
  echo "FAIL: $target active line must be verbatim: proxmox-perl-rs common/pkg pve-rs"
  fail=1
fi

# 3: offline behaviour on the SHIPPED content in a scratch repo. repo_root is
# computed from the copied script's own location, so the copy reads the stub
# config only.
cp scripts/build-deps-report.sh "$repo/scripts/"
cat > "$repo/scripts/fetch-upstream.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [ "${1:-}" = "--list" ]; then
  echo proxmox-perl-rs
fi
EOF
cp "$target" "$repo/config/build-subdirs.txt"
if ! md5sum "$repo/config/build-subdirs.txt" | grep -q "$md5"; then
  echo "FAIL: scratch stub config must carry the shipped content"
  fail=1
fi
pkg="$repo/upstream/pxvirt/packages/proxmox-perl-rs/proxmox-perl-rs"
mkdir -p "$pkg/common/pkg/debian" "$pkg/pmg-rs/debian" "$pkg/pve-rs/debian"
printf 'Package: libanyevent-perl\n' > "$pkg/common/pkg/debian/control"
printf 'Package: libpmg-rs-perl\n' > "$pkg/pmg-rs/debian/control"
printf 'Package: libpve-rs-perl\n' > "$pkg/pve-rs/debian/control"
: > "$root/empty-policy.out"

run_report
assert_rc 0
if ! printf '%s' "$out" | grep -qF -- "Wrote docs/build-deps.md"; then
  echo "FAIL: report did not write docs/build-deps.md in the scratch repo"
  printf '%s\n' "$out"
  fail=1
fi
assert_present '^libpve-rs-perl\tproxmox-perl-rs$'
assert_present '^libanyevent-perl\tproxmox-perl-rs$'
assert_absent '^libpmg-rs-perl\tproxmox-perl-rs$'

# 4a: tamper on a scratch COPY of the config: pve-rs dropped as a built
# subdir -> libpve-rs-perl vanishes from produced.tsv -> the credit pin above
# would FAIL (measured). Target untouched, md5 re-checked.
{ sed -n '1,7p' "$target"; printf 'proxmox-perl-rs common/pkg\n'; } > "$root/subdirs-drop-pve-rs.txt"
cp "$root/subdirs-drop-pve-rs.txt" "$repo/config/build-subdirs.txt"
run_report
assert_rc 0
if grep -qP -- '^libpve-rs-perl\tproxmox-perl-rs$' "$produced"; then
  echo "FAIL: tamper (a) not load-bearing: libpve-rs-perl still credited without pve-rs"
  fail=1
fi
assert_present '^libanyevent-perl\tproxmox-perl-rs$'
check_md5

# 4b: tamper on a scratch COPY: pmg-rs added as a built subdir ->
# libpmg-rs-perl gets credited -> the negative pin above would FAIL
# (measured). Target untouched, md5 re-checked.
{ sed -n '1,7p' "$target"; printf 'proxmox-perl-rs common/pkg pve-rs pmg-rs\n'; } > "$root/subdirs-add-pmg-rs.txt"
cp "$root/subdirs-add-pmg-rs.txt" "$repo/config/build-subdirs.txt"
run_report
assert_rc 0
if ! grep -qP -- '^libpmg-rs-perl\tproxmox-perl-rs$' "$produced"; then
  echo "FAIL: tamper (b) not load-bearing: libpmg-rs-perl not credited when pmg-rs is a built subdir"
  fail=1
fi
check_md5

# 5: neighbour, untouched, once (rc=0 expected)
rc=0
out="$(bash tests/test-build-deps-report.sh 2>&1)" || rc=$?
assert_rc 0
if ! printf '%s' "$out" | grep -qF -- "OK: build-deps-report credits only built subdirs"; then
  echo "FAIL: neighbour tests/test-build-deps-report.sh did not pass"
  printf '%s\n' "$out"
  fail=1
fi
check_md5

rm -rf "$root"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/build-subdirs.txt is pinned (md5, seven header lines, one active line 'proxmox-perl-rs common/pkg pve-rs') and its subdir list is load-bearing for the credit contract"
