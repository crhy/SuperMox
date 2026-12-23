#!/usr/bin/env bash
# Offline guard for config/iso-exclude-debs.txt: the exact-name deny list
# scripts/build-iso.sh stage_debs() skips, so binary packages our forks build
# that SuperMox does not depend on never land on the PC ISO (live-build
# installs every .deb in config/packages.chroot/, so a dropped isc-dhcp-server
# puts a DHCP server daemon on every desktop, and a dropped proxmox-ve lands
# the Proxmox metapackage on the ISO).
#
# tests/test-build-iso.sh (:175, :569) only checks the BEHAVIOUR for a
# hard-coded sample of names against build-iso.sh --dry-run; it never pins the
# shipped SIXTEEN-entry set, the "<name>  # <reason>" format (TWO spaces before
# the #), the EXACT-name matching rule (a prefix lookalike such as
# isc-dhcp-server-extra is still staged), the "kept on purpose, deliberately
# NOT listed" entries, or the md5. That contract is unpinned. This guard pins
# it. It never edits config/iso-exclude-debs.txt, scripts/build-iso.sh or
# tests/test-build-iso.sh (rc=0 neighbours, rule 14).
#
# Pins on the target (never edited):
# - md5 pinned (a6c9a9e5391e7fd63c97c617c281a88d), re-checked after every
#   tamper;
# - EXACTLY SIXTEEN active (non-comment, non-blank) lines, each matching
#   "<name>  # <non-empty reason>" (TWO spaces before the #), so every active
#   line carries a "# reason", with the name made only of [a-z0-9+._-];
# - the sixteen names are exactly the sixteen shipped ones, VERBATIM (no more,
#   no fewer);
# - isc-dhcp-client, isc-dhcp-common and rrcached are ABSENT from the active
#   set (supermox-ve depends on the client for /sbin/dhclient, which
#   pve-container needs for host-managed container networks; pve-cluster talks
#   to rrcached over /var/run/rrdcached.sock).
#
# Behaviour re-uses build-iso.sh's OWN exact-name matching (the load_exclude
# name="${raw%%#*}" + trim + [a-z0-9+._-] char-validate, then the exact-key
# stage/skip decision, offline, never editing the script): a scratch deb-name
# fixture proves isc-dhcp-server and proxmox-ve are EXCLUDED (exact key) while
# isc-dhcp-server-extra (prefix lookalike) and isc-dhcp-client (deliberately
# absent) are STAGED.
#
# Tamper self-tests on scratch COPIES under build/test-iso-exclude-debs/
# (gitignored, /tmp unused), the target untouched by every tamper (md5
# re-checked after), each FAILING (measured):
# (a) a copy with the isc-dhcp-server line removed -> the same fixture now
#     STAGES isc-dhcp-server (load-bearing, the deny list no longer blocks it);
# (b) a copy with one entry's "# reason" stripped -> the "every active line
#     carries a non-empty reason" pin FAILS;
# (c) a copy that ADDS isc-dhcp-client -> the "deliberately absent" pin FAILS.
#
# Scratch is removed at the end. ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."

target="config/iso-exclude-debs.txt"
md5_target="a6c9a9e5391e7fd63c97c617c281a88d"
root="build/test-iso-exclude-debs"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$target" ] || { echo "FAIL: missing target: $target"; exit 1; }

# --- md5-pin the target ------------------------------------------------------
pin_md5() {
  if ! md5sum "$target" | grep -q "$md5_target"; then
    echo "FAIL: $target md5 changed (expected $md5_target)"
    md5sum "$target"
    return 1
  fi
}

if ! pin_md5; then
  exit 1
fi

# --- the sixteen names, VERBATIM ---------------------------------------------
names=(
  isc-dhcp-server
  isc-dhcp-server-ldap
  isc-dhcp-relay
  isc-dhcp-keama
  isc-dhcp-dev
  isc-dhcp-client-ddns
  librrd-dev
  rrdtool-tcl
  lua-rrd
  lua-rrd-dev
  python3-rrdtool
  ruby-rrd
  supermox-android
  proxmox-ve
  pve-headers
  pve-ha-simulator
)

# --- exactly sixteen active (non-comment, non-blank) lines -------------------
active="$(grep -vE '^[[:space:]]*(#|$)' "$target" | wc -l)"
if [ "$active" -ne 16 ]; then
  err "$target carries $active active lines, expected 16"
fi

# --- every active line matches "<name>  # <non-empty reason>" ---------------
# TWO spaces before the #, name made only of [a-z0-9+._-], a non-empty reason.
reason_pin() { # $1 = exclude file -> 0 if every active line carries a reason
  local entry re='^[a-z0-9+._-]+  # [^[:space:]]'
  while IFS= read -r entry; do
    case "$entry" in
      ''|\#*) continue ;;
    esac
    if [[ ! "$entry" =~ $re ]]; then
      return 1
    fi
  done < "$1"
  return 0
}

if ! reason_pin "$target"; then
  err "$target carries an active line without '<name><two spaces># <non-empty reason>'"
fi

# --- the sixteen names are exactly the sixteen above, VERBATIM ---------------
i=0
while IFS= read -r entry; do
  case "$entry" in
    ''|\#*) continue ;;
  esac
  name="${entry%%  #*}"
  if [ "$i" -lt "${#names[@]}" ] && [ "$name" != "${names[i]}" ]; then
    err "$target active line $((i + 1)) name is not verbatim: $name"
  fi
  i=$((i + 1))
done < "$target"
if [ "$i" -ne "${#names[@]}" ]; then
  err "$target carries $i active names, expected ${#names[@]}"
fi

# --- the deliberately-absent entries are ABSENT from the active set ----------
absent_pin() { # $1 = exclude file -> 0 if none of the kept-on-purpose names is active
  local entry name
  while IFS= read -r entry; do
    case "$entry" in
      ''|\#*) continue ;;
    esac
    name="${entry%%  #*}"
    case "$name" in
      isc-dhcp-client | isc-dhcp-common | rrcached)
        return 1
        ;;
    esac
  done < "$1"
  return 0
}

if ! absent_pin "$target"; then
  err "$target lists a kept-on-purpose package (isc-dhcp-client / isc-dhcp-common / rrcached) that must be deliberately NOT listed"
  exit 1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/iso-exclude-debs.txt pins sixteen verbatim names, sixteen active lines, each with a '# reason', kept-on-purpose names absent"

# --- build-iso.sh's OWN exact-name matching, re-used offline (script untouched)
# load_exclude() (scripts/build-iso.sh:86-101): name="$(trim "${raw%%#*}")", skip
# empty, char-validate against *[!a-z0-9+._-]*, reason="$(trim "${raw#*#}")",
# EXCLUDE_REASON[name]=reason. stage_debs() skips a staged .deb whose EXACT
# package name is a non-empty key (:165). Names are matched exactly, never as a
# prefix or a glob.
trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s\n' "$s"
}

declare -A EXCLUDE_REASON=()
load_exclude_into() { # $1 = exclude file -> fills EXCLUDE_REASON[name]=reason
  local raw name reason
  EXCLUDE_REASON=()
  while IFS= read -r raw || [ -n "$raw" ]; do
    name="$(trim "${raw%%#*}")"
    [ -n "$name" ] || continue
    case "$name" in
      *[!a-z0-9+._-]*)
        continue
        ;;
    esac
    reason="$(trim "${raw#*#}")"
    EXCLUDE_REASON["$name"]="$reason"
  done < "$1"
}

deb_name() { # $1 = deb base -> package name via stage_debs()'s regex (:153)
  local base="$1"
  if [[ ! "$base" =~ ^(.*)_([0-9][^_]*)_(all|[^_]+)\.deb$ ]]; then
    return 1
  fi
  printf '%s\n' "${BASH_REMATCH[1]}"
}

stage_decision() { # $1 = deb base -> "SKIP" (exact key) or "STAGED"
  local name
  name="$(deb_name "$1")" || { printf 'UNPARSEABLE\n'; return; }
  if [ -n "${EXCLUDE_REASON[$name]:-}" ]; then
    printf 'SKIP\n'
  else
    printf 'STAGED\n'
  fi
}

# scratch deb-name fixture: the deny-list name, a prefix lookalike of it,
# another deny-list name, and a deliberately-absent kept-on-purpose package.
fixtures=(
  "isc-dhcp-server_4%3A4.4.1-2_amd64.deb"
  "isc-dhcp-server-extra_4%3A4.4.1-2_amd64.deb"
  "proxmox-ve_8.0-1_all.deb"
  "isc-dhcp-client_4%3A4.4.1-2_amd64.deb"
)
want=(
  "SKIP"
  "STAGED"
  "SKIP"
  "STAGED"
)

load_exclude_into "$target"
for n in 0 1 2 3; do
  got="$(stage_decision "${fixtures[n]}")"
  if [ "$got" != "${want[n]}" ]; then
    err "the shipped file ${got}d ${fixtures[n]} (expected ${want[n]})"
  fi
done
if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: (fixture) exact-name matching: isc-dhcp-server and proxmox-ve SKIP, isc-dhcp-server-extra and isc-dhcp-client STAGED"

# --- tamper self-tests on scratch COPIES (target untouched) ------------------
rm -rf "$root"
mkdir -p "$root"

# (a) a copy with the isc-dhcp-server line removed -> the fixture now STAGES it
cp_a="$root/exclude-no-isc-dhcp-server.txt"
grep -vE '^isc-dhcp-server  # ' "$target" > "$cp_a"
a_active="$(grep -vE '^[[:space:]]*(#|$)' "$cp_a" | wc -l)"
if [ "$a_active" -ne 15 ]; then
  err "tamper (a) copy carries $a_active active lines, expected 15 (tamper itself failed)"
fi
load_exclude_into "$cp_a"
a_got="$(stage_decision "isc-dhcp-server_4%3A4.4.1-2_amd64.deb")"
if [ "$a_got" != "STAGED" ]; then
  err "tamper (a): copy without isc-dhcp-server still SKIPS it (the deny list is not load-bearing)"
fi
# collateral: the other fixtures still decide correctly under the copy
if [ "$(stage_decision "isc-dhcp-server-extra_4%3A4.4.1-2_amd64.deb")" != "STAGED" ]; then
  err "tamper (a) collaterally broke isc-dhcp-server-extra (no longer STAGED)"
fi
if [ "$(stage_decision "proxmox-ve_8.0-1_all.deb")" != "SKIP" ]; then
  err "tamper (a) collaterally broke proxmox-ve (no longer SKIPPED)"
fi
if ! pin_md5; then
  err "the target changed during tamper (a)"
  rm -rf "$root"
  exit 1
fi
echo "OK: (a) isc-dhcp-server line dropped from a copy -> the fixture STAGES isc-dhcp-server (load-bearing); proxmox-ve still SKIPs"

# (b) a copy with one entry's "# reason" stripped -> the reason pin FAILS
cp_b="$root/exclude-no-reason.txt"
sed 's/^\(isc-dhcp-relay\)  # .*$/\1/' "$target" > "$cp_b"
b_active="$(grep -vE '^[[:space:]]*(#|$)' "$cp_b" | wc -l)"
if [ "$b_active" -ne 16 ]; then
  err "tamper (b) copy carries $b_active active lines, expected 16 (tamper itself failed)"
fi
if reason_pin "$cp_b"; then
  err "tamper (b): copy with a stripped '# reason' still passed the reason pin"
fi
if ! pin_md5; then
  err "the target changed during tamper (b)"
  rm -rf "$root"
  exit 1
fi
echo "OK: (b) a copy with one entry's '# reason' stripped -> the reason pin fails (measured)"

# (c) a copy that ADDS isc-dhcp-client -> the "deliberately absent" pin FAILS
cp_c="$root/exclude-adds-isc-dhcp-client.txt"
{
  cat "$target"
  printf 'isc-dhcp-client  # tampered: should never be listed\n'
} > "$cp_c"
c_active="$(grep -vE '^[[:space:]]*(#|$)' "$cp_c" | wc -l)"
if [ "$c_active" -ne 17 ]; then
  err "tamper (c) copy carries $c_active active lines, expected 17 (tamper itself failed)"
fi
if absent_pin "$cp_c"; then
  err "tamper (c): copy that adds isc-dhcp-client still passed the absent pin"
fi
if ! pin_md5; then
  err "the target changed during tamper (c)"
  rm -rf "$root"
  exit 1
fi
echo "OK: (c) a copy that ADDS isc-dhcp-client -> the deliberately-absent pin fails (measured)"

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: iso-exclude-debs contract guard passes"
