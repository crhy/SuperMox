#!/usr/bin/env bash
# f456: guard for packaging/supermox-ve/debian/postinst's sync-users contract:
# the EXACT file it creates (four format comment lines incl. the 127.0.0.1:8384/
# 8385 port-order rule), mode 0644, the no-clobber rule, and the port-base
# agreement with init.d/supermox-sync and bin/supermox-sync are pinned by ZERO
# content tests today: tests/test-supermox-ve.sh :48-77 greps the postinst for
# the guard token, the path and the rc-script rule only, its :352-359 already
# pins the debhelper marker appearing exactly once across maintainer scripts
# (NOT duplicated here), and a repo-wide grep finds 'sync-users' and
# 'BASE_PORT' in no other offline test (only VM/live code): nothing pins the
# CREATED file's bytes, its mode, its no-clobber behaviour, or the 8384/8385
# agreement between the postinst format, init.d/supermox-sync's BASE_PORT and
# bin/supermox-sync's gui_address fallback - drift in any one file is
# invisible.
# This test md5-pins the postinst (da51a19869db75d7938731ece904a254) plus its
# two consumers, which this test must never edit (md5s re-checked after every
# tamper); pins the five printf arguments, the '! -e' guard line, the mkdir -p
# line, the chmod 0644 line and the redirect VERBATIM; pins
# init.d/supermox-sync's header pair, USERS_FILE, BASE_PORT=8384 and its
# in-order start_one "$ustart" $((BASE_PORT + ui)) assignment VERBATIM; pins
# bin/supermox-sync's 'or "127.0.0.1:8384"' gui_address fallback (already
# pinned for the CLI side by tests/py/test_sync_cli.py only) VERBATIM;
# offline-runs TWO scratch COPIES of the postinst with /etc/supermox sed'ed to
# a scratch dir (the f452/f453 scratch precedent, gitignored build/, /tmp
# unused): (a) no file -> the created file is byte-exactly the four comment
# lines plus one blank line (md5 473b7273cc04033b809f07225293c88e) with mode
# 0644; (b) a pre-existing sentinel at mode 0600 -> content unchanged and mode
# unchanged (an upgrade must never clobber the admin's list); and pins the
# port-order agreement: the created content's 8384/8385 rule, the ports
# do_status really assigns in file order (scratch head cut, sourced,
# USERS_FILE pointed at a scratch two-user list) and the bin fallback must all
# name the same base (extract each measured value, diff -u; a base named in
# one file but not the others FAILS - that is the point: the file the postinst
# creates is the input these two parse). Two tamper self-tests on scratch
# COPIES (targets untouched, md5s re-checked after each), each measured FAIL:
# (a) a postinst COPY with the format line's 127.0.0.1:8385 changed to
# 127.0.0.1:8386 trips the created-content pin; (b) an init.d/supermox-sync
# COPY with BASE_PORT=8385 trips the agreement pin (the postinst copy
# unchanged - drift either way is caught). Neighbours tests/test-supermox-ve.sh
# and tests/test-init-sync-flags.sh run once, rc=0 expected, untouched (rule
# 14, no whole tests/test-*.sh loop). ZERO systemd additions.
set -euo pipefail

cd "$(dirname "$0")/.."

postinst="packaging/supermox-ve/debian/postinst"
init_sync="init.d/supermox-sync"
bin_sync="bin/supermox-sync"
root="build/test-supermox-ve-postinst-sync-users"

md_postinst="da51a19869db75d7938731ece904a254"
md_init_sync="563d31e2ac5bc78d5d43430ece7c026a"
md_bin_sync="6403aadee1d8f2b1c075f2c7162413b9"
md_sync_users="473b7273cc04033b809f07225293c88e"

fail=0

check_md5() {
  if ! printf '%s\n' \
    "$md_postinst  $postinst" \
    "$md_init_sync  $init_sync" \
    "$md_bin_sync  $bin_sync" \
    | md5sum --quiet -c -; then
    echo "FAIL: a pinned md5 changed: the postinst and its consumers must never be edited by this test"
    fail=1
  fi
}

# 1: md5-pin the postinst and its two consumers; re-checked after every tamper.
check_md5

# 2: VERBATIM pins on the untouched files: the guard line, the mkdir, the five
# printf arguments (with the printf line itself), the redirect and the chmod.
pin_lines() { # $1 = file, $2 = label; VERBATIM lines on stdin
  local line
  while IFS= read -r line; do
    if ! grep -F -q -x -- "$line" "$1"; then
      echo "FAIL: $2 no longer carries this line VERBATIM: $line"
      fail=1
    fi
  done
}
pin_lines "$postinst" "$postinst" <<'EOF'
if [ ! -e /etc/supermox/sync-users ]; then
    mkdir -p /etc/supermox
    printf '%s\n' \
        '# Users with a Syncthing instance on this node, one per line.' \
        '# Blank lines and # comments are ignored.' \
        '# File order fixes the port of each user: the first user gets' \
        '# 127.0.0.1:8384, the next 127.0.0.1:8385, and so on.' \
        '' >/etc/supermox/sync-users
    chmod 0644 /etc/supermox/sync-users
EOF
# the consumers parse the created file with this base and this order: pin the
# header pair, the users file, the base port and the in-order assignment.
pin_lines "$init_sync" "$init_sync" <<'EOF'
# /etc/supermox/sync-users, in that order: the first on 127.0.0.1:8384,
# the next on :8385, ... each with its own state directory under
USERS_FILE=/etc/supermox/sync-users
BASE_PORT=8384
        start_one "$ustart" $((BASE_PORT + ui)) || urc=1
EOF
# the CLI side's fallback base (tests/py/test_sync_cli.py pins the CLI only).
pin_lines "$bin_sync" "$bin_sync" <<'EOF'
    addr = (match.group(1).strip() if match else "") or "127.0.0.1:8384"
EOF

# the EXACT created file: four comment lines plus one blank line.
expected="$root/expected-sync-users"

# port extractors: each measured value the contract compares.
created_pair() { # $1 = sync-users file: the ordered ports of its format line
  sed -nE 's/^# 127\.0\.0\.1:([0-9]+), the next 127\.0\.0\.1:([0-9]+), and so on\.$/\1 \2/p' "$1"
}
init_pair() { # $1 = init script: its BASE_PORT and the header pair's next port
  local b n
  b="$(sed -nE 's/^BASE_PORT=([0-9]+)$/\1/p' "$1")"
  n="$(sed -nE 's/^# the next on :([0-9]+),.*/\1/p' "$1")"
  printf '%s %s' "$b" "$n"
}
status_ports() { # $1 = init script, $2 = scratch users file: the ordered ports
  # do_status assigns with no instance running: the scratch head cut before
  # its case (test-init-sync-flags.sh precedent), sourced, USERS_FILE pointed
  # at $2.
  local head="$root/init-head.$$"
  sed '/^case "\$1" in/,$d' "$1" > "$head"
  (
    # shellcheck disable=SC1090  # the scratch head cut is our own init script
    . "$head"
    # shellcheck disable=SC2034  # USERS_FILE is read by the sourced do_status
    USERS_FILE="$2"
    do_status
  ) 2>/dev/null |
    sed -nE 's/^.*would be 127\.0\.0\.1:([0-9]+)\)$/\1/p'
  rm -f "$head"
}
bin_base() { # the gui_address fallback port of a bin/supermox-sync copy
  sed -nE 's/.* or "127\.0\.0\.1:([0-9]+)".*/\1/p' "$1"
}

# 3: offline behaviour of scratch COPIES (the f452/f453 scratch precedent,
# gitignored build/, /tmp unused): /etc/supermox sed'ed to a scratch dir, run
# with bash twice - (a) no file, (b) a pre-existing sentinel.
rm -rf "$root"
mkdir -p "$root/a" "$root/b" "$root/c"

printf '%s\n' \
  '# Users with a Syncthing instance on this node, one per line.' \
  '# Blank lines and # comments are ignored.' \
  '# File order fixes the port of each user: the first user gets' \
  '# 127.0.0.1:8384, the next 127.0.0.1:8385, and so on.' \
  '' > "$expected"

sed -e "s|/etc/supermox|$root/a|g" "$postinst" > "$root/postinst-a"
if ! bash "$root/postinst-a"; then
  echo "FAIL: the scratch postinst COPY exited non-zero with no file present"
  fail=1
fi

postinst_with() { # $1 = copy target; rewrite /etc/supermox to $2, then $3 -> $4 in the COPY
  sed -e "s|/etc/supermox|$2|g" -e "s|$3|$4|" "$postinst" > "$1"
}

# (a) no file -> created byte-exactly the four comment lines plus one blank
# line (md5-pinned), mode 0644.
if ! cp "$root/a/sync-users" "$root/created-sync-users"; then
  echo "FAIL: the scratch postinst COPY created no $root/a/sync-users"
  fail=1
elif ! diff -u "$expected" "$root/created-sync-users"; then
  echo "FAIL: the created $root/a/sync-users is not byte-exactly the four comment lines plus one blank line"
  fail=1
elif ! printf '%s  %s\n' "$md_sync_users" "$root/created-sync-users" | md5sum --quiet -c -; then
  echo "FAIL: the created $root/a/sync-users does not match the pinned md5 of the format comment"
  fail=1
fi
mode="$(stat -c '%a' "$root/a/sync-users" 2>/dev/null || echo missing)"
if [ "$mode" != "644" ]; then
  echo "FAIL: the created $root/a/sync-users has mode $mode, expected 0644"
  fail=1
fi

# (b) pre-existing sentinel at mode 0600 -> UNCHANGED and not re-chmodded (the
# no-clobber upgrade rule: an upgrade must never wipe the admin's list).
printf 'existing-admin-list\n' > "$root/b/sync-users"
chmod 600 "$root/b/sync-users"
sed "s|/etc/supermox|$root/b|g" "$postinst" > "$root/postinst-b"
if ! bash "$root/postinst-b"; then
  echo "FAIL: the scratch postinst COPY exited non-zero over a pre-existing file"
  fail=1
fi
if ! cmp -s "$root/b/sync-users" <(printf 'existing-admin-list\n'); then
  echo "FAIL: the scratch postinst COPY clobbered a pre-existing $root/b/sync-users"
  fail=1
fi
mode="$(stat -c '%a' "$root/b/sync-users" 2>/dev/null || echo missing)"
if [ "$mode" != "600" ]; then
  echo "FAIL: the scratch postinst COPY re-chmodded a pre-existing file to $mode (expected mode 0600 unchanged)"
  fail=1
fi
check_md5

# 4: port-order agreement pin: the created content's 8384/8385 rule, the
# ordered ports init do_status really assigns from BASE_PORT, and
# bin/supermox-sync's gui_address fallback must all name the same base.
printf 'alice\nbob\n' > "$root/users"
cp -a "$root/a/sync-users" "$root/created-pin"
cp="$(created_pair "$root/created-pin")"
ip="$(init_pair "$init_sync")"
mapfile -t sports < <(status_ports "$init_sync" "$root/users")
sp="${sports[*]:-}"
bb="$(bin_base "$bin_sync")"
if [ "$cp" != "$ip" ] ||
  [ "$sp" != "${cp% *} ${cp#* }" ] ||
  [ "$bb" != "${cp% *}" ]; then
  echo "FAIL: the port base of the sync-users contract drifted between the postinst format, init.d/supermox-sync and bin/supermox-sync:"
  diff -u <(printf 'created: %s\ninit:    %s\nbin:     %s\n' "$cp" "$ip" "$bb") \
    <(printf 'created: %s\ninit:    %s\nbin:     %s\n' "$cp" "$cp" "$cp")
  diff -u <(printf 'ports in order: %s\n' "$sp") <(printf 'ports in order: %s\n' "$cp")
  fail=1
fi

# 5a: tamper on a scratch COPY of the postinst: the format line's
# 127.0.0.1:8385 changed to 127.0.0.1:8386 -> the created-content pin must
# FAIL (measured; the port-order rule the consumers parse would silently
# shift). Target untouched, md5 re-checked.
postinst_with "$root/postinst-tampered-8386" "$root/c" '127\.0\.0\.1:8385' '127.0.0.1:8386'
if ! grep -qF -- '# 127.0.0.1:8384, the next 127.0.0.1:8386, and so on.' "$root/postinst-tampered-8386"; then
  echo "FAIL: tamper (5a) vacuous: the scratch postinst COPY still says 127.0.0.1:8385"
  fail=1
fi
if ! bash "$root/postinst-tampered-8386"; then
  echo "FAIL: the tampered (5a) scratch postinst COPY exited non-zero"
  fail=1
fi
if cmp -s "$expected" "$root/c/sync-users"; then
  echo "FAIL: tamper (5a) not caught: the created-content pin passed with the format line naming 127.0.0.1:8386"
  fail=1
fi
check_md5

# 5b: tamper on a scratch COPY of init.d/supermox-sync: BASE_PORT=8385 -> the
# agreement pin must FAIL (measured; the postinst copy is unchanged - drift
# either way is caught). Target untouched, md5 re-checked.
sed -e 's/^BASE_PORT=8384$/BASE_PORT=8385/' "$init_sync" > "$root/init-tampered-8385"
if ! grep -qxF -- 'BASE_PORT=8385' "$root/init-tampered-8385"; then
  echo "FAIL: tamper (5b) vacuous: the scratch init COPY still has BASE_PORT=8384"
  fail=1
fi
mapfile -t sports_t < <(status_ports "$root/init-tampered-8385" "$root/users")
sp_t="${sports_t[*]:-}"
if [ "$ip" = "$(init_pair "$root/init-tampered-8385")" ] ||
  [ "$sp_t" = "${cp% *} ${cp#* }" ]; then
  echo "FAIL: tamper (5b) not caught: the agreement pin passed with a scratch init COPY at BASE_PORT=8385"
  fail=1
fi
check_md5

# 6: neighbours, untouched, once (rc=0 expected); no whole tests/test-*.sh loop.
for neighbour in tests/test-supermox-ve.sh tests/test-init-sync-flags.sh; do
  neighbour_out="$(bash "$neighbour" 2>&1)" && neighbour_rc=0 || neighbour_rc=$?
  if [ "$neighbour_rc" -ne 0 ]; then
    echo "FAIL: neighbour $neighbour exited $neighbour_rc"
    printf '%s\n' "$neighbour_out"
    fail=1
  fi
done
check_md5

rm -rf "$root"

if [ "$fail" -ne 0 ]; then
  exit 1
fi

echo "OK: supermox-ve postinst sync-users guard passes (md5-pinned postinst and consumers, five VERBATIM format arguments, byte-exact 0644 creation, no-clobber over a sentinel, and one 8384 base shared by the created rule, init BASE_PORT in order, and the bin fallback)"
