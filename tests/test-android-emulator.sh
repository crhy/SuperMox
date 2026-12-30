#!/usr/bin/env bash
# Offline guard for the Android-emulator web-client test (crhy/SuperMox#4):
# runs scripts/android-emulator-test.sh --mode headless against the fixture
# stand-in, then a tamper self-test that breaks the fixture viewport meta and
# proves the responsive-nav pin FAILS there (non-vacuous).
#
# Pins on the targets (never edited):
# - docs/android-emulator-testing.md carries the supported matrix (API 33-36,
#   411x891@420, 360x640@320, 800x1280@320), the "web/admin client, not the
#   hypervisor" clarification and all seven check names;
# - scripts/android-emulator-test.sh carries the emulator-mode commands
#   (adb reverse, screencap, wm size/density, uiautomator dump, input text);
# - the headless run produces CHECK ... PASS for all seven areas at real
#   emulated viewports and at least three screenshots over 1k under
#   build/test-android-emulator/.
# Offline: localhost http.server + google-chrome headless only, no network,
# no systemd, no emulator boot.
set -euo pipefail

cd "$(dirname "$0")/.."

out="build/test-android-emulator"
tamper="$out/tamper"
doc="docs/android-emulator-testing.md"
script="scripts/android-emulator-test.sh"
fixture="tests/fixtures/android-emulator"

fail=0
err() { echo "FAIL: $*"; fail=1; }
ok() { echo "OK: $*"; }

command -v google-chrome >/dev/null 2>&1 || { err "google-chrome missing"; exit 1; }

for f in "$doc" "$script" "$fixture/supermox-home.html"; do
  [ -f "$f" ] || { err "missing target: $f"; exit 1; }
done

# --- doc matrix pins --------------------------------------------------------
for needle in "33-36" "411x891 @ 420dpi" "360x640 @ 320dpi" "800x1280 @ 320dpi" \
  "web/admin client" "does **not** run the SuperMox host" \
  "login" "responsive-nav" "console-access" "vm-lifecycle" "reconnect" \
  "clipboard-input" "interrupted-session"; do
  if grep -qF -- "$needle" "$doc"; then
    ok "doc pins: $needle"
  else
    err "doc missing: $needle"
  fi
done

# --- script command pins ----------------------------------------------------
for needle in '"$adb" reverse' "screencap -p" "wm size" "wm density" "uiautomator dump" "input text"; do
  if grep -qF -- "$needle" "$script"; then
    ok "script pins: $needle"
  else
    err "script missing: $needle"
  fi
done

# --- headless run against the fixture ---------------------------------------
rm -rf "$out"
mkdir -p "$out"
if bash "$script" --mode headless --out "$out" >"$out/run.log" 2>&1; then
  ok "harness headless run exit 0"
else
  err "harness headless run failed (see $out/run.log)"
fi
for area in login responsive-nav console-access vm-lifecycle reconnect clipboard-input interrupted-session; do
  if grep -rq "CHECK $area PASS" "$out/dom"; then
    ok "check $area PASS in headless dom"
  else
    err "check $area did not PASS"
  fi
done
shots=$(find "$out/shots" -name '*.png' -size +1k 2>/dev/null | wc -l)
if [ "$shots" -ge 3 ]; then
  ok "screenshots over 1k: $shots"
else
  err "fewer than 3 screenshots ($shots)"
fi

# --- tamper self-test: drop the viewport meta, responsive-nav must FAIL -----
rm -rf "$tamper"
mkdir -p "$tamper"
cp "$fixture/supermox-home.html" "$tamper/supermox-home.html"
sed -i '/<meta name="viewport"/d' "$tamper/supermox-home.html"
if bash "$script" --mode headless --fixture "$tamper" --out "$tamper/out" >"$tamper/run.log" 2>&1; then
  err "tampered fixture still passed (guard is vacuous)"
else
  ok "tampered fixture fails the run"
fi
if grep -rq "CHECK responsive-nav FAIL" "$tamper/out/dom"; then
  ok "tamper shows responsive-nav FAIL"
else
  err "tamper did not fail responsive-nav"
fi
if [ ! -f "$fixture/supermox-home.html" ] || ! grep -q 'name="viewport"' "$fixture/supermox-home.html"; then
  err "fixture was edited by the tamper test"
fi

[ "$fail" -eq 0 ] && echo "OK: android emulator guard passed"
exit "$fail"