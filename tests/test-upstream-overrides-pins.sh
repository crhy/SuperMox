#!/usr/bin/env bash
# Offline guard for config/upstream-overrides.txt: the THIRTEEN pinned upstream
# commits that pin each forked component to the version Proxmox's trixie repo
# ships (milestone 1: "build each component at the version Proxmox's trixie repo
# ships").
#
# scripts/check-overrides.sh (read it, NEVER edit it) takes the file as its $1
# and, per line, FAILs on a bad format (an extra field), a missing "# reason",
# or a commit that is not 40 hex; it SKIPs when the local clone is absent
# (upstream/pxvirt/packages/<comp>/<comp>) and only THEN compares versions. So
# check-overrides.sh format-checks whatever file it is given but NEVER pins the
# SHIPPED entry set: the thirteen component->url->commit pins are the unpinned
# contract. tests/test-check-overrides.sh copies the file into a malformed-line
# fixture and checks FAIL on a bad line + pass on the real file; it never pins
# the thirteen commits or the component set. This guard pins the entry set, the
# exact 40-hex commits, the git URLs and the "# reason" contract, and drives the
# REAL (unmodified) script on scratch COPIES to prove the guard is non-vacuous.
# It never edits scripts/check-overrides.sh or tests/test-check-overrides.sh
# (the latter stays an rc=0 neighbour).
#
# Pins on the target (never edited):
# - md5 pinned (9435f3573ab7e8e9980adb81a1d2ed20), re-checked after every tamper;
# - EXACTLY thirteen active (non-comment, non-blank) lines;
# - the component set is EXACTLY the thirteen names (no more, no fewer);
# - every active line matches <comp> <https url> <40-hex>  # <reason> with the
#   two spaces before "#";
# - all thirteen lines text-pinned VERBATIM (component, git URL, exact 40-hex
#   commit and the "# reason"), so any drift in a pinned upstream commit fails.
#
# Behaviour with the REAL scripts/check-overrides.sh on the SHIPPED file (exit 0,
# no FAIL line, thirteen OK-or-SKIP lines) and on three scratch COPIES under the
# gitignored build/test-upstream-overrides-pins/ (target untouched, md5 re-checked
# after each): (a) one line's "# reason" stripped (the "#" kept) -> that component
# reports FAIL missing "# reason", exit 1; (b) one commit truncated to 39 hex ->
# FAIL commit not 40-hex, exit 1; (c) an extra field on one line -> FAIL bad
# format, exit 1. All three measured; the guard is non-vacuous.
#
# Offline: no apt/network/root, no whole tests/test-*.sh loop (rule 14), ZERO
# systemd additions; bash -n + shellcheck -S warning clean; /tmp unused; scratch
# removed at the end.
set -euo pipefail

cd "$(dirname "$0")/.."

script="scripts/check-overrides.sh"
target="config/upstream-overrides.txt"
md5_target="9435f3573ab7e8e9980adb81a1d2ed20"
root="build/test-upstream-overrides-pins"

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

# --- text-pin all thirteen lines VERBATIM (comp, url, 40-hex commit, reason) --
lines=(
  'proxmox-perl-rs https://git.proxmox.com/git/proxmox-perl-rs c6b798f72a7e9f1063d75b144835d63781006ef4  # pve-rs 0.15.3, matches Proxmox'"'"'s current crates'
  'pve-common https://git.proxmox.com/git/pve-common.git 1fc3a09b6456c487d37e602fcd85b7082a32bc50  # 9.2.5, as in Proxmox'"'"'s trixie repo'
  'pve-cluster https://git.proxmox.com/git/pve-cluster.git 66c87e0e7587a247f879f6f59e3bb5f3dd008e1f  # 9.1.7, as in Proxmox'"'"'s trixie repo'
  'pve-access-control https://git.proxmox.com/git/pve-access-control.git dff26b458651b4e1141ff0a41a296d2904b16228  # 9.1.2, as in Proxmox'"'"'s trixie repo'
  'pve-guest-common https://git.proxmox.com/git/pve-guest-common.git 191c23e385e5dbed1938b2d1d322196831ef9331  # 6.0.5, as in Proxmox'"'"'s trixie repo'
  'pve-storage https://git.proxmox.com/git/pve-storage.git 75b36a49f57fa7119a45bb69118c8c6eb58102d7  # 9.1.13, as in Proxmox'"'"'s trixie repo'
  'pve-firewall https://git.proxmox.com/git/pve-firewall.git 9480dd1739669a1abb3551d42922c2691967ea8f  # 6.0.6, as in Proxmox'"'"'s trixie repo'
  'pve-container https://git.proxmox.com/git/pve-container.git 7d99e4982438de5b2262a36ef2a32c0f48227ad2  # 6.1.15, as in Proxmox'"'"'s trixie repo'
  'pve-ha-manager https://git.proxmox.com/git/pve-ha-manager.git c73364c19d5317e6df5bb1c1b727d080a5e897ef  # 5.2.5, as in Proxmox'"'"'s trixie repo'
  'qemu-server https://git.proxmox.com/git/qemu-server.git 71ea0ac7192bb935f63cb64beb59e87d6cecd3bf  # 9.2.13, as in Proxmox'"'"'s trixie repo'
  'pve-manager https://git.proxmox.com/git/pve-manager.git 66bc407c6d90a67aa15caed394bb294af174b6e1  # 9.2.24, as in Proxmox'"'"'s trixie repo'
  'proxmox-ve https://git.proxmox.com/git/proxmox-ve.git 339b52bbec418a0978c187b1e95eea5b098b9322  # 9.2.0, as in Proxmox'"'"'s trixie repo'
  'librados2-perl https://git.proxmox.com/git/librados2-perl.git a9f0d562b20b47d51e2271f05541da494eb39e36  # 1.5.1, as in Proxmox'"'"'s trixie repo; Proxmox'"'"'s build is tied to Perl 5.40'
)
for line in "${lines[@]}"; do
  if ! grep -qxF -- "$line" "$target"; then
    err "$target line missing or not verbatim: $line"
  fi
done

# --- exactly thirteen active (non-comment, non-blank) lines ------------------
active="$(grep -vE '^[[:space:]]*(#|$)' "$target" | wc -l)"
if [ "$active" -ne 13 ]; then
  err "$target carries $active active lines, expected exactly 13"
fi

# --- the component set is EXACTLY the thirteen names (no more, no fewer) -----
want_comps='proxmox-perl-rs
pve-common
pve-cluster
pve-access-control
pve-guest-common
pve-storage
pve-firewall
pve-container
pve-ha-manager
qemu-server
pve-manager
proxmox-ve
librados2-perl'
got_comps="$(
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    [ -n "$line" ] || continue
    case "$line" in '#'*) continue ;; esac
    printf '%s\n' "${line%% *}"
  done < "$target" | sort
)"
want_comps="$(printf '%s\n' "$want_comps" | sort)"
if [ "$got_comps" != "$want_comps" ]; then
  err "$target component set is not exactly the thirteen names:"
  diff <(printf '%s\n' "$want_comps") <(printf '%s\n' "$got_comps") || true
fi

# --- every active line matches <comp> <https url> <40-hex>  # <reason> -------
# two spaces before "#"; 40-hex commit; non-empty reason.
if grep -vE '^[[:space:]]*(#|$)' "$target" | grep -vqE '^[a-z0-9-]+ https://[^[:space:]]+ [0-9a-fA-F]{40}  # .+$'; then
  err "$target carries an active line that is not '<comp> <https url> <40-hex>  # <reason>' (two spaces before '#')"
fi
matched="$(grep -cE '^[a-z0-9-]+ https://[^[:space:]]+ [0-9a-fA-F]{40}  # .+$' "$target")"
if [ "$matched" -ne 13 ]; then
  err "$target carries $matched format-valid lines, expected 13"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/upstream-overrides.txt pins thirteen verbatim component->url->commit entries with reasons"

# --- the REAL script on the SHIPPED file: exit 0, no FAIL, 13 OK-or-SKIP lines
rc=0
out="$(bash "$script" "$target" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "check-overrides.sh on the shipped file exited $rc, expected 0"
  printf '%s\n' "$out"
  exit 1
fi
if printf '%s\n' "$out" | grep -q '^FAIL '; then
  err "check-overrides.sh reported a FAIL line on the shipped file"
  printf '%s\n' "$out"
  exit 1
fi
statuslines="$(printf '%s\n' "$out" | grep -cE '^(OK|WARN|SKIP) ')"
if [ "$statuslines" -ne 13 ]; then
  err "check-overrides.sh on the shipped file printed $statuslines OK/WARN/SKIP lines, expected 13"
fi
if ! pin_md5; then
  err "$target md5 changed after the shipped-file run"
  exit 1
fi
echo "OK: shipped file -> check-overrides.sh exit 0 with 13 status (OK-or-SKIP) lines and no FAIL"

# --- three scratch COPIES under gitignored build/ (target untouched) ---------
rm -rf "$root"
mkdir -p "$root"

# (a) one line's "# reason" stripped (the "#" kept) -> FAIL missing "# reason", rc 1
cp "$target" "$root/a.txt"
sed '/^pve-common /s|  # .*$|  #|' "$target" > "$root/a.txt"
rc=0
out="$(bash "$script" "$root/a.txt" 2>&1)" || rc=$?
if ! pin_md5; then
  err "$target changed during tamper (a)"
  rm -rf "$root"; exit 1
fi
if [ "$rc" -ne 1 ]; then
  err "tamper (a) reason-stripped copy exited $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qF -- 'FAIL pve-common missing "# reason"'; then
  err "tamper (a) did not report FAIL pve-common missing \"# reason\""
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (a) pve-common \"# reason\" stripped -> FAIL missing \"# reason\", exit 1 (measured)"

# (b) one commit truncated to 39 hex -> FAIL commit not 40-hex, rc 1
sed '/^pve-cluster /s|66c87e0e7587a247f879f6f59e3bb5f3dd008e1f|66c87e0e7587a247f879f6f59e3bb5f3dd008e1|' "$target" > "$root/b.txt"
rc=0
out="$(bash "$script" "$root/b.txt" 2>&1)" || rc=$?
if ! pin_md5; then
  err "$target changed during tamper (b)"
  rm -rf "$root"; exit 1
fi
if [ "$rc" -ne 1 ]; then
  err "tamper (b) 39-hex commit copy exited $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qF -- 'FAIL pve-cluster commit not 40-hex'; then
  err "tamper (b) did not report FAIL pve-cluster commit not 40-hex"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (b) pve-cluster commit truncated to 39 hex -> FAIL commit not 40-hex, exit 1 (measured)"

# (c) an extra field on one line -> FAIL bad format, rc 1
sed '/^pve-storage /s| 75b36a49f57fa7119a45bb69118c8c6eb58102d7  #| 75b36a49f57fa7119a45bb69118c8c6eb58102d7 EXTRA #|' "$target" > "$root/c.txt"
rc=0
out="$(bash "$script" "$root/c.txt" 2>&1)" || rc=$?
if ! pin_md5; then
  err "$target changed during tamper (c)"
  rm -rf "$root"; exit 1
fi
if [ "$rc" -ne 1 ]; then
  err "tamper (c) extra-field copy exited $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qF -- 'FAIL pve-storage bad format'; then
  err "tamper (c) did not report FAIL pve-storage bad format"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (c) pve-storage line with an extra field -> FAIL bad format, exit 1 (measured)"

# the real target must be untouched by every tamper
if ! pin_md5; then
  err "$target changed during the tamper tests"
  rm -rf "$root"
  exit 1
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: upstream-overrides pins guard (tests/test-upstream-overrides-pins.sh)"
