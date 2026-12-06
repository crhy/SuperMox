#!/usr/bin/env bash
set -euo pipefail

# tests/test-supermox-logpipe.sh — scripts/supermox-logpipe is the POSIX-sh
# helper every PVE daemon init script wraps its start line with (pvestatd,
# pvedaemon, pveproxy, pvescheduler, pve-firewall, pve-ha-crm/lrm, pve-guests,
# supermox-joind, pve-cluster). `supermox-logpipe TAG CMD [ARGS...]` runs CMD
# with only its stderr forwarded to syslog (facility daemon, severity err) under
# tag TAG, leaving stdin/stdout untouched. It is the only thing that saves a
# daemon's stderr (crashes, Perl tracebacks, Rust panics) at boot, where there
# is no journald and the init script's stderr is /dev/null.
#
# The other tests (test-init-joind.sh, test-init-qmeventd.sh,
# test-init-pve-cluster.sh) exercise supermox-logpipe only as a stubbed black
# box; its own FIFO/stderr/tag contract has never had a test of its own. This
# guard pins it:
#   (1) usage: one argument prints the usage line to stderr and exits 2;
#   (2) stderr routing: a marker written to stderr reaches syslog under the tag
#       at facility daemon / severity err, and a marker written to stdout does
#       not reach syslog (stdout/stderr are not conflated, stdout is untouched);
#   (3) FIFO lifecycle: the FIFO is created with mkfifo, and after CMD returns
#       the FIFO path is gone (rm -f ran) and exactly one -p daemon.err logger
#       invocation was made for the tag;
#   (4) stdin untouched: a line on stdin still round-trips to CMD;
#   (5) daemon-holds-FIFO-open: a line a backgrounded child writes to stderr
#       after CMD has returned still reaches syslog before/at unlinking.
#
# /run is root-owned and cannot be created offline, so the cycle runs a scratch
# copy of the real script whose absolute /run path points at a scratch dir under
# build/, and a planted fake `logger` under build/bin/ captures the argv tag /
# -p line and the bytes it reads on stdin. The structural guards are run against
# the real script first; the end-to-end cycle runs the faithful scratch copy
# (byte-identical except the /run path). Tamper copies under build/ (trap-cleaned,
# never committed) each fail one guard, proving the guard is not vacuous.
#
# SuperMox is sysvinit-only (rule 5/10): the guard also fails the helper if it
# ever names systemd/systemctl.

cd "$(dirname "$0")/.."

script="scripts/supermox-logpipe"
if [ ! -f "$script" ]; then
  echo "FAIL: $script missing"
  exit 1
fi

# The helper is POSIX sh; run it the way sysvinit would (the target's /bin/sh,
# dash when present), else /bin/sh.
if [ -x /usr/bin/dash ]; then
  sh_bin=/usr/bin/dash
else
  sh_bin=/bin/sh
fi

fail=0

# --- structural guards on the REAL shipped helper ---------------------------
has_set_eu() { grep -Eq '^[[:space:]]*set -eu([[:space:]]|$)' "$1"; }
has_usage_exit2() {
  grep -qF 'usage: supermox-logpipe TAG CMD [ARGS...]' "$1" &&
    grep -Eq '^[[:space:]]*exit 2([[:space:]]|$)' "$1"
}
uses_mkfifo() { grep -Eq '^[[:space:]]*mkfifo "\$fifo"' "$1"; }
routes_only_stderr() { grep -Eq '"\$@" 2>"\$fifo"' "$1"; }
logs_daemon_err() {
  grep -Eq 'logger -t "\$tag" -p daemon\.err < "\$fifo" &' "$1"
}
cleans_fifo() { grep -Eq '^[[:space:]]*rm -f "\$fifo"' "$1"; }
names_no_systemd() { ! grep -Eqi 'systemd|systemctl' "$1"; }

assert() { # assert <desc> <predicate...>
  local desc="$1"
  shift
  if ! "$@"; then
    echo "FAIL: $script: $desc"
    fail=1
  fi
}

# syntax check
if ! "$sh_bin" -n "$script"; then
  echo "FAIL: $script does not parse under $sh_bin"
  fail=1
fi

assert "does not set -eu (an unset/failed var must abort the helper)" has_set_eu "$script"
assert "no 'usage: supermox-logpipe TAG CMD [ARGS...]' / exit 2 branch" has_usage_exit2 "$script"
assert "does not create the log pipe with mkfifo (a pipe would block a forking daemon)" uses_mkfifo "$script"
assert "does not redirect ONLY stderr (2>\"\$fifo\") into the FIFO" routes_only_stderr "$script"
assert "does not send stderr to syslog at facility daemon / severity err under the tag" logs_daemon_err "$script"
assert "does not unlink the FIFO after CMD returns" cleans_fifo "$script"
assert "names systemd or systemctl" names_no_systemd "$script"

# --- scratch: the real script + a fake logger, offline (no /run, no syslog) --
root="$(pwd)/build/logpipe-test"
rm -rf "$root"
mkdir -p "$root/bin" "$root/run"
trap 'rm -rf "$root"' EXIT

# fake logger: records the argv (the -t TAG and -p facility.severity) and the
# bytes it reads on stdin (the FIFO contents) to a capture file.
cat > "$root/bin/logger" <<'EOF'
#!/bin/sh
printf 'LOGGER_ARGV: %s\n' "$*" >> "$LOGGER_OUT"
cat >> "$LOGGER_OUT"
EOF
chmod 0755 "$root/bin/logger"

# faithful scratch copy: the real script with ONLY the absolute /run path
# pointed at the scratch dir; the contract logic is byte-identical.
sed -e "s#^fifo=/run/#fifo=\"$root\"/run/#" "$script" > "$root/logpipe"
chmod 0755 "$root/logpipe"

# planted CMD bodies.
cat > "$root/bin/marker" <<'EOF'
#!/bin/sh
printf 'STDOUT-MARKER\n'
printf 'STDERR-MARKER\n' >&2
EOF
cat > "$root/bin/stdin-reader" <<'EOF'
#!/bin/sh
line=$(cat)
printf 'STDIN-ROUNDTRIP[%s]\n' "$line"
EOF
cat > "$root/bin/daemonish" <<'EOF'
#!/bin/sh
printf 'STDERR-MARKER\n' >&2
( sleep 1; printf 'LATE-AFTER-EXIT\n' >&2 ) &
EOF
chmod 0755 "$root/bin/marker" "$root/bin/stdin-reader" "$root/bin/daemonish"

PATH="$root/bin:$PATH"
export PATH
LOGGER_OUT="$root/logger.out"
export LOGGER_OUT

# the scratch copy must be a faithful copy of the real helper (logic unchanged)
faithful_copy() {
  diff -q <(sed "s#^fifo=\"$root\"/run/#fifo=/run/#" "$root/logpipe") "$script" >/dev/null
}
assert "the scratch copy is not a faithful copy of the real helper (contract logic changed)" faithful_copy

run_logpipe() { # run_logpipe <copy> [args...]; stdin passes through
  local copy="$1"
  shift
  : > "$LOGGER_OUT"
  RUN_RC=0
  RUN_OUT="$("$sh_bin" "$copy" "$@" 2>"$root/run-err.log")" || RUN_RC=$?
  RUN_ERR="$(cat "$root/run-err.log")"
}

# (1) usage: one argument prints the usage line to stderr and exits 2 ---------
run_logpipe "$root/logpipe" tag
if [ "$RUN_RC" -ne 2 ]; then
  echo "FAIL: $script with one argument exits $RUN_RC, expected 2"
  fail=1
fi
if ! printf '%s\n' "$RUN_ERR" | grep -qF 'usage: supermox-logpipe TAG CMD [ARGS...]'; then
  echo "FAIL: $script with one argument does not print the usage line to stderr"
  fail=1
fi

# (2) stderr routing + stdout not conflated -----------------------------------
run_logpipe "$root/logpipe" tagA "$root/bin/marker"
if [ "$RUN_RC" -ne 0 ]; then
  echo "FAIL: $script running the marker helper exited $RUN_RC"
  fail=1
fi
if ! grep -qF 'LOGGER_ARGV: -t tagA -p daemon.err' "$LOGGER_OUT"; then
  echo "FAIL: $script did not log under tag 'tagA' at facility daemon / severity err"
  printf '    logger argv: %s\n' "$(grep '^LOGGER_ARGV:' "$LOGGER_OUT" | tr '\n' '|')"
  fail=1
fi
if ! grep -qF 'STDERR-MARKER' "$LOGGER_OUT"; then
  echo "FAIL: the stderr marker did not reach syslog through the FIFO"
  fail=1
fi
if grep -qF 'STDOUT-MARKER' "$LOGGER_OUT"; then
  echo "FAIL: the stdout marker leaked into the syslog path (stdout/stderr conflated)"
  fail=1
fi
if ! printf '%s\n' "$RUN_OUT" | grep -qF 'STDOUT-MARKER'; then
  echo "FAIL: the stdout marker did not reach stdout (stdout was redirected)"
  fail=1
fi

# (3) FIFO lifecycle: path gone after CMD returns, exactly one daemon.err call -
if [ -e "$root/run/supermox-logpipe.tagA.fifo" ]; then
  echo "FAIL: $script left the FIFO $root/run/supermox-logpipe.tagA.fifo in place"
  fail=1
fi
if [ "$(grep -c -- '-p daemon.err' "$LOGGER_OUT")" -ne 1 ]; then
  echo "FAIL: $script did not make exactly one -p daemon.err logger call for the tag"
  printf '    daemon.err count: %s\n' "$(grep -c -- '-p daemon.err' "$LOGGER_OUT")"
  fail=1
fi

# (4) stdin untouched: a line on stdin round-trips to CMD, not to syslog ------
: > "$LOGGER_OUT"
RUN_RC=0
RUN_STDIN_OUT="$(printf 'STDIN-MARKER\n' | "$sh_bin" "$root/logpipe" tagS "$root/bin/stdin-reader" 2>"$root/run-err.log")" || RUN_RC=$?
if ! printf '%s\n' "$RUN_STDIN_OUT" | grep -qF 'STDIN-ROUNDTRIP[STDIN-MARKER]'; then
  echo "FAIL: $script did not pass stdin through to the command"
  fail=1
fi
if grep -qF 'STDIN-MARKER' "$LOGGER_OUT"; then
  echo "FAIL: $script routed stdin to syslog (stdin is meant to be untouched)"
  fail=1
fi

# (5) daemon holds the FIFO open after CMD returns ----------------------------
: > "$LOGGER_OUT"
RUN_RC=0
"$sh_bin" "$root/logpipe" tagD "$root/bin/daemonish" >"$root/late-out.log" 2>"$root/late-err.log" || RUN_RC=$?
# logpipe has already returned (and rm -f'd the FIFO); the detached child writes
# its late line after CMD exits, reaching logger over the still-open write end.
if [ -e "$root/run/supermox-logpipe.tagD.fifo" ]; then
  echo "FAIL: $script left the daemonish FIFO in place after CMD returned"
  fail=1
fi
late_ok=0
for _ in $(seq 50); do
  if grep -qF 'LATE-AFTER-EXIT' "$LOGGER_OUT"; then
    late_ok=1
    break
  fi
  sleep 0.1
done
if [ "$late_ok" -ne 1 ]; then
  echo "FAIL: a stderr line written after CMD returned did not reach syslog (FIFO closed too early)"
  printf '    logger saw: %s\n' "$(tr '\n' '|' <"$LOGGER_OUT")"
  fail=1
fi
if ! grep -qF 'STDERR-MARKER' "$LOGGER_OUT"; then
  echo "FAIL: the daemonish stderr marker before CMD exit did not reach syslog"
  fail=1
fi

# --- runtime predicates reused by the tamper self-tests ----------------------
routes_stderr_to_logger() { # <copy> <tag>: 0 iff stderr marker reaches syslog at daemon.err under the tag
  : > "$LOGGER_OUT"
  "$sh_bin" "$1" "$2" "$root/bin/marker" >/dev/null 2>&1 || true
  grep -qF "LOGGER_ARGV: -t $2 -p daemon.err" "$LOGGER_OUT" &&
    grep -qF 'STDERR-MARKER' "$LOGGER_OUT" &&
    ! grep -qF 'STDOUT-MARKER' "$LOGGER_OUT"
}

check_usage_exit2() { # <copy>: 0 iff one argument exits 2 with the usage line
  local out rc=0
  out="$("$sh_bin" "$1" onlyarg 2>&1)" || rc=$?
  [ "$rc" -eq 2 ] && printf '%s\n' "$out" | grep -qF 'usage: supermox-logpipe TAG CMD [ARGS...]'
}

# sanity: the faithful copy passes the runtime guards
if ! routes_stderr_to_logger "$root/logpipe" tagOK; then
  echo "FAIL: the faithful scratch copy does not satisfy the stderr-routing guard"
  fail=1
fi
if ! check_usage_exit2 "$root/logpipe"; then
  echo "FAIL: the faithful scratch copy does not satisfy the usage/exit-2 guard"
  fail=1
fi

# tamper 1: drop the 2>"$fifo" redirect (stderr no longer reaches logger)
sed 's#2>"\$fifo"##' "$root/logpipe" > "$root/tam-no-redirect"
chmod 0755 "$root/tam-no-redirect"
if routes_stderr_to_logger "$root/tam-no-redirect" tamNR; then
  echo "FAIL tamper: removing the 2>\"\$fifo\" redirect still routes stderr to syslog"
  fail=1
fi

# tamper 2: drop the mkfifo line. A FIFO is the helper's whole trick (a plain
# pipe/regular file does not synchronise the logger or keep a forking daemon's
# stderr open), so the mkfifo guard itself is the matching assertion.
sed '/^mkfifo "\$fifo"$/d' "$root/logpipe" > "$root/tam-no-mkfifo"
chmod 0755 "$root/tam-no-mkfifo"
if uses_mkfifo "$root/tam-no-mkfifo"; then
  echo "FAIL tamper: a copy without mkfifo still satisfies the mkfifo guard"
  fail=1
fi

# tamper 3: drop the usage exit-2 branch
sed '/^if \[ "\$#" -lt 2 \]; then$/,/^fi$/d' "$root/logpipe" > "$root/tam-no-usage"
chmod 0755 "$root/tam-no-usage"
if check_usage_exit2 "$root/tam-no-usage"; then
  echo "FAIL tamper: removing the usage branch still exits 2 with the usage line"
  fail=1
fi

# tamper 4: change -p daemon.err to another severity
sed 's#-p daemon\.err#-p daemon.info#' "$root/logpipe" > "$root/tam-wrong-sev"
chmod 0755 "$root/tam-wrong-sev"
if routes_stderr_to_logger "$root/tam-wrong-sev" tamSE; then
  echo "FAIL tamper: changing -p daemon.err to another severity still satisfies the daemon.err guard"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  exit 1
fi
echo "OK: scripts/supermox-logpipe pinned offline: usage exits 2 with its usage line; stderr (not stdout/stdin) reaches syslog at facility daemon / severity err under the tag; the FIFO is created with mkfifo and unlinked after CMD returns; a daemon's post-exit stderr still reaches syslog over the held FIFO; tamper self-tests (drop 2>\$fifo, drop mkfifo, drop the usage branch, change the severity) each fail their guard"
