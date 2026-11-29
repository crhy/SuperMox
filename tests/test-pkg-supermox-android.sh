#!/usr/bin/env bash
# Offline guard for the supermox-android packaging tree:
# packaging/supermox-android/debian/{rules,control} and
# packaging/supermox-android/etc/modules-load.d/waydroid.conf.
#
# The fork's Waydroid/Lawnchair Android-layer package supplies the sysvinit
# service and the binder module config, and is pinned by ZERO test: a
# full-path grep of tests/ (excl fixtures/pycache) for
# 'supermox-android/debian' and 'supermox-android/etc/modules-load.d'
# returns NONE; tests/test-android-setup.sh guards the SETUP SCRIPT
# (scripts/supermox-android-setup.sh), NOT this package's debian/rules
# install contract or its modules-load config. So this is the first guard
# for the package; it pins by FULL PATH + md5.
#
# The guard runs the rules' mkdir/chmod/cp lines VERBATIM (extracted from
# the override_dh_auto_install recipe) against a scratch tree under
# build/test-pkg-supermox-android/ (gitignored, /tmp unused) holding
# stand-in inputs (a fake usr/sbin/supermox-android-setup and a copy of
# the real etc/modules-load.d/waydroid.conf), and asserts the two
# destinations land at
#   debian/supermox-android/usr/sbin/supermox-android-setup (mode 0755)
#   debian/supermox-android/etc/modules-load.d/waydroid.conf (mode 0644)
# Two tamper self-tests on scratch COPIES (a rules copy whose setup
# install is retargeted off /usr/sbin, a conf copy with vndbinder dropped)
# show the destination/binder pins FAIL there - the guard is non-vacuous.
# The real targets are never edited: md5s are re-checked after every tamper.
#
# Offline: no dh/dpkg-buildpackage, no apt, no waydroid/network/emulator;
# ZERO systemd (the package's service is sysvinit via
# dh_installinit --name=waydroid-container; no systemd/OnCalendar text in
# the three files).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

pkg="packaging/supermox-android"
rules="$pkg/debian/rules"
control="$pkg/debian/control"
conf="$pkg/etc/modules-load.d/waydroid.conf"
md5_rules="ad5293706a5009f82ff3bb43f68f7d1a"
md5_control="6410e391109a14ce3df6a51193e1f853"
md5_conf="d08c528e31b80f220b31f4d1c0ef8165"
root="build/test-pkg-supermox-android"

# the two install destinations, as the rules carry them
setup_dest="debian/supermox-android/usr/sbin/supermox-android-setup"
conf_dest="debian/supermox-android/etc/modules-load.d/waydroid.conf"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$rules" "$control" "$conf"; do
  [ -f "$f" ] || { echo "FAIL: missing target: $f"; exit 1; }
done

# --- md5-pin all three targets (full path; no test references them) ---------
pin_md5s() {
  local f want bad=0
  for pair in "$rules $md5_rules" "$control $md5_control" "$conf $md5_conf"; do
    f="${pair% *}" want="${pair##* }"
    if ! md5sum "$f" | grep -q "$want"; then
      echo "FAIL: $f md5 changed (expected $want)"
      md5sum "$f"
      bad=1
    fi
  done
  return "$bad"
}

if ! pin_md5s; then
  exit 1
fi

# --- text-pin the contract on the targets (never edited) --------------------
# rules: override_dh_installinit supplies the sysvinit service the upstream
# waydroid unit can not provide, and the recipe installs the setup script
# (0755) and the modules-load config (0644)
if ! grep -qxF -- 'override_dh_installinit:' "$rules"; then
  err "rules lacks the override_dh_installinit target"
fi
if ! grep -qF -- 'dh_installinit --name=waydroid-container' "$rules"; then
  err "rules does not run dh_installinit --name=waydroid-container"
fi
for dest in "$setup_dest" "$conf_dest"; do
  if ! grep -qF -- "$dest" "$rules"; then
    err "rules does not name the install destination $dest"
  fi
done
if ! grep -qF -- "chmod 0755 $setup_dest" "$rules"; then
  err "rules does not chmod 0755 $setup_dest"
fi
if ! grep -qF -- "chmod 0644 $conf_dest" "$rules"; then
  err "rules does not chmod 0644 $conf_dest"
fi

# control: Source/Package supermox-android, Architecture all, Depends
# supermox-ve and waydroid (>= 1.6.3), Recommends squashfs-tools,
# Build-Depends debhelper-compat (= 13), Rules-Requires-Root: no
grep -qxF -- 'Source: supermox-android' "$control" || err "control lacks 'Source: supermox-android'"
grep -qxF -- 'Package: supermox-android' "$control" || err "control lacks 'Package: supermox-android'"
grep -qxF -- 'Architecture: all' "$control" || err "control lacks 'Architecture: all'"
grep -qF -- 'debhelper-compat (= 13)' "$control" || err "control lacks Build-Depends debhelper-compat (= 13)"
grep -qF -- 'supermox-ve' "$control" || err "control lacks Depends supermox-ve"
grep -qF -- 'waydroid (>= 1.6.3)' "$control" || err "control lacks Depends waydroid (>= 1.6.3)"
grep -qF -- 'Recommends: squashfs-tools' "$control" || err "control lacks Recommends squashfs-tools"
grep -qxF -- 'Rules-Requires-Root: no' "$control" || err "control lacks 'Rules-Requires-Root: no'"

# waydroid.conf: binder_linux with the device arguments given at load time
if ! grep -qxF -- 'binder_linux devices=binder,hwbinder,vndbinder' "$conf"; then
  err "waydroid.conf does not pin 'binder_linux devices=binder,hwbinder,vndbinder'"
fi
if [ "$(grep -cF -- 'binder_linux' "$conf")" -ne 1 ]; then
  err "waydroid.conf carries more than one binder_linux line"
fi

# ZERO systemd: the package's service is sysvinit (dh_installinit --name,
# asserted above) and no file mentions systemd
for f in "$rules" "$control" "$conf"; do
  if grep -qiE 'systemd|OnCalendar' "$f"; then
    err "$f mentions systemd/OnCalendar"
  fi
done

# --- scratch: stand-in inputs, then the rules' install lines VERBATIM -------
# extract_install_cmds RULESFILE: the override_dh_auto_install recipe's
# mkdir/cp/chmod commands, one per line, continuations joined.
extract_install_cmds() {
  python3 - "$1" <<'PY'
import sys
raw = open(sys.argv[1]).read().split('\n')
out, i, inblock = [], 0, False
while i < len(raw):
    line = raw[i]
    i += 1
    if line.startswith('override_dh_auto_install:'):
        inblock = True
        continue
    if not inblock:
        continue
    if line.startswith('\t'):
        s = line.strip()
        while i < len(raw) and s.endswith('\\'):
            s = s[:-1].rstrip() + ' ' + raw[i].strip()
            i += 1
        if s.split(' ', 1)[0] in ('mkdir', 'cp', 'chmod'):
            out.append(s)
    else:
        inblock = False
print('\n'.join(out))
PY
}

prep_scratch() {
  local s="$1"
  rm -rf "$s"
  mkdir -p "$s/usr/sbin" "$s/etc/modules-load.d"
  # stand-in setup script: the setup script itself is not run, its bytes
  # are only a cp input for the install contract
  printf '#!/bin/sh\n# stand-in supermox-android-setup (not run)\n' > "$s/usr/sbin/supermox-android-setup"
  cp "$repo_root/$conf" "$s/etc/modules-load.d/waydroid.conf"
}

run_contract() {
  local s="$1" rulesfile="$2" script
  script="$repo_root/$s/install-contract.sh"
  extract_install_cmds "$rulesfile" > "$script"
  ( cd "$s" && bash -e "$script" ) 2>&1
}

rm -rf "$root"
prep_scratch "$root/main"
n="$(extract_install_cmds "$rules" | grep -cE '^(mkdir|cp|chmod) ')"
if [ "$n" -ne 6 ]; then
  err "rules recipe carries $n install commands, expected 6 (2 mkdir + 2 cp + 2 chmod)"
fi
rc=0
out="$(run_contract "$root/main" "$rules")" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: the rules' install lines do not run in the scratch tree (exit $rc)"
  printf '%s\n' "$out"
  rm -rf "$root"
  exit 1
fi
if ! [ -f "$root/main/$setup_dest" ] || [ "$(stat -c '%a' "$root/main/$setup_dest")" != "755" ]; then
  err "install contract did not land $setup_dest at mode 0755"
fi
if ! [ -f "$root/main/$conf_dest" ] || [ "$(stat -c '%a' "$root/main/$conf_dest")" != "644" ]; then
  err "install contract did not land $conf_dest at mode 0644"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the rules' install lines land both destinations (/usr/sbin/supermox-android-setup at mode 0755 and /etc/modules-load.d/waydroid.conf at mode 0644)"

# --- tamper self-tests on scratch COPIES (targets untouched) ----------------
# (a) a rules copy whose setup install is retargeted off /usr/sbin ->
#     the setup destination pin FAILS
sed 's|debian/supermox-android/usr/sbin|debian/supermox-android/usr/bin|g' \
  "$rules" > "$root/rules-tamper-a"
if [ "$(grep -c 'debian/supermox-android/usr/bin' "$root/rules-tamper-a")" -ne 3 ]; then
  err "tamper A did not retarget all three setup-install lines (mkdir, cp, chmod)"
fi
prep_scratch "$root/tA"
rc=0
out="$(run_contract "$root/tA" "$repo_root/$root/rules-tamper-a")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A install run failed (exit $rc): the pin can't tell a missing dest from a broken run"
  printf '%s\n' "$out"
elif [ -f "$root/tA/$setup_dest" ]; then
  err "tamper A: the setup destination pin is vacuous (the setup still landed under /usr/sbin)"
else
  if ! [ -f "$root/tA/$conf_dest" ] || [ "$(stat -c '%a' "$root/tA/$conf_dest")" != "644" ]; then
    err "tamper A: the waydroid.conf install was collaterally dropped"
  fi
  echo "OK: tamper A (setup install retargeted off /usr/sbin) makes the setup destination pin fail"
fi

# (b) a conf copy with vndbinder dropped from the devices list ->
#     the binder devices pin FAILS
sed 's|devices=binder,hwbinder,vndbinder|devices=binder,hwbinder|' \
  "$conf" > "$root/conf-tamper-b"
if grep -qF -- 'vndbinder' "$root/conf-tamper-b"; then
  err "tamper B did not drop vndbinder from the devices list"
fi
if grep -qxF -- 'binder_linux devices=binder,hwbinder,vndbinder' "$root/conf-tamper-b"; then
  err "tamper B: the binder devices pin is vacuous (tampered conf still passes it)"
else
  echo "OK: tamper B (vndbinder dropped from the devices list) makes the binder devices pin fail"
fi

# the real targets must be untouched by every tamper
if ! pin_md5s; then
  err "a target changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: supermox-android packaging tree guard (tests/test-pkg-supermox-android.sh)"
