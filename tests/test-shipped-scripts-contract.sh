#!/usr/bin/env bash
# Offline content guard for config/shipped-scripts.txt: the single source of
# truth for every script/file the SuperMox packages install. The file is the
# `<package> <repo source path> <install path, no leading slash>` contract, the
# per-component entry counts, the launcher+module set and the "no leading slash
# on the install path" rule, and it is CONSUMED but never pinned by content:
#   scripts/build-manager.sh (:14-19) reads it with
#     `while read -r package source destination; do [ "$package" =
#     supermox-manager ] || continue; mode=0644; [ "$source" !=
#     bin/supermox-manager ] || mode=0755; install -Dm "$mode" "$source"
#     "$stage/$destination"; done < config/shipped-scripts.txt`
#   and scripts/vm-build-pkg.sh (:193-205) stages every entry at its install
#   path (mode 0755) via SHIPPED_SCRIPTS. Neither is edited here (rule 14).
#
# Neighbour tests CONSUME the file but never pin its content/format/md5:
# tests/test-supermox-manager.sh (:80/:106 grep the seven core entries plus
# every find module - membership only), tests/test-build-manager.sh (scratch
# svg-line tamper - behaviour only), tests/test-node-caps.sh (:105), tests/
# test-vm-build-pkg.sh (:463 writes its own fixture), tests/test-android-setup.sh
# (:112 one grep). No test asserts the 61-entry set, the per-component counts,
# the 3-field format, the no-leading-slash rule, or the md5: that contract is
# unpinned. This guard pins it and proves the launcher/module lines load-bearing.
#
# Pins on the target (NEVER edited, md5 644cac7fff444f1c121babb4608d7faa,
# re-checked after every tamper):
# - the header contract line VERBATIM, EXACTLY 61 active (non-comment,
#   non-blank) lines, and the per-component active-line counts exactly
#   supermox-ve 17 / supermox-manager 41 / supermox-ui 2 / supermox-android 1;
# - every active line has EXACTLY THREE space-separated fields and the THIRD
#   field does NOT start with `/` (usr/sbin/supermox-node-caps, never /usr/...);
# - the supermox-manager core entries VERBATIM (the launcher, the five package
#   modules __init__/logic/api/advanced/app, and the scalable svg) plus the
#   module SET pinned by RE-USING tests/test-supermox-manager.sh's own rule
#   (every `find src/supermox_manager -name '*.py' -not -path '*/__pycache__/*'`
#   module has a matching `supermox-manager <module>
#   usr/lib/python3/dist-packages/<module#src/>` line), not just sampled;
# - offline install-contract re-use of build-manager.sh's OWN loop (the
#   `while read -r package source destination` + 0755-for-bin/supermox-manager +
#   `install -Dm` block, the script never edited): stand-in files planted under
#   build/test-shipped-scripts-contract/, the copied loop run over the real
#   config -> the launcher lands at stage/usr/bin/supermox-manager mode 0755 and
#   the module at its install path mode 0644.
#
# Two tamper self-tests on scratch COPIES (target untouched, md5 re-checked):
# (a) a copy missing the launcher line -> the launcher-membership pin FAILS
#     (load-bearing: build-manager.sh would install no launcher, the .deb ships
#     an app with no binary);
# (b) a copy with one supermox-manager line reduced to two fields (install path
#     dropped) -> the "every active line has exactly 3 fields, 3rd no leading
#     slash" pin FAILS (vm-build-pkg.sh would install to the wrong path).
# Both non-vacuous. Scratch lives under build/test-shipped-scripts-contract/
# (gitignored, /tmp unused), removed at the end. ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."
repo="$PWD"

target="config/shipped-scripts.txt"
md5_target="644cac7fff444f1c121babb4608d7faa"
root="build/test-shipped-scripts-contract"

header_contract='# Format: <package name> <repo source path> <install path, no leading slash>'

launcher_line='supermox-manager bin/supermox-manager usr/bin/supermox-manager'
svg_line='supermox-manager website/assets/supermox-symbol.svg usr/share/icons/hicolor/scalable/apps/supermox-manager.svg'
# the five package modules of the manager itself (app/pages/ops modules are
# covered by the find rule below); pinned VERBATIM here as well.
core_modules=(
  "supermox-manager src/supermox_manager/__init__.py usr/lib/python3/dist-packages/supermox_manager/__init__.py"
  "supermox-manager src/supermox_manager/logic.py usr/lib/python3/dist-packages/supermox_manager/logic.py"
  "supermox-manager src/supermox_manager/api.py usr/lib/python3/dist-packages/supermox_manager/api.py"
  "supermox-manager src/supermox_manager/advanced.py usr/lib/python3/dist-packages/supermox_manager/advanced.py"
  "supermox-manager src/supermox_manager/app.py usr/lib/python3/dist-packages/supermox_manager/app.py"
)

fail=0
err() { echo "FAIL: $*"; fail=1; }

[ -f "$target" ] || { echo "FAIL: missing target: $target"; exit 1; }

# --- md5-pin the target (re-checked after every tamper) ----------------------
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

# --- active-line helpers (full-line '#' comments and blanks ignored) --------
active_count() {
  grep -vE '^[[:space:]]*(#|$)' "$1" | wc -l
}
comp_count() { # $1 = file, $2 = package name -> number of active lines for it
  grep -vE '^[[:space:]]*(#|$)' "$1" | awk -v c="$2" '$1 == c' | wc -l
}

# three_field_pin <file>: 0 iff every active line has EXACTLY THREE whitespace-
# separated fields and the THIRD does not start with '/'. Mirrors the header
# contract and what vm-build-pkg.sh's `read -r pkg src dest` expects.
three_field_pin() {
  local file="$1" line trimmed n=0
  while IFS= read -r line || [ -n "$line" ]; do
    trimmed="${line#"${line%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    [ -n "$trimmed" ] || continue
    case "$trimmed" in '#'*) continue ;; esac
    n=$((n + 1))
    local -a fields
    read -ra fields <<< "$trimmed"
    if [ "${#fields[@]}" -ne 3 ]; then
      return 1
    fi
    case "${fields[2]}" in '/'*) return 1 ;; esac
  done < "$file"
  [ "$n" -gt 0 ] || return 1
  return 0
}

# --- pins on the real target ------------------------------------------------
if ! grep -qxF "$header_contract" "$target"; then
  err "$target missing the header contract line VERBATIM"
fi

active="$(active_count "$target")"
if [ "$active" -ne 61 ]; then
  err "$target carries $active active lines, expected EXACTLY 61"
fi

if ! three_field_pin "$target"; then
  err "$target has an active line without exactly 3 fields, or a 3rd field with a leading slash"
fi

for pair in "supermox-ve 17" "supermox-manager 41" "supermox-ui 2" "supermox-android 1"; do
  comp="${pair% *}"
  want="${pair#* }"
  got="$(comp_count "$target" "$comp")"
  if [ "$got" -ne "$want" ]; then
    err "$target carries $got active lines for $comp, expected $want"
  fi
done
total="$(comp_count "$target" supermox-ve)"
total=$((total + $(comp_count "$target" supermox-manager)))
total=$((total + $(comp_count "$target" supermox-ui)))
total=$((total + $(comp_count "$target" supermox-android)))
if [ "$total" -ne 61 ]; then
  err "$target per-component counts sum to $total, expected 61 (unknown component?)"
fi

# core entries VERBATIM
grep -qxF "$launcher_line" "$target" || err "$target missing the launcher line VERBATIM"
grep -qxF "$svg_line" "$target" || err "$target missing the scalable svg line VERBATIM"
for entry in "${core_modules[@]}"; do
  grep -qxF "$entry" "$target" || err "$target missing a core module line VERBATIM: $entry"
done

# module SET pinned by RE-USING tests/test-supermox-manager.sh's own rule
[ -d src/supermox_manager ] || err "src/supermox_manager is missing (the find rule needs it)"
modules_seen=0
while IFS= read -r module; do
  entry="supermox-manager $module usr/lib/python3/dist-packages/${module#src/}"
  modules_seen=$((modules_seen + 1))
  grep -qxF "$entry" "$target" || err "$target missing a find-module line: $entry"
done < <(find src/supermox_manager -name '*.py' -not -path '*/__pycache__/*' | sort)
if [ "$modules_seen" -lt 1 ]; then
  err "the find rule saw no supermox_manager modules - the module-set pin would be vacuous"
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: $target pins the header contract, 61 active lines, 3-field/no-slash format,"
echo "    counts 17/41/2/1, the manager core entries VERBATIM and the whole find-module set"

# --- offline install-contract: build-manager.sh's OWN loop, copied verbatim --
# The loop body is taken from scripts/build-manager.sh:14-19 (NEVER edit that
# script). We plant a stand-in for every supermox-manager source the real file
# references, run the copied loop, and assert the launcher (0755) and a module
# (0644) land at their install paths.
rm -rf "$root"
mkdir -p "$root"

inst_root="$root/repo"
stage="$(cd "$root" && printf '%s' "$PWD")/stage"
mkdir -p "$inst_root"

# plant a stand-in for every supermox-manager source referenced by the real file
while IFS= read -r line || [ -n "$line" ]; do
  line="${line%%#*}"
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -n "$line" ] || continue
  read -r pkg src _dst <<< "$line"
  [ "$pkg" = supermox-manager ] || continue
  mkdir -p "$inst_root/$(dirname "$src")"
  : > "$inst_root/$src"
done < "$target"

# build-manager.sh's own loop, copied verbatim (only the < file redirected)
(
  cd "$inst_root"
  while read -r package source destination; do
    [ "$package" = supermox-manager ] || continue
    mode=0644
    [ "$source" != bin/supermox-manager ] || mode=0755
    install -Dm "$mode" "$source" "$stage/$destination"
  done < "$repo/$target"
)

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

launcher_stage="$stage/usr/bin/supermox-manager"
module_stage="$stage/usr/lib/python3/dist-packages/supermox_manager/logic.py"
if [ ! -f "$launcher_stage" ]; then
  err "build-manager.sh loop: the launcher did not land at usr/bin/supermox-manager"
else
  lmode="$(stat -c '%a' "$launcher_stage")"
  [ "$lmode" = "755" ] || err "build-manager.sh loop: launcher mode $lmode, expected 0755"
fi
if [ ! -f "$module_stage" ]; then
  err "build-manager.sh loop: the logic.py module did not land at its install path"
else
  mmode="$(stat -c '%a' "$module_stage")"
  [ "$mmode" = "644" ] || err "build-manager.sh loop: module mode $mmode, expected 0644"
fi
if ! pin_md5; then
  err "the target changed during the install-contract run"
  rm -rf "$root"
  exit 1
fi
if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi
echo "OK: (install-contract) build-manager.sh's own loop -> launcher 0755 at usr/bin/supermox-manager, module 0644 at its install path"

# --- tamper self-tests on scratch COPIES (target untouched) -----------------
# (a) a copy missing the launcher line -> the launcher-membership pin FAILS.
cp_a="$root/no-launcher.txt"
grep -vxF "$launcher_line" "$target" > "$cp_a"
a_active="$(active_count "$cp_a")"
if [ "$a_active" -ne 60 ]; then
  err "tamper (a) copy carries $a_active active lines, expected 60 (tamper itself failed)"
fi
if ! grep -qxF "$launcher_line" "$target"; then
  err "tamper (a) inconclusive: the real $target does not even carry the launcher line"
fi
if grep -qxF "$launcher_line" "$cp_a"; then
  err "tamper (a): copy without the launcher line still passes the launcher-membership pin"
fi
if ! pin_md5; then
  err "the target changed during tamper (a)"
  rm -rf "$root"
  exit 1
fi
echo "OK: (a) launcher line dropped from a copy -> the launcher-membership pin fails (load-bearing)"

# (b) a copy with one supermox-manager line reduced to two fields (install path
#     dropped) -> the 3-field / no-leading-slash pin FAILS.
cp_b="$root/two-field.txt"
sed -E 's#^(supermox-manager bin/supermox-manager) usr/bin/supermox-manager$#\1#' "$target" > "$cp_b"
b_active="$(active_count "$cp_b")"
if [ "$b_active" -ne 61 ]; then
  err "tamper (b) copy carries $b_active active lines, expected 61 (tamper itself failed)"
fi
if ! three_field_pin "$target"; then
  err "tamper (b) inconclusive: the real $target does not pass the 3-field pin to begin with"
fi
if three_field_pin "$cp_b"; then
  err "tamper (b): copy with a 2-field line still passed the 3-field/no-slash pin"
fi
if ! pin_md5; then
  err "the target changed during tamper (b)"
  rm -rf "$root"
  exit 1
fi
if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi
echo "OK: (b) one supermox-manager line reduced to two fields in a copy -> the 3-field/no-slash pin fails"

rm -rf "$root"
echo "OK: shipped-scripts.txt contract guard passes"
