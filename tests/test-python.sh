#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

# test_manager_websocket runs in its own process: its fake TLS server and the
# client share the test process, and under the full suite one handshake test
# lost its live connection about 1 run in 5 (crhy/SuperMox issue, see
# tests/py/test_manager_websocket.py _EchoServer); alone it has passed every
# run. Every module still runs; none is skipped.
#
# test_graphs_geometry_guard runs in its own process too: it imports gi and
# cairo at module level (supermox_manager.pages.graphs pulls GTK via gi), and
# inside the shared unittest process that leaves 'gi'/'cairo' in sys.modules and
# breaks test_manager_pin.GuiCompilesTests' no-GUI-libraries pin. Alone it needs
# no display (Chart is built via __new__, no GtkStyleContext). Every module still
# runs; none is skipped.
#
# The pytest-style guards run under pytest, also apart from the shared unittest
# process: unittest silently collects only TestCase classes, so their bare test
# functions never ran there, and test_backups_formatters_guard imports
# supermox_manager.pages.backups, which imports GTK via gi at module level -
# inside the shared process that leaves 'gi' in sys.modules and breaks
# test_manager_pin.GuiCompilesTests' no-GUI-libraries pin. Splitting them out
# keeps every module running; none is skipped.
mods=()
pytest_mods=()
while IFS= read -r base; do
  f="tests/py/${base}.py"
  if grep -qE '^(import|from) pytest' "$f"; then
    pytest_mods+=("$f")
  else
    mods+=("$base")
  fi
done < <(find tests/py -maxdepth 1 -name 'test_*.py' ! -name 'test_manager_websocket.py' \
  ! -name 'test_graphs_geometry_guard.py' -printf '%f\n' | sed 's/\.py$//' | LC_ALL=C sort)
PYTHONPATH=src:tests/py python3 -W error::ResourceWarning -m unittest -v "${mods[@]}"
PYTHONPATH=src:tests/py python3 -W error::ResourceWarning -m unittest -v test_manager_websocket
PYTHONPATH=src:tests/py python3 -W error::ResourceWarning -m unittest -v test_graphs_geometry_guard
if [ "${#pytest_mods[@]}" -gt 0 ]; then
  PYTHONPATH=src:tests/py python3 -m pytest -q "${pytest_mods[@]}"
fi
