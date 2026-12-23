#!/usr/bin/env bash
# Offline guard for config/branding-allowlist.txt: the four fragments the
# branding/trademark gate (tests/test-branding.sh) permits when scanning the
# patched web UI (www/manager6) for a user-visible "Proxmox VE" /
# "Proxmox Virtual Environment" (AGENTS.md: "Proxmox" is a trademark).
#
# tests/test-branding.sh USES the allowlist (:13, then the while-loop reading
# each entry, taking frag="${entry%%  #*}" and allowing a scanned web-UI line
# only if it contains one of these fragments; anything else FAILS) but never
# pins its CONTENT or format: it does not assert the four entries, that every
# active line carries a "# reason", or the two-space-before-# format. This
# guard pins the entry set, the reasons and the format, and proves the
# fragments are load-bearing. It never edits test-branding.sh or
# scripts/apply-patches.sh (rc=0 neighbours, rule 14).
#
# Pins on the target (never edited):
# - md5 pinned (d6f1933dab2216ec324835fc33cfd36b), re-checked after every
#   tamper;
# - EXACTLY FOUR active (non-comment) lines, each matching
#   "<fragment>  # <non-empty reason>" (TWO spaces before the #), so every
#   active line carries a "# reason";
# - the four fragments are exactly the four shipped ones, VERBATIM, so a
#   renamed or dropped fragment is caught.
#
# Behaviour re-uses the gate's OWN matching rule (the same
# frag="${entry%%  #*}" + [[ "$content" == *"$frag"* ]] loop, offline, no
# apply-patches run):
# (A) for each of the four fragments, a scratch fixture line containing it is
#     ALLOWED by the shipped allowlist;
# (B) a copy missing fragment 1, matched against the fixture line
#     console.log('Starting Proxmox VE Manager') -> the loop reports the line
#     UN-BRANDED (fragment 1 is load-bearing, the guard is non-vacuous; the
#     other three fragments still allow their fixtures - no collateral);
# (C) a copy with one fragment's "# reason" stripped -> the "every active
#     line carries a # reason" pin FAILS.
#
# Scratch copies live under build/test-branding-allowlist-content/
# (gitignored, /tmp unused), the target is untouched by every tamper (md5
# re-checked after), scratch is removed at the end. ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."

target="config/branding-allowlist.txt"
md5_target="d6f1933dab2216ec324835fc33cfd36b"
root="build/test-branding-allowlist-content"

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

# --- the four fragments, VERBATIM --------------------------------------------
frags=(
  "console.log('Starting Proxmox VE Manager')"
  "already filtered for the node's architecture and Proxmox VE release"
  "the Proxmox VE documentation for cleanup steps"
  "The official Proxmox VE Administration Guide"
)

# --- exactly four active (non-comment) lines ---------------------------------
active="$(grep -vE '^[[:space:]]*(#|$)' "$target" | wc -l)"
if [ "$active" -ne 4 ]; then
  err "$target carries $active active lines, expected 4"
fi

# --- every active line matches "<fragment>  # <non-empty reason" -------------
reason_pin() { # $1 = allowlist file -> 0 if every active line carries a reason
  local entry re='  # [^[:space:]]'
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
  err "$target carries an active line without '<two spaces># <non-empty reason>'"
fi

# --- the four fragments are exactly the four above, VERBATIM -----------------
i=0
while IFS= read -r entry; do
  case "$entry" in
    ''|\#*) continue ;;
  esac
  frag="${entry%%  #*}"
  if [ "$i" -lt "${#frags[@]}" ] && [ "$frag" != "${frags[i]}" ]; then
    err "$target active line $((i + 1)) fragment is not verbatim: $frag"
  fi
  i=$((i + 1))
done < "$target"
if [ "$i" -ne "${#frags[@]}" ]; then
  err "$target carries $i fragments, expected ${#frags[@]}"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/branding-allowlist.txt pins four verbatim fragments, four active lines, each with a '# reason'"

# --- the gate's OWN matching loop (from tests/test-branding.sh, unmodified) --
line_allowed() { # $1 = allowlist file, $2 = scanned content line
  local entry frag
  while IFS= read -r entry; do
    case "$entry" in
      ''|\#*) continue ;;
    esac
    frag="${entry%%  #*}"
    if [[ "$2" == *"$frag"* ]]; then
      return 0
    fi
  done < "$1"
  return 1
}

# scratch fixture lines: plausible patched-web-UI source lines, each carrying
# one of the four fragments (all four fragments contain "Proxmox VE", so the
# gate's grep would scan all of them)
fixtures=(
  "                    console.log('Starting Proxmox VE Manager');"
  "            // already filtered for the node's architecture and Proxmox VE release"
  "            msg: 'see the Proxmox VE documentation for cleanup steps'"
  "            var win = 'The official Proxmox VE Administration Guide';"
)

for n in 0 1 2 3; do
  if ! line_allowed "$target" "${fixtures[n]}"; then
    err "the shipped allowlist does not allow fixture line $((n + 1)): ${fixtures[n]}"
  fi
done
if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: (A) the shipped allowlist allows one fixture line per fragment"

# --- tamper self-tests on scratch COPIES (target untouched) ------------------
rm -rf "$root"
mkdir -p "$root"

# (B) a copy missing fragment 1 -> its fixture line is reported UN-BRANDED
cp_b="$root/allowlist-no-fragment-1.txt"
grep -vF -- "console.log('Starting Proxmox VE Manager')" "$target" > "$cp_b"
b_active="$(grep -vE '^[[:space:]]*(#|$)' "$cp_b" | wc -l)"
if [ "$b_active" -ne 3 ]; then
  err "tamper (B) copy carries $b_active active lines, expected 3 (tamper itself failed)"
fi
if line_allowed "$cp_b" "console.log('Starting Proxmox VE Manager')"; then
  err "tamper (B): copy without fragment 1 still allows the console.log fixture line"
fi
for n in 1 2 3; do
  if ! line_allowed "$cp_b" "${fixtures[n]}"; then
    err "tamper (B) collaterally broke fragment $((n + 1)): fixture line $((n + 1)) no longer allowed"
  fi
done
if ! pin_md5; then
  err "the target changed during tamper (B)"
  rm -rf "$root"
  exit 1
fi
echo "OK: (B) fragment 1 dropped from a copy -> the console.log fixture line is UN-BRANDED (load-bearing); fragments 2-4 still allow their fixtures"

# (C) a copy with fragment 3's "# reason" stripped -> the reason pin FAILS
cp_c="$root/allowlist-no-reason.txt"
sed 's/^\(the Proxmox VE documentation for cleanup steps\)  # .*$/\1/' "$target" > "$cp_c"
c_active="$(grep -vE '^[[:space:]]*(#|$)' "$cp_c" | wc -l)"
if [ "$c_active" -ne 4 ]; then
  err "tamper (C) copy carries $c_active active lines, expected 4 (tamper itself failed)"
fi
if reason_pin "$cp_c"; then
  err "tamper (C): copy with a stripped '# reason' still passed the reason pin"
fi
if ! pin_md5; then
  err "the target changed during tamper (C)"
  rm -rf "$root"
  exit 1
fi
echo "OK: (C) a copy with one fragment's '# reason' stripped -> the reason pin fails (measured)"

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: branding allowlist content guard passes"
