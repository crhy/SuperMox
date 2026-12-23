#!/usr/bin/env bash
# Offline guard for the pve-common daemon/tools sysv + init-ppid + timezone patch
# trio: patches/pve-common/0002-daemon-tools-sysv.patch +
# patches/pve-common/0003-init-script-caller.patch +
# patches/pve-common/0004-sysv-timezone.patch. (0001-sysvservice.patch, the
# PVE::SysvService module itself, is already guarded by tests/test-sysvservice.sh
# + tests/perl/test-sysvservice.pl, so it is NOT in this guard.)
#
# The fixtures (tests/fixtures/pve-common-sysv-patches/pve-common/src/PVE/) are
# the verbatim pre-images the CURRENT trio applies to with --fuzz=0,
# reconstructed ONLY from the patches' own context/'-' lines (never by reading
# upstream/): src/PVE/Daemon.pm (the status_control region carrying the three
# ['systemctl', ...] run lines AND the $init_ppid 'if (getppid() == 1)' line -
# 0002 and 0003 both touch Daemon.pm at different regions, so ONE fixture
# carries both; 0003's hunk header is relative to the tree AFTER 0002, so its
# block sits one line earlier in the pre-image), src/PVE/Tools.pm (the
# journalctl $cmd/push/outfunc block) and src/PVE/Systemd.pm (the get_timezone/
# set-timezone/list-timezones bodies with their timedatectl calls). Each hunk
# region is padded with blank lines up to the hunk's own old-start line so
# every hunk matches at its suggested position. The 0002/0003/0004 basenames
# are not unique repo-wide, so this guard pins by FULL PATH + md5. All three
# patches apply to ONE scratch tree in order 0002, 0003, 0004 - no upstream
# checkout, no perl execution (text pins only), no network, ZERO systemd (the
# systemctl strings pinned are the DROPPED lines: the fixture proves them
# present, the patched tree proves them gone).
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"

p1="patches/pve-common/0002-daemon-tools-sysv.patch"
p2="patches/pve-common/0003-init-script-caller.patch"
p3="patches/pve-common/0004-sysv-timezone.patch"
md5_1="243bfe5244e9834edaae9b3b0846be5e"
md5_2="e541e2a56fccb6f1d6e59a7e0dfc2c09"
md5_3="9e94d028505a0c6498f0401b194c947e"
fixtures="tests/fixtures/pve-common-sysv-patches/pve-common"
root="build/test-pve-common-sysv"
tree="$root/tree"

daemon="$tree/src/PVE/Daemon.pm"
tools="$tree/src/PVE/Tools.pm"
sysd="$tree/src/PVE/Systemd.pm"

fd="$fixtures/src/PVE/Daemon.pm"
ft="$fixtures/src/PVE/Tools.pm"
fs="$fixtures/src/PVE/Systemd.pm"

fail=0
err() { echo "FAIL: $*"; fail=1; }

for f in "$p1" "$p2" "$p3" "$fd" "$ft" "$fs"; do
  [ -f "$f" ] || { echo "FAIL: missing: $f"; exit 1; }
done
if ! md5sum "$p1" | grep -q "$md5_1"; then
  echo "FAIL: patch md5 changed (expected $md5_1)"; md5sum "$p1"; exit 1
fi
if ! md5sum "$p2" | grep -q "$md5_2"; then
  echo "FAIL: patch md5 changed (expected $md5_2)"; md5sum "$p2"; exit 1
fi
if ! md5sum "$p3" | grep -q "$md5_3"; then
  echo "FAIL: patch md5 changed (expected $md5_3)"; md5sum "$p3"; exit 1
fi

# fresh scratch tree: the fixture files at the paths the patches carry
prep_tree() {
  local t="$1"
  rm -rf "$t"
  mkdir -p "$t/src/PVE"
  cp "$fd" "$t/src/PVE/Daemon.pm"
  cp "$ft" "$t/src/PVE/Tools.pm"
  cp "$fs" "$t/src/PVE/Systemd.pm"
}

apply_patch() {
  local t="$1" p="$2"
  ( cd "$t" && patch -p1 --forward --batch --no-backup-if-mismatch --fuzz=0 < "$p" ) 2>&1
}

need() {
  local desc="$1" file="$2"; shift 2
  if ! grep -qF -e "$@" -- "$file"; then
    err "patched text missing: $desc"
  fi
}

absent() {
  local desc="$1" file="$2"; shift 2
  if grep -qF -e "$@" -- "$file"; then
    err "patched text present: $desc"
  fi
}

# --- the trio applies in order 0002, 0003, 0004 with --fuzz=0 ------------------
rm -rf "$root"
prep_tree "$tree"
for p in "$p1" "$p2" "$p3"; do
  rc=0
  out="$(apply_patch "$tree" "$repo_root/$p")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "FAIL: $p does not apply to the fixture with --fuzz=0 (exit $rc)"
    printf '%s\n' "$out"
    exit 1
  fi
done

# --- 0002: Daemon.pm status_control converts to PVE::SysvService ---------------
if grep -qF -- "['systemctl'" "$daemon"; then
  err "patched Daemon.pm still carries a ['systemctl', ...] run line"
fi
for call in \
  "PVE::SysvService::start(\$self->{name});" \
  "PVE::SysvService::reload_or_restart(\$self->{name});" \
  "PVE::SysvService::restart(\$self->{name});" \
  "PVE::SysvService::stop(\$self->{name});"; do
  need "the $call call" "$daemon" "$call"
done
need "the use PVE::SysvService import" "$daemon" "use PVE::SysvService;"
n="$(grep -cF -- "PVE::SysvService::" "$daemon")"
if [ "$n" -ne 4 ]; then
  err "patched Daemon.pm carries $n PVE::SysvService:: calls, expected 4"
fi
n="$(grep -cF -- "use PVE::SysvService;" "$daemon")"
if [ "$n" -ne 1 ]; then
  err "patched Daemon.pm carries $n use PVE::SysvService imports, expected 1"
fi
need "the \$use_hup if/else block" "$daemon" "if (\$use_hup) {"
for bad in \
  "PVE::Cmd::run(['systemctl', 'start', \$self->{name}]);" \
  "['systemctl', \$use_hup ? 'reload-or-restart' : 'restart', \$self->{name}]);" \
  "PVE::Cmd::run(['systemctl', 'stop', \$self->{name}]);"; do
  absent "the $bad run line survived" "$daemon" "$bad"
done
# the fixture proves the replaced lines were there
for bad in \
  "PVE::Cmd::run(['systemctl', 'start', \$self->{name}]);" \
  "['systemctl', \$use_hup ? 'reload-or-restart' : 'restart', \$self->{name}]);" \
  "PVE::Cmd::run(['systemctl', 'stop', \$self->{name}]);"; do
  if ! grep -qF -- "$bad" "$fd"; then
    err "fixture Daemon.pm does not even carry the original $bad line"
  fi
done

# --- 0003: $init_ppid accepts PVE_SYSV_INIT like being started by init ---------
need "the PVE_SYSV_INIT init-ppid line" "$daemon" \
  "    if (getppid() == 1 || \$ENV{PVE_SYSV_INIT}) {"
absent "the bare getppid() == 1 branch survived" "$daemon" "    if (getppid() == 1) {"
need "the SuperMox init-ppid comment" "$daemon" \
  "# SuperMox: our sysvinit scripts set PVE_SYSV_INIT=1 when they run the daemon's start/stop/restart."
if ! grep -qF -- "    if (getppid() == 1) {" "$fd"; then
  err "fixture Daemon.pm does not even carry the original 'if (getppid() == 1) {' line"
fi

# --- 0002: Tools.pm journalctl reader becomes the syslog-file reader -----------
absent "journalctl survived" "$tools" "journalctl"
for bad in \
  "push @\$cmd, '--unit', \$service if \$service;" \
  "push @\$cmd, '--since', \$since if \$since;" \
  "push @\$cmd, '--until', \$until if \$until;" \
  "run_command(\$cmd, outfunc => \$parser);"; do
  absent "the $bad push survived" "$tools" "$bad"
done
need "the %month_re map" "$tools" "my %month_re = ("
need "the Jan month_re entry" "$tools" "'Jan' => '01', 'Feb' => '02', 'Mar' => '03', 'Apr' => '04',"
need "the Sep month_re entry" "$tools" "'Sep' => '09', 'Oct' => '10', 'Nov' => '11', 'Dec' => '12',"
need "the \$line_in_range closure" "$tools" "my \$line_in_range = sub {"
need "the normalized timestamp line" "$tools" \
  "my \$ts = sprintf(\"%02d-%02d %02d:%02d:%02d\", \$mm, \$2, \$3, \$4, \$5);"
need "the normalise-since/until comment" "$tools" \
  "# normalise user-provided since/until to MM-DD HH:MM:SS"
need "the syslog file loop" "$tools" \
  "for my \$file ('/var/log/syslog.1', '/var/log/syslog') {"
need "the IO::File open" "$tools" "my \$fh = IO::File->new(\$file, \"r\");"
need "the substring service filter" "$tools" "next if \$service && \$line !~ /\\Q\$service\\E/;"
need "the \$line_in_range filter" "$tools" "next if !\$line_in_range->(\$line);"
need "the parser call" "$tools" "\$parser->(\$line);"
need "the limit break" "$tools" "last if \$limit <= 0;"
for bad in "journalctl" "push @\$cmd, '--unit'" "outfunc => \$parser"; do
  if ! grep -qF -- "$bad" "$ft"; then
    err "fixture Tools.pm does not even carry the original $bad block"
  fi
done

# --- 0004: Systemd.pm timezone goes off timedatectl onto /etc/localtime --------
# (the 0004 comment legitimately MENTIONS timedatectl; what must be gone is
# every ['timedatectl'... run call)
if grep -qF -- "['timedatectl'" "$sysd"; then
  err "patched Systemd.pm still carries a ['timedatectl' run call"
fi
need "the SuperMox timezone comment (timedatectl named only in prose)" "$sysd" \
  "# SuperMox: there is no systemd on this host, so there is no timedatectl. The"
need "the use Cwd abs_path import" "$sysd" "use Cwd qw(abs_path);"
need "the \$ZONEINFO_DIR" "$sysd" "my \$ZONEINFO_DIR = '/usr/share/zoneinfo';"
need "the _is_zone_name filter" "$sysd" "sub _is_zone_name {"
need "the _is_zone_name extension skip" "$sysd" \
  "return 0 if \$zone =~ /\\.(tab|json|md|xml|auth)\$/;"
need "the _is_zone_name bookkeeping skip" "$sysd" \
  "return 0 if \$zone =~ /(^|\\/)(README.*|leapseconds|localtime|ChangeLog)\$/;"
need "the abs_path get_timezone" "$sysd" "my \$path = abs_path('/etc/localtime');"
need "the get_timezone zoneinfo match" "$sysd" \
  "return undef if ! defined(\$path) || \$path !~ m|^\\Q\$ZONEINFO_DIR\\E/(.+)\$|;"
need "the /etc/localtime.supermox.tmp set-timezone" "$sysd" \
  "my \$target = \"\$ZONEINFO_DIR/\$timezone\";"
need "the tmp symlink path" "$sysd" "my \$tmp = '/etc/localtime.supermox.tmp';"
need "the tmp symlink" "$sysd" "symlink(\$target, \$tmp);"
need "the rename into /etc/localtime" "$sysd" "rename(\$tmp, '/etc/localtime') or do {"
need "the find -type f list-timezones" "$sysd" \
  "['find', \$ZONEINFO_DIR, '-type', 'f'],"
need "the list-timezones zone filter" "$sysd" "return if !_is_zone_name(\$zone);"
need "the list-timezones push" "$sysd" "push(@timezones, \$zone);"
need "the sorted list-timezones return" "$sysd" "return sort @timezones;"
for bad in "['timedatectl', 'show', '--property=Timezone', '--value']," \
  "['timedatectl', 'set-timezone', \$timezone]);" \
  "['timedatectl', 'list-timezones'], outfunc => sub { push(@timezones, shift); },"; do
  if ! grep -qF -- "$bad" "$fs"; then
    err "fixture Systemd.pm does not even carry the original $bad call"
  fi
done

# --- fixture discipline ---------------------------------------------------------
# (1) applying any patch a second time must fail (--forward no-op)
for p in "$p1" "$p2" "$p3"; do
  rc=0
  out="$(apply_patch "$tree" "$repo_root/$p")" || rc=$?
  if [ "$rc" -eq 0 ]; then
    err "applying $p a second time should fail, but it succeeded"
  fi
done

# (2) one-character context mutations must make --fuzz=0 application FAIL
prep_tree "$root/mut-daemon"
sed "s/'systemctl', 'stop'/'xystemctl', 'stop'/" "$fd" > "$root/mut-daemon/src/PVE/Daemon.pm"
rc=0
out="$(apply_patch "$root/mut-daemon" "$repo_root/$p1")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p1 applied over a one-character-mutated Daemon.pm systemctl line (--fuzz=0 should refuse)"
fi

prep_tree "$root/mut-ppid"
sed 's/if (getppid() == 1) {/if (getppid() == 11) {/' "$fd" > "$root/mut-ppid/src/PVE/Daemon.pm"
rc=0
out="$(apply_patch "$root/mut-ppid" "$repo_root/$p1")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "$p1 should apply to the ppid-mutated fixture, but it failed (exit $rc)"
fi
rc=0
out="$(apply_patch "$root/mut-ppid" "$repo_root/$p2")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p2 applied over a one-character-mutated getppid line (--fuzz=0 should refuse)"
fi

prep_tree "$root/mut-sysd"
sed "s/'show', '--property=Timezone'/'showx', '--property=Timezone'/" "$fs" \
  > "$root/mut-sysd/src/PVE/Systemd.pm"
rc=0
out="$(apply_patch "$root/mut-sysd" "$repo_root/$p3")" || rc=$?
if [ "$rc" -eq 0 ]; then
  err "$p3 applied over a one-character-mutated Systemd.pm timedatectl call (--fuzz=0 should refuse)"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

echo "OK: the patch trio applies to the pinned fixture and pins the systemctl->PVE::SysvService conversion + journalctl->syslog reader, the PVE_SYSV_INIT init-ppid branch and the timedatectl->/etc/localtime+zoneinfo timezone rewrite (no ['systemctl' run line, import + four \$self->{name} calls, the exact getppid() == 1 || \$ENV{PVE_SYSV_INIT} line, no journalctl/--unit/--since/--until push, the %month_re map + \$line_in_range closure + /var/log/syslog.1 + /var/log/syslog loop, no ['timedatectl' run call, \$ZONEINFO_DIR + _is_zone_name + abs_path('/etc/localtime') + the /etc/localtime.supermox.tmp symlink/rename + the find -type f zone scan)"

# --- tamper self-tests: the pins are non-vacuous (real patches untouched) -------
# (a) a copy of 0002 whose stop hunk 'adds' the very line it deletes (the + line
#     rewritten identical to the - line, line count unchanged, a no-op
#     conversion) -> zero-fuzz apply still succeeds, so the scratch tree keeps
#     the ['systemctl', 'stop', $self->{name}] run line and the no-systemctl
#     pin must FAIL on that scratch copy
tamA="$root/tamper-a.patch"
python3 - "$repo_root/$p1" "$tamA" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ("-                PVE::Cmd::run(['systemctl', 'stop', $self->{name}]);\n"
       "+                PVE::SysvService::stop($self->{name});\n")
assert src.count(old) == 1, 'stop systemctl/SysvService pair not found in 0002'
new = src.replace(old,
                  "-                PVE::Cmd::run(['systemctl', 'stop', $self->{name}]);\n"
                  "+                PVE::Cmd::run(['systemctl', 'stop', $self->{name}]);\n")
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tA"
rc=0
out="$(apply_patch "$root/tA" "$repo_root/$tamA")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper A ($p1 with the stop conversion dropped) should still apply, but it failed (exit $rc)"
elif grep -qF -- "['systemctl', 'stop', \$self->{name}]" "$root/tA/src/PVE/Daemon.pm"; then
  echo "OK: tamper A (0002 without the stop conversion) applies but the no-systemctl pin fails"
else
  err "tamper A: no-systemctl pin is vacuous (the dropped systemctl line did not reappear)"
fi

# (b) a copy of 0004 whose set-timezone hunk deletes the timedatectl line and
#     'adds' that very line back (the block's first + line rewritten identical
#     to the - line, line counts unchanged) -> zero-fuzz apply succeeds, so the
#     scratch tree keeps run(['timedatectl', 'set-timezone', $timezone]) and
#     the no-timedatectl pin must FAIL on that scratch copy
tamB="$root/tamper-b.patch"
python3 - "$repo_root/$p3" "$tamB" <<'PY'
import sys
src = open(sys.argv[1]).read()
old = ("-    run(['timedatectl', 'set-timezone', $timezone]);\n"
       "+    my $target = \"$ZONEINFO_DIR/$timezone\";\n")
assert src.count(old) == 1, 'set-timezone timedatectl/+target pair not found in 0004'
new = src.replace(old,
                  "-    run(['timedatectl', 'set-timezone', $timezone]);\n"
                  "+    run(['timedatectl', 'set-timezone', $timezone]);\n")
open(sys.argv[2], 'w').write(new)
PY
prep_tree "$root/tB"
rc=0
out="$(apply_patch "$root/tB" "$repo_root/$tamB")" || rc=$?
if [ "$rc" -ne 0 ]; then
  err "tamper B ($p3 restoring the timedatectl set-timezone run line) should still apply, but it failed (exit $rc)"
elif grep -qF -- "run(['timedatectl', 'set-timezone', \$timezone]);" "$root/tB/src/PVE/Systemd.pm"; then
  echo "OK: tamper B (0004 restoring the timedatectl set-timezone call) applies but the no-timedatectl pin fails"
else
  err "tamper B: no-timedatectl pin is vacuous (the dropped timedatectl line did not reappear)"
fi

# the real trio must be untouched by every tamper
if ! md5sum "$p1" | grep -q "$md5_1"; then
  err "the real 0002 changed during the tamper tests"
fi
if ! md5sum "$p2" | grep -q "$md5_2"; then
  err "the real 0003 changed during the tamper tests"
fi
if ! md5sum "$p3" | grep -q "$md5_3"; then
  err "the real 0004 changed during the tamper tests"
fi

if [ "$fail" -ne 0 ]; then
  rm -rf "$root"
  exit 1
fi

rm -rf "$root"
echo "OK: pve-common daemon-tools sysv + init-script-caller + sysv-timezone patch guard (tests/test-pve-common-sysv-patches.sh)"
