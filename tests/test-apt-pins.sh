#!/usr/bin/env bash
# Structural offline guard for the two shipped apt pin conffiles:
#   packaging/supermox-ve/etc/apt/preferences.d/{supermox-origins,supermox-no-systemd}
#
# tests/test-supermox-ve.sh (already on the chain) covers: the -1 stanza vs
# scripts/supermox-pin-packages.sh drift, the two cp -a registration lines in
# debian/rules, apt-cache policy systemd with a preferencesparts dir, and the
# indented continuation records. This test COMPLEMENTS (does not copy) it. Fresh
# gap closed here:
#   * stanza well-formedness of BOTH files (the stanzas()/check_pin parser),
#   * every priority stanza in supermox-origins (local 999, SuperMox > 1000,
#     Proxmox 100, swtpm 600, the -1 Proxmox + Devuan blocks) and the absence
#     of any version hold (docs/notes/supermox-track-current-proxmox.md),
#   * the EXACT six-name list in supermox-no-systemd, each a real package name,
#   * apt itself parsing both files (Dir::Etc::preferences, no E: line),
#   * single source of truth: conffiles + debian/rules install the SAME files the
#     ISO copies verbatim, and no scripts/ file re-types the package stanzas.
#
# It reuses the awk stanza parser from the pre-split f022 test but DROPS that
# era's "# <component> -> <package>" mapping-comment checks: the current -1
# stanza has no such comments, and drift is enforced by
# scripts/supermox-pin-packages.sh + tests/test-supermox-ve.sh.
set -euo pipefail

cd "$(dirname "$0")/.."

pin_dir="packaging/supermox-ve/etc/apt/preferences.d"
origins="$pin_dir/supermox-origins"
nosystemd="$pin_dir/supermox-no-systemd"
rules="packaging/supermox-ve/debian/rules"
conffiles="packaging/supermox-ve/debian/conffiles"
buildiso="scripts/build-iso.sh"

# Scratch only; the two shipped targets are NEVER edited.
root="build/test-apt-pins"
rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

fail=0

# md5 of the shipped targets, recorded up front and re-checked after every
# tamper so we prove the test touched only scratch copies.
md5_origins="$(md5sum "$origins" | cut -d' ' -f1)"
md5_nosystemd="$(md5sum "$nosystemd" | cut -d' ' -f1)"

# Preferences stanzas as <packages>\t<pin>\t<priority>; "#" comments and
# field-continuation lines are not fields (apt only continues a record on an
# indented line, so the parser ignores indented continuation lines too).
stanzas() {
  awk '
    function flush() { if (pkg != "") printf "%s\t%s\t%s\n", pkg, pin, pri; pkg = pin = pri = "" }
    {
      if ($0 ~ /^[[:space:]]*$/) { flush(); next }
      if ($0 ~ /^Package:[[:space:]]/) { pkg = $0; sub(/^Package:[[:space:]]*/, "", pkg) }
      else if ($0 ~ /^Pin:[[:space:]]/) { pin = $0; sub(/^Pin:[[:space:]]*/, "", pin) }
      else if ($0 ~ /^Pin-Priority:[[:space:]]/) { pri = $0; sub(/^Pin-Priority:[[:space:]]*/, "", pri) }
    }
    END { flush() }
  ' "$1"
}

# Validate supermox-origins: well-formed stanzas + every priority stanza present.
check_origins() {
  local f="$1" bad=0 s big
  if [ ! -f "$f" ]; then
    printf 'FAIL pin file missing: %s\n' "$f"
    return 1
  fi
  s="$(stanzas "$f")"

  # has <pin> <priority> [<package-set>]  -> a stanza matches (exact fields)
  has() {
    printf '%s\n' "$s" | awk -F'\t' -v p="$1" -v q="$2" -v pk="${3-}" '
      { m = ($2 == p && $3 == q); if (pk != "") m = (m && $1 == pk); if (m) n++ }
      END { exit (n > 0 ? 0 : 1) }'
  }

  # SuperMox's own local builds win over every repository: Pin: origin "" at 999.
  if ! has 'origin ""' 999 '*'; then
    printf 'FAIL missing local-origin block: Package: * / Pin: origin "" / Pin-Priority: 999\n'
    bad=1
  fi
  # The hosted SuperMox suite must be pinned ABOVE 1000. apt_preferences(5)
  # reads 990 as "install even if it does not come from the target release,
  # unless the installed version is more recent" and only 1000 or more as
  # unconditional, so 990 leaves an escape hatch and the node can end up on
  # another repository's build of a package SuperMox also rebuilds.
  big="$(printf '%s\n' "$s" | awk -F'\t' '$1 == "*" && $2 == "release o=SuperMox" { print $3 }')"
  if [ -z "$big" ]; then
    printf 'FAIL missing SuperMox-suite block: Package: * / Pin: release o=SuperMox\n'
    bad=1
  elif ! printf '%s\n' "$big" | grep -qE '^[0-9]+$' || [ "$big" -le 1000 ]; then
    printf 'FAIL SuperMox-suite Pin-Priority is %s, want a number > 1000\n' "$big"
    bad=1
  fi
  # Proxmox repo is a dependency source, not a distribution: Package: * at 100.
  if ! has 'origin download.proxmox.com' 100 '*'; then
    printf 'FAIL missing Proxmox-origin block: Package: * / Pin: origin download.proxmox.com / Pin-Priority: 100\n'
    bad=1
  fi
  # qemu-server needs Proxmox's patched swtpm trio from the Proxmox origin at 600.
  if ! has 'origin download.proxmox.com' 600 'swtpm swtpm-libs swtpm-tools'; then
    printf 'FAIL swtpm swtpm-libs swtpm-tools no longer pinned 600 from the Proxmox origin\n'
    bad=1
  fi
  # Every binary rebuilt from patches/ is refused from the Proxmox origin at -1.
  if ! has 'origin download.proxmox.com' -1; then
    printf 'FAIL no Pin-Priority: -1 block from the Proxmox origin\n'
    bad=1
  else
    # Structural sanity only (drift of the list is test-supermox-ve.sh's job).
    big="$(printf '%s\n' "$s" | awk -F'\t' '$2 == "origin download.proxmox.com" && $3 == "-1" { print $1 }')"
    for p in proxmox-ve qemu-server pve-manager; do
      if ! printf '%s\n' "$big" | tr ' ' '\n' | grep -qx -- "$p"; then
        printf 'FAIL %s (rebuilt from patches/) is not refused from the Proxmox origin at -1\n' "$p"
        bad=1
      fi
    done
  fi
  # SuperMox forks of Debian sources are refused from Devuan at -1.
  if ! has 'release o=Devuan' -1; then
    printf 'FAIL no Pin: release o=Devuan / Pin-Priority: -1 block for the rrdtool/isc-dhcp forks\n'
    bad=1
  else
    big="$(printf '%s\n' "$s" | awk -F'\t' '$2 == "release o=Devuan" && $3 == "-1" { print $1 }')"
    for p in rrdtool rrdcached isc-dhcp-client; do
      if ! printf '%s\n' "$big" | tr ' ' '\n' | grep -qx -- "$p"; then
        printf 'FAIL %s (a SuperMox fork) is not refused from the Devuan origin at -1\n' "$p"
        bad=1
      fi
    done
  fi
  # No version holds (docs/notes/supermox-track-current-proxmox.md): a version pin
  # that names a version silently blocks whatever the pinned tree needs next month,
  # as the libpve-network 1.6.7 hold did when pve-manager 9.3.1 grew
  # libpve-network-api-perl >= 1.6.11. The bare "Pin: version *" is not a hold and
  # does not block a future version of anything we need: it is the structural
  # systemd block (docs/notes/supermox-apt-pins.md) that excludes the service
  # manager at -1 from every origin, and tests/test-supermox-ve.sh reads the same
  # rule, so only a pin that names a version is a hold and only that fails here.
  if printf '%s\n' "$s" | awk -F'\t' '$2 ~ /^version / && $2 != "version *" { found = 1 } END { exit found ? 0 : 1 }'; then
    printf 'FAIL supermox-origins holds a package version (SuperMox ships no version pins)\n'
    bad=1
  fi

  return "$bad"
}

# Validate supermox-no-systemd: the EXACT six names, each version * / -1, and
# every name in the block is a real package name (no unit files, no paths, no
# the systemctl command itself).
check_no_systemd() {
  local f="$1" bad=0 s got want t
  if [ ! -f "$f" ]; then
    printf 'FAIL pin file missing: %s\n' "$f"
    return 1
  fi
  s="$(stanzas "$f")"

  # Names refused outright by Pin: version * / Pin-Priority: -1.
  got="$(printf '%s\n' "$s" | awk -F'\t' '$2 == "version *" && $3 == "-1" { print $1 }' | LC_ALL=C sort -u)"
  want="$(printf '%s\n' systemd systemd-sysv libsystemd0 libpam-systemd \
                 systemd-standalone-sysusers systemd-standalone-tmpfiles | LC_ALL=C sort -u)"
  if [ "$got" != "$want" ]; then
    printf 'FAIL the no-systemd block names differ from the exact six:\n  got:  %s\n  want: %s\n' \
      "$(printf '%s' "$got" | tr '\n' ' ')" "$(printf '%s' "$want" | tr '\n' ' ')"
    bad=1
  fi
  if [ -z "$got" ]; then
    printf 'FAIL no Pin: version * / Pin-Priority: -1 block for the packages to keep out\n'
    return 1
  fi

  # Package-name-only sanity for every name in the block (regexes reused from f022).
  for t in $got; do
    if [[ ! "$t" =~ ^[a-z0-9][-a-z0-9_.+]*$ ]]; then
      printf 'FAIL the block to keep out names %s, which is not a package name\n' "$t"
      bad=1
    fi
    if [[ "$t" =~ ^[a-z]*system[a-z]*ctl$ ]]; then
      printf 'FAIL the block to keep out names %s: the service manager command itself, not a package\n' "$t"
      bad=1
    fi
    case "$t" in
      /* | *.service | *.target | *.socket | *.timer | *.unit | *.conf)
        printf 'FAIL the block to keep out names %s: a path or a unit file, not a package\n' "$t"
        bad=1
        ;;
    esac
  done

  # No systemd name may be pinned by origin: the service manager is excluded by
  # version *, never named as an origin.
  if printf '%s\n' "$s" | awk -F'\t' '$1 ~ /systemd/ && $2 ~ /^origin/ { n++ } END { exit (n > 0 ? 0 : 1) }'; then
    printf 'FAIL a package to keep out is pinned by origin: no service manager may be named as an origin\n'
    bad=1
  fi

  return "$bad"
}

# apt itself must parse a preferences file: a continuation record without its
# leading space makes apt reject the file. Prints an E: line on failure.
apt_parse() {
  local f="$1" out
  out="$(apt-cache policy -o "Dir::Etc::preferences=$PWD/$f" bash 2>&1 || true)"
  if printf '%s\n' "$out" | grep -qE '^E: '; then
    printf '%s\n' "$out" | grep -m1 -E '^E: '
    return 1
  fi
  return 0
}

# 1) the real files must pass the structural parser.
check_origins "$origins" || fail=1
check_no_systemd "$nosystemd" || fail=1

# 2) apt itself must parse both shipped files without an E: line.
if ! err="$(apt_parse "$origins")"; then
  printf 'FAIL apt rejects supermox-origins: %s\n' "$err"
  fail=1
fi
if ! err="$(apt_parse "$nosystemd")"; then
  printf 'FAIL apt rejects supermox-no-systemd: %s\n' "$err"
  fail=1
fi

# 3) single source of truth across the ISO build:
#    - debian/conffiles declares both /etc/apt/preferences.d paths,
for f in supermox-origins supermox-no-systemd; do
  if ! grep -qx "/etc/apt/preferences.d/$f" "$conffiles"; then
    printf 'FAIL %s does not declare /etc/apt/preferences.d/%s\n' "$conffiles" "$f"
    fail=1
  fi
done
#    - debian/rules installs BOTH conffiles from the SAME source path,
for f in supermox-origins supermox-no-systemd; do
  if ! grep -qF "cp -a etc/apt/preferences.d/$f debian/supermox-ve/etc/apt/preferences.d/$f" "$rules"; then
    printf 'FAIL %s does not install the pin file etc/apt/preferences.d/%s\n' "$rules" "$f"
    fail=1
  fi
done
#    - build-iso.sh preflights both files and copies them VERBATIM into the
#      chroot .pref.chroot (so the ISO and the package agree by construction),
for f in supermox-origins supermox-no-systemd; do
  if ! grep -qF "packaging/supermox-ve/etc/apt/preferences.d/$f" "$buildiso"; then
    printf 'FAIL %s does not preflight the shipped pin file %s\n' "$buildiso" "$f"
    fail=1
  fi
  if ! grep -qF "cp -f \"\$repo_root/packaging/supermox-ve/etc/apt/preferences.d/$f\" \"\$lb_dir/config/archives/$f.pref.chroot\"" "$buildiso"; then
    printf 'FAIL %s does not copy %s verbatim to config/archives/%s.pref.chroot\n' "$buildiso" "$f" "$f"
    fail=1
  fi
done
#    - NO scripts/ file re-types the package stanzas (the conffile is the only
#      source). VM-local pins in scripts/vm-setup-proxmox-repos.sh are separate
#      and allowed, so only the package's own markers are checked.
if retyped="$(grep -rl 'Pin: origin ""' scripts/ 2>/dev/null)"; [ -n "$retyped" ]; then
  printf 'FAIL a scripts/ file re-types the package stanzas (Pin: origin ""): %s\n' "$retyped"
  fail=1
fi

# 4) tamper self-tests on scratch COPIES (targets untouched; md5 re-checked below).
#    (a) a de-indented continuation line -> the apt-cache parse guard FAILS.
cp "$origins" "$root/a-origins"
line="$(grep -nE '^  ' "$root/a-origins" | head -1 | cut -d: -f1)"
sed -i "${line}s/^[[:space:]]*//" "$root/a-origins"
if err="$(apt_parse "$root/a-origins")"; then
  printf 'FAIL apt parsed a pin file with a de-indented continuation without an error\n'
  fail=1
else
  printf 'OK: apt rejects a continuation without its leading space (%s)\n' "$err"
fi

#    (b) the 999 Pin: origin "" record deleted -> the key-stanza guard FAILS.
cp "$origins" "$root/b-origins"
awk '
  BEGIN { RS = "\n\n" }
  /Pin: origin ""/ { next }
  { print }
' "$origins" > "$root/b-origins"
if check_origins "$root/b-origins" >/dev/null 2>&1; then
  printf 'FAIL check_origins accepted a pin file with its Pin: origin "" 999 record deleted\n'
  fail=1
else
  printf 'OK: check_origins rejects a pin file missing its Pin: origin "" 999 record\n'
fi

#    (c) a version-hold stanza added -> the no-version-pin guard FAILS.
cp "$origins" "$root/c-origins"
printf '\nPackage: libpve-network-*\nPin: version 1.6.7*\nPin-Priority: 990\n' >> "$root/c-origins"
if check_origins "$root/c-origins" >/dev/null 2>&1; then
  printf 'FAIL check_origins accepted a pin file carrying a Pin: version hold\n'
  fail=1
else
  printf 'OK: check_origins rejects a pin file carrying a Pin: version hold\n'
fi

#    (d) the SuperMox-suite priority dropped back to 990 -> the >1000 guard FAILS.
cp "$origins" "$root/d-origins"
sed -i 's/^Pin-Priority: 1001$/Pin-Priority: 990/' "$root/d-origins"
if grep -q '^Pin-Priority: 1001$' "$root/d-origins"; then
  printf 'FAIL tamper d-origins did not lower the SuperMox-suite priority\n'
  fail=1
fi
if check_origins "$root/d-origins" >/dev/null 2>&1; then
  printf 'FAIL check_origins accepted Pin-Priority: 990 for the SuperMox suite (990 still yields to a more recent installed version)\n'
  fail=1
else
  printf 'OK: check_origins rejects a SuperMox-suite priority of 990 (must be > 1000)\n'
fi

# 5) the shipped targets were never touched by any tamper.
if [ "$(md5sum "$origins" | cut -d' ' -f1)" != "$md5_origins" ]; then
  printf 'FAIL supermox-origins was modified (md5 changed)\n'
  fail=1
fi
if [ "$(md5sum "$nosystemd" | cut -d' ' -f1)" != "$md5_nosystemd" ]; then
  printf 'FAIL supermox-no-systemd was modified (md5 changed)\n'
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: both apt pin conffiles are well-formed: supermox-origins keeps local 999, the SuperMox suite above 1000 (the only band apt_preferences(5) reads unconditionally), Proxmox 100, swtpm 600, every rebuilt package refused from the Proxmox origin at -1, the Devuan forks at -1, and no version hold (docs/notes/supermox-track-current-proxmox.md); supermox-no-systemd names exactly the six systemd packages (packages only); apt parses both; conffiles/debian/rules/build-iso.sh keep them as one source and no scripts/ file re-types the stanzas"
