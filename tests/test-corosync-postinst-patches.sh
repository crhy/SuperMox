#!/usr/bin/env bash
# Offline behavioural + structural guard for the single-node corosync postinst
# patch pair:
#   patches/pve-cluster/0005-single-node-corosync.patch adds
#   setup_single_node_cluster() to debian/pve-cluster.postinst and calls it from
#   the configure) case ONLY when $2 is empty (first install). It returns 0 when
#   /etc/corosync/corosync.conf exists WITHOUT the placeholder marker
#   "name: node1" (never clobber a real multi-node config), picks the first
#   non-loopback address of `hostname -I`, warns and changes nothing when there
#   is none, appends "$IP $HOSTN" to /etc/hosts only when the hosts grep misses,
#   and rewrites the conf.
#   patches/pve-cluster/0007-single-node-corosync-quorum.patch then REWRITES
#   that heredoc: the old totem head (with crypto_cipher/crypto_hash) becomes
#   logging { to_syslog: yes }, quorum { provider: corosync_votequorum } and a
#   new-style totem (interface/bindnetaddr, ip_version: ipv4, secauth: off);
#   the node gains quorum_votes: 1. Measured at this chain tip the FINAL text
#   keeps exactly one totem { and one cluster_name: line (the 0007 rewrites
#   replace, they do not drop); only the crypto_cipher/crypto_hash lines are
#   gone - the pins below pin that measured final text.
#
# The pair is a CHAIN: 0007's context only exists after 0005 applied, so the
# guard applies 0005 then 0007 over a fixture pre-image with
# `patch -p1 --no-backup-if-mismatch --fuzz=0` - drift in either patch's context
# fails. 0007 alone over the pre-image must fail (chain proof).
# The fixture (tests/fixtures/corosync-postinst-patches/pve-cluster.postinst) is
# the verbatim upstream pre-image (verified byte-exact against
# upstream/pxvirt/packages/pve-cluster/pve-cluster/debian/pve-cluster.postinst
# when written); the test itself never reads upstream/.
#
# tests/test-init-corosync.sh guards init.d/supermox-corosync (the BOOT-time
# writer) and only excerpts 0011's in_build_chroot(); the postinst FIRST-INSTALL
# writer itself was pinned by nothing. This test runs the function extracted
# from the PATCHED fixture (heredoc closed: awk stops after the heredoc EOF
# line's closing brace, since a /,/^}/ range would truncate at the logging
# block's column-0 brace) with only the CONF and /etc/hosts paths rewritten to
# scratch files and `hostname` / `hostname -I` stubbed through PATH - no root,
# no network, ZERO systemd. Tamper self-tests run on scratch COPIES only; the
# real patches keep their pinned md5s.
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-cluster/0005-single-node-corosync.patch"
p2="patches/pve-cluster/0007-single-node-corosync-quorum.patch"
p1_md5="477da4038e429d2c1beceaab5e0f7500"
p2_md5="c2bb6a8a98208f6c361d70e0b488ca8d"
fixture="tests/fixtures/corosync-postinst-patches/pve-cluster.postinst"
root="build/test-corosync-postinst-patches"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$p1" "$p2"; do
  if [ ! -f "$f" ]; then
    echo "FAIL: pve-cluster patch missing: $f"
    exit 1
  fi
done
if [ ! -f "$fixture" ]; then
  echo "FAIL: fixture missing: $fixture"
  exit 1
fi

rm -rf "$root"

# the real patch files must be byte-identical to the shipped pair
check_md5() {
  if ! md5sum "$p1" | grep -q "$p1_md5"; then
    echo "FAIL: $p1 md5 changed (expected $p1_md5)"
    md5sum "$p1"
    exit 1
  fi
  if ! md5sum "$p2" | grep -q "$p2_md5"; then
    echo "FAIL: $p2 md5 changed (expected $p2_md5)"
    md5sum "$p2"
    exit 1
  fi
}
check_md5

prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/debian"
  cp "$fixture" "$t/debian/pve-cluster.postinst"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --no-backup-if-mismatch --fuzz=0 < "$repo_root/$p" )
}

# hostname stub: name from state/hostname, `hostname -I` from state/ips
# (same shape as test-init-corosync.sh)
mkdir -p "$root/bin" "$root/state"
cat > "$root/bin/hostname" <<'EOF'
#!/bin/sh
state="${POSTINST_STATE_DIR:?}"
if [ "${1:-}" = "-I" ]; then
  cat "$state/ips" 2>/dev/null || exit 1
  exit 0
fi
cat "$state/hostname"
EOF
chmod +x "$root/bin/hostname"
printf 'myhost\n' > "$root/state/hostname"
printf '10.0.2.15 127.0.0.1 \n' > "$root/state/ips"
export POSTINST_STATE_DIR="$root/state"
export PATH="$root/bin:$PATH"

# extract setup_single_node_cluster() from a patched postinst, heredoc intact:
# start at the definition, stop after the line following the heredoc's EOF line
extract_fn() {
  local src="$1" dst="$2"
  awk '/setup_single_node_cluster\(\) \{/{f=1} f{print} f&&/^EOF$/{getline; print; exit}' "$src" > "$dst"
  if [ ! -s "$dst" ] || ! grep -qF 'CONF="/etc/corosync/corosync.conf"' "$dst"; then
    echo "FAIL: setup_single_node_cluster() with its CONF path not found in $src"
    exit 1
  fi
  if ! bash -n "$dst"; then
    echo "FAIL: extracted function is not bash-clean (heredoc not closed?)"
    exit 1
  fi
}

# rewrite only the CONF path and the /etc/hosts references to scratch files
make_runner() {
  local fn="$1" dst="$2" conf="$3" hosts="$4"
  python3 - "$fn" "$dst" "$conf" "$hosts" <<'PY'
import sys
fn, dst, conf, hosts = sys.argv[1:5]
src = open(fn).read()
old = 'CONF="/etc/corosync/corosync.conf"'
assert src.count(old) == 1, "cannot locate the CONF path"
src = src.replace(old, 'CONF="%s"' % conf)
assert '/etc/hosts' in src, "cannot locate the /etc/hosts references"
src = src.replace('/etc/hosts', hosts)
open(dst, 'w').write(src + '\nsetup_single_node_cluster\n')
PY
}

# scratch conf/hosts per scenario, run the function, capture rc/stdout/stderr
run_fn() {
  local runner="$1"
  rc=0
  bash "$runner" > "$root/out" 2> "$root/err" || rc=$?
}

placeholder_conf() {
  cat > "$1" <<'EOF'
# Please read the corosync.conf.5 manual page
totem {
	version: 2
	cluster_name: debian
}
nodelist {
	node {
		name: node1
		nodeid: 1
		ring0_addr: 127.0.0.1
	}
}
EOF
}

multinode_conf() {
  cat > "$1" <<'EOF'
# generated by pvecm create
totem {
    version: 2
    cluster_name: mycluster
}
nodelist {
    node {
        name: pve01
        nodeid: 1
        ring0_addr: 10.0.2.15
    }
    node {
        name: pve02
        nodeid: 2
        ring0_addr: 10.0.2.16
    }
}
EOF
}

# --- apply the pair with --fuzz=0, in chain order -----------------------------
rm -rf "$root/tree"
tree="$root/tree"
prep_tree "$tree"
rc=0
out="$(apply_patch "$tree" "$p1" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: 0005 does not apply to the fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
rc=0
out="$(apply_patch "$tree" "$p2" 2>&1)" || rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: 0007 does not apply to the 0005-patched fixture with --fuzz=0 (exit $rc)"
  printf '%s\n' "$out"
  exit 1
fi
post="$tree/debian/pve-cluster.postinst"

# --- chain proof: 0007 over the PRE-image must fail (context needs 0005) ------
prep_tree "$root/t0"
if apply_patch "$root/t0" "$p2" > /dev/null 2>&1; then
  err "0007 applied without 0005 - the pair is not the chain the guard proves"
fi
rm -rf "$root/t0"

# --- structural pins on the patched postinst -----------------------------------
calls="$(grep -cE '^[[:space:]]*setup_single_node_cluster$' "$post")"
if [ "$calls" != 1 ]; then
  err "patched postinst calls setup_single_node_cluster $calls times, expected exactly once (first-install wiring)"
fi
if ! grep -qE 'if test -z "\$2"; then' "$post"; then
  err "patched postinst lost the first-install guard 'if test -z \"\$2\"; then'"
fi
for want in 'setup_single_node_cluster() {' 'CONF="/etc/corosync/corosync.conf"' \
            'if test -f "$CONF" && ! grep -q "name: node1" "$CONF"; then'; do
  grep -qF -- "$want" "$post" || err "patched postinst missing: $want"
done
# 0007 rewrote the heredoc: logging + quorum in, old totem head and crypto gone
for want in 'logging {' 'to_syslog: yes' 'quorum {' 'provider: corosync_votequorum' \
            'quorum_votes: 1' 'bindnetaddr: $IP' 'ip_version: ipv4' 'secauth: off'; do
  grep -qF -- "$want" "$post" || err "patched postinst heredoc missing: $want"
done
if grep -qE 'crypto_cipher|crypto_hash' "$post"; then
  err "patched postinst still carries the 0005 crypto_cipher/crypto_hash lines (0007 did not rewrite them)"
fi
if [ "$(grep -c '^totem {' "$post")" != 1 ] || [ "$(grep -c 'cluster_name:' "$post")" != 1 ]; then
  err "patched postinst heredoc must carry exactly one totem { and one cluster_name: line"
fi

# --- run the extracted function ------------------------------------------------
extract_fn "$post" "$root/fn.sh"

# scenario 1: placeholder conf + hosts file without the line -> rewritten once,
# hosts line appended once, a rerun changes nothing
conf="$root/s1/corosync.conf" hosts="$root/s1/hosts"
mkdir -p "$root/s1"
placeholder_conf "$conf"
: > "$hosts"
make_runner "$root/fn.sh" "$root/s1/runner" "$conf" "$hosts"
run_fn "$root/s1/runner"
if [ "$rc" -ne 0 ]; then
  err "scenario 1: the function exited $rc on a placeholder conf"
fi
for want in '# generated by pve-cluster for single-node SuperMox' \
            'logging {' 'to_syslog: yes' 'quorum {' 'provider: corosync_votequorum' \
            'quorum_votes: 1' 'nodeid: 1' 'name: myhost' 'ring0_addr: 10.0.2.15' \
            'bindnetaddr: 10.0.2.15' 'ip_version: ipv4' 'secauth: off' 'version: 2'; do
  grep -qF -- "$want" "$conf" || err "scenario 1: rewritten conf missing: $want"
done
if grep -qF 'node1' "$conf" || grep -qE 'crypto_cipher|crypto_hash' "$conf" \
   || [ "$(grep -c '^totem {' "$conf")" != 1 ] || [ "$(grep -c 'cluster_name: supermox' "$conf")" != 1 ]; then
  err "scenario 1: rewritten conf keeps the placeholder or the old totem head"
fi
if [ "$(grep -cE '^[[:space:]]*name:' "$conf")" != 1 ]; then
  err "scenario 1: rewritten conf names exactly one node expected, got $(grep -cE '^[[:space:]]*name:' "$conf")"
fi
if [ "$(grep -c '^10\.0\.2\.15 myhost$' "$hosts")" != 1 ]; then
  err "scenario 1: hosts line '10.0.2.15 myhost' not appended exactly once"
fi
cp "$conf" "$root/s1/after"
run_fn "$root/s1/runner"
if [ "$rc" -ne 0 ]; then
  err "scenario 1 rerun: the function exited $rc"
fi
if ! cmp -s "$conf" "$root/s1/after"; then
  err "scenario 1 rerun rewrote the conf it had just written"
fi
if [ "$(grep -c '^10\.0\.2\.15 myhost$' "$hosts")" != 1 ]; then
  err "scenario 1 rerun duplicated the hosts line"
fi

# scenario 2: an existing conf WITHOUT the placeholder marker -> byte-identical
conf="$root/s2/corosync.conf" hosts="$root/s2/hosts"
mkdir -p "$root/s2"
multinode_conf "$conf"
: > "$hosts"
make_runner "$root/fn.sh" "$root/s2/runner" "$conf" "$hosts"
cp "$conf" "$root/s2/before"
run_fn "$root/s2/runner"
if [ "$rc" -ne 0 ]; then
  err "scenario 2: the function exited $rc on a real multi-node conf"
fi
if ! cmp -s "$conf" "$root/s2/before"; then
  err "scenario 2: a real multi-node conf was rewritten (never-clobber violated)"
fi
if [ -s "$hosts" ]; then
  err "scenario 2: hosts line appended for a real cluster"
fi

# scenario 3: no non-loopback address -> warning on stderr, conf unchanged
conf="$root/s3/corosync.conf" hosts="$root/s3/hosts"
mkdir -p "$root/s3"
placeholder_conf "$conf"
: > "$hosts"
make_runner "$root/fn.sh" "$root/s3/runner" "$conf" "$hosts"
cp "$conf" "$root/s3/before"
printf '127.0.0.1 ::1 fe80::1 \n' > "$root/state/ips"
run_fn "$root/s3/runner"
if [ "$rc" -ne 0 ]; then
  err "scenario 3: the function exited $rc with only loopback addresses (must not fail)"
fi
if ! grep -qF "no non-loopback IP for 'myhost'; leaving corosync.conf unchanged" "$root/err"; then
  err "scenario 3: no warning on stderr although no non-loopback IP exists"
fi
if ! cmp -s "$conf" "$root/s3/before"; then
  err "scenario 3: conf rewritten although no usable address exists"
fi
if [ -s "$hosts" ]; then
  err "scenario 3: hosts line appended without an address"
fi
printf '10.0.2.15 127.0.0.1 \n' > "$root/state/ips"

# --- tamper self-tests on scratch COPIES (targets untouched, md5 re-checked) ---

# (a) drop the `! grep -q "name: node1"` never-clobber guard (its whole early
#     return; with only `test -f` left the function returns on ANY conf and
#     stops rewriting, measured here) from a scratch COPY of the function: the
#     planted multi-node conf must get clobbered, or the never-clobber pin
#     above is vacuous.
extract_fn "$post" "$root/fnA.sh"
python3 - "$root/fnA.sh" <<'PY'
import sys
f = sys.argv[1]
src = open(f).read()
old = ('  if test -f "$CONF" && ! grep -q "name: node1" "$CONF"; then\n'
       '    return 0\n'
       '  fi\n')
assert src.count(old) == 1, "cannot locate the never-clobber guard"
open(f, 'w').write(src.replace(old, ''))
PY
conf="$root/tamperA/corosync.conf" hosts="$root/tamperA/hosts"
mkdir -p "$root/tamperA"
multinode_conf "$conf"
: > "$hosts"
make_runner "$root/fnA.sh" "$root/tamperA/runner" "$conf" "$hosts"
cp "$conf" "$root/tamperA/before"
run_fn "$root/tamperA/runner"
if cmp -s "$conf" "$root/tamperA/before"; then
  err "tamper A is vacuous: without the placeholder condition the multi-node conf still survived"
else
  echo "NOTE: tamper A (never-clobber guard dropped) clobbers the planted multi-node conf - the pin is live"
fi

# (b) delete the whole setup_single_node_cluster call block from a scratch COPY
#     of the patched postinst: the first-install wiring pin must find nothing.
cp "$post" "$root/tamperB.postinst"
python3 - "$root/tamperB.postinst" <<'PY'
import sys
f = sys.argv[1]
src = open(f).read()
block = ('    # first install: set up a working single-node corosync.conf\n'
         '    if test -z "$2"; then\n'
         '      setup_single_node_cluster\n'
         '    fi\n')
assert src.count(block) == 1, "cannot locate the first-install call block"
open(f, 'w').write(src.replace(block, ''))
PY
if [ "$(grep -cE '^[[:space:]]*setup_single_node_cluster$' "$root/tamperB.postinst")" != 0 ]; then
  err "tamper B is vacuous: the first-install call survived its deletion from the scratch postinst"
else
  echo "NOTE: tamper B (call block deleted) empties the first-install call count - the rewrite pin is live"
fi
# the real patch pair must be untouched by every tamper
check_md5

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: 0005 then 0007 apply to the pinned fixture with --fuzz=0 (0007 alone fails: chain); the extracted postinst function replaces the placeholder, never clobbers a real conf, warns without an address, appends the hosts line exactly once, and the final conf carries logging/to_syslog, quorum_votequorum, quorum_votes+nodeid 1 and the node's address with no crypto lines; both tampers fail loudly (tests/test-corosync-postinst-patches.sh)"
