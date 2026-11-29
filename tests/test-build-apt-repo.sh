#!/usr/bin/env bash
set -euo pipefail

# Fresh offline guard for scripts/build-apt-repo.sh (f402).
# `git rev-list --all | xargs git ls-tree -r --name-only | grep -c
# test-build-apt-repo` prints 0 on EVERY ref: this script has no test on any
# ref, so this is a fresh contract test, not a re-guard. It pins the
# check-ordered die contracts and the selection rules read from the script
# source (scripts/build-apt-repo.sh is NOT edited; its md5 is re-checked at
# the end):
#   (A) missing DEB_DIR -> "build-apt-repo: no deb dir: <DEB_DIR>" exit 1,
#       fires BEFORE the keyring and clone checks and before any gpg call
#       (run with a missing keyring, an absent repo dir and no .debs);
#   (B) missing KEYRING -> "build-apt-repo: no keyring: <KEYRING>" exit 1,
#       fires before the clone check (the shipped default keyring
#       packaging/supermox-ve/usr/share/keyrings/supermox-archive-keyring.gpg
#       IS on HEAD; the test points SUPERMOX_APT_KEYRING at a nonexistent
#       scratch path, so this is a fixture-path test);
#   (C) APT_REPO_DIR absent -> "<dir> is not a clone of crhy/supermox-apt:
#       run 'git clone https://github.com/crhy/supermox-apt' there first"
#       exit 1 (no gpg call);
#   (D) the NON-CLONE refusal (the key safety contract): APT_REPO_DIR exists
#       as a directory but is NOT a git clone toplevel - it merely sits
#       inside another scratch `git init` repo, so
#       `git -C <dir> rev-parse --show-toplevel` resolves to the OUTER repo's
#       root != the dir -> the SAME die exit 1, NOTHING is written under it,
#       and gpg is never called (stub marker absent);
#   (E) substituted signing identity: a PATH stub gpg whose
#       `--show-keys --with-colons` prints a fingerprint DIFFERENT from the
#       pinned SIGNING_KEY -> "signing key does not match the shipped archive
#       key" exit 1, and dists/ + pool/ are never created;
#   (F) no private key: a stub gpg whose `--list-secret-keys` exits non-zero
#       -> "no secret key <signing key> available for signing" exit 1, and
#       dists/ + pool/ are never created;
#   (G) the selection rules (the meat, lines 67-117), reached after the stub
#       gpg passes (fpr == pinned SIGNING_KEY, --list-secret-keys exit 0):
#       DEB_DIR seeded with foo_1.0_all.deb, foo_1.2_all.deb,
#       foo-dbgsym_1.2_all.deb, bar_2.0_amd64.deb, baz_9.9_armhf.deb (arch
#       NOT published) and a junk-named file; after the run the pool under
#       the scratch APT_REPO_DIR holds EXACTLY foo_1.2_all.deb (newest wins
#       via `dpkg --compare-versions ... gt`; a stale pre-seeded
#       foo_0.9_all.deb pool copy is wiped), bar_2.0_amd64.deb present,
#       baz ABSENT (armhf not published, WARNed), foo-dbgsym ABSENT (the
#       *-dbgsym_*/*-build-deps_* skip) and the junk name WARNed and
#       skipped; with a stub apt-ftparchive the canned index splits into
#       dists/supermox/main/binary-{amd64,arm64,all} (arm64 empty) and
#       Release/Release.gpg/InRelease publish;
#   (H) all-skipped set: a DEB_DIR containing ONLY *-dbgsym_*/*-build-deps_*
#       .debs -> "no SuperMox .debs found in <DEB_DIR>" exit 1 (the managed
#       array is empty) and no .deb reaches the pool.
#
# Rule 14: the test is bounded and OFFLINE: everything lives under the
# gitignored build/ - scratch DEB_DIRs, scratch KEYRING files, scratch
# APT_REPO_DIRs (a real `git init` clone with dists/ + pool/ for the
# success-path cases; a subdir of a scratch repo for the non-clone case) -
# plus PATH stubs for gpg and apt-ftparchive placed FIRST on PATH
# (external-command override, same pattern as a stubbed fetch-upstream.sh).
# No network, no real signing, no real apt-ftparchive output validity; the
# fixture .debs are empty placeholder files with correct names;
# trap-cleaned; no sudo, no /tmp.
#
# Rule 5/10: sysvinit only - nothing here adds or names systemd.
#
# Tamper self-tests prove non-vacuity and are reported: (a) removing the
# `[ rev-parse --show-toplevel = APT_REPO_DIR ]` non-clone guard (line 46)
# must let the script proceed to write pool/ and dists/ metadata under the
# non-clone dir and call gpg; (b) removing the `*-dbgsym_*`/`*-build-deps_*`
# skip in the selection loop must put a dbgsym .deb into the pool and
# publish it. Both tampers run on scratch copies and are flagged.

cd "$(dirname "$0")/.."
checkout="$PWD"

SCRIPT="scripts/build-apt-repo.sh"
SHIPPED_KEYRING="packaging/supermox-ve/usr/share/keyrings/supermox-archive-keyring.gpg"
PINNED_KEY="D7FA64A80A5D7ABA007C701AF0D2E8CFC76CE6CF"
CLONE_DIE_SUFFIX="is not a clone of crhy/supermox-apt: run 'git clone https://github.com/crhy/supermox-apt' there first"

root="build/test-build-apt-repo"

if [ ! -f "$SCRIPT" ]; then
  echo "FAIL: $SCRIPT does not exist"
  exit 1
fi
md5_before=$(md5sum "$SCRIPT" | awk '{print $1}')

if [ ! -f "$SHIPPED_KEYRING" ]; then
  echo "FAIL: the shipped keyring $SHIPPED_KEYRING is not on HEAD"
  exit 1
fi

rm -rf "$root"
mkdir -p "$root"
cleanup() {
  rm -rf "$root"
}
trap cleanup EXIT

failed=0
fail() { echo "FAIL: $1"; failed=1; }
ok() { echo "OK: $1"; }

rc=0
out=""

# mk_scratch <name>: scratch repo root with a copy of the script, a stub gpg
# and a stub apt-ftparchive in <scratch>/bin (placed FIRST on PATH at run
# time), and <scratch>/build for the script's own mktemp. Echoes the path.
mk_scratch() {
  local s="$checkout/$root/$1"
  rm -rf "$s"
  mkdir -p "$s/scripts" "$s/bin" "$s/build"
  cp "$SCRIPT" "$s/scripts/build-apt-repo.sh"
  # Stub gpg: --show-keys prints STUB_GPG_FPR (what the script parses from
  # the KEYRING file), --list-secret-keys exits STUB_GPG_SECRET_RC, --verify
  # exits 0, signing ops just write their --output file. It records every
  # call in STUB_GPG_MARKER (if set). No real crypto, no keyring parsing.
  cat >"$s/bin/gpg" <<'STUB_GPG'
#!/usr/bin/env bash
if [ -n "${STUB_GPG_MARKER:-}" ]; then
  printf 'gpg %s\n' "$*" >>"$STUB_GPG_MARKER"
fi
for a in "$@"; do
  case "$a" in
    --show-keys) printf 'fpr:::::::::%s:\n' "${STUB_GPG_FPR:-}"; exit 0 ;;
    --list-secret-keys) exit "${STUB_GPG_SECRET_RC:-0}" ;;
    --verify) exit 0 ;;
  esac
done
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = "--output" ]; then out="$a"; fi
  prev="$a"
done
if [ -n "$out" ]; then printf 'stub-signature\n' >"$out"; fi
exit 0
STUB_GPG
  # Stub apt-ftparchive: `packages ...` prints a canned Packages index (two
  # records: bar/amd64 and foo/all), `release .` prints a canned Release.
  cat >"$s/bin/apt-ftparchive" <<'STUB_FTP'
#!/usr/bin/env bash
case " $* " in
  *" packages "*)
    cat <<'CANNED_PACKAGES'
Package: bar
Version: 2.0
Architecture: amd64
Filename: pool/main/b/bar/bar_2.0_amd64.deb

Package: foo
Version: 1.2
Architecture: all
Filename: pool/main/f/foo/foo_1.2_all.deb

CANNED_PACKAGES
    ;;
  *" release "*)
    cat <<'CANNED_RELEASE'
Origin: SuperMox
Label: SuperMox apt repository
Suite: supermox
Codename: supermox
Components: main
Architectures: amd64 arm64 all
CANNED_RELEASE
    ;;
esac
exit 0
STUB_FTP
  chmod +x "$s/bin/gpg" "$s/bin/apt-ftparchive"
  printf '%s\n' "$s"
}

# mk_debdir <dir> [names...]: empty placeholder .debs with correct names.
mk_debdir() {
  local d="$1"
  shift
  rm -rf "$d"
  mkdir -p "$d"
  local f
  for f in "$@"; do
    : >"$d/$f"
  done
}

# mk_clone <dir>: a scratch `git init` clone with dists/ + pool/ present.
mk_clone() {
  local d="$1"
  rm -rf "$d"
  mkdir -p "$d"
  git init -q "$d"
  mkdir -p "$d/dists/supermox/main" "$d/pool/main"
}

# Globals set before every run_case: the stub identity, secret-key exit,
# marker file, and the SUPERMOX_APT_KEYRING value the script sees.
RUN_FPR="$PINNED_KEY"
RUN_SECRET_RC=0
RUN_MARKER=""
RUN_KEYRING=""

# run_case <scratch> <DEB_DIR arg> <APT_REPO_DIR arg>
run_case() {
  local s="$1" deb="$2" repo="$3"
  rc=0
  out="$(
    env PATH="$s/bin:$PATH" \
      SUPERMOX_APT_KEYRING="$RUN_KEYRING" \
      STUB_GPG_FPR="$RUN_FPR" \
      STUB_GPG_SECRET_RC="$RUN_SECRET_RC" \
      STUB_GPG_MARKER="$RUN_MARKER" \
      bash "$s/scripts/build-apt-repo.sh" "$deb" "$repo" 2>&1
  )" || rc=$?
}

check_rc() {
  if [ "$rc" -ne "$1" ]; then
    fail "$2: exit code $rc, expected $1 (output: $out)"
  fi
}

check_has() {
  if ! printf '%s\n' "$out" | grep -qF -- "$1"; then
    fail "$2: output does not contain: $1 (output: $out)"
  fi
}

check_die_is() {
  if ! printf '%s\n' "$out" | grep -qxF -- "$1"; then
    fail "$2: stderr line is not exactly: $1 (output: $out)"
  fi
}

# count_files <dir>: number of plain files directly in dir (0 if absent).
count_files() {
  local d="$1"
  if [ ! -d "$d" ]; then printf '0\n'; return; fi
  find "$d" -maxdepth 1 -type f | wc -l | tr -d ' '
}

# ---------------------------------------------------------------------------
# (A) missing DEB_DIR fires FIRST: no .debs, missing keyring, absent repo.
s=$(mk_scratch a)
RUN_KEYRING="$s/keyring-absent"
RUN_MARKER="$s/gpg-calls"
mkdir -p "$s/plain-dir"
run_case "$s" "$s/no-deb-dir" "$s/plain-dir"
check_rc 1 "(A) missing DEB_DIR exit code"
check_die_is "build-apt-repo: no deb dir: $s/no-deb-dir" "(A) first-check die message"
if [ ! -e "$s/gpg-calls" ]; then ok "(A) no deb dir wins over keyring/clone/no-debs and touches no gpg"; else fail "(A) gpg was called"; fi

# (B) missing KEYRING fires before the clone check (fixture-path test: the
# shipped default keyring IS on HEAD, checked above).
mkdir -p "$s/debs"
: >"$s/debs/foo_1.0_all.deb"
run_case "$s" "$s/debs" "$s/no-repo"
check_rc 1 "(B) missing KEYRING exit code"
check_die_is "build-apt-repo: no keyring: $s/keyring-absent" "(B) second-check die message"
ok "(B) no keyring reported (SUPERMOX_APT_KEYRING fixture path)"

RUN_KEYRING="$s/keyring"
: >"$s/keyring"

# (C) APT_REPO_DIR absent -> the "is not a clone" die.
run_case "$s" "$s/debs" "$s/no-repo"
check_rc 1 "(C) absent APT_REPO_DIR exit code"
check_die_is "build-apt-repo: $s/no-repo $CLONE_DIE_SUFFIX" "(C) absent-dir die message"
ok "(C) absent APT_REPO_DIR refuses to run"

# (D) NON-CLONE refusal: APT_REPO_DIR merely sits inside another scratch repo.
mk_scratch_d=$(mk_scratch d)
mkdir -p "$mk_scratch_d/outer"
git init -q "$mk_scratch_d/outer"
mkdir -p "$mk_scratch_d/outer/not-a-clone"
RUN_KEYRING="$mk_scratch_d/keyring"
: >"$RUN_KEYRING"
RUN_MARKER="$mk_scratch_d/gpg-calls"
mk_debdir "$mk_scratch_d/debs" foo_1.0_all.deb
run_case "$mk_scratch_d" "$mk_scratch_d/debs" "$mk_scratch_d/outer/not-a-clone"
check_rc 1 "(D) non-clone dir exit code"
check_die_is "build-apt-repo: $mk_scratch_d/outer/not-a-clone $CLONE_DIE_SUFFIX" "(D) non-clone die message"
if [ -z "$(ls -A "$mk_scratch_d/outer/not-a-clone")" ]; then
  ok "(D) NOTHING written under the non-clone dir"
else
  fail "(D) the non-clone dir was written into: $(ls -A "$mk_scratch_d/outer/not-a-clone")"
fi
if [ ! -e "$mk_scratch_d/gpg-calls" ]; then
  ok "(D) the guard fires BEFORE any gpg/apt-ftparchive call (no stubs needed)"
else
  fail "(D) gpg was called for the non-clone dir"
fi

# (E) substituted signing identity -> die, no metadata created.
e=$(mk_scratch e)
RUN_KEYRING="$e/keyring"
: >"$RUN_KEYRING"
RUN_FPR="0000000000000000000000000000000000000000"
RUN_MARKER="$e/gpg-calls"
mk_debdir "$e/debs" foo_1.0_all.deb
mk_clone "$e/repo"
run_case "$e" "$e/debs" "$e/repo"
check_rc 1 "(E) foreign signing key exit code"
check_has "signing key does not match the shipped archive key" "(E) fingerprint-mismatch die"
if [ -z "$(find "$e/repo/pool" "$e/repo/dists" -type f)" ]; then
  ok "(E) foreign key refuses before writing any pool/dists metadata"
else
  fail "(E) foreign key wrote metadata: $(find "$e/repo/pool" "$e/repo/dists" -type f | tr '\n' ' ')"
fi

# (F) no secret key -> die, no metadata created.
f=$(mk_scratch f)
RUN_KEYRING="$f/keyring"
: >"$RUN_KEYRING"
RUN_FPR="$PINNED_KEY"
RUN_SECRET_RC=1
mk_debdir "$f/debs" foo_1.0_all.deb
mk_clone "$f/repo"
run_case "$f" "$f/debs" "$f/repo"
check_rc 1 "(F) missing secret key exit code"
check_has "no secret key $PINNED_KEY available for signing" "(F) no-secret-key die"
if [ -z "$(find "$f/repo/pool" "$f/repo/dists" -type f)" ]; then
  ok "(F) no secret key refuses before writing any pool/dists metadata"
else
  fail "(F) no secret key wrote metadata: $(find "$f/repo/pool" "$f/repo/dists" -type f | tr '\n' ' ')"
fi

# (G) selection rules after the stub gpg passes.
g=$(mk_scratch g)
RUN_KEYRING="$g/keyring"
: >"$RUN_KEYRING"
RUN_FPR="$PINNED_KEY"
RUN_SECRET_RC=0
RUN_MARKER="$g/gpg-calls"
mk_debdir "$g/debs" foo_1.0_all.deb foo_1.2_all.deb foo-dbgsym_1.2_all.deb \
  bar_2.0_amd64.deb baz_9.9_armhf.deb junkname.deb
mk_clone "$g/repo"
mkdir -p "$g/repo/pool/main/f/foo"
: >"$g/repo/pool/main/f/foo/foo_0.9_all.deb"
run_case "$g" "$g/debs" "$g/repo"
if [ "$rc" -ne 0 ]; then
  fail "(G) success-path run exit code $rc (output: $out)"
fi
check_has "Published 2 package(s) from $g/debs into $g/repo/dists/supermox" "(G) published 2 managed packages"
check_has "WARN: skipping unparseable deb name: junkname.deb" "(G) junk name WARNed"
check_has "WARN: skipping baz_9.9_armhf.deb (arch armhf not published by this suite)" "(G) unpublished arch WARNed"
foo_pool="$g/repo/pool/main/f/foo"
if [ "$(count_files "$foo_pool")" -eq 1 ] && [ -f "$foo_pool/foo_1.2_all.deb" ]; then
  ok "(G) foo's pool dir holds EXACTLY the newest .deb (foo_1.2_all.deb; stale 0.9 wiped, 1.0 skipped by dpkg --compare-versions gt)"
else
  fail "(G) foo pool: $(ls -A "$foo_pool" 2>/dev/null | tr '\n' ' ')"
fi
if [ -f "$g/repo/pool/main/b/bar/bar_2.0_amd64.deb" ]; then
  ok "(G) bar_2.0_amd64 published"
else
  fail "(G) bar_2.0_amd64 missing from the pool"
fi
if [ -z "$(find "$g/repo/pool" -name 'baz_*')" ] && [ ! -e "$g/repo/pool/main/b/baz" ]; then
  ok "(G) baz (armhf) ABSENT from the pool"
else
  fail "(G) baz (armhf) reached the pool"
fi
if [ -z "$(find "$g/repo/pool" -name '*dbgsym*')" ]; then
  ok "(G) foo-dbgsym ABSENT from the pool (dbgsym skip)"
else
  fail "(G) foo-dbgsym reached the pool"
fi
if [ -z "$(find "$g/repo/pool" -name 'junkname*')" ]; then
  ok "(G) junk name skipped from the pool"
else
  fail "(G) junk name reached the pool"
fi
if grep -qF -- "Package: foo" "$g/repo/dists/supermox/main/binary-all/Packages" \
  && grep -qF -- "Package: bar" "$g/repo/dists/supermox/main/binary-amd64/Packages" \
  && [ ! -s "$g/repo/dists/supermox/main/binary-arm64/Packages" ] \
  && [ -s "$g/repo/dists/supermox/main/binary-all/Packages.gz" ]; then
  ok "(G) canned index split into binary-{amd64,arm64,all} (arm64 empty) and gzipped"
else
  fail "(G) binary-* index split"
fi
if [ -f "$g/repo/dists/supermox/Release" ] && [ -f "$g/repo/dists/supermox/Release.gpg" ] \
  && [ -f "$g/repo/dists/supermox/InRelease" ]; then
  ok "(G) Release + InRelease + Release.gpg published (stub gpg, no real signing)"
else
  fail "(G) Release/InRelease/Release.gpg not published"
fi
if [ -e "$g/gpg-calls" ]; then
  ok "(G) stub gpg on PATH was used for key check, secret check and signing"
else
  fail "(G) stub gpg never called on the success path"
fi

# (H) all-skipped set -> "no SuperMox .debs found in <DEB_DIR>".
h=$(mk_scratch h)
RUN_KEYRING="$h/keyring"
: >"$RUN_KEYRING"
RUN_FPR="$PINNED_KEY"
RUN_SECRET_RC=0
mk_debdir "$h/debs" supermox-ve-dbgsym_1.0_amd64.deb supermox-ve-build-deps_1.0_all.deb
mk_clone "$h/repo"
run_case "$h" "$h/debs" "$h/repo"
check_rc 1 "(H) all-skipped exit code"
check_has "no SuperMox .debs found in $h/debs" "(H) empty managed array die"
if [ -z "$(find "$h/repo/pool" -type f)" ]; then
  ok "(H) no .deb staged in the pool for an all-skipped set"
else
  fail "(H) pool polluted: $(find "$h/repo/pool" -type f)"
fi

# ---------------------------------------------------------------------------
# Tamper (a): drop the non-clone guard (line 46) -> the non-clone dir is
# written into and gpg runs. Scratch copy only; scripts/build-apt-repo.sh
# stays untouched.
ta=$(mk_scratch ta)
sed -i '/git -C "\$APT_REPO_DIR" rev-parse --show-toplevel 2>\/dev\/null)" = "\$APT_REPO_DIR" \]/,+1d' \
  "$ta/scripts/build-apt-repo.sh"
if grep -qF -- 'rev-parse --show-toplevel' "$ta/scripts/build-apt-repo.sh" \
  || [ "$(grep -c "$CLONE_DIE_SUFFIX" "$ta/scripts/build-apt-repo.sh")" -ne 1 ]; then
  fail "(a) tamper did not remove exactly the non-clone guard"
fi
bash -n "$ta/scripts/build-apt-repo.sh"
mkdir -p "$ta/outer"
git init -q "$ta/outer"
mkdir -p "$ta/outer/not-a-clone"
RUN_KEYRING="$ta/keyring"
: >"$RUN_KEYRING"
RUN_FPR="$PINNED_KEY"
RUN_SECRET_RC=0
RUN_MARKER="$ta/gpg-calls"
mk_debdir "$ta/debs" foo_1.0_all.deb foo_1.2_all.deb bar_2.0_amd64.deb
run_case "$ta" "$ta/debs" "$ta/outer/not-a-clone"
if [ "$rc" -eq 0 ] && [ -f "$ta/outer/not-a-clone/pool/main/b/bar/bar_2.0_amd64.deb" ] \
  && [ -f "$ta/outer/not-a-clone/dists/supermox/Release" ] \
  && [ -e "$ta/gpg-calls" ]; then
  echo "TAMPER FLAGGED (a): without the rev-parse non-clone guard the script proceeds (rc 0) and writes pool/ + dists/ metadata under the non-clone dir; gpg runs"
else
  fail "(a) tamper NOT flagged: guard-free run rc=$rc; pool/dists: $(ls -A "$ta/outer/not-a-clone" 2>/dev/null | tr '\n' ' ')"
fi

# Tamper (b): drop the dbgsym/build-deps skip -> a dbgsym .deb pollutes the
# pool and gets published. Scratch copy only.
tb=$(mk_scratch tb)
sed -i '/\*-dbgsym_\*\.deb | \*-build-deps_\*\.deb) continue ;;/d' "$tb/scripts/build-apt-repo.sh"
if grep -qF -- ') continue ;;' "$tb/scripts/build-apt-repo.sh"; then
  fail "(b) tamper did not remove the dbgsym/build-deps skip"
fi
bash -n "$tb/scripts/build-apt-repo.sh"
RUN_KEYRING="$tb/keyring"
: >"$RUN_KEYRING"
RUN_FPR="$PINNED_KEY"
RUN_SECRET_RC=0
mk_debdir "$tb/debs" foo_1.0_all.deb foo_1.2_all.deb foo-dbgsym_1.2_all.deb bar_2.0_amd64.deb
mk_clone "$tb/repo"
run_case "$tb" "$tb/debs" "$tb/repo"
if [ "$rc" -eq 0 ] && [ -f "$tb/repo/pool/main/f/foo-dbgsym/foo-dbgsym_1.2_all.deb" ] \
  && printf '%s\n' "$out" | grep -qF -- "Published 3 package(s)"; then
  echo "TAMPER FLAGGED (b): without the dbgsym/build-deps skip the dbgsym .deb lands in the pool and is published (Published 3)"
else
  fail "(b) tamper NOT flagged: rc=$rc; dbgsym pool: $(ls -A "$tb/repo/pool/main/f" 2>/dev/null | tr '\n' ' ')"
fi

# ---------------------------------------------------------------------------
md5_after=$(md5sum "$SCRIPT" | awk '{print $1}')
if [ "$md5_before" != "$md5_after" ]; then
  fail "$SCRIPT was edited during the test (md5 $md5_before -> $md5_after)"
fi

if [ "$failed" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/build-apt-repo.sh contracts pinned (A no-deb-dir first, B no-keyring, C missing-dir, D non-clone refusal before writing, E fingerprint mismatch, F no secret key, G selection rules, H all-skipped) + tamper (a)/(b) flagged; offline via PATH stubs, trap-cleaned, no sudo, no /tmp"
