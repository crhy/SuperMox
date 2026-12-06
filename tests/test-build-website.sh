#!/usr/bin/env bash
set -euo pipefail

# Offline guard for scripts/build-website.sh's staging contract (f320): the
# website build stages ONLY the public assets - exactly the nine files pinned
# below - and never repository or private files (website/package.json,
# README.md, .gitignore, dev-server.mjs, or a planted secret-like file). The
# contract is the comment in build-website.sh itself: "Stage only public
# assets, never repository files or credentials."
#
# Rule 14: bounded and offline. build-website.sh is cp/rm only, so it runs
# once per case (a handful of copies), never the whole tests/test-*.sh loop.
# Scratch lives under the gitignored build/ and is trap-cleaned. A private
# file is planted inside the real website/ tree only for the duration of the
# test and is removed by the trap, never committed.
#
# Rule 10: sysvinit only - nothing here names systemd. No network, no audio,
# no sudo.
#
# The tamper self-test at the end copies build-website.sh into a scratch tree
# and makes it leak the whole website/ directory, proving the exact-tree
# assertion actually catches a private-file leak (the guard is not vacuous).

cd "$(dirname "$0")/.."

SCRIPT="scripts/build-website.sh"
root="build/test-build-website"
out_dir="build/website"
secret="website/.secret-f320"

rm -rf "$root"
cleanup() {
  rm -rf "$root" "$out_dir"
  rm -f "$secret"
}
trap cleanup EXIT

fail=0
run_rc=0
run_out=""

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi

# expected_list: the nine public assets the measured run stages.
expected_list() {
  cat <<'EOF'
_headers
assets/screenshots/android-lawnchair.jpg
assets/screenshots/spaced-desktop.webp
assets/screenshots/supermox-original-phone.png
assets/supermox-symbol.svg
documents/supermox-whitepaper.pdf
index.html
script.js
styles.css
EOF
}

# tree_list <dir>: staged files, relative to <dir>, sorted.
tree_list() {
  find "$1" -type f -printf '%P\n' | LC_ALL=C sort
}

# check_tree <dir> <label>: the staged tree is exactly the nine public files.
check_tree() {
  local dir="$1" label="$2" diff_out
  if [ ! -d "$dir" ]; then
    echo "FAIL: $label staged no tree at $dir"
    return 1
  fi
  diff_out="$(diff -u <(expected_list) <(tree_list "$dir") || true)"
  if [ -n "$diff_out" ]; then
    echo "FAIL: $label staged tree is not exactly the 9 public assets:"
    printf '%s\n' "$diff_out"
    return 1
  fi
  return 0
}

# run_script <script>: run a build-website.sh (real or scratch copy).
run_script() {
  run_rc=0
  run_out="$(bash "$1" 2>&1)" || run_rc=$?
}

# 1. the real script, run from the checkout, stages exactly nine files.
run_script "$SCRIPT"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: $SCRIPT exited $run_rc"
  printf '%s\n' "$run_out"
  exit 1
fi
if ! printf '%s\n' "$run_out" | grep -qF "Website staged in $out_dir"; then
  echo "FAIL: $SCRIPT did not report staging in $out_dir"
  printf '%s\n' "$run_out"
  fail=1
fi
check_tree "$out_dir" "real run" || fail=1

# 2. the repo files next to the public assets are never staged.
for repo_file in package.json README.md dev-server.mjs .gitignore; do
  if [ -e "$out_dir/$repo_file" ]; then
    echo "FAIL: website repo file staged: website/$repo_file"
    fail=1
  fi
done

# 3. a planted private file in website/ is never copied: throwaway secret ->
#    run -> assert absent from the staged tree -> remove it.
printf 'supermox-f320-throwaway-secret\n' > "$secret"
run_script "$SCRIPT"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: $SCRIPT exited $run_rc with a private file present"
  printf '%s\n' "$run_out"
  rm -f "$secret"
  exit 1
fi
check_tree "$out_dir" "run with planted $secret" || fail=1
leaks="$(find "$out_dir" -name "$(basename "$secret")" | wc -l)"
if [ "$leaks" -ne 0 ]; then
  echo "FAIL: planted private file $secret was staged in $out_dir"
  fail=1
fi
rm -f "$secret"
if [ -e "$secret" ]; then
  echo "FAIL: could not remove the planted $secret"
  fail=1
fi

# 4. idempotence: staging twice yields the same tree.
first="$(tree_list "$out_dir")"
run_script "$SCRIPT"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: second run of $SCRIPT exited $run_rc"
  printf '%s\n' "$run_out"
  exit 1
fi
second="$(tree_list "$out_dir")"
if [ "$first" != "$second" ]; then
  echo "FAIL: staging twice is not idempotent:"
  printf '%s\n---\n%s\n' "$first" "$second"
  fail=1
fi
check_tree "$out_dir" "second run" || fail=1

# Tamper self-test: a scratch copy of build-website.sh that copies the whole
# website/ directory must be flagged by check_tree. The real assertions above
# are load-bearing only if a leaky staging fails them, which this proves.
tamper="$root/tamper-leaky"
mkdir -p "$tamper/scripts"
cp -a website "$tamper/website"
printf 'supermox-f320-throwaway-secret\n' > "$tamper/website/.secret-f320"
cat > "$tamper/scripts/build-website.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
output=build/website
rm -rf -- "$output"
mkdir -p "$output"
cp -a website/. "$output/"
EOS
chmod +x "$tamper/scripts/build-website.sh"
run_script "$tamper/scripts/build-website.sh"
if [ "$run_rc" -ne 0 ]; then
  echo "FAIL: tamper self-test setup: leaky copy exited $run_rc"
  printf '%s\n' "$run_out"
  fail=1
elif [ ! -f "$tamper/build/website/.secret-f320" ]; then
  echo "FAIL: tamper self-test inconclusive - the leaky copy staged nothing private"
  fail=1
else
  if leak_out="$(check_tree "$tamper/build/website" "tampered leaky copy" 2>&1)"; then
    echo "FAIL: tamper self-test inconclusive - check_tree missed a leaky staging"
    fail=1
  else
    printf 'tamper self-test flagged the leaky copy (expected):\n%s\n' "$leak_out"
  fi
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: build-website.sh stages exactly the 9 public assets, never repo files or a planted secret, and is idempotent"
