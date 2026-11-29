#!/usr/bin/env bash
# Offline guard for the librust-proxmox-systemd-dev packaging tree:
# packaging/librust-proxmox-systemd-dev/debian/{rules,control,changelog,
# copyright,source/format} + original-control.txt + the vendored crate/.
#
# The SuperMox drop of Debian's librust-proxmox-systemd-dev package carries
# the install contract (the crate lands in the cargo registry at
# proxmox-systemd-<Cargo.toml version>), the libsystemd-dev drop (the
# original Debian build Depends it; ours must not) and the libsystemd-free
# stub crate. Pinned by ZERO md5s today: tests/test-proxmox-systemd-pkg.sh
# greps only the Depends block for the WORD libsystemd, the changelog header
# and sys.rs existence; tests/test-proxmox-systemd-crate.sh is the VM cargo
# test (skips rc=0 offline). A full-path grep of tests/ for
# 'packaging/librust-proxmox-systemd-dev' matches only those two. So this
# guard pins the eight targets by FULL PATH + md5.
#
# The guard runs the two override_dh_auto_install command lines VERBATIM
# against a scratch tree under build/test-pkg-librust-proxmox-systemd-dev/
# (gitignored, /tmp unused) holding a copy of the real crate/, and asserts
# the destination lands at exactly
#   debian/librust-proxmox-systemd-dev/usr/share/cargo/registry/proxmox-systemd-1.0.1
# holding all 11 crate files, with the version suffix matching Cargo.toml.
# Two tamper self-tests on scratch COPIES (a rules copy whose destination
# loses the version suffix, a control copy with libsystemd-dev restored into
# Depends) show the destination/delta pins FAIL there - the guard is
# non-vacuous. The real targets are never edited: md5s are re-checked after
# every tamper.
#
# Offline: no dh/dpkg-buildpackage/apt/cargo/network, ZERO systemd text
# (no systemctl/OnCalendar/dh_installsystemd in the five debian files or
# original-control.txt; the word systemd in package names/descriptions is
# allowed).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

pkg="packaging/librust-proxmox-systemd-dev"
rules="$pkg/debian/rules"
control="$pkg/debian/control"
changelog="$pkg/debian/changelog"
copyright="$pkg/debian/copyright"
format="$pkg/debian/source/format"
orig_control="$pkg/original-control.txt"
cargo_toml="$pkg/crate/Cargo.toml"
sysrs="$pkg/crate/src/sys.rs"
checksum="$pkg/crate/.cargo-checksum.json"

md5_rules="c6dbdcfc34c1bc97b0bf9fdb1e5e4b20"
md5_control="990a5ff7e5c28491a9d905ed4e7cf8a4"
md5_changelog="c63b794d0a5b834c5f7b5aafbc9c2648"
md5_copyright="6d8f4e2e837ad4451043a39b4462b232"
md5_format="c5fc031a250b2d76fe051ac3621620ab"
md5_orig_control="9a6ef00810044fdc30ffeb838fbe489a"
md5_cargo_toml="6ffd52093ab770dc0508bc036c45180d"
md5_sysrs="e4f88ba8ab50cc88eeb816f66efc213b"

root="build/test-pkg-librust-proxmox-systemd-dev"
regdir="debian/librust-proxmox-systemd-dev/usr/share/cargo/registry"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$rules" "$control" "$changelog" "$copyright" "$format" \
         "$orig_control" "$cargo_toml" "$sysrs" "$checksum"; do
  [ -f "$f" ] || { echo "FAIL: missing target: $f"; exit 1; }
done

# --- md5-pin the eight targets (full path; no test pins them today) ---------
pin_md5s() {
  local f want bad=0
  for pair in "$rules $md5_rules" "$control $md5_control" \
              "$changelog $md5_changelog" "$copyright $md5_copyright" \
              "$format $md5_format" "$orig_control $md5_orig_control" \
              "$cargo_toml $md5_cargo_toml" "$sysrs $md5_sysrs"; do
    f="${pair% *}"
    want="${pair##* }"
    if ! md5sum "$f" | grep -q "$want"; then
      echo "FAIL: $f md5 changed (expected $want)"
      md5sum "$f"
      bad=1
    fi
  done
  return "$bad"
}

if ! pin_md5s; then
  exit 1
fi

# --- Cargo.toml pins: name, version, ONLY dependency libc (0.2.107) ---------
cargover="$(python3 -c '
import tomllib, sys
d = tomllib.load(open(sys.argv[1], "rb"))
p = d["package"]
assert p["name"] == "proxmox-systemd", p["name"]
deps = d["dependencies"]
assert set(deps) == {"libc"}, deps
assert deps["libc"]["version"] == "0.2.107", deps["libc"]
print(p["version"])
' "$cargo_toml")"
if [ "$cargover" != "1.0.1" ]; then
  echo "FAIL: Cargo.toml package version is $cargover, expected 1.0.1"
  exit 1
fi

# the install destination, with the suffix == the Cargo.toml version
dest="$regdir/proxmox-systemd-$cargover"

# --- rules contract: exactly two commands under override_dh_auto_install ----
extract_install_cmds() {
  python3 - "$1" <<'PY'
import sys
raw = open(sys.argv[1]).read().split('\n')
out, i, inblock = [], 0, False
while i < len(raw):
    line = raw[i]
    i += 1
    if line.startswith('override_dh_auto_install:'):
        inblock = True
        continue
    if not inblock:
        continue
    if line.startswith('\t'):
        out.append(line[1:])
    elif line.strip() == '':
        continue
    else:
        inblock = False
print('\n'.join(out))
PY
}

install_cmds="$(extract_install_cmds "$rules")"
if [ "$(printf '%s\n' "$install_cmds" | grep -c .)" -ne 2 ]; then
  err "rules carries not exactly two commands under override_dh_auto_install"
  printf '%s\n' "$install_cmds"
else
  mapfile -t cmd_lines <<< "$install_cmds"
  if [ "${cmd_lines[0]}" != "mkdir -p $regdir" ]; then
    err "rules command 1 is not verbatim 'mkdir -p $regdir': ${cmd_lines[0]}"
  fi
  if [ "${cmd_lines[1]}" != "cp -a crate $dest" ]; then
    err "rules command 2 is not verbatim 'cp -a crate $dest' (suffix must equal Cargo.toml version): ${cmd_lines[1]}"
  fi
fi

# --- control delta and pins --------------------------------------------------
depends_block() {
  awk '
    /^Depends:/ { f=1; sub(/^Depends:[[:space:]]+/, ""); print; next }
    f && /^[[:space:]]/ { sub(/^[[:space:]]+/, ""); print; next }
    f { exit }
  ' "$1"
}

# ours: Depends == librust-libc-0.2+default-dev (>= 0.2.107-~~) ONLY,
# and it must NOT contain libsystemd-dev (the SuperMox drop)
ours_depends="$(depends_block "$control")"
if [ "$ours_depends" != "librust-libc-0.2+default-dev (>= 0.2.107-~~)" ]; then
  err "control Depends is not exactly librust-libc-0.2+default-dev (>= 0.2.107-~~)"
  printf '%s\n' "$ours_depends"
fi
if printf '%s\n' "$ours_depends" | grep -q 'libsystemd-dev'; then
  err "control delta: our Depends contains libsystemd-dev (the upstream dependency we drop)"
fi
# the original Debian build DOES depend on it: assert the delta both ways
orig_depends="$(depends_block "$orig_control")"
if ! printf '%s\n' "$orig_depends" | grep -q 'libsystemd-dev'; then
  err "control delta: original-control.txt Depends does not contain libsystemd-dev"
fi

grep -qxF -- 'Source: librust-proxmox-systemd-dev' "$control" || err "control lacks 'Source: librust-proxmox-systemd-dev'"
grep -qxF -- 'Package: librust-proxmox-systemd-dev' "$control" || err "control lacks 'Package: librust-proxmox-systemd-dev'"
grep -qxF -- 'Section: rust' "$control" || err "control lacks 'Section: rust'"
grep -qxF -- 'Architecture: any' "$control" || err "control lacks 'Architecture: any'"
grep -qxF -- 'Multi-Arch: same' "$control" || err "control lacks 'Multi-Arch: same'"
grep -qxF -- 'Build-Depends: debhelper-compat (= 13)' "$control" || err "control lacks 'Build-Depends: debhelper-compat (= 13)'"
grep -qxF -- 'Rules-Requires-Root: no' "$control" || err "control lacks 'Rules-Requires-Root: no'"
grep -qxF -- 'Standards-Version: 4.6.2' "$control" || err "control lacks 'Standards-Version: 4.6.2'"

provides_field() {
  awk '
    /^Provides:/ { f=1; print; next }
    f && /^[[:space:]]/ { print; next }
    f { exit }
  ' "$1"
}

# exactly one Provides field, seven entries, all at (= 1.0.1-1+supermox1)
if [ "$(grep -c '^Provides:' "$control")" -ne 1 ]; then
  err "control does not carry exactly one Provides field"
fi
provides="$(provides_field "$control")"
if [ "$(printf '%s\n' "$provides" | grep -c .)" -ne 7 ]; then
  err "control Provides does not carry exactly seven entries"
  printf '%s\n' "$provides"
fi
if [ "$(printf '%s\n' "$provides" | grep -c 'librust-proxmox-systemd.*dev (= 1\.0\.1-1+supermox1)')" -ne 7 ]; then
  err "control Provides entries are not all librust-proxmox-systemd*dev (= 1.0.1-1+supermox1)"
  printf '%s\n' "$provides"
fi

# --- source/format exactly '3.0 (native)' ------------------------------------
if [ "$(wc -l < "$format")" -ne 1 ] || [ "$(cat "$format")" != "3.0 (native)" ]; then
  err "debian/source/format is not exactly '3.0 (native)'"
fi

# --- ZERO systemd text in the five debian files and original-control.txt -----
for f in "$rules" "$control" "$changelog" "$copyright" "$format" "$orig_control"; do
  if grep -qE 'systemctl|OnCalendar|dh_installsystemd' "$f"; then
    err "$f mentions systemctl/OnCalendar/dh_installsystemd"
  fi
done

# --- stub-crate pins on the untouched crate ----------------------------------
crate_files=$(find "$pkg/crate" -type f | sort)
if [ "$(printf '%s\n' "$crate_files" | grep -c .)" -ne 11 ]; then
  err "crate carries $(printf '%s\n' "$crate_files" | grep -c .) files, expected 11"
fi
# the libsystemd-free stub contract: no extern keyword and no link(name
# attribute anywhere in crate/src (the sd_* fns are plain Rust)
if grep -rnE '\bextern\b' "$pkg/crate/src" | grep .; then
  err "crate/src contains the extern keyword (no libsystemd FFI allowed)"
fi
if grep -rn 'link' "$pkg/crate/src" | grep .; then
  err "crate/src contains a link text/attribute (no link(name) attribute allowed)"
fi
# sys.rs stub bodies: sd_notify returns 0, sd_journal_stream_fd is
# libc::dup(2), sd_id128_get_machine_app_specific derives via the crate's own
# sha256::hmac_sha256 over /etc/machine-id
if ! python3 - "$sysrs" <<'PY'
import sys
text = open(sys.argv[1]).read()

def body(sig):
    i = text.index(sig)
    j = text.index('{', i)
    depth = 0
    for k in range(j, len(text)):
        if text[k] == '{':
            depth += 1
        elif text[k] == '}':
            depth -= 1
            if depth == 0:
                return text[j + 1:k]
    raise AssertionError('unbalanced braces for ' + sig)

notify = body('pub unsafe fn sd_notify(unset_environment: c_int, state: *const c_char) -> c_int')
assert notify.strip().splitlines()[-1].strip() == '0', notify
stream = body('pub unsafe fn sd_journal_stream_fd(')
assert 'unsafe { libc::dup(2) }' in stream, stream
id128 = body('pub unsafe fn sd_id128_get_machine_app_specific(')
assert 'sha256::hmac_sha256(&machine_id, &app_id.bytes)' in id128, id128
assert 'read_machine_id()' in id128, id128
PY
then
  err "sys.rs does not carry the libsystemd-free stub bodies (sd_notify -> 0, sd_journal_stream_fd -> libc::dup(2), hmac via sha256::hmac_sha256)"
fi
# the repackaged-crate form of .cargo-checksum.json: empty "files" map, and a
# package field (measured here: the literal 'Could not get crate checksum'
# that Debian's repackaging writes; the task fact's 64-hex sha256 does not
# hold in this checkout - see notes-f442)
if ! python3 - "$checksum" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d['files'] == {}, 'files map is not empty'
assert d['package'] == 'Could not get crate checksum', repr(d['package'])
PY
then
  err ".cargo-checksum.json is not the repackaged-crate form (empty files map, repackaged package field)"
fi

# --- install-contract run, offline -------------------------------------------
prep_scratch() {
  local s="$1"
  rm -rf "$s"
  mkdir -p "$s"
  cp -a "$repo_root/$pkg/crate" "$s/crate"
}

run_contract() {
  local s="$1" rulesfile="$2" script
  script="$repo_root/$s/install-contract.sh"
  extract_install_cmds "$rulesfile" > "$script"
  ( cd "$s" && bash -e "$script" ) 2>&1
}

rm -rf "$root"
prep_scratch "$root/main"
rc=0
out="$(run_contract "$root/main" "$rules")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: the rules' install lines do not run in the scratch tree (exit $rc)"
  printf '%s\n' "$out"
  rm -rf "$root"
  exit 1
fi
if [ ! -d "$root/main/$dest" ]; then
  err "install contract did not land the crate at exactly $dest"
else
  landed=$(find "$root/main/$dest" -type f | sed "s|^$root/main/$dest/||" | sort)
  expected=$(printf '%s\n' "$crate_files" | sed "s|^$pkg/crate/||" | sort)
  if [ "$landed" != "$expected" ]; then
    err "installed crate at $dest does not hold all 11 crate files"
    diff <(printf '%s\n' "$expected") <(printf '%s\n' "$landed")
  fi
  if [ "${dest##*/}" != "proxmox-systemd-$cargover" ]; then
    err "install destination suffix does not match the Cargo.toml version"
  fi
fi
if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi
echo "OK: the rules' install lines land the crate at exactly $dest (all 11 crate files)"

# --- tamper self-tests on scratch COPIES (targets untouched) -----------------
# (a) a rules copy with the destination retargeted to .../registry/
#     proxmox-systemd (no version suffix) -> install rc=0, files land, but
#     the destination pin FAILS
sed 's|/proxmox-systemd-1\.0\.1$|/proxmox-systemd|' "$rules" > "$root/rules-tamper-a"
if grep -q 'proxmox-systemd-1\.0\.1' "$root/rules-tamper-a"; then
  err "tamper A did not drop the version suffix from the destination"
fi
prep_scratch "$root/tA"
rc=0
out="$(run_contract "$root/tA" "$repo_root/$root/rules-tamper-a")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A install run failed (exit $rc): the pin can't tell a missing dest from a broken run"
  printf '%s\n' "$out"
elif [ -d "$root/tA/$dest" ]; then
  err "tamper A: the destination pin is vacuous (the versioned destination still landed)"
elif [ ! -d "$root/tA/$regdir/proxmox-systemd" ] || \
     [ "$(find "$root/tA/$regdir/proxmox-systemd" -type f | grep -c .)" -ne 11 ]; then
  err "tamper A: the tampered install did not put all 11 files at the suffix-less destination"
else
  echo "OK: tamper A (destination loses the version suffix) makes the destination pin fail"
fi
if ! pin_md5s; then
  err "a target changed during tamper A"
fi

# (b) a control copy with libsystemd-dev restored into Depends -> the delta
#     pin FAILS (Provides pins intact - no collateral)
sed 's/^Depends: \(.*\)$/Depends: \1, libsystemd-dev/' "$control" > "$root/control-tamper-b"
if ! depends_block "$root/control-tamper-b" | grep -q 'libsystemd-dev'; then
  err "tamper B did not restore libsystemd-dev into Depends"
fi
if depends_block "$root/control-tamper-b" | grep -q 'libsystemd-dev' &&
   [ "$(printf '%s\n' "$(provides_field "$root/control-tamper-b")" | grep -c .)" -eq 7 ]; then
  echo "OK: tamper B (libsystemd-dev restored into Depends) makes the delta pin fail (Provides pins intact)"
else
  err "tamper B: the delta/Provides pins are vacuous or collateral-damaged"
fi
if ! pin_md5s; then
  err "a target changed during tamper B"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

# --- neighbours: the existing thin tests still pass (no contradiction) -------
if ! bash "$repo_root/tests/test-proxmox-systemd-pkg.sh"; then
  err "neighbour tests/test-proxmox-systemd-pkg.sh no longer passes"
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: librust-proxmox-systemd-dev packaging tree guard (tests/test-pkg-librust-proxmox-systemd-dev.sh)"
