#!/usr/bin/env bash
# Probe every name in a debian/control's Build-Depends against apt inside the build VM.
# apt-get install does not take version constraints, so each dependency string is split
# into name + constraint: the name is resolved with `apt-get install -s` (which also
# resolves virtual packages from debcargo's versioned `Provides:`), and the resolved
# version is then compared with dpkg --compare-versions.
# Prints "MISSING <dep>" for each dependency apt cannot satisfy, "OK <dep> <version>" otherwise.
# usage: scripts/vm-probe-build-deps.sh <vm-source-dir-under-/root/build> [control-relative-path]
set -euo pipefail
repo_root="$(cd "$(dirname "$0")/.." && pwd)"
vm_ssh="$repo_root/scripts/vm-ssh.sh"

src="${1:?usage: vm-probe-build-deps.sh <vm-source-dir> [control path]}"
ctl="${2:-debian/control}"

bash "$vm_ssh" "bash -s -- '$src' '$ctl'" <<'REMOTE'
set -e
src="$1"; ctl="$2"
cd "/root/build/$src"
[ -f "$ctl" ] || { echo "ERROR: no $ctl under /root/build/$src" >&2; exit 2; }
while IFS= read -r dep; do
  [ -n "$dep" ] || continue
  name="${dep%% \(*}"
  constraint="${dep#"$name"}"
  pkg="$name"
  case "$pkg" in *:native) pkg="${pkg%%:*}" ;; esac
  op=""; want=""
  if [ "$constraint" != "$dep" ] && [ -n "$constraint" ]; then
    cstr="$(printf '%s' "$constraint" | tr -d '()' | tr -s ' ' | sed 's/^ //;s/ $//')"
    opstr="${cstr%% *}"
    want="${cstr#* }"
    case "$opstr" in
      ">=") op="ge" ;;
      "<<") op="le" ;;
      "=")  op="eq" ;;
      *)    op="" ; want="" ;;
    esac
  fi
  sim="$(apt-get install -s -y --no-install-recommends "$pkg" 2>&1)" || {
    printf 'MISSING %s | %s\n' "$dep" "$(printf '%s\n' "$sim" | tail -1)"; continue; }
  # Concrete packages report their candidate in apt-cache policy; a debcargo virtual
  # name (librust-<crate>-<major>+<feature>-dev) has none, and its version comes from
  # the providing package's `Provides: (= <version>)`, which apt-cache showpkg lists
  # under Reverse Provides.
  vers="$(apt-cache policy "$pkg" 2>/dev/null | sed -n 's/^[[:space:]]*Candidate:[[:space:]]*//p' | head -1)"
  [ "${vers:-}" = "(none)" ] && vers=""
  if [ -z "$vers" ]; then
    # debcargo emits the versioned names as virtual packages (`Provides:
    # librust-<crate>-<major>+<feature>-dev (= <version>)`), and debhelper does the
    # same for debhelper-compat (= <compat>); apt-cache showpkg lists those under
    # Reverse Provides, where the `(= <version>)` part is the provided version.
    vers="$(apt-cache showpkg "$pkg" 2>/dev/null | awk '
      /^Reverse Provides:/ { f = 1; next }
      f && NF {
        v = $0
        if (v ~ /\(= /) { sub(/.*\(= /, "", v); sub(/\).*/, "", v) } else { v = $2 }
        print v
      }')"
  fi
  [ -n "$vers" ] || vers="$(dpkg-query -W -f='${Version}' "$pkg" 2>/dev/null || true)"
  hit=""
  if [ -n "$op" ] && [ -n "$want" ]; then
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      if dpkg --compare-versions "$v" "$op" "$want"; then hit="$v"; break; fi
    done <<<"$(printf '%s\n' "$vers" | sort -u)"
    if [ -n "$hit" ]; then
      printf 'OK %s (%s)\n' "$dep" "$hit"
    else
      printf 'MISSING %s | candidate %s does not satisfy\n' "$dep" "$(printf '%s' "$vers" | tr '\n' ' ')"
    fi
  else
    printf 'OK %s (%s)\n' "$dep" "$(printf '%s' "$vers" | tr '\n' ',' )"
  fi
done < <(
  awk '
    BEGIN { val=""; inbd=0 }
    /^[A-Za-z][-A-Za-z0-9]*:/ {
      if (inbd) emit(val)
      ci = index($0, ":")
      f = substr($0, 1, ci - 1)
      val = substr($0, ci + 1)
      inbd = (f ~ /^Build-Depends/)
      gsub(/^[ \t]+/, "", val)
      next
    }
    /^[ \t]/ { if (inbd) { t = $0; gsub(/^[ \t]+/, "", t); val = val " " t } next }
    END { if (inbd) emit(val) }
    function emit(v,   n, i, p, m, j, a) {
      n = split(v, parts, ",")
      for (i = 1; i <= n; i++) {
        p = parts[i]
        if (p ~ /<!nocheck>/) continue
        gsub(/\[[^]]*\]/, "", p)
        gsub(/<[^>]*>/, "", p)
        m = split(p, alts, "|")
        for (j = 1; j <= m; j++) {
          a = alts[j]
          gsub(/^[ \t]+/, "", a); gsub(/[ \t]+$/, "", a)
          if (a == "" || a ~ /\$/) continue
          print a
        }
      }
    }
  ' "$ctl" | LC_ALL=C sort -u
)
REMOTE
