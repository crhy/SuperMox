#!/usr/bin/env bash
# scripts/iso-boot-test.sh boots the PC ISO (BIOS + UEFI), installs it over the
# serial console and checks the web UI. Real QEMU is not run here: the test builds
# a ~1 MB fake ISO with xorriso (boot/grub/grub.cfg, live/vmlinuz*, live/initrd.img*
# and live/filesystem.squashfs with a sysvinit /usr/sbin/init), a fake qemu named
# qemu-system-x86_64 that speaks the serial unix chardev, the file serial and a
# minimal QMP (screendump + quit), and a plain http.server standing in for pveproxy.
# That covers everything a real boot-test costs 20 minutes for except the guest.
set -euo pipefail

cd "$(dirname "$0")/.."

# Determinism, the way tests/test-vm-boot-iso.sh does it: a developer shell
# exporting SUPERMOX_* would make the assertions describe the caller's machine.
while IFS= read -r _smx_var; do
  unset "$_smx_var"
done < <(compgen -e | grep -E '^SUPERMOX_[A-Za-z_][A-Za-z0-9_]*$')
unset _smx_var

target="scripts/iso-boot-test.sh"
if [ ! -f "$target" ]; then
  echo "FAIL: $target does not exist"
  exit 1
fi

# amd64 is forced so the fake qemu's name matches supermox_qemu_comm for amd64.
export SUPERMOX_ARCH=amd64

T="$PWD/build/test-iso-boot-test"
rm -rf "$T"
mkdir -p "$T/iso" "$T/stage/boot/grub" "$T/stage/live" "$T/stage/rootfs/usr/sbin" "$T/bin"
# The serial/QMP chardev sockets live under the work dir, and a unix socket path
# must fit in 107 characters: the worktree name alone eats most of that, so the
# work dir goes to the short data-disk path (the fake ISO and the fake qemu stay
# under build/). A leftover from an earlier failed run is removed and killed.
WORK_BASE="/media/rhy/data/smx4-iso-boot-test"
[ -d /media/rhy/data ] || WORK_BASE="$T/work"
export SUPERMOX_ISO_BOOT_TEST_WORK="$WORK_BASE"
export SUPERMOX_BOOT_TEST_NO_SSH=1
rm -rf "$WORK_BASE"
mkdir -p "$WORK_BASE"
for leftover_pid in $(pgrep -x qemu-system-x86 2>/dev/null); do
  if tr '\0' ' ' < "/proc/$leftover_pid/cmdline" 2>/dev/null | grep -qF "$WORK_BASE"; then
    kill -TERM "$leftover_pid" 2>/dev/null || true
  fi
done

if ! command -v xorriso >/dev/null 2>&1 || ! command -v mksquashfs >/dev/null 2>&1; then
  echo "SKIP: xorriso and mksquashfs are needed to build the fake ISO"
  exit 0
fi
if ! command -v cc >/dev/null 2>&1; then
  echo "SKIP: cc is needed to compile the fake qemu"
  exit 0
fi
if ! command -v qemu-img >/dev/null 2>&1; then
  echo "SKIP: qemu-img is needed to create the install disk"
  exit 0
fi

cat > "$T/stage/boot/grub/grub.cfg" <<'CFG'
set timeout=1
set default=0
menuentry "SuperMox live" {
linux /boot/vmlinuz-fake root=cdr-isolated cdrom-id=FAKE quiet --noexec --autoboot findiso=${iso_path}
}
CFG
printf 'fake kernel\n' > "$T/stage/live/vmlinuz-fake"
printf 'fake initrd\n' > "$T/stage/live/initrd.img-fake"
printf '#!/bin/sh\nexec /lib/init.d/rc 2\n' > "$T/stage/rootfs/usr/sbin/init"
chmod 755 "$T/stage/rootfs/usr/sbin/init"
mksquashfs "$T/stage/rootfs" "$T/stage/live/filesystem.squashfs" -noappend -comp gzip >/dev/null
iso="$T/iso/supermox-fake.iso"
xorriso -as mkisofs -o "$iso" -V FAKE -quiet "$T/stage" 2>/dev/null
[ -f "$iso" ] || { echo "FAIL: xorriso wrote no $iso"; exit 1; }

fake_src="$T/bin/fake-qemu.c"
fake_bin="$T/bin/qemu-system-x86_64"
cat > "$fake_src" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/select.h>
#include <sys/un.h>

static volatile int running = 1;
static void onterm(int sig) { (void)sig; running = 0; }

static int make_listener(const char *path) {
  struct sockaddr_un addr;
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  unlink(path);
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  strncpy(addr.sun_path, path, sizeof(addr.sun_path) - 1);
  if (bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) { perror("bind"); exit(1); }
  if (listen(fd, 4) < 0) { perror("listen"); exit(1); }
  return fd;
}

/* QEMU chardev values carry options after the path: "unix:/path,server,nowait".
 * The fake must cut at the comma or the options become part of the socket name. */
static void strip_chardev_opts(char *s) {
  char *c = strchr(s, ',');
  if (c) *c = 0;
}

int main(int argc, char **argv) {
  const char *pidfile = NULL, *serial = NULL, *qmp = NULL, *drive = NULL;
  int daemonize = 0, i;
  for (i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "-pidfile") && i + 1 < argc) pidfile = argv[++i];
    else if (!strcmp(argv[i], "-serial") && i + 1 < argc) serial = argv[++i];
    else if (!strcmp(argv[i], "-qmp") && i + 1 < argc) qmp = argv[++i];
    else if (!strcmp(argv[i], "-daemonize")) daemonize = 1;
    else if (!strcmp(argv[i], "-drive") && i + 1 < argc) {
      /* "file=/path,if=virtio,format=qcow2" -> /path */
      const char *d = argv[++i];
      if (!strncmp(d, "file=", 5)) {
        const char *comma = strchr(d, ',');
        drive = malloc((comma ? (size_t)(comma - d) : strlen(d)) - 5 + 1);
        snprintf((char *)drive, (comma ? (size_t)(comma - d) : strlen(d)) - 5 + 1, "%s", d + 5);
      }
    }
  }
  if (daemonize) {
    /* Real qemu -daemonize forks: the parent returns at once and the child
     * writes the pidfile and keeps running. The fake must do the same, or the
     * script under test blocks on the qemu call itself. */
    pid_t pid = fork();
    if (pid < 0) { perror("fork"); return 1; }
    if (pid > 0) return 0;
    setsid();
  }
  int serial_fd = -1, qmp_fd = -1, conn = -1;
  if (serial && !strncmp(serial, "unix:", 5)) {
    strip_chardev_opts((char *)serial + 5);
    serial_fd = make_listener(serial + 5);
  }
  if (qmp && !strncmp(qmp, "unix:", 5)) {
    strip_chardev_opts((char *)qmp + 5);
    qmp_fd = make_listener(qmp + 5);
  }
  /* The pidfile is written only once the chardev listeners exist, so a reader
   * that sees the pidfile can rely on the sockets being there. */
  if (pidfile) {
    FILE *f = fopen(pidfile, "w");
    if (f) { fprintf(f, "%d\n", (int)getpid()); fclose(f); }
  }
  if (serial && !strncmp(serial, "file:", 5)) {
    FILE *f = fopen(serial + 5, "w");
    if (f) {
      fprintf(f, "Linux version 6.0.0-fake (gcc) #1 SMP x86_64\n"
                  "  Starting service a: ok\n"
                  "  Starting service b: ok\n"
                  "startpar: service(s) restarted> 2\n"
                  "SuperMox PC login:\n");
      fclose(f);
    }
  }

  signal(SIGTERM, onterm);
  signal(SIGINT, onterm);
  signal(SIGPIPE, SIG_IGN);
  char buf[8192];
  static char accum[16384];
  int accum_len = 0;
  while (running) {
    fd_set rf;
    struct timeval tv = { 1, 0 };
    int maxfd = -1;
    FD_ZERO(&rf);
    if (serial_fd >= 0) { FD_SET(serial_fd, &rf); maxfd = serial_fd; }
    if (qmp_fd >= 0) { FD_SET(qmp_fd, &rf); if (qmp_fd > maxfd) maxfd = qmp_fd; }
    if (conn >= 0) { FD_SET(conn, &rf); if (conn > maxfd) maxfd = conn; }
    if (select(maxfd + 1, &rf, NULL, NULL, &tv) <= 0) continue;
    if (serial_fd >= 0 && FD_ISSET(serial_fd, &rf)) {
      int c = accept(serial_fd, NULL, NULL);
      if (c >= 0) {
        conn = c;
        const char *banner = "SuperMox PC login: ";
        write(c, banner, strlen(banner));
      }
    }
    if (qmp_fd >= 0 && FD_ISSET(qmp_fd, &rf)) {
      int c = accept(qmp_fd, NULL, NULL);
      if (c >= 0) {
        const char *hello = "{\"QMP\":{\"version\":{\"qemu\":{\"micro\":0,\"minor\":0,\"nano\":0}},\"capabilities\":[\"oob\"]}}\n";
        const char *ret = "{\"return\":{}}\n";
        char cmd[4096];
        write(c, hello, strlen(hello));
        for (;;) {
          int n = read(c, cmd, sizeof(cmd) - 1);
          if (n <= 0) break;
          cmd[n] = 0;
          if (strstr(cmd, "qmp_capabilities")) write(c, ret, strlen(ret));
          if (strstr(cmd, "screendump")) {
            char *p = strstr(cmd, "\"filename\":\"");
            if (p) {
              p += 12;
              char *e = strchr(p, '"');
              if (e) {
                *e = 0;
                FILE *f = fopen(p, "wb");
                if (f) {
                  fprintf(f, "P6\n64 64\n255\n");
                  unsigned char px[64 * 64 * 3];
                  int x, y;
                  for (y = 0; y < 64; y++)
                    for (x = 0; x < 64; x++) {
                      px[(y * 64 + x) * 3 + 0] = x * 4;
                      px[(y * 64 + x) * 3 + 1] = y * 4;
                      px[(y * 64 + x) * 3 + 2] = (x + y) * 2;
                    }
                  fwrite(px, 1, sizeof(px), f);
                  fclose(f);
                }
              }
            }
            write(c, ret, strlen(ret));
          }
          if (strstr(cmd, "quit")) { running = 0; break; }
        }
        close(c);
      }
    }
    if (conn >= 0 && FD_ISSET(conn, &rf)) {
      int n = read(conn, buf, sizeof(buf) - 1);
      if (n <= 0) { close(conn); conn = -1; accum_len = 0; continue; }
      /* The driver sends every line at once, so one read can hold many: keep
       * the bytes, process each complete line, remember the remainder. */
      if (accum_len + n >= (int)sizeof(accum)) { close(conn); conn = -1; accum_len = 0; continue; }
      memcpy(accum + accum_len, buf, n);
      accum_len += n;
      accum[accum_len] = 0;
      char *p = accum;
      while (1) {
        char *nl = strchr(p, '\n');
        if (!nl) break;
        *nl = 0;
        write(conn, p, strlen(p));
        write(conn, "\r\n", 2);
        if (!strcmp(p, "root")) { const char *pw = "Password: "; write(conn, pw, strlen(pw)); }
        else if (!strcmp(p, "spaced")) { const char *pr = "# "; write(conn, pr, strlen(pr)); }
        if (strstr(p, "bash /root/supermox-install.sh")) {
          const char *m = "SUPERMOX_INSTALL_DONE rc=0\r\n";
          write(conn, m, strlen(m));
        }
        if (strstr(p, "poweroff -f")) running = 0;
        p = nl + 1;
      }
      char *rest = p;
      if (rest != accum) { memmove(accum, rest, accum_len - (rest - accum) + 1); }
      accum_len -= rest - accum;
    }
  }
  /* The guest install wrote to the attached drive; persist a qcow2 header so the
   * script under test sees a non-empty disk after poweroff, like real qemu. */
  if (drive) {
    FILE *f = fopen(drive, "wb");
    if (f) {
      static const char hdr[16] = { 'Q', 'F', 'I', 0xfb, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
      fwrite(hdr, 1, sizeof(hdr), f);
      fclose(f);
    }
  }
  return 0;
}
C
if ! cc -O0 -o "$fake_bin" "$fake_src" 2>/dev/null; then
  echo "FAIL: the fake qemu did not compile"
  exit 1
fi

fail=0
expect() { # $1 description, $2 fixed string, $3 text
  if ! printf '%s\n' "$3" | grep -qF -- "$2"; then
    echo "FAIL: $1 (missing: $2)"
    fail=1
  fi
}
reject() { # $1 description, $2 fixed string that must NOT appear, $3 text
  if printf '%s\n' "$3" | grep -qF -- "$2"; then
    echo "FAIL: $1 (unexpected: $2)"
    fail=1
  fi
}

# --- --dry-run: the command lines a real run would use ---------------------------
out="$(PATH="$T/bin:$PATH" bash "$target" --dry-run "$iso")"
for pat in "-cdrom $iso" '-m 3072' '-no-reboot' '-kernel' '-initrd' \
  '-serial unix:' ',server,nowait' '-qmp unix:' '-daemonize' '-pidfile' \
  '-bios' '-drive file=' 'hostfwd' 'SUPERMOX_INSTALL_DONE'; do
  expect 'dry-run output' "$pat" "$out"
done
expect 'dry-run install disk' "$WORK_BASE/install.qcow2" "$out"
expect 'dry-run webui port' '8443' "$out"

# A timeout too small to boot, a bad firmware and a missing ISO are refused.
if PATH="$T/bin:$PATH" bash "$target" --timeout 30 "$iso" >/dev/null 2>&1; then
  echo "FAIL: iso-boot-test.sh accepted --timeout 30"
  fail=1
fi
if PATH="$T/bin:$PATH" bash "$target" --firmware hybrid "$iso" >/dev/null 2>&1; then
  echo "FAIL: iso-boot-test.sh accepted --firmware hybrid"
  fail=1
fi
if PATH="$T/bin:$PATH" bash "$target" /no/such/file.iso >/dev/null 2>&1; then
  echo "FAIL: iso-boot-test.sh accepted a missing ISO"
  fail=1
fi

# --- a full run against the fake ISO ---------------------------------------------
# A previous run's BIOS qemu is left running on purpose (pidfile unlinked, as a
# real qemu that exits does): the script must stop it before starting its own.
rm -f "$SUPERMOX_ISO_BOOT_TEST_WORK/bios-qemu.pid"
"$fake_bin" -pidfile "$SUPERMOX_ISO_BOOT_TEST_WORK/bios-qemu.pid" >/dev/null 2>&1 &
stale=$!
rm -f "$SUPERMOX_ISO_BOOT_TEST_WORK/bios-qemu.pid"
sleep 1
if ! kill -0 "$stale" 2>/dev/null; then
  echo "FAIL: the fake qemu did not start"
  exit 1
fi

# pveproxy stand-in for the WEBUI_OK check (NO_SSH=1 skips the ssh wait).
python3 -m http.server 8443 --bind 127.0.0.1 >/dev/null 2>&1 &
webui=$!
sleep 1

out="$(PATH="$T/bin:$PATH" bash "$target" --timeout 60 "$iso" 2>&1 || true)"

kill "$webui" 2>/dev/null || true
wait "$webui" 2>/dev/null || true

expect 'previous qemu stopped' 'a previous iso-boot-test qemu is still running' "$out"
if kill -0 "$stale" 2>/dev/null; then
  echo "FAIL: iso-boot-test.sh left the previous qemu (pid $stale) running"
  fail=1
fi
kill "$stale" 2>/dev/null || true
wait "$stale" 2>/dev/null || true

expect 'BIOS boot' 'PASS: BIOS_BOOT_OK' "$out"
expect 'UEFI boot' 'PASS: UEFI_BOOT_OK' "$out"
expect 'install' 'PASS: INSTALL_OK' "$out"
expect 'webui' 'PASS: WEBUI_OK' "$out"
expect 'all passed' 'All boot-test checks passed.' "$out"
reject 'no failure lines' 'FAIL:' "$out"

# No qemu of this test may survive the script, whatever path it took.
leftover="$(pgrep -x qemu-system-x86 -a 2>/dev/null | grep -F "$SUPERMOX_ISO_BOOT_TEST_WORK" || true)"
if [ -n "$leftover" ]; then
  echo "FAIL: qemu survived the run: $leftover"
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  printf '%s\n' "$out"
  exit 1
fi
echo "OK: iso-boot-test.sh boots the fake ISO (BIOS+UEFI), installs over serial and checks the web UI"