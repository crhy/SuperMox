#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

# Guard scripts/build-website.sh: it stages the public SuperMox site into
# build/website from a clean slate every run, and never leaks repo files or
# credentials into the staged tree. Its own comment states the contract:
# "Stage only public assets, never repository files or credentials."

fail=0
out=build/website

# The exact set of public assets the script must stage (relative to $out).
expected=(
  _headers
  assets/screenshots/android-lawnchair.jpg
  assets/screenshots/spaced-desktop.webp
  assets/screenshots/supermox-original-phone.png
  assets/supermox-symbol.svg
  documents/supermox-whitepaper.pdf
  index.html
  script.js
  styles.css
)

# 1. Clean-slate / idempotency contract: stage once, plant a stale file inside
#    the tree, stage again, and prove the stale file is wiped while the public
#    assets are rebuilt. The script's `rm -rf` must reset the tree every run.
if ! bash scripts/build-website.sh >/dev/null; then
  echo "FAIL: build-website.sh failed on the first run"
  exit 1
fi
mkdir -p "$out"
echo stale > "$out/stale.txt"

stdout="$(bash scripts/build-website.sh)"

if [ -e "$out/stale.txt" ]; then
  echo "FAIL: build/website/stale.txt survived the rebuild; the tree is not wiped clean each run"
  fail=1
fi

# 2. Final stdout line is exactly the contract's message.
final_line="$(printf '%s\n' "$stdout" | tail -n1)"
if [ "$final_line" != "Website staged in build/website" ]; then
  echo "FAIL: final stdout line is '$final_line', expected 'Website staged in build/website'"
  fail=1
fi

# 3. Every expected public asset is present and non-empty.
for f in "${expected[@]}"; do
  if [ ! -f "$out/$f" ]; then
    echo "FAIL: missing staged public asset: $f"
    fail=1
  elif [ ! -s "$out/$f" ]; then
    echo "FAIL: staged public asset is empty: $f"
    fail=1
  fi
done

# 4. Leak guard: the staged tree contains ONLY the public assets above.
#    No extra (repo) file may appear alongside them.
if ! diff -u <(printf '%s\n' "${expected[@]}" | sort) \
             <(find "$out" -mindepth 1 ! -type d -printf '%P\n' | sort); then
  echo "FAIL: staged tree contains files other than the public assets"
  fail=1
fi

# 5. Belt-and-suspenders: explicitly forbid .git, source subtrees, and
#    credential/secret-named paths anywhere in the staged tree.
if find "$out" -name '.git' | grep -q .; then
  echo "FAIL: staged tree contains a .git path"
  fail=1
fi
if find "$out" \( -name src -o -name scripts -o -name tests \) | grep -q .; then
  echo "FAIL: staged tree contains a source subtree (src/scripts/tests)"
  fail=1
fi
secret_re='(\.git|\.env|\.key$|\.pem$|secret|credential|token|password|id_rsa|\.netrc)'
if find "$out" | grep -Eiq "$secret_re"; then
  echo "FAIL: staged tree contains a credential/secret-named path"
  fail=1
fi

rm -rf "$out"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: build-website.sh stages only the public assets into a clean build/website"
