#!/usr/bin/env bash
# Offline guard for config/systemd-allowlist.txt: the carve-outs that
# scripts/check-no-systemd.sh --source applies to scans of the source tree
# and of our debs.
#
# scripts/check-no-systemd.sh source_mode loads the shipped file as the
# SYSTEMD_ALLOWLIST_FILE default (:162), parses glob+reason (:164-185, a
# non-comment line without a "# reason" exits 2) and matches
# [[ "$rel" == $g ]] (:202). tests/test-check-no-systemd.sh covers the
# PARSER only through its own fixture files via the env override and never
# names the shipped file: a grep of tests/ for 'systemd-allowlist' returns
# none. The shipped file's ENTRIES are the unpinned contract, so this
# guard pins the entry set, the reason format and the load-bearing
# behaviour. It never edits check-no-systemd.sh or test-check-no-systemd.sh
# (the latter stays an rc=0 neighbour).
#
# Pins on the target (never edited):
# - md5 pinned (31852321783cc17752768df5c477f4b1), re-checked after every
#   tamper;
# - all active lines VERBATIM (glob + reason);
# - exactly 33 active (non-comment) lines, each carrying a "# reason";
# - exactly three deb-mode globs (entries 3-5), each containing ".deb/".
#
# Behaviour with the REAL (unmodified) script on scratch trees under
# build/ (gitignored, /tmp unused, removed at the end), fixture baseline
# via SYSTEMD_BASELINE_FILE (the precedent at tests/test-check-no-systemd.sh:83-132):
# (a) shipped allowlist + three source-tree fixtures (rel-pathed
#     pve-container/pve-container/src/test/x.service,
#     pve-container/pve-container/src/PVE/LXC/Setup/y.pm containing
#     'systemctl', rrdtool/rrdtool/debian/changelog containing a
#     systemctl mention) + baseline 0 -> ALL ALLOWED (ALLOWED 3, COUNT 0),
#     rc=0;
# (b) same fixtures with entry 6 dropped from a COPY of the allowlist
#     (SYSTEMD_ALLOWLIST_FILE pointed at the copy) -> the rrdtool
#     changelog is reported, rc=1 (entry 6 is load-bearing, the guard is
#     non-vacuous; the other two entries still ALLOWED - no collateral);
# (c) a '.deb/' fixture path
#     (librust-proxmox-systemd-dev_1.0.1-1+supermox1_amd64.deb/./usr/share/cargo/z.service)
#     is NOT allowed under --source, rc=1: the glob's literal "/./" never
#     matches the real find output of a source scan, proving the deb
#     carve-outs are deb-scan-only (the file's own comment);
# (d) a COPY whose entry 6 has its "# reason" stripped -> the parser
#     exits 2, matching the file's documented format rule.
#
# Offline: no apt/network/root, no crontab, ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."

script="scripts/check-no-systemd.sh"
target="config/systemd-allowlist.txt"
md5_target="31852321783cc17752768df5c477f4b1"
root="build/test-systemd-source-allowlist"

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

# --- text-pin all active lines VERBATIM (glob + reason) -------------------------
lines=(
  'pve-container/pve-container/src/test/*  # guest OS fixtures for container setup tests'
  'pve-container/pve-container/src/PVE/LXC/Setup/*  # configures init inside guest containers'
  'librust-proxmox-systemd-dev_*.deb/./usr/share/cargo/*  # SuperMox'\''s own copy of the proxmox-systemd crate: Rust sources only, libsystemd FFI calls replaced by stubs in src/sys.rs, no unit files, build-time -dev package'
  'librust-proxmox-systemd-dev_*.deb/./usr/share/doc/*  # package docs of that crate (name contains "systemd")'
  'supermox-tmpfiles_*.deb/./usr/bin/systemd-tmpfiles  # our own POSIX-sh tmpfiles.d processor shipped by supermox-tmpfiles; PVE tooling calls this name (same carve-out as scripts/check-no-systemd.sh image_mode)'
  'rrdtool/rrdtool/debian/changelog  # our fork'\''s changelog entry, which names the systemd unit install it removes; no systemd code, and the unit files it mentions are not built'
  'packaging/supermox-ve/etc/apt/preferences.d/supermox-origins  # names systemd packages only to pin them out of the Proxmox origin (Pin-Priority: -1); SuperMox stays sysvinit'
  'tests/test-init-*.sh  # sysvinit init.d guards: each asserts its init script runs no systemctl/sd_notify/journalctl, so the name is in the assertion'
  'tests/test-inventory-systemd.sh  # drives scripts/inventory-systemd.sh, whose job is to report systemd packages, against fixtures under build/'
  'tests/test-onion-setup.sh  # asserts scripts/supermox-onion-setup.sh writes no systemd unit and starts no systemctl timer'
  'tests/test-dhcp-client-port.sh  # asserts the isc-dhcp patch adds no systemctl/libsystemd/sd_notify/.service to the ISC client'
  'tests/test-dhcp-one-path.sh  # same negative assertion as test-dhcp-client-port.sh, for the udhcpc one-shot path'
  'tests/test-supermox-dhcp-client.sh  # same negative assertion as test-dhcp-client-port.sh, for the shipped adapter'
  'tests/test-supermox-hosts.sh  # asserts scripts/supermox-hosts writes no systemctl/sd_notify/journalctl'
  'tests/test-supermox-logpipe.sh  # asserts scripts/supermox-logpipe runs no systemctl'
  'tests/fixtures/*  # copies of the upstream files our patches rewrite, so they carry the systemctl/dh_installsystemd lines the patches remove'
  'tests/test-apt-pins.sh  # asserts the apt pins keep systemd out at -1 and name no version hold'
  'tests/test-inventory-systemd-guard.sh  # guards scripts/inventory-systemd.sh, whose job is to report systemd packages'
  'tests/test-join-e2e-net-functions.sh  # asserts the join protocol'\''s net helpers start no systemd service'
  'tests/test-pkg-librust-proxmox-systemd-dev.sh  # guards the packaging of the crate whose name contains systemd'
  'tests/test-pve-cluster-packaging-patches.sh  # asserts pve-cluster'\''s patches convert dh_installsystemd to invoke-rc.d'
  'tests/test-pve-cluster-sysvservice-callers.sh  # asserts pve-cluster calls pvesysvservice, never systemctl'
  'tests/test-pve-common-sysv-patches.sh  # asserts pve-common'\''s patches drop .journald() and the systemd bootstrap'
  'tests/test-pve-container-sysv-patches.sh  # asserts pve-container'\''s patches convert its units to sysvinit'
  'tests/test-pve-daily-update-cron.sh  # asserts the daily update cron runs no systemctl restart'
  'tests/test-pve-firewall-sysv-patches.sh  # asserts pve-firewall'\''s patches convert its units to sysvinit'
  'tests/test-pve-ha-manager-storage-packaging-patches.sh  # asserts pve-ha-manager'\''s packaging patches drop dh_installsystemd'
  'tests/test-pve-manager-sysv-patches.sh  # asserts pve-manager'\''s patches convert its units and pveupdate to sysvinit'
  'tests/test-rrdtool-sysvinit-rados-patches.sh  # asserts the rrdtool fork'\''s patches remove the rrdcached systemd unit'
  'tests/test-supermox-onion-setup.sh  # asserts scripts/supermox-onion-setup.sh starts no systemd timer'
  'tests/test-systemd-image-allowlist-content.sh  # pins the deb-scan allowlist, whose entries are systemd package names'
  'tests/test-systemd-source-allowlist.sh  # pins the source-scan allowlist, whose entries are systemd paths'
  'tests/test-tmpfiles-shim-full-contract.sh  # guards the tmpfiles.d shim that replaces systemd-tmpfiles'
)
for line in "${lines[@]}"; do
  if ! grep -qxF -- "$line" "$target"; then
    err "$target line missing or not verbatim: $line"
  fi
done

# --- exactly 33 active (non-comment) lines ----------------------------------
active="$(grep -vE '^[[:space:]]*(#|$)' "$target" | wc -l)"
if [ "$active" -ne 33 ]; then
  err "$target carries $active active lines, expected 33"
fi

# --- every active line carries a "# reason" ----------------------------------
if grep -vE '^[[:space:]]*(#|$)' "$target" | grep -vF -- '#' | grep -q .; then
  err "$target carries an active line without a '# reason'"
fi

# --- exactly three deb-mode globs (entries 3-5), each containing ".deb/" -----
deb_globs=0
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"
  [ -n "$line" ] || continue
  case "$line" in '#'*) continue ;; esac
  glob="${line%%#*}"
  case "$glob" in *'.deb/'*) deb_globs=$((deb_globs + 1)) ;; esac
done < "$target"
if [ "$deb_globs" -ne 3 ]; then
  err "$target carries $deb_globs globs containing '.deb/', expected 3"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: config/systemd-allowlist.txt pins 33 verbatim entries, each with a reason, three of them deb-mode globs"

# --- behaviour with the REAL script on scratch trees -------------------------
rm -rf "$root"
mkdir -p "$root"

baseline="$root/baseline-0.txt"
printf '0\n' > "$baseline"

# the three source-tree fixtures (rel-pathed exactly like a real scan)
s="$root/src"
mkdir -p "$s/pve-container/pve-container/src/test" \
         "$s/pve-container/pve-container/src/PVE/LXC/Setup" \
         "$s/rrdtool/rrdtool/debian"
printf '[Unit]\nDescription=fixture\n' > "$s/pve-container/pve-container/src/test/x.service"
printf 'systemctl restart fixture\n' > "$s/pve-container/pve-container/src/PVE/LXC/Setup/y.pm"
printf 'drop the systemctl enable of the rrdcacheflush unit\n' > "$s/rrdtool/rrdtool/debian/changelog"

rc=0
out="$(SYSTEMD_BASELINE_FILE="$PWD/$baseline" bash "$script" --source "$s" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: shipped allowlist + source fixtures + baseline 0 exited $rc, expected 0"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'ALLOWED 3'; then
  echo "FAIL: the three source fixtures were not all ALLOWED (expected 'ALLOWED 3')"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'COUNT 0'; then
  echo "FAIL: expected 'COUNT 0' with the shipped allowlist"
  printf '%s\n' "$out"
  fail=1
fi
if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi
echo "OK: (a) shipped allowlist + the three source fixtures + baseline 0 -> rc=0 (ALLOWED 3, COUNT 0)"

# (b) entry 6 dropped from a COPY -> the rrdtool changelog is reported, rc=1
al_no6="$root/allowlist-no-entry6.txt"
sed '/^rrdtool\/rrdtool\/debian\/changelog/d' "$target" > "$al_no6"
rc=0
out="$(SYSTEMD_BASELINE_FILE="$PWD/$baseline" SYSTEMD_ALLOWLIST_FILE="$PWD/$al_no6" bash "$script" --source "$s" 2>&1)" || rc=$?
if ! pin_md5; then
  err "the target changed during tamper (b)"
  rm -rf "$root"
  exit 1
fi
if [ "$rc" -ne 1 ]; then
  echo "FAIL: allowlist copy without entry 6 exited $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'rrdtool/rrdtool/debian/changelog'; then
  echo "FAIL: without entry 6 the rrdtool changelog was not reported"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'ALLOWED 2'; then
  echo "FAIL: tamper (b) collaterally broke entries 1-2 (expected 'ALLOWED 2')"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'COUNT 1'; then
  echo "FAIL: tamper (b) expected 'COUNT 1'"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (b) entry 6 dropped from a copy -> the rrdtool changelog is reported, rc=1 (entry 6 is load-bearing, no collateral)"

# (c) a '.deb/' fixture path is NOT allowed under --source: the glob's literal
#     "/./" can never match the find output of a source scan (deb-scan-only)
debtree="$root/debtree"
mkdir -p "$debtree/librust-proxmox-systemd-dev_1.0.1-1+supermox1_amd64.deb/./usr/share/cargo"
printf '[Unit]\nDescription=fixture\n' > "$debtree/librust-proxmox-systemd-dev_1.0.1-1+supermox1_amd64.deb/./usr/share/cargo/z.service"
rc=0
out="$(SYSTEMD_BASELINE_FILE="$PWD/$baseline" bash "$script" --source "$debtree" 2>&1)" || rc=$?
if ! pin_md5; then
  err "the target changed during tamper (c)"
  rm -rf "$root"
  exit 1
fi
if [ "$rc" -ne 1 ]; then
  echo "FAIL: '.deb/' fixture path under --source exited $rc, expected 1 (the deb carve-outs are deb-scan-only)"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'usr/share/cargo/z.service'; then
  echo "FAIL: the '.deb/' fixture z.service was not reported under --source"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'ALLOWED 0'; then
  echo "FAIL: the '.deb/' fixture was ALLOWED under --source (expected 'ALLOWED 0')"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (c) the '.deb/' path fixture is NOT allowed by --source, rc=1 (deb carve-outs are deb-scan-only)"

# (d) entry 6 with its "# reason" stripped -> the parser exits 2
al_no_reason="$root/allowlist-no-reason.txt"
sed 's|^rrdtool/rrdtool/debian/changelog.*|rrdtool/rrdtool/debian/changelog|' "$target" > "$al_no_reason"
rc=0
out="$(SYSTEMD_BASELINE_FILE="$PWD/$baseline" SYSTEMD_ALLOWLIST_FILE="$PWD/$al_no_reason" bash "$script" --source "$s" 2>&1)" || rc=$?
if ! pin_md5; then
  err "the target changed during tamper (d)"
  rm -rf "$root"
  exit 1
fi
if [ "$rc" -ne 2 ]; then
  echo "FAIL: allowlist copy with entry 6 reason stripped exited $rc, expected 2"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s' "$out" | grep -qF -- 'ERROR: allowlist line without reason: rrdtool/rrdtool/debian/changelog'; then
  echo "FAIL: reason-stripped copy did not trigger the documented 'without reason' error"
  printf '%s\n' "$out"
  fail=1
fi
echo "OK: (d) entry 6 without its '# reason' -> the parser exits 2 (the file's documented format rule)"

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
echo "OK: systemd-allowlist guard (tests/test-systemd-source-allowlist.sh)"
