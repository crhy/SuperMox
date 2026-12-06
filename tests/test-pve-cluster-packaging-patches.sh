#!/usr/bin/env bash
# Offline guard for the pve-cluster sysvinit/bootstrap/doc/state-dir/
# start-on-install packaging patch set: patches/pve-cluster/0002-debian-
# sysvinit.patch + 0003-bootstrap-access-control.patch + 0004-doc-depends-
# on-ipcc.patch + 0008-corosync-state-dir.patch + 0009-corosync-start-on-
# install.patch.
#
# The fixtures (tests/fixtures/pve-cluster-packaging-patches/pve-cluster/) are
# the verbatim pre-images the CURRENT set applies to with --fuzz=0,
# reconstructed ONLY from the patches' own context/'-' lines (never by reading
# upstream/): debian/control (ONE file carrying both the @@ -36,7 Depends block
# with the 'systemd,' line and the @@ -10,7 Build-Depends block with the bare
# 'libpve-access-control,' line), debian/rules (the @@ -7,7 region between %:
# and dh_missing), the top Makefile (the @@ -40,7 'lintian $(DEB)' region),
# src/PVE/Makefile (the @@ -10,21 all:/install: region and the @@ -62,6
# doc-generator region), debian/pve-cluster.dirs (the 2-line file) and
# debian/pve-cluster.postinst (the @@ -77,6 region around the 'version: 2'
# EOF heredoc block). The basenames 0002-debian-sysvinit.patch and
# 0003-bootstrap-* are shared with pve-firewall/pve-ha-manager/qemu-server
# copies, so this guard pins by FULL PATH + md5, never by basename. The five
# patches apply to ONE scratch tree in order 0002, 0003, 0004, 0008, 0009 with
# 'patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0' - no upstream
# checkout, no perl/pvecm execution (text pins only), no network, ZERO systemd
# (the systemd strings pinned are debian target names and the DROPPED lines;
# the lintian tag name mentions systemd and must survive).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p2="patches/pve-cluster/0002-debian-sysvinit.patch"
p3="patches/pve-cluster/0003-bootstrap-access-control.patch"
p4="patches/pve-cluster/0004-doc-depends-on-ipcc.patch"
p8="patches/pve-cluster/0008-corosync-state-dir.patch"
p9="patches/pve-cluster/0009-corosync-start-on-install.patch"
md5_2="1c9f7bca24c8570bcdf34ea08e5825de"
md5_3="6fc7cebfc7c35258a7235778c6645c5a"
md5_4="939bdb7e0b52f41bf9eea87b7b96c3df"
md5_8="b5d43855cc9c1543ce900953bfdd1550"
md5_9="3c3ca74c4a2eb155b228f6fe250014c2"
fixtures="tests/fixtures/pve-cluster-packaging-patches/pve-cluster"
root="build/test-pve-cluster-packaging"
tree="$root/pc"

ctl="$tree/debian/control"
rules="$tree/debian/rules"
dirs="$tree/debian/pve-cluster.dirs"
post="$tree/debian/pve-cluster.postinst"
mk="$tree/Makefile"
pve="$tree/src/PVE/Makefile"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for p in "$p2" "$p3" "$p4" "$p8" "$p9"; do
  [ -f "$p" ] || { echo "FAIL: patch missing: $p"; exit 1; }
done
for f in "$fixtures/debian/control" "$fixtures/debian/rules" \
         "$fixtures/debian/pve-cluster.dirs" "$fixtures/debian/pve-cluster.postinst" \
         "$fixtures/Makefile" "$fixtures/src/PVE/Makefile"; do
  [ -f "$f" ] || { echo "FAIL: fixture missing: $f"; exit 1; }
done

# the shipped set must be byte-identical (full path + md5, never basename)
pin_md5s() {
  local where="$1" rc=0
  for pair in "$p2:$md5_2" "$p3:$md5_3" "$p4:$md5_4" "$p8:$md5_8" "$p9:$md5_9"; do
    local p="${pair%%:*}" m="${pair#*:}"
    if ! md5sum "$p" | grep -q "$m"; then
      echo "FAIL: patch md5 changed $where (expected $m for $p)"
      md5sum "$p"
      rc=1
    fi
  done
  return "$rc"
}
pin_md5s "in-test" || exit 1

# fresh scratch tree: the fixture files at the paths the patches carry
prep() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian" "$t/src/PVE"
  cp "$fixtures/debian/control" "$t/debian/control"
  cp "$fixtures/debian/rules" "$t/debian/rules"
  cp "$fixtures/debian/pve-cluster.dirs" "$t/debian/pve-cluster.dirs"
  cp "$fixtures/debian/pve-cluster.postinst" "$t/debian/pve-cluster.postinst"
  cp "$fixtures/Makefile" "$t/Makefile"
  cp "$fixtures/src/PVE/Makefile" "$t/src/PVE/Makefile"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0 < "$p" ) 2>&1
}

apply_chain() {
  local t="$1" p rc=0 out
  for p in "$repo_root/$p2" "$repo_root/$p3" "$repo_root/$p4" "$repo_root/$p8" "$repo_root/$p9"; do
    rc=0
    out="$(apply_patch "$t" "$p")" || rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "FAIL: $p does not apply to the fixture with --fuzz=0 (exit $rc)"
      printf '%s\n' "$out"
      return 1
    fi
  done
  return 0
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

absent_re() {
  local desc="$1" file="$2" re="$3"
  if grep -qE -e "$re" -- "$file"; then
    err "patched text present: $desc"
  fi
}

# --- the five patches apply to the fixtures with --fuzz=0 in order -------------
rm -rf "$root"
prep "$tree"
apply_chain "$tree" || exit 1

# --- 0002: debian/control DROPS the systemd Depends line, keeps the tail ------
need "sqlite3, in the Depends block" "$ctl" 'sqlite3,'
need "the \${misc:Depends}, tail" "$ctl" '${misc:Depends},'
absent "the systemd, Depends line survived" "$ctl" 'systemd,'
if ! grep -qF -e 'systemd,' "$fixtures/debian/control"; then
  err "fixture control pre-image does not even carry the systemd, Depends line"
fi

# --- 0003: debian/control bootstraps libpve-access-control with <!nocheck> ----
need "the libpve-access-control <!nocheck> annotation" "$ctl" \
  'libpve-access-control <!nocheck>,'
need "the libpve-apiclient-perl Build-Depends neighbour" "$ctl" 'libpve-apiclient-perl,'
absent_re "the bare libpve-access-control, line survived" "$ctl" \
  '^[[:space:]]*libpve-access-control,[[:space:]]*$'
if ! grep -qE -e '^[[:space:]]*libpve-access-control,[[:space:]]*$' "$fixtures/debian/control"; then
  err "fixture control pre-image does not even carry the bare libpve-access-control, line"
fi

# --- 0002: debian/rules has an EMPTY override_dh_installsystemd and exactly ----
#     one dh_installinit -ppve-cluster --name=pve-cluster line (init script,
#     not a .service unit) before override_dh_missing
if ! grep -qxF 'override_dh_installsystemd:' "$rules"; then
  err "patched debian/rules lacks the override_dh_installsystemd target"
else
  n="$(grep -nxF 'override_dh_installsystemd:' "$rules" | head -1 | cut -d: -f1)"
  if [ -n "$(sed -n "$((n + 1))p" "$rules")" ] || \
     [ "$(sed -n "$((n + 2))p" "$rules")" != "override_dh_installinit:" ]; then
    err "override_dh_installsystemd is not an EMPTY target (next line not blank, \
next target not override_dh_installinit)"
  fi
fi
grep -qxF "$(printf '\tdh_installinit -ppve-cluster --name=pve-cluster')" "$rules" || \
  err "patched debian/rules lacks the exact dh_installinit -ppve-cluster --name=pve-cluster line"
cnt="$(grep -c 'dh_installinit -ppve-cluster --name' "$rules" || true)"
if [ "$cnt" != "1" ]; then
  err "patched debian/rules carries $cnt (not exactly 1) dh_installinit --name lines"
fi
names="$(sed -n 's/.*--name=\([^ ]*\).*/\1/p' "$rules" | sort | paste -sd' ' -)"
if [ "$names" != "pve-cluster" ]; then
  err "patched debian/rules installs init names: $names"
fi
if [ ! -f "init.d/pve-cluster" ]; then
  err "shipped init.d/pve-cluster missing: the --name pve-cluster init script has no source"
fi
absent "a .service argument survived" "$rules" '.service'
absent "a dh_installsystemd recipe survived" "$rules" 'dh_installsystemd -p'

# --- 0004: top Makefile lintian gets the systemd-unit lintian tag suppressed ---
grep -qxF "$(printf '\tlintian --suppress-tags missing-systemd-service-for-init.d-script $(DEB)')" "$mk" || \
  err "patched Makefile lacks the exact lintian --suppress-tags line"
absent_re "bare lintian \$(DEB) survived" "$mk" '^[[:space:]]*lintian \$\(DEB\)[[:space:]]*$'
need "the surviving sbuild recipe" "$mk" 'sbuild: $(DSC)'

# --- 0004: src/PVE/Makefile gates doc generation/install on DOC_OK --------------
need "the DOC_OK shell line" "$pve" \
  "DOC_OK := \$(shell perl -e 'use PVE::RPCEnvironment' 2>/dev/null && echo 1)"
grep -qxF 'all: IPCC.so Cluster/IPCConst.pm' "$pve" || \
  err "patched src/PVE/Makefile lacks the all: IPCC.so Cluster/IPCConst.pm prerequisite"
absent_re "bare all: target survived" "$pve" '^[[:space:]]*all:[[:space:]]*$'
need "the conditional install prerequisite" "$pve" \
  'install: pvecm $(SOURCES) IPCC.so $(if $(DOC_OK),pvecm.1 pvecm.bash-completion pvecm.zsh-completion datacenter.cfg.5)'
absent_re "bare install: prerequisite survived" "$pve" \
  '^install: pvecm \$\(SOURCES\) IPCC\.so pvecm\.1 '
for line in \
  '$(if $(DOC_OK),install -D pvecm.1 $(MAN)/man1/pvecm.1)' \
  '$(if $(DOC_OK),install -D datacenter.cfg.5 $(MAN)/man5/datacenter.cfg.5)' \
  '$(if $(DOC_OK),install -m 0644 -D pvecm.bash-completion $(BASHCOMPLETION)/pvecm)' \
  '$(if $(DOC_OK),install -m 0644 -D pvecm.zsh-completion $(ZSHCOMPLETION)/_pvecm)'; do
  grep -qxF "$(printf '\t%s' "$line")" "$pve" || \
    err "patched src/PVE/Makefile lacks the conditional install line: $line"
done
absent_re "bare install -D pvecm.1 line survived" "$pve" \
  '^[[:space:]]*install -D pvecm\.1 '
absent_re "bare install -D datacenter.cfg.5 line survived" "$pve" \
  '^[[:space:]]*install -D datacenter\.cfg\.5 '
absent_re "bare install -m 0644 -D pvecm.bash-completion line survived" "$pve" \
  '^[[:space:]]*install -m 0644 -D pvecm\.bash-completion '
absent_re "bare install -m 0644 -D pvecm.zsh-completion line survived" "$pve" \
  '^[[:space:]]*install -m 0644 -D pvecm\.zsh-completion '
cnt="$(grep -cF -e '$(if $(DOC_OK),' "$pve" || true)"
if [ "$cnt" != "5" ]; then
  err "patched src/PVE/Makefile carries $cnt (not 5) \$(if \$(DOC_OK),...) lines"
fi
need "the generated-docs dependency line" "$pve" \
  'generated/pvecm.1-synopsis.adoc generated/pvecm.1-opts.adoc generated/datacenter.cfg.5-synopsis.adoc generated/datacenter.cfg.5-opts.adoc pvecm.bash-completion pvecm.zsh-completion: IPCC.so Cluster/IPCConst.pm'
need "the surviving pvecm binary install" "$pve" \
  'install -D -m 0755 pvecm $(DESTDIR)/usr/bin/pvecm'
need "the surviving IPCC.so install" "$pve" 'install -D IPCC.so $(PVE_VENDORARCH)/IPCC.so'

# --- 0008: debian/pve-cluster.dirs adds the corosync state dir ------------------
if [ "$(wc -l < "$dirs")" != "3" ]; then
  err "patched debian/pve-cluster.dirs has $(wc -l < "$dirs") (not 3) lines"
fi
need "the /usr/bin dirs entry" "$dirs" '/usr/bin'
need "the /var/lib/pve-cluster dirs entry" "$dirs" '/var/lib/pve-cluster'
need "the /var/lib/corosync dirs entry" "$dirs" '/var/lib/corosync'
if [ "$(wc -l < "$fixtures/debian/pve-cluster.dirs")" != "2" ] || \
   grep -qF -e 'corosync' "$fixtures/debian/pve-cluster.dirs"; then
  err "fixture dirs pre-image is not the 2-line /usr/bin + /var/lib/pve-cluster file"
fi

# --- 0009: postinst (re)starts corosync via invoke-rc.d only, NO systemctl -----
need "the corosync log dir mkdir" "$post" 'mkdir -p /var/log/corosync'
need "the invoke-rc.d corosync restart-then-start line" "$post" \
  'invoke-rc.d corosync restart >/dev/null 2>&1 || invoke-rc.d corosync start >/dev/null 2>&1 || true'
absent "systemctl survived in the patched postinst" "$post" 'systemctl'
need "the EOF heredoc block context" "$post" '    version: 2'
need "the EOF heredoc terminator" "$post" 'EOF'
if grep -qF -e 'invoke-rc.d' -e 'mkdir -p /var/log/corosync' "$fixtures/debian/pve-cluster.postinst"; then
  err "fixture postinst pre-image already carries the corosync start block"
fi
if ! grep -qxF -e '    version: 2' -e 'EOF' "$fixtures/debian/pve-cluster.postinst"; then
  err "fixture postinst pre-image does not even carry the version: 2 EOF block"
fi

# --- fixture discipline ---------------------------------------------------------
# (1) applying any patch a second time must fail (--forward no-op)
for p in "$p2" "$p3" "$p4" "$p8" "$p9"; do
  rc=0
  out="$(apply_patch "$tree" "$repo_root/$p")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    err "applying $p a second time should fail, but it succeeded"
  fi
done

# (2) context drift must make --fuzz=0 application FAIL
prep "$root/mut-ctl"
sed 's/libqb100,/libqb101,/' "$fixtures/debian/control" > "$root/mut-ctl/debian/control"
rc=0
out="$(apply_patch "$root/mut-ctl" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated control Depends fixture (--fuzz=0 should refuse)"
fi
prep "$root/mut-bd"
sed 's/(>= 2\.0\.1)/(>= 2.1-1)/' "$fixtures/debian/control" > "$root/mut-bd/debian/control"
rc=0
out="$(apply_patch "$root/mut-bd" "$repo_root/$p3")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p3 applied over a one-character-mutated control Build-Depends fixture (--fuzz=0 should refuse)"
fi
prep "$root/mk"
sed 's/sbuild: \$(DSC)/sbuild: $(DSCX)/' "$fixtures/Makefile" > "$root/mk/Makefile"
rc=0
out="$(apply_patch "$root/mk" "$repo_root/$p4")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p4 applied over a one-character-mutated top Makefile fixture (--fuzz=0 should refuse)"
fi
prep "$root/mk-pve"
sed 's/%\.bash-completion:/%.bash-completionx:/' "$fixtures/src/PVE/Makefile" > "$root/mk-pve/src/PVE/Makefile"
rc=0
out="$(apply_patch "$root/mk-pve" "$repo_root/$p4")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p4 applied over a one-character-mutated src/PVE/Makefile fixture (--fuzz=0 should refuse)"
fi
prep "$root/mut-dirs"
sed 's|/var/lib/pve-cluster|/var/lib/pve-clusterx|' "$fixtures/debian/pve-cluster.dirs" \
  > "$root/mut-dirs/debian/pve-cluster.dirs"
rc=0
out="$(apply_patch "$root/mut-dirs" "$repo_root/$p8")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p8 applied over a one-character-mutated dirs fixture (--fuzz=0 should refuse)"
fi
prep "$root/mut-post"
sed 's/version: 2/version: 3/' "$fixtures/debian/pve-cluster.postinst" \
  > "$root/mut-post/debian/pve-cluster.postinst"
rc=0
out="$(apply_patch "$root/mut-post" "$repo_root/$p9")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p9 applied over a one-character-mutated EOF block fixture (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the five patches apply to the pinned fixtures and pin the sysvinit conversion (no systemd, Depends line, EMPTY override_dh_installsystemd, exactly one dh_installinit --name=pve-cluster line with no .service argument), the libpve-access-control <!nocheck> bootstrap annotation, the lintian --suppress-tags line, the DOC_OK doc-generation gate with every bare install doc line gone, the /var/lib/corosync dirs entry and the invoke-rc.d-only corosync restart/start (no systemctl)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -------
# (a) a copy of 0002 dropping the dh_installinit -ppve-cluster --name=pve-cluster
#     line (hunk new count bumped) -> zero-fuzz apply still succeeds, so the
#     --name pin itself must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p2" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = '+\tdh_installinit -ppve-cluster --name=pve-cluster\n'
assert src.count(old) == 1, "dh_installinit --name pve-cluster line not found in 0002"
out = src.replace(old, '')
assert out.count('@@ -7,7 +7,10 @@') == 1, "0002 rules hunk header not found"
out = out.replace('@@ -7,7 +7,10 @@', '@@ -7,7 +7,9 @@')
open(sys.argv[2], 'w').write(out)
PY
prep "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A (0002 without the --name pve-cluster line) should still apply, but it failed (exit $rc)"
elif grep -qxF "$(printf '\tdh_installinit -ppve-cluster --name=pve-cluster')" "$root/tA/debian/rules" || \
     [ "$(grep -c 'dh_installinit -ppve-cluster --name' "$root/tA/debian/rules" || true)" != "0" ]; then
  err "tamper A: the --name pve-cluster pin is vacuous (the dropped line still pinned)"
else
  echo "OK: tamper A (0002 without the dh_installinit --name=pve-cluster line) applies but the --name pin fails"
fi

# (b) a copy of 0009 replacing 'invoke-rc.d corosync restart' with
#     'systemctl restart corosync' (line count unchanged) -> zero-fuzz apply
#     still succeeds, so the invoke-rc.d pins themselves must FAIL there
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p9" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = 'invoke-rc.d corosync restart'
new = 'systemctl restart corosync'
assert src.count(old) == 1, "invoke-rc.d corosync restart not found once in 0009"
out = src.replace(old, new)
assert out.count('\n') == src.count('\n'), "tamper B changed the line count"
open(sys.argv[2], 'w').write(out)
PY
prep "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B (0009 with systemctl restart corosync) should still apply, but it failed (exit $rc)"
elif grep -qxF -e '  invoke-rc.d corosync restart >/dev/null 2>&1 || invoke-rc.d corosync start >/dev/null 2>&1 || true' \
        "$root/tB/debian/pve-cluster.postinst" || \
     ! grep -qF -e 'systemctl' "$root/tB/debian/pve-cluster.postinst"; then
  err "tamper B: the invoke-rc.d-only pins are vacuous (systemctl restart still survived)"
else
  echo "OK: tamper B (0009 replacing invoke-rc.d with systemctl restart corosync) applies but the invoke-rc.d pins fail"
fi

# the real five patches must be untouched by every tamper
pin_md5s "after the tamper tests" || exit 1

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-cluster sysvinit/bootstrap/doc/state-dir/start-on-install packaging patch guard (tests/test-pve-cluster-packaging-patches.sh)"
