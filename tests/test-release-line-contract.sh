#!/usr/bin/env bash
# tests/test-release-line-contract.sh — offline tests for the SuperMox release
# line contract in config/release (task f465).
#
# config/release holds the SuperMox release line (its only line, 11.26) and
# scripts/build-iso.sh derives the ISO name supermox-<release>-pc-<arch>.iso
# from it, keeping the release line INDEPENDENT of the Spaced base version
# (spaced_version stays the base: /etc/supermox/release SUPERMOX_BASE and the
# GRUB "Spaced Linux" naming). tests/test-build-iso.sh checks the base-line
# NOTE logic and non-emptiness only; this test pins the literal release line,
# the ISO-name derivation, the base-independence invariant, and build-iso.sh's
# own missing/empty guards for config/release.
set -euo pipefail

cd "$(dirname "$0")/.."

release_file="config/release"
target="scripts/build-iso.sh"

missing=0

if [ ! -f "$release_file" ]; then
  echo "FAIL: $release_file does not exist"
  exit 1
fi
if [ ! -f "$target" ]; then
  echo "FAIL: $target does not exist"
  exit 1
fi

# --- (a) the literal release-line pin --------------------------------------
release_line="$(head -n1 "$release_file" | tr -d '[:space:]')"
if [ "$release_line" != "11.26" ]; then
  echo "FAIL: config/release first trimmed line is '$release_line', the SuperMox release line must be 11.26"
  missing=1
fi

# --- (b) the ISO-name derivation and base independence in $target ----------
if ! grep -qF -- 'iso_name="supermox-${release}-pc-${SUPERMOX_ARCH}.iso"' "$target"; then
  echo "FAIL: $target does not derive the ISO name from the release line as supermox-\${release}-pc-\${SUPERMOX_ARCH}.iso"
  missing=1
fi
if grep -qF -- 'iso_name="supermox-${spaced_version}' "$target"; then
  echo "FAIL: $target derives the ISO name from the Spaced base version; the release line must stay independent"
  missing=1
fi
if ! grep -qF -- 'release_file="$repo_root/config/release"' "$target"; then
  echo "FAIL: $target does not read the release line from config/release"
  missing=1
fi
if ! grep -qF -- 'release="$(trim "$(head -n1 "$release_file")")"' "$target"; then
  echo "FAIL: $target does not trim the first line of config/release into \$release"
  missing=1
fi
# The release line is its own setting: the comment says so, /etc/supermox/release
# SUPERMOX_BASE keeps naming the Spaced base (never the release), and the release
# line itself is what SUPERMOX_VERSION ships.
if ! grep -qF -- 'not derived from the Spaced base' "$target"; then
  echo "FAIL: $target lost the comment stating the SuperMox release line is not derived from the Spaced base"
  missing=1
fi
if ! grep -qF -- 'spaced_version stays the Spaced base version' "$target"; then
  echo "FAIL: $target lost the comment keeping spaced_version as the Spaced base version"
  missing=1
fi
if ! grep -qF -- 'SUPERMOX_BASE=spaced-$spaced_version' "$target"; then
  echo "FAIL: the etc/supermox/release SUPERMOX_BASE no longer stays the Spaced base (spaced_version)"
  missing=1
fi
if grep -qF -- 'SUPERMOX_BASE=spaced-$release' "$target"; then
  echo "FAIL: SUPERMOX_BASE is derived from the SuperMox release line instead of the Spaced base"
  missing=1
fi
if ! grep -qF -- 'SUPERMOX_VERSION=$release' "$target"; then
  echo "FAIL: the etc/supermox/release SUPERMOX_VERSION no longer holds the config/release line"
  missing=1
fi

# --- (c) build-iso.sh's own guards for config/release ----------------------
if ! grep -qF -- '[ -f "$release_file" ] || fail "no config/release' "$target"; then
  echo "FAIL: $target lost its guard failing the build when config/release is missing"
  missing=1
fi
if ! grep -qF -- '[ -n "$release" ] || fail "config/release is empty' "$target"; then
  echo "FAIL: $target lost its guard failing the build when config/release is empty"
  missing=1
fi

# --- (d) non-vacuity: a tampered scratch copy changes the derived ISO name ---
# Every path comes from the local settings, as in test-build-iso.sh.
source scripts/local-env.sh

scratch="$PWD/build/test-release-line-contract"
rm -rf "$scratch"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch"
cp -r scripts config packaging "$scratch/"
printf '99.99\n' > "$scratch/config/release"
# A stand-in build/supermox-manager_*.deb so stage_manager has a newest deb in
# the scratch copy: --dry-run only prints its rm/cp, it never packages it.
mkdir -p "$scratch/build"
: > "$scratch/build/supermox-manager_0.0.1_all.deb"

# The literal pin from (a) must FAIL on the tampered file, or it is vacuous.
if [ "$(head -n1 "$scratch/config/release" | tr -d '[:space:]')" = "$release_line" ]; then
  echo "FAIL: the literal release pin accepted the tampered config/release (vacuous test)"
  missing=1
fi

run_scratch() {
  SUPERMOX_SPACED_REPO="$SUPERMOX_SPACED_REPO" SUPERMOX_ARCH=amd64 \
    SUPERMOX_SPACED_WORKTREE="$scratch/wt" SUPERMOX_DEBS_DIR="$scratch/debs" \
    bash "$scratch/scripts/build-iso.sh" --dry-run
}

# bash leaves the variable unbound when a command substitution fails, and the
# guards exit build-iso.sh non-zero on purpose; capture stdout+stderr together
# with the exit code as the last line so every run is inspectable.
run_scratch_report() {
  { run_scratch 2>&1; printf '@rc=%s@\n' "$?"; }
}
ran_ok() { printf '%s\n' "$1" | grep -qxF -- '@rc=0@'; }

tamper_out="$(run_scratch_report)"
if ! ran_ok "$tamper_out"; then
  echo "FAIL: the scratch build-iso.sh --dry-run failed on a tampered config/release:"
  printf '%s\n' "$tamper_out"
  missing=1
fi
if ! printf '%s\n' "$tamper_out" | grep -qF -- 'supermox-99.99-pc-amd64.iso'; then
  echo "FAIL: with config/release=99.99 the scratch --dry-run did not derive supermox-99.99-pc-amd64.iso: the ISO name is not derived from config/release"
  missing=1
fi
if printf '%s\n' "$tamper_out" | grep -qF -- 'supermox-11.26-pc-amd64.iso'; then
  echo "FAIL: the scratch --dry-run still derived the ISO name from the real release 11.26"
  missing=1
fi
if ! printf '%s\n' "$tamper_out" | grep -qF -- 'release line 99.99'; then
  echo "FAIL: the scratch --dry-run does not report the tampered release line"
  missing=1
fi

# The guards are live, not just text: a scratch copy without config/release and
# one with an empty config/release must both fail the --dry-run by name.
rm -f "$scratch/config/release"
guard_out="$(run_scratch_report)"
if ran_ok "$guard_out"; then
  echo "FAIL: the scratch --dry-run accepted a copy with no config/release"
  missing=1
elif ! printf '%s\n' "$guard_out" | grep -qF -- 'no config/release'; then
  echo "FAIL: the missing config/release guard did not name config/release:"
  printf '%s\n' "$guard_out"
  missing=1
fi
printf '\n' > "$scratch/config/release"
guard_out="$(run_scratch_report)"
if ran_ok "$guard_out"; then
  echo "FAIL: the scratch --dry-run accepted an empty config/release"
  missing=1
elif ! printf '%s\n' "$guard_out" | grep -qF -- 'config/release is empty'; then
  echo "FAIL: the empty config/release guard did not say config/release is empty:"
  printf '%s\n' "$guard_out"
  missing=1
fi

rm -rf "$scratch"
trap - EXIT

if [ "$missing" -ne 0 ]; then
  exit 1
fi

echo "OK: config/release pins the SuperMox release line 11.26; scripts/build-iso.sh derives supermox-<release>-pc-<arch>.iso from it (a tampered 99.99 release derives supermox-99.99-pc-amd64.iso and fails the literal pin), keeps the release line independent of the Spaced base (SUPERMOX_BASE stays spaced-\$spaced_version), and fails on a missing or empty config/release"
