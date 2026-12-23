#!/usr/bin/env bash
# Offline behavioural guard for cron/pve-daily-update: the sysvinit
# replacement for the upstream pve-daily-update timer unit
# (OnCalendar=*-*-* 1:00, RandomizedDelaySec=5h).
#
# The ONLY current coverage of this file is the structural lint inside
# tests/test-init-scripts.sh:104-137 (cron exists; no systemctl/systemd/
# sd_notify/journalctl text; each line carries time/user/command fields;
# user field == root). It never pins the actual schedule or command: no
# test pins the schedule '0 1 * * *', the 'sleep $(shuf -i 0-18000 -n 1)'
# random delay, or the '/usr/bin/pveupdate' command against THIS file
# (tests/test-pve-manager-sysv-patches.sh pins the same schedule string,
# but against the patched upstream tree's debian/pve-manager.cron.d, not
# the fork's own cron/pve-daily-update). So this is the behavioural guard;
# it pins by FULL PATH + md5 and never edits test-init-scripts.sh (it
# stays an rc=0 neighbour).
#
# Pins on the target (never edited):
# - the job line matches '^0 1 \* \* \* root ' (minute 0 / hour 1 / every
#   day / user root) and is exactly
#   '0 1 * * * root sleep $(shuf -i 0-18000 -n 1); /usr/bin/pveupdate';
# - the shuf range '-i 0-18000' (the RandomizedDelaySec=5h stand-in, in
#   seconds) and the '/usr/bin/pveupdate' executable are present;
# - ZERO systemd: no systemctl/systemd/sd_notify/journalctl text anywhere;
#   no OnCalendar text on the ACTIVE (non-comment) lines - the timer's
#   semantics are re-expressed in the cron time fields + the sleep, while
#   the header comment may only name OnCalendar to explain what it
#   replaces (that is what the md5-pinned file's comment says);
# - md5 pinned (becef52413a0d2c3b950d2df8bb2e564), re-checked after every
#   tamper.
#
# Two tamper self-tests on scratch COPIES under build/ (gitignored, /tmp
# unused, removed at the end; target untouched, md5 re-checked after):
# (a) a copy whose minute field is '2' instead of '0' -> the '^0 1'
#     schedule pin FAILS (rc=1);
# (b) a copy whose command drops 'sleep $(shuf ...)' -> the shuf-range
#     pin FAILS while the /usr/bin/pveupdate pin still passes (no
#     collateral).
# Both fail; the guard is non-vacuous.
#
# Offline: no crontab install, no apt, no network, ZERO systemd.
set -euo pipefail

cd "$(dirname "$0")/.."

cron="cron/pve-daily-update"
md5_cron="becef52413a0d2c3b950d2df8bb2e564"
root="build/test-pve-daily-update-cron"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$cron" ] || { echo "FAIL: missing target: $cron"; exit 1; }

# --- md5-pin the target (full path; only the structural lint covers it) ----
pin_md5() {
  if ! md5sum "$cron" | grep -q "$md5_cron"; then
    echo "FAIL: $cron md5 changed (expected $md5_cron)"
    md5sum "$cron"
    return 1
  fi
}

if ! pin_md5; then
  exit 1
fi

# --- the behavioural pins, as functions so the tamper self-tests can run
#     them against scratch COPIES (the same checks, same file argument) ----
pin_schedule() { grep -qE -- '^0 1 \* \* \* root ' "$1"; }
pin_shuf_range() { grep -qF -- '-i 0-18000' "$1"; }
pin_command() { grep -qF -- '/usr/bin/pveupdate' "$1"; }

# the pins hold on the real target (non-vacuous baseline)
if ! pin_schedule "$cron"; then
  err "$cron job line does not match '^0 1 * * * root ' (minute 0 / hour 1 / every day / user root)"
fi
if ! pin_shuf_range "$cron"; then
  err "$cron lacks the shuf range '-i 0-18000' (the RandomizedDelaySec=5h stand-in)"
fi
if ! pin_command "$cron"; then
  err "$cron lacks the '/usr/bin/pveupdate' executable"
fi

# the command after the user field, and the full job line, pinned exactly
if ! grep -qF -- 'sleep $(shuf -i 0-18000 -n 1); /usr/bin/pveupdate' "$cron"; then
  err "$cron command is not 'sleep \$(shuf -i 0-18000 -n 1); /usr/bin/pveupdate'"
fi
if ! grep -qxF -- '0 1 * * * root sleep $(shuf -i 0-18000 -n 1); /usr/bin/pveupdate' "$cron"; then
  err "$cron job line is not exactly '0 1 * * * root sleep \$(shuf -i 0-18000 -n 1); /usr/bin/pveupdate'"
fi

# exactly one active (non-comment, non-blank) job line
active="$(grep -vE '^[[:space:]]*(#|$)' "$cron" | wc -l)"
if [ "$active" -ne 1 ]; then
  err "$cron carries $active active job lines, expected 1"
fi

# ZERO systemd: no systemctl/systemd/sd_notify/journalctl text anywhere...
if grep -qiE 'systemctl|systemd|sd_notify|journalctl' "$cron"; then
  err "$cron carries systemd-text (systemctl/systemd/sd_notify/journalctl)"
fi
# ...and no OnCalendar text on the ACTIVE lines: the schedule is re-expressed
# in the cron time fields + the sleep; only the explanatory header comment may
# name the timer semantics it replaces (the comment is part of the md5-pinned
# file; test-init-scripts.sh's lint ignores comment lines the same way).
if grep -vE '^[[:space:]]*#' "$cron" | grep -qF -- 'OnCalendar'; then
  err "$cron active lines carry OnCalendar text instead of cron time fields"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: cron/pve-daily-update pins '0 1 * * * root sleep \$(shuf -i 0-18000 -n 1); /usr/bin/pveupdate' (daily 01:00 + random delay up to 5h, user root, ZERO systemd)"

# --- tamper self-tests on scratch COPIES (target untouched) ---------------
rm -rf "$root"
mkdir -p "$root"

# (a) minute field '2' instead of '0' -> the '^0 1' schedule pin FAILS
sed 's|^0 1 |2 1 |' "$cron" > "$root/cron-tamper-a"
if ! grep -qE -- '^2 1 \* \* \* root ' "$root/cron-tamper-a"; then
  err "tamper A did not move the minute field off 0"
fi
if pin_schedule "$root/cron-tamper-a"; then
  err "tamper A: the '^0 1' schedule pin is vacuous (tampered copy still passes it)"
else
  if ! pin_shuf_range "$root/cron-tamper-a" || ! pin_command "$root/cron-tamper-a"; then
    err "tamper A collaterally broke the shuf-range or command pin"
  fi
  echo "OK: tamper A (minute field '2' instead of '0') makes the '^0 1' schedule pin fail"
fi

# (b) command drops 'sleep $(shuf -i 0-18000 -n 1); ' -> the shuf-range pin FAILS
sed 's|sleep \$(shuf -i 0-18000 -n 1); ||' "$cron" > "$root/cron-tamper-b"
if grep -qF -- 'shuf' "$root/cron-tamper-b"; then
  err "tamper B did not drop the sleep \$(shuf ...) stand-in"
fi
if pin_shuf_range "$root/cron-tamper-b"; then
  err "tamper B: the shuf-range pin is vacuous (tampered copy still passes it)"
else
  if ! grep -qE -- '^0 1 \* \* \* root ' "$root/cron-tamper-b" || ! pin_command "$root/cron-tamper-b"; then
    err "tamper B collaterally broke the schedule or command pin"
  fi
  echo "OK: tamper B (command drops the sleep \$(shuf ...) stand-in) makes the shuf-range pin fail"
fi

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
echo "OK: pve-daily-update cron guard (tests/test-pve-daily-update-cron.sh)"
