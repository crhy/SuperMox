#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/apply-patches.sh (f409).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-apply-patches\.sh` prints 0 on EVERY ref: this script has no test on any
# ref, so this is a fresh contract test, not a re-guard. It pins the contracts
# read from the script source (scripts/apply-patches.sh is NOT edited; its md5
# f1ca41d0f9d941f3f82b7f1968e70708 is re-checked at the end):
#   (A) entry gates: no args / 2 args / 3 args -> stderr "usage: apply-patches.sh
#       <outdir>" exit 2 with ZERO fetch-upstream calls recorded; a --list that
#       returns nothing -> "ERROR: fetch-upstream.sh --list returned no
#       components" exit 1; a component whose --src-dir is empty or a missing
#       dir is skipped silently (rsync never called for it, no ERROR, banner
#       still counts it).
#   (B) copy + patch: the fixture source (with a .git/HEAD marker) rsyncs to
#       <outdir>/<c>/<c>/ with .git excluded (marker never in the copy); two
#       *.patch files under patches/<c>/ apply in LC_ALL=C order (B-first before
#       a-second - the run is launched under LC_ALL=en_US.UTF-8, where a plain
#       sort would take a-second first and fail, so a green run pins the
#       LC_ALL=C sort); a patch whose context no longer matches -> "ERROR: patch
#       failed: <p>" + the patch output exit 1; a patch that lands with fuzz ->
#       the exact "ERROR: <name> applies to <c> with fuzz/offset (rebase against
#       the pinned upstream):" exit 1 BEFORE any changelog step runs (the dpkg
#       stub stays silent).
#   (C) changelog + init.d: a fresh version -> first line
#       "pkg (1.0-1+supermox1) unstable; urgency=medium" and the sysvinit body;
#       the -S Version/Source/Distribution queries recorded on a PATH-stub
#       dpkg-parsechangelog (no system dpkg state read); a version already
#       ending +supermoxN is left untouched (Version recorded, no prepend, no
#       Source/Distribution query); a full re-run yields EXACTLY ONE +supermox1
#       entry (idempotent); a Version the stub cannot read -> "ERROR:
#       dpkg-parsechangelog cannot read <cl>" exit 1; Source/Distribution
#       unreadable -> its own ERROR exit 1; an init-scripts.txt line for the
#       component installs init.d/<svc> as debian/<pkg>.<svc>.init mode 0755,
#       while blank/comment/other-component/missing-init.d lines are ignored; a
#       good run prints "Applied patches to <outdir> (<N> components)" exit 0.
#   (D/E) tamper self-tests prove the pinned fuzz guard and the two-temp
#       changelog trick are non-vacuous: dropping the fuzz guard's body lets a
#       fuzzing patch wrongly reach the banner exit 0; collapsing the two-temp
#       trick to `cat "$CL_TMP" "$cl" > "$cl"` (truncate-before-read) drops the
#       original changelog body so the re-run/idempotence assertion fails.
#
# Rule 14: bounded and OFFLINE. The script computes repo_root from `dirname
# $0/..`, so it is copied into scratch repo layouts under the gitignored build/
# (trap-cleaned). It runs there against a planted STUB scripts/fetch-upstream.sh
# (--list / --src-dir per env toggles, recording every call), PATH-stub rsync
# (records its args, then execs /usr/bin/rsync) and PATH-stub
# dpkg-parsechangelog (records every -S query, answers canned
# Version/Source/Distribution, never reads system dpkg state). The scratch dir
# is build/, never /tmp. No sudo, no network, no VM.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/apply-patches.sh"
MD5_EXPECTED="f1ca41d0f9d941f3f82b7f1968e70708"
root="build/test-apply-patches"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$MD5_EXPECTED" ]; then
  echo "FAIL: $SCRIPT md5 $md5_before != expected $MD5_EXPECTED"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() { rm -rf "$root"; }
trap cleanup EXIT

fail=0

# rc/out/counters refreshed by run_ap.
rc=0
out=""
fetch_calls=0
rsync_calls=0
dpkg_calls=0

# mk_scratch <name>: a scratch repo layout under $root holding a copy of the
# script, a planted STUB scripts/fetch-upstream.sh, and a bin/ dir with a
# recording rsync wrapper and a canned dpkg-parsechangelog stub. repo_root and
# everything the script reads resolve inside the scratch, so nothing outside
# build/ is touched.
mk_scratch() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin"
  cp "$SCRIPT" "$s/scripts/apply-patches.sh"

  cat >"$s/scripts/fetch-upstream.sh" <<'STUB_FETCH'
#!/usr/bin/env bash
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${FETCH_LOG:-}" ]; then printf '%s\n' "$*" >>"$FETCH_LOG"; fi
if [ "${1:-}" = "--list" ]; then
  for c in ${STUB_LIST:-}; do printf '%s\n' "$c"; done
  exit 0
fi
if [ "${1:-}" = "--src-dir" ] && [ -n "${2:-}" ]; then
  for e in ${STUB_EMPTY:-}; do
    if [ "$2" = "$e" ]; then exit 0; fi
  done
  printf '%s\n' "$repo_root/fixture/$2"
  exit 0
fi
printf 'stub fetch-upstream: want --list or --src-dir <component>\n' >&2
exit 9
STUB_FETCH

  cat >"$s/bin/rsync" <<'STUB_RSYNC'
#!/usr/bin/env bash
if [ -n "${RSYNC_LOG:-}" ]; then printf '%s\n' "$*" >>"$RSYNC_LOG"; fi
exec /usr/bin/rsync "$@"
STUB_RSYNC

  cat >"$s/bin/dpkg-parsechangelog" <<'STUB_DPKG'
#!/usr/bin/env bash
if [ -n "${DPKG_LOG:-}" ]; then printf '%s\n' "$*" >>"$DPKG_LOG"; fi
field=""
while [ "$#" -gt 0 ]; do
  if [ "$1" = "-S" ] && [ -n "${2:-}" ]; then field="$2"; fi
  shift
done
if [ -n "${STUB_VERSION_FAIL:-}" ] && [ "$field" = "Version" ]; then exit 1; fi
if [ -n "${STUB_FIELD_FAIL:-}" ] && [ "$field" != "Version" ]; then exit 1; fi
case "$field" in
  Version) printf '%s\n' "${STUB_VERSION:-1.0-1}" ;;
  Source) printf '%s\n' "${STUB_SOURCE:-pkg}" ;;
  Distribution) printf '%s\n' "${STUB_DIST:-unstable}" ;;
  *) exit 1 ;;
esac
STUB_DPKG

  chmod +x "$s/scripts/fetch-upstream.sh" "$s/bin/rsync" "$s/bin/dpkg-parsechangelog"
}

# run_ap <name> <arg...>: run the scratch copy of the script with the recording
# stubs and canned dpkg answers; refreshes rc/out and the three call counters.
run_ap() {
  local s="$checkout/$root/$1"
  shift
  : >"$s/fetch.log"
  : >"$s/rsync.log"
  : >"$s/dpkg.log"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      FETCH_LOG="$s/fetch.log" RSYNC_LOG="$s/rsync.log" DPKG_LOG="$s/dpkg.log" \
      STUB_LIST="${STUB_LIST:-}" STUB_EMPTY="${STUB_EMPTY:-}" \
      STUB_VERSION="${STUB_VERSION:-1.0-1}" STUB_SOURCE="${STUB_SOURCE:-pkg}" \
      STUB_DIST="${STUB_DIST:-unstable}" \
      STUB_VERSION_FAIL="${STUB_VERSION_FAIL:-}" STUB_FIELD_FAIL="${STUB_FIELD_FAIL:-}" \
      PATCHES_DIR="$s/patches" INIT_SCRIPTS="${INIT_SCRIPTS:-}" \
      LC_ALL="${RUN_LOCALE:-C}" \
      bash "$s/scripts/apply-patches.sh" "$@" 2>&1
  )" || rc=$?
  fetch_calls=$(grep -c . "$s/fetch.log" 2>/dev/null || true)
  rsync_calls=$(grep -c . "$s/rsync.log" 2>/dev/null || true)
  dpkg_calls=$(grep -c . "$s/dpkg.log" 2>/dev/null || true)
}

# mk_src <scratch> <component>: fixture source tree with a nested file, a
# .git/HEAD marker (must never be copied) and a debian/changelog carrying a
# pristine-entry marker that must survive the changelog prepend.
mk_src() {
  local src="$1/fixture/$2"
  mkdir -p "$src/sub" "$src/.git" "$src/debian"
  printf 'line1\nline2\nline3\n' >"$src/app.txt"
  printf 'deep\n' >"$src/sub/deep.txt"
  printf 'GITMARKER\n' >"$src/.git/HEAD"
  printf 'pkg (1.0-1) unstable; urgency=low\n\n  * pristine entry marker\n\n -- Upstream <u@example.com>  %s\n' "$(date -R)" >"$src/debian/changelog"
}

# mk_patch <from-label> <to-label> <from> <to> <out>: unified diff (a/ b/ labels
# so `patch -p1` strips a component and finds the target file).
mk_patch() {
  diff -u --label "$1" --label "$2" "$3" "$4" >"$5" || true
}

# ---------------------------------------------------------------------------
# (A1) entry gates: no args, 2 args, 3 args -> usage exit 2, ZERO fetch calls.
mk_scratch usage
for args in "" "outdir extra" "outdir a b"; do
  # shellcheck disable=SC2086  # intentional word-split of the argument set
  run_ap usage $args
  if [ "$rc" -ne 2 ]; then
    echo "FAIL: args='$args' exit code $rc, expected 2"
    printf '%s\n' "$out"
    fail=1
  fi
  if ! printf '%s\n' "$out" | grep -qxF "usage: apply-patches.sh <outdir>"; then
    echo "FAIL: args='$args' did not print the exact usage line"
    printf '%s\n' "$out"
    fail=1
  fi
  if [ "$fetch_calls" -ne 0 ]; then
    echo "FAIL: args='$args' made $fetch_calls fetch-upstream calls, expected 0"
    fail=1
  fi
done

# ---------------------------------------------------------------------------
# (A2) --list returns nothing -> exact ERROR exit 1 (the fetch --list is called).
STUB_LIST=""
mk_scratch nolist
run_ap nolist "$checkout/$root/nolist/outdir"
STUB_LIST=widget
if [ "$rc" -ne 1 ]; then
  echo "FAIL: empty --list exit code $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qxF "ERROR: fetch-upstream.sh --list returned no components"; then
  echo "FAIL: empty --list did not print the exact ERROR line"
  printf '%s\n' "$out"
  fail=1
fi
if [ "$fetch_calls" -ne 1 ] || ! grep -qxF -- "--list" "$checkout/$root/nolist/fetch.log"; then
  echo "FAIL: empty --list did not record exactly one fetch --list call (got $fetch_calls)"
  fail=1
fi
if [ "$rsync_calls" -ne 0 ]; then
  echo "FAIL: empty --list still ran rsync ($rsync_calls calls)"
  fail=1
fi

# ---------------------------------------------------------------------------
# (A3) empty --src-dir and missing --src-dir: silently skipped (no rsync, no
# ERROR, no outdir/<c>), but the component is still counted in the banner.
STUB_LIST="emptyc missingc"
STUB_EMPTY="emptyc"
mk_scratch skip
run_ap skip "$checkout/$root/skip/outdir"
STUB_LIST=widget
STUB_EMPTY=
if [ "$rc" -ne 0 ]; then
  echo "FAIL: all-skipped run exit code $rc, expected 0"
  printf '%s\n' "$out"
  fail=1
fi
if printf '%s\n' "$out" | grep -qF 'ERROR'; then
  echo "FAIL: silently-skipped components printed an ERROR line"
  printf '%s\n' "$out"
  fail=1
fi
if [ "$rsync_calls" -ne 0 ]; then
  echo "FAIL: silently-skipped components ran rsync ($rsync_calls calls)"
  fail=1
fi
if [ -e "$checkout/$root/skip/outdir/emptyc" ] || [ -e "$checkout/$root/skip/outdir/missingc" ]; then
  echo "FAIL: a silently-skipped component created a copy dir"
  ls -lR "$checkout/$root/skip/outdir" || true
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qxF "Applied patches to $checkout/$root/skip/outdir (2 components)"; then
  echo "FAIL: all-skipped run did not print the banner counting both components"
  printf '%s\n' "$out"
  fail=1
fi

# ---------------------------------------------------------------------------
# (B) copy + patch paths. A shared staging tree feeds the chained fixtures.
mkdir -p "$root/stage"
printf 'line1\nline2\nline3\n' >"$root/stage/base.txt"
printf 'line1\nMIDLINE\nline3\n' >"$root/stage/mid.txt"
printf 'line1\nAPPLIED\nline3\n' >"$root/stage/fin.txt"

# scratch fixture with the chained patches pre-built (B-first + a-second).
cs="$root/chainpatches"
mkdir -p "$cs/patches/widget"
mk_patch a/app.txt b/app.txt "$checkout/$root/stage/base.txt" "$checkout/$root/stage/mid.txt" "$cs/patches/widget/B-first.patch"
mk_patch a/app.txt b/app.txt "$checkout/$root/stage/mid.txt" "$checkout/$root/stage/fin.txt" "$cs/patches/widget/a-second.patch"

STUB_LIST=widget
RUN_LOCALE=en_US.UTF-8
mk_scratch copy
cp -a "$checkout/$root/chainpatches/patches" "$checkout/$root/copy/"
mk_src "$checkout/$root/copy" widget
run_ap copy "$checkout/$root/copy/outdir"
RUN_LOCALE=C

if [ "$rc" -ne 0 ]; then
  echo "FAIL: copy+patch run exit code $rc, expected 0"
  printf '%s\n' "$out"
  fail=1
fi
# rsync invoked with --exclude .git into <outdir>/<widget>/<widget>/
if ! grep -qF -- '--exclude .git' "$checkout/$root/copy/rsync.log"; then
  echo "FAIL: rsync log does not record the --exclude .git flag"
  cat "$checkout/$root/copy/rsync.log"
  fail=1
fi
if ! grep -qE -- 'widget/widget/' "$checkout/$root/copy/rsync.log"; then
  echo "FAIL: rsync did not copy into <outdir>/<widget>/<widget>/"
  cat "$checkout/$root/copy/rsync.log"
  fail=1
fi
# .git excluded from the copy
if find "$checkout/$root/copy/outdir" -name GITMARKER -print -quit | grep -q .; then
  echo "FAIL: the .git marker leaked into the copy (rsync --exclude .git not pinned)"
  fail=1
fi
# patches applied in LC_ALL=C order (B before a) -> final content
if ! diff -q "$checkout/$root/stage/fin.txt" "$checkout/$root/copy/outdir/widget/widget/app.txt" >/dev/null; then
  echo "FAIL: patched app.txt does not equal final (LC_ALL=C patch order not pinned)"
  diff "$checkout/$root/stage/fin.txt" "$checkout/$root/copy/outdir/widget/widget/app.txt" || true
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qxF "Applied patches to $checkout/$root/copy/outdir (1 components)"; then
  echo "FAIL: copy+patch run did not print the banner"
  printf '%s\n' "$out"
  fail=1
fi

# (B) a patch whose context no longer matches -> ERROR patch failed + exit 1.
mk_scratch badpatch
mkdir -p "$checkout/$root/badpatch/patches/widget"
printf -- '--- a/app.txt\n+++ b/app.txt\n@@ -1,3 +1,3 @@\n line1\n-NOPE\n+CHANGED\n line3\n' \
  >"$checkout/$root/badpatch/patches/widget/99-bad.patch"
mk_src "$checkout/$root/badpatch" widget
run_ap badpatch "$checkout/$root/badpatch/outdir"
if [ "$rc" -ne 1 ]; then
  echo "FAIL: failing patch exit code $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qF "ERROR: patch failed:"; then
  echo "FAIL: failing patch did not print the 'ERROR: patch failed:' line"
  printf '%s\n' "$out"
  fail=1
fi

# (B) a patch that lands with fuzz -> fuzz/offset ERROR exit 1 BEFORE changelog.
mk_scratch fuzz
mkdir -p "$checkout/$root/fuzz/patches/widget"
# a hand-written patch that applies with fuzz (single leading + trailing context
# line where patch expects three): real GNU patch reports "with fuzz 1", exit 0,
# so the script's fuzz/offset guard is what must catch it.
printf -- '--- a/f.txt\n+++ b/f.txt\n@@ -13,3 +13,3 @@\n l13\n-l14\n-l15\n+l14\n+CHANGE\n l16\n' \
  >"$checkout/$root/fuzz/patches/widget/01-fuzz.patch"
mk_src "$checkout/$root/fuzz" widget
printf 'l1\nl2\nl3\nl4\nl5\nl6\nl7\nl8\nl9\nl10\nl11\nl12\nl13\nl14\nl15\nl16\nl17\nl18\nl19\nl20\n' \
  >"$checkout/$root/fuzz/fixture/widget/f.txt"
run_ap fuzz "$checkout/$root/fuzz/outdir"
if [ "$rc" -ne 1 ]; then
  echo "FAIL: fuzzing patch exit code $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qF "applies to widget with fuzz/offset (rebase against the pinned upstream):"; then
  echo "FAIL: fuzzing patch did not print the exact fuzz/offset ERROR line"
  printf '%s\n' "$out"
  fail=1
fi
# the fuzz guard fired before the changelog step: the dpkg stub was never called
if [ "$dpkg_calls" -ne 0 ]; then
  echo "FAIL: a fuzzing patch reached the changelog step (dpkg called $dpkg_calls times)"
  cat "$checkout/$root/fuzz/dpkg.log" || true
  fail=1
fi

# ---------------------------------------------------------------------------
# (C) changelog paths. Fresh version 1.0-1 -> prepend one +supermox1 entry.
STUB_LIST=widget
STUB_VERSION="1.0-1"
STUB_SOURCE=pkg
STUB_DIST=unstable
mk_scratch cl
mk_src "$checkout/$root/cl" widget
run_ap cl "$checkout/$root/cl/outdir"
if [ "$rc" -ne 0 ]; then
  echo "FAIL: changelog run exit code $rc, expected 0"
  printf '%s\n' "$out"
  fail=1
fi
cl_file="$checkout/$root/cl/outdir/widget/widget/debian/changelog"
if ! head -1 "$cl_file" | grep -qxF 'pkg (1.0-1+supermox1) unstable; urgency=medium'; then
  echo "FAIL: fresh changelog first line is not the +supermox1 entry"
  head -5 "$cl_file" || true
  fail=1
fi
if ! grep -qF 'Rebuilt for SuperMox: sysvinit, no systemd.' "$cl_file"; then
  echo "FAIL: fresh changelog is missing the sysvinit rebuild body"
  fail=1
fi
if ! grep -qF 'SuperMox <noreply@supermox.me>' "$cl_file"; then
  echo "FAIL: fresh changelog is missing the SuperMox trailer"
  fail=1
fi
if ! grep -qF 'pristine entry marker' "$cl_file"; then
  echo "FAIL: the two-temp trick dropped the original changelog body"
  fail=1
fi
if ! grep -qE -- '-S Version' "$checkout/$root/cl/dpkg.log" ||
  ! grep -qE -- '-S Source' "$checkout/$root/cl/dpkg.log" ||
  ! grep -qE -- '-S Distribution' "$checkout/$root/cl/dpkg.log"; then
  echo "FAIL: dpkg stub did not record the -S Version/Source/Distribution queries"
  cat "$checkout/$root/cl/dpkg.log" || true
  fail=1
fi

# (C) version already ending +supermox2 -> untouched (Version recorded, no prepend,
# no Source/Distribution query).
STUB_VERSION="1.0-1+supermox2"
mk_scratch clkeep
mk_src "$checkout/$root/clkeep" widget
run_ap clkeep "$checkout/$root/clkeep/outdir"
STUB_VERSION=1.0-1
if [ "$rc" -ne 0 ]; then
  echo "FAIL: +supermox2 changelog run exit code $rc, expected 0"
  printf '%s\n' "$out"
  fail=1
fi
cl_keep="$checkout/$root/clkeep/outdir/widget/widget/debian/changelog"
if ! head -1 "$cl_keep" | grep -qxF 'pkg (1.0-1) unstable; urgency=low'; then
  echo "FAIL: a +supermoxN version changed the changelog first line (must stay untouched)"
  head -5 "$cl_keep" || true
  fail=1
fi
if grep -qF '+supermox1)' "$cl_keep"; then
  echo "FAIL: a +supermoxN version got an extra +supermox1 entry prepended"
  fail=1
fi
if ! grep -qE -- '-S Version' "$checkout/$root/clkeep/dpkg.log"; then
  echo "FAIL: dpkg stub did not record the Version query for the +supermox2 case"
  fail=1
fi
if grep -qE -- '-S (Source|Distribution)' "$checkout/$root/clkeep/dpkg.log"; then
  echo "FAIL: a +supermoxN version still queried Source/Distribution (no continue)"
  fail=1
fi

# (C) idempotence: re-running the whole script yields EXACTLY ONE +supermox1 entry.
STUB_LIST=widget
mk_scratch clidem
mk_src "$checkout/$root/clidem" widget
run_ap clidem "$checkout/$root/clidem/outdir"
run_ap clidem "$checkout/$root/clidem/outdir"
cl_idem="$checkout/$root/clidem/outdir/widget/widget/debian/changelog"
n_super1=$(grep -c 'supermox1)' "$cl_idem" || true)
if [ "$n_super1" -ne 1 ]; then
  echo "FAIL: re-running stacked changelog entries ($n_super1 +supermox1 entries, expected 1)"
  cat "$cl_idem" || true
  fail=1
fi
if ! grep -qF 'pristine entry marker' "$cl_idem"; then
  echo "FAIL: idempotent re-run lost the pristine original changelog body"
  fail=1
fi

# (C) Version unreadable -> "ERROR: dpkg-parsechangelog cannot read <cl>" exit 1.
STUB_VERSION_FAIL=1
mk_scratch clbad
mk_src "$checkout/$root/clbad" widget
run_ap clbad "$checkout/$root/clbad/outdir"
STUB_VERSION_FAIL=
if [ "$rc" -ne 1 ]; then
  echo "FAIL: unreadable changelog exit code $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qE 'ERROR: dpkg-parsechangelog cannot read .*changelog'; then
  echo "FAIL: unreadable changelog did not print the cannot-read ERROR"
  printf '%s\n' "$out"
  fail=1
fi

# (C) Source/Distribution unreadable -> its own ERROR exit 1.
STUB_FIELD_FAIL=1
mk_scratch clfld
mk_src "$checkout/$root/clfld" widget
run_ap clfld "$checkout/$root/clfld/outdir"
STUB_FIELD_FAIL=
if [ "$rc" -ne 1 ]; then
  echo "FAIL: unreadable Source/Distribution exit code $rc, expected 1"
  printf '%s\n' "$out"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qF 'ERROR: dpkg-parsechangelog cannot read Source/Distribution of'; then
  echo "FAIL: unreadable Source/Distribution did not print its ERROR"
  printf '%s\n' "$out"
  fail=1
fi

# (C) init.d copy: the component line installs init.d/<svc> as
# debian/<pkg>.<svc>.init mode 0755; blank/comment/other-component/missing lines
# are ignored.
mk_scratch initd
mk_src "$checkout/$root/initd" widget
mkdir -p "$checkout/$root/initd/init.d"
printf '#!/bin/sh\necho SVC-CONTENT\n' >"$checkout/$root/initd/init.d/svcA"
cat >"$checkout/$root/initd/fixture-init-scripts.txt" <<'INITS'
# full-line comment widget ignored pkgX svcX

widget   pkgA   svcA
# trailing inline comment # widget ignored svcX
notwidget pkgB svcA
widget pkgC svcMissing
INITS
INIT_SCRIPTS="$checkout/$root/initd/fixture-init-scripts.txt"
run_ap initd "$checkout/$root/initd/outdir"
INIT_SCRIPTS=
if [ "$rc" -ne 0 ]; then
  echo "FAIL: init.d run exit code $rc, expected 0"
  printf '%s\n' "$out"
  fail=1
fi
init_out="$checkout/$root/initd/outdir/widget/widget/debian/pkgA.svcA.init"
if [ ! -f "$init_out" ]; then
  echo "FAIL: the matching component line did not install debian/pkgA.svcA.init"
  ls -l "$checkout/$root/initd/outdir/widget/widget/debian" || true
  fail=1
else
  if [ "$(stat -c '%a' "$init_out")" != "755" ]; then
    echo "FAIL: installed init file mode $(stat -c '%a' "$init_out"), expected 755"
    fail=1
  fi
  if ! grep -qF 'SVC-CONTENT' "$init_out"; then
    echo "FAIL: installed init file is not the planted init.d/svcA content"
    fail=1
  fi
fi
if [ -e "$checkout/$root/initd/outdir/widget/widget/debian/pkgC.svcMissing.init" ]; then
  echo "FAIL: a line naming a missing init.d script installed a file"
  fail=1
fi
if [ -e "$checkout/$root/initd/outdir/widget/widget/debian/pkgB.svcA.init" ]; then
  echo "FAIL: an other-component line installed a file for this component"
  fail=1
fi
if ! printf '%s\n' "$out" | grep -qxF "Applied patches to $checkout/$root/initd/outdir (1 components)"; then
  echo "FAIL: init.d run did not print the banner"
  printf '%s\n' "$out"
  fail=1
fi

# ---------------------------------------------------------------------------
# (D) tamper: drop the fuzz guard's body -> a fuzzing patch reaches the banner.
mk_scratch tamperfuzz
mkdir -p "$checkout/$root/tamperfuzz/patches/widget"
# drop the whole fuzz/offset guard if-block (bash forbids an empty then).
sed "/grep -qE 'fuzz|offset'; then/,/^      fi\$/d" \
  "$checkout/$root/fuzz/scripts/apply-patches.sh" \
  >"$checkout/$root/tamperfuzz/scripts/apply-patches.sh"
if grep -qF "grep -qE 'fuzz|offset'" "$checkout/$root/tamperfuzz/scripts/apply-patches.sh"; then
  echo "FAIL: tamper D did not drop the fuzz guard"
  fail=1
fi
bash -n "$checkout/$root/tamperfuzz/scripts/apply-patches.sh"
mkdir -p "$checkout/$root/tamperfuzz/fixture/widget/debian"
cp "$checkout/$root/fuzz/fixture/widget/f.txt" "$checkout/$root/tamperfuzz/fixture/widget/f.txt"
cp "$checkout/$root/fuzz/patches/widget/01-fuzz.patch" "$checkout/$root/tamperfuzz/patches/widget/01-fuzz.patch"
printf 'pkg (1.0-1) unstable; urgency=low\n\n  * pristine\n\n -- Upstream <u@example.com>  %s\n' "$(date -R)" >"$checkout/$root/tamperfuzz/fixture/widget/debian/changelog"
STUB_LIST=widget
run_ap tamperfuzz "$checkout/$root/tamperfuzz/outdir"
if [ "$rc" -eq 1 ] && printf '%s\n' "$out" | grep -qF 'with fuzz/offset'; then
  echo "FAIL: tamper D inconclusive - the fuzz guard still fired (rc=1 fuzz ERROR)"
  fail=1
elif [ "$rc" -ne 0 ] || ! printf '%s\n' "$out" | grep -qF 'Applied patches to'; then
  echo "FAIL: tamper D inconclusive - fuzzing patch did not reach the banner (rc=$rc)"
  printf '%s\n' "$out"
  fail=1
else
  echo "TAMPER FLAGGED (D): without the fuzz guard body a fuzzing patch wrongly reaches the banner exit 0"
fi

# (E) tamper: collapse the two-temp trick to `cat "$CL_TMP" "$cl" > "$cl"`
# (truncate-before-read) -> the original changelog body is dropped, so the
# re-run/idempotence assertion fails.
mk_scratch tampercl
sed -e 's|> "\$CL_TMP\.all"$|> "$cl"|' -e '/cat "\$CL_TMP\.all" > "\$cl"/d' \
  "$checkout/$root/cl/scripts/apply-patches.sh" \
  >"$checkout/$root/tampercl/scripts/apply-patches.sh"
if ! grep -qF 'cat "$CL_TMP" "$cl" > "$cl"' "$checkout/$root/tampercl/scripts/apply-patches.sh" ||
  grep -qE -- '> "\$CL_TMP\.all"' "$checkout/$root/tampercl/scripts/apply-patches.sh"; then
  echo "FAIL: tamper E did not collapse the two-temp trick to a truncate-before-read write"
  fail=1
fi
bash -n "$checkout/$root/tampercl/scripts/apply-patches.sh"
mk_src "$checkout/$root/tampercl" widget
STUB_LIST=widget
run_ap tampercl "$checkout/$root/tampercl/outdir"
if grep -qF 'pristine entry marker' "$checkout/$root/tampercl/outdir/widget/widget/debian/changelog"; then
  echo "FAIL: tamper E inconclusive - the original changelog body survived the truncate-before-read copy"
  fail=1
else
  echo "TAMPER FLAGGED (E): without the two-temp trick the changelog copy truncates before reading, dropping the original body"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  echo "FAIL: $SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: apply-patches.sh pins entry gates (usage exit 2 with zero fetch calls; empty --list ERROR exit 1; empty/missing --src-dir silently skipped with no rsync), the rsync copy (--exclude .git into <outdir>/<c>/<c>/), LC_ALL=C patch order, failing patch 'ERROR: patch failed:' exit 1, fuzz patch 'applies to <c> with fuzz/offset' exit 1 before any changelog, fresh version -> one +supermox1 entry with the sysvinit body + SuperMox trailer, +supermoxN untouched, idempotent re-run (exactly one entry), unreadable changelog + Source/Distribution ERRORs, init.d install mode 0755 + ignored lines, banner exit 0; tamper (D) fuzz-guard and (E) two-temp trick flagged; offline via scratch layout + planted fetch stub + PATH-stub rsync/dpkg-parsechangelog, trap-cleaned, no sudo/network/tmp"
