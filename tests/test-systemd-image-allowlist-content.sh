#!/usr/bin/env bash
# Offline guard for config/systemd-image-allowlist.txt: the single entry that
# scripts/check-no-systemd.sh --image permits among INSTALLED package names.
#
# scripts/check-no-systemd.sh image_mode loads the shipped file as the
# SYSTEMD_IMAGE_ALLOWLIST_FILE default (:29), parses each line as
# "<glob>  # <reason>" and a non-comment line WITHOUT a "# reason" prints
# "ERROR: allowlist line without reason" and exits 2 (:39-41, :47-49), then
# matches installed package names from var/lib/dpkg/status against it.
# tests/test-check-no-systemd.sh covers the --image PARSER only through its
# own fixture file via the SYSTEMD_IMAGE_ALLOWLIST_FILE env override (:134-153)
# plus a default-shipped check, and never pins the shipped file's entry set,
# format, reason rule or md5. That contract is the unpinned one this guard
# pins. It is a DISTINCT file from config/systemd-allowlist.txt (the SOURCE
# allowlist, --source mode), already guarded by
# tests/test-systemd-source-allowlist.sh (f443). check-no-systemd.sh,
# test-check-no-systemd.sh and test-systemd-source-allowlist.sh are never
# edited here (rc=0 neighbours).
#
# Pins on the target (never edited):
# - md5 pinned (179d552535349383a87caed29b1f5700), re-checked after every
#   tamper;
# - the header contract VERBATIM, incl. the "<package name>  # <reason>"
#   format and "A non-comment line without a "# reason" is an error (exit 2).";
# - EXACTLY ONE active (non-comment, non-blank) line, of the form
#   "<package name><two spaces># <non-empty reason>";
# - that one entry VERBATIM (name librust-proxmox-systemd-dev and its full
#   reason), so a renamed or dropped entry is caught.
#
# Behaviour with the REAL (unmodified) script on scratch trees under build/
# (gitignored, /tmp unused, removed at the end), following the precedent at
# tests/test-check-no-systemd.sh:134-153:
# (3) scratch image with dpkg status listing librust-proxmox-systemd-dev and
#     libsystemd0 and a sbin/init, shipped file as the DEFAULT allowlist (no
#     env override) -> 'ALLOWED: ... librust-proxmox-systemd-dev' and
#     'FAIL: ... libsystemd0', rc=1;
# (a) a COPY whose single line has its "# reason" stripped, passed via
#     SYSTEMD_IMAGE_ALLOWLIST_FILE -> exits 2 with "allowlist line without
#     reason" (the file's own documented contract);
# (b) a COPY with the entry removed -> the scratch image now reports
#     librust-proxmox-systemd-dev as a systemd match (>= 1 FAIL line, rc=1):
#     the entry is load-bearing, the guard is non-vacuous.
#
# Offline: no apt/network/root, no crontab, ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."

script="scripts/check-no-systemd.sh"
target="config/systemd-image-allowlist.txt"
md5_target="179d552535349383a87caed29b1f5700"
root="build/test-systemd-image-allowlist-content"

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

# --- pin the header contract VERBATIM ----------------------------------------
header=(
  '# Allowlist for --image: installed package names that may contain "systemd"'
  '# because SuperMox ships them itself. Format, as in config/systemd-allowlist.txt:'
  '#   <package name>  # <reason>'
  '# A non-comment line without a "# reason" is an error (exit 2).'
)
for line in "${header[@]}"; do
  if ! grep -qxF -- "$line" "$target"; then
    err "$target header line missing or not verbatim: $line"
  fi
done

# --- exactly one active line, '<package name>  # <reason>' -------------------
format_re='^[^[:space:]#]+  # [^[:space:]]'
active_count=0
active_line=""
while IFS= read -r line || [ -n "$line" ]; do
  line="${line#"${line%%[![:space:]]*}"}"
  [ -n "$line" ] || continue
  case "$line" in '#'*) continue ;; esac
  active_count=$((active_count + 1))
  active_line="$line"
done < "$target"
if [ "$active_count" -ne 1 ]; then
  err "$target carries $active_count active lines, expected exactly 1"
fi
if [ "$active_count" -eq 1 ] && ! [[ "$active_line" =~ $format_re ]]; then
  err "$target active line does not match '<package name><two spaces># <non-empty reason>': $active_line"
fi

# --- pin the one entry VERBATIM (name + full reason) -------------------------
entry='librust-proxmox-systemd-dev  # our own copy of the proxmox-systemd crate (see config/systemd-allowlist.txt): Rust sources only, libsystemd FFI calls replaced by stubs in src/sys.rs, no unit files, no daemon binaries'
if ! grep -qxF -- "$entry" "$target"; then
  err "$target entry missing or not verbatim: $entry"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/systemd-image-allowlist.txt pins one verbatim entry with a reason in the documented format"

# --- behaviour with the REAL script on a scratch image ------------------------
rm -rf "$root"
mkdir -p "$root"

g="$root/image"
mkdir -p "$g/var/lib/dpkg" "$g/sbin"
printf 'Package: librust-proxmox-systemd-dev\nStatus: install ok installed\n\n' > "$g/var/lib/dpkg/status"
printf 'Package: libsystemd0\nStatus: install ok installed\n\n' >> "$g/var/lib/dpkg/status"
printf '#!/sbin/init\n' > "$g/sbin/init"

rc=0
out="$(bash "$script" --image "$g" 2>&1)" || rc=$?
if [ "$rc" -ne 1 ]; then
  echo "FAIL: shipped allowlist + scratch image exited $rc, expected 1 (libsystemd0 must still fail)"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'ALLOWED: installed package matches systemd: librust-proxmox-systemd-dev'; then
  echo "FAIL: the shipped allowlist did not ALLOW our own librust-proxmox-systemd-dev"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'FAIL: installed package matches systemd: libsystemd0'; then
  echo "FAIL: libsystemd0 was not reported as a systemd match"
  printf '%s\n' "$out"
  fail=1
fi
if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi
echo "OK: (3) shipped file as default allowlist -> librust-proxmox-systemd-dev ALLOWED, libsystemd0 FAILed, rc=1"

# (a) the single line with its "# reason" stripped -> exits 2 with the
#     file's own documented "allowlist line without reason" error
al_no_reason="$root/image-allow-no-reason.txt"
sed 's/[[:space:]]*#.*$//' "$target" > "$al_no_reason"
rc=0
out="$(SYSTEMD_IMAGE_ALLOWLIST_FILE="$PWD/$al_no_reason" bash "$script" --image "$g" 2>&1)" || rc=$?
if ! pin_md5; then
  err "the target changed during tamper (a)"
  rm -rf "$root"
  exit 1
fi
if [ "$rc" -ne 2 ]; then
  echo "FAIL: allowlist copy with the reason stripped exited $rc, expected 2"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'ERROR: allowlist line without reason'; then
  echo "FAIL: reason-stripped copy did not trigger the documented 'without reason' error"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (a) entry without its '# reason' -> the parser exits 2 (the file's documented contract)"

# (b) the entry removed from a COPY -> our own crate is reported as a systemd
#     match: the entry is load-bearing, the guard is non-vacuous
al_no_entry="$root/image-allow-no-entry.txt"
sed '/^librust-proxmox-systemd-dev  #/d' "$target" > "$al_no_entry"
rc=0
out="$(SYSTEMD_IMAGE_ALLOWLIST_FILE="$PWD/$al_no_entry" bash "$script" --image "$g" 2>&1)" || rc=$?
if ! pin_md5; then
  err "the target changed during tamper (b)"
  rm -rf "$root"
  exit 1
fi
if [ "$rc" -ne 1 ]; then
  echo "FAIL: allowlist copy without the entry exited $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'FAIL: installed package matches systemd: librust-proxmox-systemd-dev'; then
  echo "FAIL: without the entry, librust-proxmox-systemd-dev was not reported as a systemd match"
  printf '%s\n' "$out"
  fail=1
fi
systemd_fails="$(printf '%s\n' "$out" | grep -c '^FAIL: installed package matches systemd:' || true)"
if [ "$systemd_fails" -lt 1 ]; then
  echo "FAIL: expected >= 1 systemd package FAIL line without the entry, got $systemd_fails"
  printf '%s\n' "$out"
  fail=1
fi
if printf '%s' "$out" | grep -qF -- 'ALLOWED: installed package matches systemd: librust-proxmox-systemd-dev'; then
  echo "FAIL: the entry-removed copy still ALLOWED librust-proxmox-systemd-dev"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (b) entry removed from a copy -> librust-proxmox-systemd-dev is reported as a systemd match, rc=1 (the entry is load-bearing)"

# the real target must be untouched by every tamper
if ! pin_md5; then
  err "the target changed during the tamper tests"
  rm -rf "$root"
  exit 1
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: systemd-image-allowlist guard (tests/test-systemd-image-allowlist-content.sh)"
