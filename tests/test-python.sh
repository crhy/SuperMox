#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

# One process per test_*.py module, never one process for the whole suite.
# A daemon thread, an open socket or a reused fd number left behind by an
# earlier module can then neither break a later module's test nor let a
# shared-process flake hide a real failure (SuperMox#11). This subsumes the
# earlier arrangement that ran test_manager_websocket alone, because its fake
# TLS server and client share the test process and under the full suite one
# handshake test lost its live connection about 1 run in 5.
# -W error::ResourceWarning is kept from that arrangement: a socket left
# unclosed by a module fails the module rather than leaking into the next one.
#
# A module that imports pytest runs under pytest, in its own process: unittest
# silently collects only TestCase classes, so their bare test functions never
# ran there, and test_backups_formatters_guard imports
# supermox_manager.pages.backups, which imports GTK via gi at module level -
# shared with test_manager_pin.GuiCompilesTests' no-GUI-libraries pin that
# breaks inside one process. Every module still runs; none is skipped.
# Scratch logs live under build/, never /tmp.
log_dir="build/test-python"
rm -rf "$log_dir"
mkdir -p "$log_dir"

fail=0
total=0
modules=0

for f in tests/py/test_*.py; do
  module="${f#tests/py/}"
  module="${module%.py}"
  log="$log_dir/$module.log"
  started=$SECONDS
  if grep -qE '^(import|from) pytest' "$f"; then
    ran_cmd=(python3 -m pytest -q "$f")
  else
    ran_cmd=(python3 -W error::ResourceWarning -m unittest "$module")
  fi
  if PYTHONPATH=src:tests/py "${ran_cmd[@]}" >"$log" 2>&1; then
    status=ok
  else
    status=fail
    fail=1
  fi
  ran=$(grep -Eo '^Ran [0-9]+ test|[0-9]+ passed' "$log" | grep -Eo '[0-9]+' | head -1 || true)
  ran=${ran:-0}
  total=$((total + ran))
  modules=$((modules + 1))
  printf '%-6s %s (%s tests, %ss)\n' "$status" "$module" "$ran" "$((SECONDS - started))"
  if [ "$status" = fail ]; then
    cat "$log"
  fi
done

if [ "$modules" -eq 0 ]; then
  echo "FAIL: no tests/py/test_*.py modules found"
  exit 1
fi

echo "Ran $total tests in ${SECONDS}s across $modules processes"
exit "$fail"