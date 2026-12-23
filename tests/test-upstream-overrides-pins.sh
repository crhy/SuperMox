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
# - md5 pinned (9f5cb22af9dda7c9255b65313b36c0b9), re-checked after every tamper;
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
md5_target="9f5cb22af9dda7c9255b65313b36c0b9"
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
  'proxmox-perl-rs https://git.proxmox.com/git/proxmox-perl-rs 34cfa65acf5176fb54d6042acb1f732bc7e48c0f  # pve-rs 0.16.8, as shipped by Proxmox'"'"'s trixie repo'
  'pve-common https://git.proxmox.com/git/pve-common.git 54925b0ac565c164355f154b7f97d9cc031005cc  # 9.2.15, as shipped by Proxmox'"'"'s trixie repo'
  'pve-cluster https://git.proxmox.com/git/pve-cluster.git 2a8bc69a99a399771d746d7a76e42ab3ff75cc0e  # 9.1.17, as shipped by Proxmox'"'"'s trixie repo'
  'pve-access-control https://git.proxmox.com/git/pve-access-control.git 7596eb2310938e19cb64b61e1d0544f5eaeab264  # 9.2.3, as shipped by Proxmox'"'"'s trixie repo'
  'pve-guest-common https://git.proxmox.com/git/pve-guest-common.git 17c2695a747051d10641392c3608046046197d13  # 6.0.15, as shipped by Proxmox'"'"'s trixie repo'
  'pve-storage https://git.proxmox.com/git/pve-storage.git 3ac027fd9fcd8fdfe6bb3acb1e4b58e8cd1cfde8  # 9.1.26, as shipped by Proxmox'"'"'s trixie repo'
  'pve-firewall https://git.proxmox.com/git/pve-firewall.git 8381d964b9f1f546a6df59fe4f9975f8eca148ef  # 6.0.9, as shipped by Proxmox'"'"'s trixie repo'
  'pve-container https://git.proxmox.com/git/pve-container.git ae86a25d9f58daa0f2fa316d134d88f66f804d0d  # 6.1.28, as shipped by Proxmox'"'"'s trixie repo'
  'pve-ha-manager https://git.proxmox.com/git/pve-ha-manager.git c86bca477f4e10763c470526ca33f8e2d656593b  # 5.2.8, as shipped by Proxmox'"'"'s trixie repo'
  'qemu-server https://git.proxmox.com/git/qemu-server.git 2f13e34784c5e0fee0df5d7e9669e732f57ef359  # 9.2.24, as shipped by Proxmox'"'"'s trixie repo'
  'pve-manager https://git.proxmox.com/git/pve-manager.git 4cbab754a7da645d3da52ceb5f5276f03d38a126  # 9.3.1, as shipped by Proxmox'"'"'s trixie repo'
  'proxmox-ve https://git.proxmox.com/git/proxmox-ve.git 75f62ea5d89734fbe27920991a9e5569378c87ee  # 9.3.0, trixie ships it but the bump commit is not public; newest public master'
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
sed '/^pve-cluster /s|2a8bc69a99a399771d746d7a76e42ab3ff75cc0e|2a8bc69a99a399771d746d7a76e42ab3ff75cc0|' "$target" > "$root/b.txt"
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
sed '/^pve-storage /s| 3ac027fd9fcd8fdfe6bb3acb1e4b58e8cd1cfde8  #| 3ac027fd9fcd8fdfe6bb3acb1e4b58e8cd1cfde8 EXTRA #|' "$target" > "$root/c.txt"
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
