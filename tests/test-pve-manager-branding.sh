#!/usr/bin/env bash
# Offline guard for the pve-manager branding patch: patches/pve-manager/0004-branding.patch
# (md5 c8b65267b0a3182f14b1aec5b27a3b09, 226 lines).
#
# The fork renames the Proxmox product/brand to SuperMox in the web UI sources and
# drops the trademark name/logo - AGENTS.md: "Never use the 'Proxmox' name or logo
# for our branding". NO test on ANY ref references this patch (the basename
# 0004-branding.patch is referenced by zero tests; tests/test-pve-manager-sysv-
# patches.sh pins only 0001 + 0002 and tests/test-pve-manager-sources.sh only
# 0006's "Enabled: no"), so this guard pins the patch by FULL PATH + md5, never
# by basename (0004-* basenames collide across the patches/<component>/ trees).
#
# The fixtures (tests/fixtures/pve-manager-branding/pve-manager/) are the
# verbatim pre-images the patch applies to with --fuzz=0, reconstructed ONLY
# from the patch's own context/'-' lines (never by reading upstream/):
# PVE/Service/pveproxy.pm (the add_dirs block + the 'my $theme = "auto";'
# region), www/index.html.tpl (the Proxmox title + the two 128x128
# logo-128.png icon links), www/manager6/dc/Config.js (the Proxmox VE
# issuerName), www/manager6/node/StatusView.js (product: 'Proxmox VE'),
# www/manager6/storage/CephFSEdit.js + RBDEdit.js (the 'Use Proxmox VE
# managed ...' boxLabels), www/manager6/Utils.js ('Proxmox VE authentication
# server'), www/manager6/window/GuestImport.js ('... on Proxmox VE and
# imports ...'), www/manager6/window/LoginWindow.js ('Proxmox VE services
# not running?' + 'Proxmox VE Login') and www/manager6/Workspace.js ('Proxmox
# Virtual Environment' title, the two ui.update('Virtual Environment...')
# lines, the proxmoxLogoSvg/pwt logo block and html: 'Virtual Environment').
# The rebased patch also rebrands four more gettext literals, so the fixture
# carries them too: www/manager6/dc/ClusterEdit.js ('This node runs Proxmox VE
# {0}...'), www/manager6/dc/SAN.js ('...if Proxmox VE did not set it up.'),
# www/manager6/panel/GuestIdentity.js ('...node with Proxmox VE {0} or newer')
# and www/manager6/window/Migrate.js ('The selected target node runs Proxmox VE
# {0}...'). Each hunk region is padded with blank lines up to the hunk's own
# old-start line so every hunk matches at its suggested position. The
# Proxmox.NodeName identifier in Config.js's ${...} is KEPT by the patch (only
# the literal prefix renames), so this guard pins the display literals, not that
# variable. No upstream checkout, no perl/js execution (text pins only), no
# network, ZERO systemd.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-manager/0004-branding.patch"
md5_1="c8b65267b0a3182f14b1aec5b27a3b09"
fixtures="tests/fixtures/pve-manager-branding/pve-manager"
root="build/test-pve-manager-branding"
tree="$root/tree"

ppm="$tree/PVE/Service/pveproxy.pm"
tpl="$tree/www/index.html.tpl"
cfg="$tree/www/manager6/dc/Config.js"
stv="$tree/www/manager6/node/StatusView.js"
cfs="$tree/www/manager6/storage/CephFSEdit.js"
rbd="$tree/www/manager6/storage/RBDEdit.js"
utl="$tree/www/manager6/Utils.js"
gim="$tree/www/manager6/window/GuestImport.js"
lw="$tree/www/manager6/window/LoginWindow.js"
wsp="$tree/www/manager6/Workspace.js"
ce="$tree/www/manager6/dc/ClusterEdit.js"
san="$tree/www/manager6/dc/SAN.js"
gi="$tree/www/manager6/panel/GuestIdentity.js"
mig="$tree/www/manager6/window/Migrate.js"

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$p1" ] || { echo "FAIL: patch missing: $p1"; exit 1; }
for f in PVE/Service/pveproxy.pm www/index.html.tpl www/manager6/dc/Config.js \
         www/manager6/dc/ClusterEdit.js www/manager6/dc/SAN.js \
         www/manager6/node/StatusView.js www/manager6/storage/CephFSEdit.js \
         www/manager6/storage/RBDEdit.js www/manager6/Utils.js \
         www/manager6/panel/GuestIdentity.js \
         www/manager6/window/GuestImport.js www/manager6/window/LoginWindow.js \
         www/manager6/window/Migrate.js www/manager6/Workspace.js; do
  [ -f "$fixtures/$f" ] || { echo "FAIL: fixture missing: $fixtures/$f"; exit 1; }
done

# the shipped patch must be byte-identical (full path + md5, never basename)
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"
  md5sum "$p1"
  exit 1
fi

# fresh scratch tree: the fixture files at the paths the patch carries
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/PVE/Service" "$t/www/manager6/dc" "$t/www/manager6/node" \
           "$t/www/manager6/panel" "$t/www/manager6/storage" "$t/www/manager6/window"
  cp "$fixtures/PVE/Service/pveproxy.pm" "$t/PVE/Service/pveproxy.pm"
  cp "$fixtures/www/index.html.tpl" "$t/www/index.html.tpl"
  cp "$fixtures/www/manager6/dc/Config.js" "$t/www/manager6/dc/Config.js"
  cp "$fixtures/www/manager6/dc/ClusterEdit.js" "$t/www/manager6/dc/ClusterEdit.js"
  cp "$fixtures/www/manager6/dc/SAN.js" "$t/www/manager6/dc/SAN.js"
  cp "$fixtures/www/manager6/node/StatusView.js" "$t/www/manager6/node/StatusView.js"
  cp "$fixtures/www/manager6/panel/GuestIdentity.js" "$t/www/manager6/panel/GuestIdentity.js"
  cp "$fixtures/www/manager6/storage/CephFSEdit.js" "$t/www/manager6/storage/CephFSEdit.js"
  cp "$fixtures/www/manager6/storage/RBDEdit.js" "$t/www/manager6/storage/RBDEdit.js"
  cp "$fixtures/www/manager6/Utils.js" "$t/www/manager6/Utils.js"
  cp "$fixtures/www/manager6/window/GuestImport.js" "$t/www/manager6/window/GuestImport.js"
  cp "$fixtures/www/manager6/window/LoginWindow.js" "$t/www/manager6/window/LoginWindow.js"
  cp "$fixtures/www/manager6/window/Migrate.js" "$t/www/manager6/window/Migrate.js"
  cp "$fixtures/www/manager6/Workspace.js" "$t/www/manager6/Workspace.js"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0 < "$p" ) 2>&1
}

need() {
  local desc="$1" file="$2"; shift 2
  if ! grep -qF -e "$@" -- "$file"; then
    err "patched text missing: $desc"
  fi
}

absent() {
  local desc="$1" file="$2"; shift 2
  if grep -qF -e "$@" -- "$file"; then
    err "patched text present: $desc"
  fi
}

# --- the fixture proves the Proxmox display literals were there -----------------
if ! grep -qF -- 'my $theme = "auto";' "$fixtures/PVE/Service/pveproxy.pm"; then
  err "fixture pveproxy.pm does not even carry the original my \$theme = \"auto\" line"
fi
for lit in '<title>[% nodename %] - Proxmox Virtual Environment</title>' \
           '<link rel="icon" sizes="128x128" href="/pve2/images/logo-128.png" />' \
           '<link rel="apple-touch-icon" sizes="128x128" href="/pve2/images/logo-128.png" />'; do
  if ! grep -qF -- "$lit" "$fixtures/www/index.html.tpl"; then
    err "fixture index.html.tpl does not even carry the original $lit line"
  fi
done
if ! grep -qF -- 'issuerName: `Proxmox VE - ${PVE.ClusterName || Proxmox.NodeName}`,' \
     "$fixtures/www/manager6/dc/Config.js"; then
  err "fixture Config.js does not even carry the original Proxmox VE issuerName line"
fi
if ! grep -qF -- "product: 'Proxmox VE'," "$fixtures/www/manager6/node/StatusView.js"; then
  err "fixture StatusView.js does not even carry the original product: 'Proxmox VE' line"
fi
if ! grep -qF -- "boxLabel: gettext('Use Proxmox VE managed hyper-converged cephFS')," \
     "$fixtures/www/manager6/storage/CephFSEdit.js"; then
  err "fixture CephFSEdit.js does not even carry the original Proxmox VE cephFS boxLabel"
fi
if ! grep -qF -- "boxLabel: gettext('Use Proxmox VE managed hyper-converged ceph pool')," \
     "$fixtures/www/manager6/storage/RBDEdit.js"; then
  err "fixture RBDEdit.js does not even carry the original Proxmox VE ceph pool boxLabel"
fi
if ! grep -qF -- "name: 'Proxmox VE authentication server'," "$fixtures/www/manager6/Utils.js"; then
  err "fixture Utils.js does not even carry the original Proxmox VE authentication server name"
fi
if ! grep -qF -- "'Starts a previously stopped VM on Proxmox VE and imports the disks in the background.'," \
     "$fixtures/www/manager6/window/GuestImport.js"; then
  err "fixture GuestImport.js does not even carry the original '... on Proxmox VE and imports ...' line"
fi
for lit in "'Connection failure. Network error or Proxmox VE services not running?'," \
           "title: gettext('Proxmox VE Login'),"; do
  if ! grep -qF -- "$lit" "$fixtures/www/manager6/window/LoginWindow.js"; then
    err "fixture LoginWindow.js does not even carry the original $lit line"
  fi
done
for lit in "title: 'Proxmox Virtual Environment'," \
           "ui.update('Virtual Environment ' + PVE.VersionInfo.version);" "ui.update('Virtual Environment');" \
           "xtype: 'proxmoxLogoSvg'," "prefix: 'pwt'," "html: 'Virtual Environment',"; do
  if ! grep -qF -- "$lit" "$fixtures/www/manager6/Workspace.js"; then
    err "fixture Workspace.js does not even carry the original $lit line"
  fi
done
# the rebased patch also rebrands four more gettext literals; each fixture must
# still carry the original Proxmox VE form the patch replaces
for pair in \
  "www/manager6/dc/ClusterEdit.js|This node runs Proxmox VE {0}, but the newest cluster node runs Proxmox VE {1}." \
  "www/manager6/dc/SAN.js|if Proxmox VE did not set it up." \
  "www/manager6/panel/GuestIdentity.js|on a node with Proxmox VE {0} or newer" \
  "www/manager6/window/Migrate.js|The selected target node runs Proxmox VE {0}, but keeping the guest identity"; do
  rel="${pair%%|*}"; lit="${pair#*|}"
  if ! grep -qF -- "$lit" "$fixtures/$rel"; then
    err "fixture $rel does not even carry the original $lit line"
  fi
done

# --- the patch applies to the fixture with --fuzz=0 -----------------------------
rm -rf "$root"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: $p1 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi

# --- the patched tree carries NO Proxmox display literal (AGENTS.md trademark) --
for bad in 'Proxmox VE' 'Proxmox Virtual Environment' 'Virtual Environment' \
           'proxmoxLogoSvg' 'logo-128.png' "prefix: 'pwt'" 'my $theme = "auto";'; do
  if grep -rqF -- "$bad" "$tree"; then
    err "patched tree still carries the display literal $bad"
  fi
done

# --- the patched tree carries every SuperMox literal ----------------------------
need "the supermox add_dirs entry" "$ppm" \
  "add_dirs(\$dirs, '/supermox/' => '/usr/share/supermox-ui/images/');"
need "the supermox-dark default theme" "$ppm" 'my $theme = "supermox-dark";'
n="$(grep -cF -- "'/supermox/' => '/usr/share/supermox-ui/images/'" "$ppm")"
if [ "$n" -ne 1 ]; then
  err "patched pveproxy.pm carries $n supermox add_dirs entries, expected 1"
fi
need "the SuperMox title" "$tpl" '<title>[% nodename %] - SuperMox</title>'
absent "a 128x128 icon link survived" "$tpl" 'sizes="128x128"'
need "the SuperMox icon link" "$tpl" '<link rel="icon" sizes="256x256" href="/supermox/logo.png" />'
need "the SuperMox apple-touch-icon link" "$tpl" \
  '<link rel="apple-touch-icon" sizes="256x256" href="/supermox/logo.png" />'
n="$(grep -cF -- 'sizes="256x256" href="/supermox/logo.png"' "$tpl")"
if [ "$n" -ne 2 ]; then
  err "patched index.html.tpl carries $n /supermox/logo.png icon links, expected 2"
fi
need "the SuperMox issuerName keeps the Proxmox.NodeName identifier" "$cfg" \
  'issuerName: `SuperMox - ${PVE.ClusterName || Proxmox.NodeName}`,'
n="$(grep -cF -- 'Proxmox.NodeName' "$cfg")"
if [ "$n" -ne 1 ]; then
  err "patched Config.js carries $n Proxmox.NodeName identifiers, expected 1 (the patch keeps the variable)"
fi
need "the SuperMox product" "$stv" "product: 'SuperMox',"
need "the SuperMox cephFS boxLabel" "$cfs" \
  "boxLabel: gettext('Use SuperMox managed hyper-converged cephFS'),"
need "the SuperMox ceph pool boxLabel" "$rbd" \
  "boxLabel: gettext('Use SuperMox managed hyper-converged ceph pool'),"
need "the SuperMox authentication server name" "$utl" "name: 'SuperMox authentication server',"
need "the SuperMox import gettext" "$gim" \
  "'Starts a previously stopped VM on SuperMox and imports the disks in the background.',"
need "the SuperMox connection-failure gettext" "$lw" \
  "'Connection failure. Network error or SuperMox services not running?',"
need "the SuperMox Login title" "$lw" "title: gettext('SuperMox Login'),"
need "the SuperMox Workspace title" "$wsp" "title: 'SuperMox',"
need "the SuperMox version update" "$wsp" "ui.update('SuperMox ' + PVE.VersionInfo.version);"
need "the bare SuperMox update" "$wsp" "ui.update('SuperMox');"
need "the img logo xtype" "$wsp" "xtype: 'img',"
need "the /supermox/logo.png src" "$wsp" "src: '/supermox/logo.png',"
need "the height: 30 logo" "$wsp" "height: 30,"
need "the SuperMox html" "$wsp" "html: 'SuperMox',"
need "the SuperMox ClusterEdit version string" "$ce" \
  "'This node runs SuperMox {0}, but the newest cluster node runs SuperMox {1}.',"
need "the SuperMox SAN unmanaged string" "$san" "if SuperMox did not set it up."
need "the SuperMox GuestIdentity pending string" "$gi" \
  "'Assigned with the next configuration change on a node with SuperMox {0} or newer',"
need "the SuperMox Migrate target-node string" "$mig" \
  "'The selected target node runs SuperMox {0}, but keeping the guest identity requires {1} or newer. Upgrade the target node first.',"
n="$(grep -cF -- "ui.update('SuperMox" "$wsp")"
if [ "$n" -ne 2 ]; then
  err "patched Workspace.js carries $n ui.update('SuperMox...') lines, expected 2"
fi

# --- fixture discipline ---------------------------------------------------------
# (1) applying the patch a second time must fail (--forward no-op)
rc=0
out="$(apply_patch "$tree" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "applying $p1 a second time should fail, but it succeeded"
fi

# (2) one-character context drifts (mutating a Proxmox literal) must make the
#     --fuzz=0 apply FAIL
mutate_fail() {
  local name="$1" expr="$2" rel="$3"
  prep_tree "$root/mut-$name"
  sed "$expr" "$fixtures/$rel" > "$root/mut-$name/$rel"
  local rc2=0
  out="$(apply_patch "$root/mut-$name" "$repo_root/$p1")" || rc2=$?
  if [ "$rc2" -eq 0 ]; then
    printf '%s\n' "$out"
    err "$p1 applied over a one-character-mutated $rel (--fuzz=0 should refuse)"
  fi
}
mutate_fail ppm 's@theme = "auto"@thene = "auto"@' PVE/Service/pveproxy.pm
mutate_fail tpl 's@Proxmox Virtual Environment@Proxmox Virtual Bnvironment@' www/index.html.tpl
mutate_fail cfg 's@Proxmox VE - @Proxmox Ve - @' www/manager6/dc/Config.js
mutate_fail stv "s@product: 'Proxmox VE'@product: 'Proxnmx VE'@" www/manager6/node/StatusView.js
mutate_fail cfs 's@Proxmox VE managed@Proxmox VE manged@' www/manager6/storage/CephFSEdit.js
mutate_fail rbd 's@Proxmox VE managed@Proxmox VX managed@' www/manager6/storage/RBDEdit.js
mutate_fail utl 's@Proxmox VE auth@Proxmox VE ath@' www/manager6/Utils.js
mutate_fail gim 's@on Proxmox VE and@on Proxmox VX and@' www/manager6/window/GuestImport.js
mutate_fail lw 's@Proxmox VE services@Proxmox VX services@' www/manager6/window/LoginWindow.js
mutate_fail wsp 's@proxmoxLogoSvg@proxrnimoxLogoSvg@' www/manager6/Workspace.js
mutate_fail ce 's@node runs Proxmox VE@node runs Proxmox VX@' www/manager6/dc/ClusterEdit.js
mutate_fail san 's@if Proxmox VE did@if Proxmox VX did@' www/manager6/dc/SAN.js
mutate_fail gi 's@node with Proxmox VE@node with Proxmox VX@' www/manager6/panel/GuestIdentity.js
mutate_fail mig 's@target node runs Proxmox VE@target node runs Proxmox VX@' www/manager6/window/Migrate.js

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch applies to the pinned fixture and pins the SuperMox rebrand (no Proxmox VE / Proxmox Virtual Environment / Virtual Environment display literal, no proxmoxLogoSvg / logo-128.png / prefix: 'pwt' / my \$theme = \"auto\" remnant, the supermox add_dirs entry + supermox-dark theme, the 256x256 /supermox/logo.png icon links, the SuperMox issuerName keeping the Proxmox.NodeName identifier, the StatusView product + boxLabel x2 + authentication-server + import + connection-failure + Login + Workspace title literals, the ClusterEdit + SAN + GuestIdentity + Migrate gettext rebrand strings, the img + /supermox/logo.png + height: 30 logo block and two SuperMox ui.update lines)"

# --- tamper self-tests: the pins are non-vacuous (the real patch untouched) -----
# (a) a copy of 0004 whose index.html.tpl hunk 'adds' the very Proxmox title it
#     deletes (+ line rewritten identical to the - line, counts unchanged, a
#     no-op conversion) -> zero-fuzz apply still succeeds, so the tree keeps the
#     'Proxmox Virtual Environment' title and the SuperMox-title pin must FAIL
#     on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+    <title>[% nodename %] - SuperMox</title>\n'
assert src.count(old) == 1, 'SuperMox title + line not found in 0004'
new = src.replace(old, '+    <title>[% nodename %] - Proxmox Virtual Environment</title>\n')
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (0004 restoring the Proxmox Virtual Environment title) should still apply, but it failed (exit $rc)"
elif grep -qF -- '<title>[% nodename %] - Proxmox Virtual Environment</title>' "$root/tA/www/index.html.tpl" && \
     ! grep -qF -- '<title>[% nodename %] - SuperMox</title>' "$root/tA/www/index.html.tpl"; then
  echo "OK: tamper A (0004 without the title conversion) applies but the SuperMox-title pin fails"
else
  err "tamper A: SuperMox-title pin is vacuous (the Proxmox title did not reappear)"
fi

# (b) a copy of 0004 whose pveproxy.pm hunk 'adds' the very theme line it
#     deletes (+ line rewritten identical to the - line, counts unchanged) ->
#     zero-fuzz apply still succeeds, so the tree keeps my $theme = "auto" and
#     the supermox-dark pin must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p1" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+    my $theme = "supermox-dark";\n'
assert src.count(old) == 1, 'supermox-dark theme + line not found in 0004'
new = src.replace(old, '+    my $theme = "auto";\n')
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (0004 restoring the auto theme) should still apply, but it failed (exit $rc)"
elif grep -qF -- 'my $theme = "auto";' "$root/tB/PVE/Service/pveproxy.pm" && \
     ! grep -qF -- 'my $theme = "supermox-dark";' "$root/tB/PVE/Service/pveproxy.pm"; then
  echo "OK: tamper B (0004 without the theme conversion) applies but the supermox-dark pin fails"
else
  err "tamper B: supermox-dark pin is vacuous (the auto theme did not reappear)"
fi

# the real patch must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0004-branding.patch changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-manager branding patch guard (tests/test-pve-manager-branding.sh)"
