#!/usr/bin/env bash
# Offline guard for the SuperMox website front-end contract (f444): the
# Cloudflare security headers, the menu/step DOM contract and the
# no-external-resources rule across website/_headers, website/script.js and
# website/styles.css, read against website/index.html.
#
# tests/test-build-website.sh pins the STAGED FILE NAMES (the nine public
# assets, which include these three) but never their CONTENT or the
# JS<->HTML DOM contract, and is left untouched as an rc=0 neighbour
# (rule 14: the gate runs this test plus that neighbour once, never the
# whole tests/test-*.sh loop).
#
# Pins on the targets (never edited):
# - md5 pins: _headers a674c3e5668e006bcf50424d6474cd88, script.js
#   ed5ee545d08dd623eaa9b58569496e71, styles.css c39315fc408e784bd9afdeeacb7088be,
#   re-checked after every tamper;
# - _headers line-by-line: line 1 is the `/*` block, then EXACTLY three
#   directive lines (X-Content-Type-Options: nosniff, Referrer-Policy:
#   strict-origin-when-cross-origin, Permissions-Policy: camera=(),
#   microphone=(), geolocation=()) and no other header lines (4 lines total);
# - DOM contract (index.html, read-only cross-reference): menu-toggle button
#   with aria-expanded + aria-controls="navigation", <nav id="navigation">
#   with .nav-github, exactly three .step buttons with data-step 0/1/2 and
#   exactly one .step active, and #concept-title/#concept-description/
#   #concept-index;
# - script.js: concepts array has EXACTLY three pairs (and pairs == steps
#   == 3), concepts[0] matches index.html's initial #concept-title
#   ("Your cluster starts with you.") and #concept-description
#   ("Independent devices. One personal computing environment.") VERBATIM,
#   the #concept-index label is written as `0N—03`, Escape closes the menu
#   (closeMenu -> toggle.focus()) and every nav link click closes it;
# - self-contained: no @import, no url(, no http(s):// and no eval in
#   script.js or styles.css; styles.css carries nav.open{display:flex
#   inside an @media(max-width:720px) line and the :root palette with
#   --teal:#35d8b0.
#
# Two tamper self-tests on scratch COPIES under build/ (gitignored, /tmp
# unused, removed at the end), targets untouched (md5 re-checked after each):
# (a) a script.js copy with the concepts array cut to 2 pairs -> the
#     3-concepts-vs-3-steps pin FAILS (measured);
# (b) an index.html copy with #concept-title renamed -> the DOM-id pin and
#     the pair[0]-vs-initial-text pin FAIL (measured). Both fail; the
#     guard is non-vacuous.
#
# Offline and quiet: no browser, no network, no dev-server, ZERO systemd
# added. bash -n and ShellCheck (-S warning) clean.

set -euo pipefail

cd "$(dirname "$0")/.."

H=website/_headers
J=website/script.js
C=website/styles.css
X=website/index.html

MD5_H=a674c3e5668e006bcf50424d6474cd88
MD5_J=ed5ee545d08dd623eaa9b58569496e71
MD5_C=c39315fc408e784bd9afdeeacb7088be

root=build/test-website-frontend-contract
rm -rf "$root"
trap 'rm -rf "$root"' EXIT

fail=0

# count <fixed> <file>: occurrences (the HTML is one long line, so lines != hits)
count() {
  { grep -oF -- "$1" "$2" || true; } | wc -l
}

md5_ok() {
  local pair f want got
  for pair in "$H:$MD5_H" "$J:$MD5_J" "$C:$MD5_C"; do
    f=${pair%%:*}
    want=${pair##*:}
    got=$(md5sum "$f" | cut -d' ' -f1)
    if [ "$got" != "$want" ]; then
      echo "FAIL: target changed: $f is $got, want $want"
      return 1
    fi
  done
}

# check_headers <file>: the `/*` block and EXACTLY the three directives.
check_headers() {
  local f="$1" n l
  n=$(wc -l < "$f")
  if [ "$n" -ne 4 ]; then
    echo "FAIL: $f has $n lines, want exactly 4 (the /* block + 3 directives)"
    return 1
  fi
  l=$(sed -n '1p' "$f")
  if [ "$l" != '/*' ]; then
    echo "FAIL: $f line 1 is not the /* block: [$l]"
    return 1
  fi
  l=$(sed -n '2p' "$f")
  if [ "$l" != '  X-Content-Type-Options: nosniff' ]; then
    echo "FAIL: $f line 2 is not the nosniff directive: [$l]"
    return 1
  fi
  l=$(sed -n '3p' "$f")
  if [ "$l" != '  Referrer-Policy: strict-origin-when-cross-origin' ]; then
    echo "FAIL: $f line 3 is not the Referrer-Policy directive: [$l]"
    return 1
  fi
  l=$(sed -n '4p' "$f")
  if [ "$l" != '  Permissions-Policy: camera=(), microphone=(), geolocation=()' ]; then
    echo "FAIL: $f line 4 is not the Permissions-Policy directive: [$l]"
    return 1
  fi
}

# check_dom <html>: the menu/step/concept DOM contract.
check_dom() {
  local f="$1" n
  n=$(count 'class="menu-toggle"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n menu-toggle buttons, want exactly 1"; return 1; }
  n=$(count 'aria-expanded' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n aria-expanded, want exactly 1 (the menu button)"; return 1; }
  n=$(count 'aria-controls="navigation"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n aria-controls=navigation, want exactly 1"; return 1; }
  n=$(count '<nav id="navigation"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n nav id=navigation, want exactly 1"; return 1; }
  n=$(count 'class="nav-github"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n .nav-github links, want exactly 1"; return 1; }
  n=$(count 'data-step="0"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n data-step=0 buttons, want exactly 1"; return 1; }
  n=$(count 'data-step="1"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n data-step=1 buttons, want exactly 1"; return 1; }
  n=$(count 'data-step="2"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n data-step=2 buttons, want exactly 1"; return 1; }
  n=$(count 'data-step="' "$f")
  [ "$n" -eq 3 ] || { echo "FAIL: $f has $n step buttons, want exactly 3"; return 1; }
  n=$(count 'class="step active"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n active step buttons, want exactly 1"; return 1; }
  n=$(count 'class="step"' "$f")
  [ "$n" -eq 2 ] || { echo "FAIL: $f has $n plain .step buttons, want exactly 2"; return 1; }
  n=$(count 'id="concept-title"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n #concept-title, want exactly 1"; return 1; }
  n=$(count 'id="concept-description"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n #concept-description, want exactly 1"; return 1; }
  n=$(count 'id="concept-index"' "$f")
  [ "$n" -eq 1 ] || { echo "FAIL: $f has $n #concept-index, want exactly 1"; return 1; }
}

# pair0_field <js> <1|2>: title/description of the first concepts pair.
pair0_field() {
  local line first second
  line=$(sed -n '/^const concepts = \[/{n;p}' "$1")
  if [[ "$line" != *"', '"* ]]; then
    return 1
  fi
  first=${line%%"', '"*}
  second=${line##*"', '"}
  first=${first#*\'}
  second=${second%%\'\]*}
  if [ "$2" = 1 ]; then
    printf '%s\n' "$first"
  else
    printf '%s\n' "$second"
  fi
}

# html_concept <html> <id>: the element's initial text.
html_concept() {
  sed -n "s/.*id=\"$2\">\([^<]*\)<.*/\1/p" "$1"
}

# check_pairs_vs_steps <js> <html>: exactly three concepts pairs, one per step.
check_pairs_vs_steps() {
  local pairs steps
  pairs=$(awk '/^const concepts = \[/{f=1; next} /^\];/{f=0} f && /^ \[/' "$1" | wc -l)
  steps=$(count 'data-step="' "$2")
  if [ "$pairs" -ne 3 ] || [ "$steps" -ne 3 ] || [ "$pairs" -ne "$steps" ]; then
    echo "FAIL: concepts pairs ($pairs) vs step buttons ($steps): want exactly 3 and 3"
    return 1
  fi
}

# check_pair0 <js> <html>: concepts[0] == index.html's initial concept texts.
check_pair0() {
  local pt pd ht hd
  pt=$(pair0_field "$1" 1) || { echo "FAIL: $1 has no parseable first concepts pair"; return 1; }
  pd=$(pair0_field "$1" 2) || { echo "FAIL: $1 has no parseable first concepts pair"; return 1; }
  ht=$(html_concept "$2" concept-title)
  hd=$(html_concept "$2" concept-description)
  if [ "$pt" != "Your cluster starts with you." ] ||
     [ "$pd" != "Independent devices. One personal computing environment." ]; then
    echo "FAIL: $1 concepts[0] is not the pinned hero pair: [$pt] / [$pd]"
    return 1
  fi
  if [ -z "$ht" ] || [ -z "$hd" ] || [ "$pt" != "$ht" ] || [ "$pd" != "$hd" ]; then
    echo "FAIL: $1 concepts[0] does not match $2's initial #concept-title/#concept-description VERBATIM: [$pt|$pd] vs [$ht|$hd]"
    return 1
  fi
}

# check_close <js>: Escape and link clicks close the menu; the 0N—03 label.
check_close() {
  local f="$1"
  grep -qF -- "key === 'Escape'" "$f" || { echo "FAIL: $f has no Escape handler"; return 1; }
  grep -qF -- 'closeMenu(); toggle.focus()' "$f" || { echo "FAIL: $f Escape path does not closeMenu then toggle.focus()"; return 1; }
  grep -qF -- 'function closeMenu' "$f" || { echo "FAIL: $f has no closeMenu function"; return 1; }
  grep -qF -- "addEventListener('click', closeMenu)" "$f" || { echo "FAIL: $f does not close the menu on nav link clicks"; return 1; }
  grep -qF -- '0${index + 1}—03' "$f" || { echo "FAIL: $f does not write the #concept-index label as 0N—03"; return 1; }
}

# check_self_contained <js> <css>: zero external references in either file.
check_self_contained() {
  local f
  for f in "$1" "$2"; do
    [ "$(count '@import' "$f")" -eq 0 ] || { echo "FAIL: @import in $f"; return 1; }
    [ "$(count 'url(' "$f")" -eq 0 ] || { echo "FAIL: url( in $f"; return 1; }
    [ "$(count 'eval' "$f")" -eq 0 ] || { echo "FAIL: eval in $f"; return 1; }
    if grep -qE 'https?://' "$f"; then
      echo "FAIL: external http(s) reference in $f (the site is offline-self-contained)"
      return 1
    fi
  done
}

# check_css_contract <css>: the mobile-menu rule and the palette.
check_css_contract() {
  local f="$1"
  grep -qE '^@media\(max-width:720px\).*nav\.open\{display:flex' "$f" || {
    echo "FAIL: $f has no nav.open{display:flex inside an @media(max-width:720px) line"
    return 1
  }
  grep -qF -- ':root{--bg:#092b32;--deep:#07252c;--text:#eef5ef;--muted:#a4bcb9;--teal:#35d8b0;--line:#ffffff20;--ink:#12373b}' "$f" || {
    echo "FAIL: $f does not carry the pinned :root palette (incl. --teal:#35d8b0)"
    return 1
  }
}

# --- the contract on the real targets --------------------------------------

if ! md5_ok; then
  echo "FAIL: md5 pins do not match the targets"
  exit 1
fi
if ! check_headers "$H"; then fail=1; fi
if ! check_dom "$X"; then fail=1; fi
if ! check_pairs_vs_steps "$J" "$X"; then fail=1; fi
if ! check_pair0 "$J" "$X"; then fail=1; fi
if ! check_close "$J"; then fail=1; fi
if ! check_self_contained "$J" "$C"; then fail=1; fi
if ! check_css_contract "$C"; then fail=1; fi
if [ "$fail" -ne 0 ]; then
  exit 1
fi

# --- tamper (a): script.js copy with the concepts array cut to 2 pairs ------

a="$root/tamper-a"
mkdir -p "$a"
cp -a "$J" "$a/script.js"
sed -i "/\['Your memories\. Your machines\./d" "$a/script.js"
if check_pairs_vs_steps "$a/script.js" "$X"; then
  echo "FAIL: tamper (a) inconclusive - a 2-pair concepts array passed the 3-vs-3 pin"
  fail=1
else
  printf 'tamper (a) flagged (expected): 2 concepts pairs vs 3 steps\n'
fi
if ! md5_ok; then
  exit 1
fi

# --- tamper (b): index.html copy with #concept-title renamed -----------------

b="$root/tamper-b"
mkdir -p "$b"
cp -a "$X" "$b/index.html"
sed -i 's/id="concept-title"/id="concept-title-hijacked"/' "$b/index.html"
if check_dom "$b/index.html"; then
  echo "FAIL: tamper (b) inconclusive - a renamed #concept-title passed the DOM pin"
  fail=1
else
  printf 'tamper (b) flagged (expected): renamed #concept-title id\n'
fi
if check_pair0 "$J" "$b/index.html"; then
  echo "FAIL: tamper (b) inconclusive - concepts[0] passed against an index.html with no #concept-title"
  fail=1
else
  printf 'tamper (b) flagged (expected): pair[0] lost its index.html anchor\n'
fi
if ! md5_ok; then
  exit 1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: website front-end contract pinned - _headers is the /* block + exactly 3 security directives, the menu/step/concept DOM contract holds across index.html and script.js, concepts[0] matches index.html's initial hero texts VERBATIM, 3 pairs vs 3 steps, Escape/link menu-close and the 0N—03 label hold, script.js+styles.css are self-contained (no @import/url(/http(s)/eval) with the mobile nav.open rule and pinned palette; both tampers measured, targets md5-intact"
