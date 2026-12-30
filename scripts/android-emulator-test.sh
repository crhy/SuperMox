#!/usr/bin/env bash
# Test the SuperMox web/admin client the way a phone sees it: an Android
# emulator (or a phone-sized headless Chrome window) loading the pveproxy-served
# UI. The emulator is the phone's browser layer only - it does NOT run the
# SuperMox host or the hypervisor; the UI it loads is what a node serves.
#
# Modes:
#   headless  google-chrome --headless at phone/tablet window sizes against
#             --fixture (default: tests/fixtures/android-emulator), recording
#             screenshots and the DOM contract per size.
#   emulator  a real Android emulator from the SDK (adb + emulator), wm
#             size/density per phone shape, Chrome launched on the UI,
#             screenshots + uiautomator dumps, text typed into the login field.
#   auto      emulator when adb+emulator exist, else headless.
#
# Checks (crhy/SuperMox#4): login, responsive-nav, console-access,
# vm-lifecycle, reconnect, clipboard-input, interrupted-session. The fixture
# computes the checks into CHECK lines in its DOM; the harness reads them from
# CDP Runtime.evaluate at a real emulated viewport (headless) or the
# uiautomator dump (emulator).
#
# Offline: localhost http.server only, no network, no systemd. Screenshots and
# the recorded emulator config land under --out (build/, gitignored).
set -euo pipefail

cd "$(dirname "$0")/.."

repo_root="$PWD"
mode="auto"
out="build/xx4-android-emulator"
fixture="$repo_root/tests/fixtures/android-emulator"
sizes="411x891:420 360x640:320 800x1280:320"
avd="xx4-emulator"
sdk="${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}"
url=""
keep=0
# Unique per run: a stale server/chrome from a previous run would otherwise
# serve its cached pages to this run (the guard test runs the harness twice).
port=$((8093 + $$ % 100))
cdp_port=$((9300 + $$ % 200))

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --mode) mode="$2"; shift 2 ;;
    --out) out="$2"; shift 2 ;;
    --fixture) fixture="$2"; shift 2 ;;
    --sizes) sizes="$2"; shift 2 ;;
    --avd) avd="$2"; shift 2 ;;
    --sdk) sdk="$2"; shift 2 ;;
    --url) url="$2"; shift 2 ;;
    --keep) keep=1; shift ;;
    *) die "unknown argument: $1" ;;
  esac
done

case "$mode" in
  auto | headless | emulator) ;;
  *) die "--mode must be auto, headless or emulator (got: $mode)" ;;
esac

chrome=""
for c in google-chrome chromium chromium-browser google-chrome-stable; do
  if command -v "$c" >/dev/null 2>&1; then
    chrome="$(command -v "$c")"
    break
  fi
done

adb="$sdk/platform-tools/adb"
emu="$sdk/emulator/emulator"
avdmanager="$sdk/cmdline-tools/latest/bin/avdmanager"

have_emulator=0
if [ -x "$adb" ] && [ -x "$emu" ]; then
  have_emulator=1
fi
if [ "$mode" = auto ]; then
  if [ "$have_emulator" -eq 1 ]; then
    mode="emulator"
  else
    mode="headless"
  fi
fi
if [ "$mode" = emulator ] && [ "$have_emulator" -ne 1 ]; then
  die "--mode emulator needs $adb and $emu"
fi
if [ "$mode" = headless ] && [ -z "$chrome" ]; then
  die "--mode headless needs google-chrome or chromium"
fi

mkdir -p "$out/shots" "$out/dom"
: >"$out/config.txt"

{
  printf 'date: %s\n' "$(date -u +%FT%TZ)"
  printf 'mode: %s\n' "$mode"
  printf 'sizes: %s\n' "$sizes"
  printf 'chrome: %s\n' "${chrome:-none}"
  if [ -n "$chrome" ]; then
    printf 'chrome-version: %s\n' "$("$chrome" --version 2>/dev/null || echo unknown)"
  fi
  printf 'avd: %s\nsdk: %s\n' "$avd" "$sdk"
  if [ -x "$emu" ]; then
    printf 'emulator-version: %s\n' "$("$emu" -version 2>/dev/null | head -1)"
  fi
} >>"$out/config.txt"

srv=""
emu_pid=""
stop_all() {
  [ -n "$srv" ] && kill "$srv" 2>/dev/null || true
  if [ -n "$emu_pid" ] && [ "$keep" -eq 0 ]; then
    kill "$emu_pid" 2>/dev/null || true
    "$adb" kill-server 2>/dev/null || true
  fi
}
trap stop_all EXIT

if [ -z "$url" ]; then
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$fixture" >/dev/null 2>&1 &
  srv=$!
  sleep 1
  url="http://127.0.0.1:$port/supermox-home.html"
fi
printf 'url: %s\n' "$url" >>"$out/config.txt"

run_headless() {
  local size w dpi vw vh view prefix chrome_pid rc=0
  "$chrome" --headless --disable-gpu --disable-dev-shm-usage \
    --remote-debugging-port="$cdp_port" --remote-allow-origins='*' about:blank >/dev/null 2>&1 &
  chrome_pid=$!
  sleep 2
  for size in $sizes; do
    w="${size%%:*}"
    dpi="${size##*:}"
    vw="${w%%x*}"
    vh="${w##*x}"
    for view in "" "?view=home" "?session=interrupted"; do
      prefix="$out/dom/headless-${w}x${dpi}${view//\?/_}"
      CDP_PORT="$cdp_port" node "$repo_root/scripts/android-emulator-cdp.mjs" \
        "$url$view" "$vw" "$vh" "$prefix" || rc=1
      mv "$prefix.png" "$out/shots/headless-${w}x${dpi}${view//\?/_}.png"
    done
  done
  kill "$chrome_pid" 2>/dev/null || true
  return "$rc"
}

dismiss_consent() {
  local xml bounds left right x1 y1 x2 y2
  for _ in 1 2 3; do
    "$adb" shell uiautomator dump /sdcard/uidump.xml >/dev/null 2>&1 || return 0
    xml="$("$adb" shell cat /sdcard/uidump.xml 2>/dev/null)"
    case "$xml" in
      *"agree to the Terms"*) ;;
      *) return 0 ;;
    esac
    bounds=$(printf '%s\n' "$xml" | tr '<' '\n' | grep -m1 'android.widget.Button' |
      grep -o 'bounds="\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]"' | tr -d '"' | sed 's/^bounds=//')
    [ -n "$bounds" ] || return 0
    left=$(printf '%s' "$bounds" | sed 's/^\[//; s/\].*//')
    right=$(printf '%s' "$bounds" | sed 's/.*\]\[//; s/\]$//')
    x1="${left%,*}"
    y1="${left#*,}"
    x2="${right%,*}"
    y2="${right#*,}"
    "$adb" shell input tap "$(( (x1 + x2) / 2 ))" "$(( (y1 + y2) / 2 ))" >/dev/null 2>&1
    sleep 2
  done
}

run_emulator() {
  local size w dpi view shot dump boot pkg
  export ANDROID_AVD_HOME="$out/avd"
  if [ ! -d "$ANDROID_AVD_HOME/$avd" ]; then
    "$avdmanager" create avd -n "$avd" -k "system-images;android-36;google_apis;x86_64" \
      -d pixel_5 --force >>"$out/config.txt" 2>&1 || die "avdmanager create avd failed"
  fi
  "$emu" -avd "$avd" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect \
    -no-snapshot-save >/dev/null 2>&1 &
  emu_pid=$!
  "$adb" wait-for-device
  boot=""
  for _ in $(seq 1 100); do
    boot="$("$adb" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')"
    [ "$boot" = "1" ] && break
    sleep 3
  done
  [ "$boot" = "1" ] || die "emulator did not finish booting"
  {
    printf 'device-sdk: %s\n' "$("$adb" shell getprop ro.build.version.sdk | tr -d '\r')"
    printf 'device-release: %s\n' "$("$adb" shell getprop ro.build.version.release | tr -d '\r')"
    printf 'device-model: %s\n' "$("$adb" shell getprop ro.product.model | tr -d '\r')"
    printf 'device-abi: %s\n' "$("$adb" shell getprop ro.product.cpu.abi | tr -d '\r')"
  } >>"$out/config.txt"
  "$adb" reverse "tcp:$port" "tcp:$port"
  pkg=""
  if "$adb" shell pm list packages 2>/dev/null | grep -q com.android.chrome; then
    pkg="com.android.chrome"
  fi
  for size in $sizes; do
    w="${size%%:*}"
    dpi="${size##*:}"
    "$adb" shell wm size "$w" >/dev/null
    "$adb" shell wm density "$dpi" >/dev/null
    for view in "" "?view=home" "?session=interrupted"; do
      if [ -n "$pkg" ]; then
        "$adb" shell am start -a android.intent.action.VIEW -d "$url$view" "$pkg" >/dev/null 2>&1 ||
          "$adb" shell am start -a android.intent.action.VIEW -d "$url$view" >/dev/null
      else
        "$adb" shell am start -a android.intent.action.VIEW -d "$url$view" >/dev/null
      fi
      sleep 4
      if [ "$view" = "" ]; then
        dismiss_consent
      fi
      shot="$out/shots/emulator-${w}x${dpi}${view//\?/_}.png"
      "$adb" exec-out screencap -p >"$shot"
      dump="$out/dom/emulator-${w}x${dpi}${view//\?/_}.xml"
      "$adb" shell uiautomator dump /sdcard/uidump.xml >/dev/null 2>&1 || true
      "$adb" shell cat /sdcard/uidump.xml >"$dump" 2>/dev/null || true
    done
    "$adb" shell input tap $(( ${w%%x*} / 2 )) 60 >/dev/null 2>&1 || true
    "$adb" shell input text xx4proof >/dev/null 2>&1 || true
    sleep 2
    "$adb" exec-out screencap -p >"$out/shots/emulator-typed-${dpi}.png"
  done
}

case "$mode" in
  headless) run_headless ;;
  emulator) run_emulator ;;
esac

fail=0
if [ "$mode" = headless ]; then
  for area in login responsive-nav console-access vm-lifecycle reconnect clipboard-input interrupted-session; do
    if grep -rq "CHECK $area PASS" "$out/dom"; then
      printf 'OK: %s PASS\n' "$area"
    else
      printf 'FAIL: %s did not PASS in any run\n' "$area"
      fail=1
    fi
  done
else
  for needle in "Sign in" "Menu" "Console" "Start" "interrupted" "xx4proof"; do
    if grep -rq "$needle" "$out/dom"/emulator-*.xml 2>/dev/null; then
      printf 'OK: emulator UI shows "%s"\n' "$needle"
    else
      printf 'FAIL: emulator UI dump missing "%s"\n' "$needle"
      fail=1
    fi
  done
fi
shots=$(find "$out/shots" -name '*.png' -size +1k 2>/dev/null | wc -l)
printf 'screenshots over 1k: %s\n' "$shots"
if [ "$shots" -lt 3 ]; then
  printf 'FAIL: fewer than 3 screenshots\n'
  fail=1
fi
printf 'config: %s\n' "$out/config.txt"
if [ "$fail" -eq 0 ]; then
  echo "OK: android emulator test passed"
fi
exit "$fail"