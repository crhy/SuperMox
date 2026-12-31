# Changelog

## 11.26 (unreleased)

### Changed

- The Android layer now selects the Waydroid image by node architecture
  (`supermox-android-setup --arch`: amd64 -> x86_64, arm64/armhf -> aarch64, riscv64/loong64
  refused) and refuses to download the image when no `waydroid (>= 1.6.3)` package is
  available on that node.

### Added

- Proxmox VE 9.2 (pve-manager 9.2.24, qemu-server 9.2.13, pve-container 6.1.15) built
  from source on Devuan Ceres, running under sysvinit with zero systemd.
- Web UI on port 8006, survives reboot.
- Node join with a 12-word BIP39 phrase or QR invite (`supermox-join`,
  `supermox-joind`), built and unit-tested.
- Real Proxmox clusters on a LAN: `supermox-join create` makes a corosync cluster on
  the node's WireGuard overlay address (`secauth: on`); a node that joins over a link
  under 5 ms with no guests becomes a corosync core member through PVE's own
  addnode/finish_join and shares `/etc/pve`. Proven on two VMs on one LAN
  (`scripts/lan-cluster-e2e.sh`), including a reboot. Other nodes stay edge nodes.
- SuperMox Manager Cluster page: create a cluster, invite a node, approve or deny join
  requests, list members as core or edge, make a member core.
- `scripts/vm-lan-pair.sh` (two test VMs on one virtual LAN) and
  `scripts/lan-cluster-e2e.sh`; `scripts/vm-boot-iso.sh` boot-tests the ISO.
- The GRUB menu, installed-system GRUB name and installer boot entry say SuperMox.
- PC edition: Spaced Linux desktop (MATE, Windows-XP panel, Flatpak, Calamares)
  with the SuperMox packages and branding. Built by `scripts/build-iso.sh`.
- `supermox-ve` meta-package (it carries the `supermox-joind` join daemon) and `supermox-tmpfiles`.
- `supermox-dhcp-client`: a thin alias depending on `pve-container` (crhy/SuperMox#9). It
  ships no `/usr/sbin/dhclient` any more - the one DHCP path is pve-container's patched
  `manage_dhclient`, which runs the container image's own client through the
  `pve-container`-shipped `/usr/share/lxc/hooks/pve-dhcp-client` adapter.
- `scripts/check-no-systemd.sh` verifies no systemd on the running system.
- `scripts/supermox-node-caps.sh` reports node capability tier (KVM/LXC/TCG).
- `scripts/hardware-matrix.sh` prints the offline hardware matrix: one line per profile
  (amd64, arm64, armhf, riscv64, loong64) with the kernel, QEMU binary, console, machine,
  binfmt and rootfs `scripts/arch.sh` would use, plus a host line from
  `scripts/supermox-node-caps.sh`. It is a monthly-build step now, not a placeholder, and
  exits 1 naming the profile when a targeted QEMU binary is absent. The physical half of
  the matrix is the checklist in `docs/any-hardware.md`.

- Discovery layer 1: signed gossip of endpoint records (`src/supermox/gossip.py`).
- Discovery layer 3: mainline-DHT locator under a daily key derived from the cluster
  secret (`src/supermox/locator.py`).
- Daemon stderr reaches syslog under sysvinit (`scripts/supermox-logpipe`).
- `scripts/check-overrides.sh`: offline check of `config/upstream-overrides.txt`.
- `supermox-ve` ships `/etc/apt/preferences.d/supermox-origins` (#10 item 2): the
  apt origin pins (local builds 999 > Proxmox 100, swtpm 600, `Pin-Priority: -1`
  from the Proxmox origin for every package we rebuild, systemd packages -1), so
  an upstream Proxmox release can never replace one of our sysvinit builds on an
  installed system. `scripts/vm-setup-proxmox-repos.sh` and `scripts/build-iso.sh`
  copy that one file instead of carrying their own copy of the text.
- `scripts/monthly-build.sh`: one monthly build command - the offline checks in registry
  order with `OK`/`FAIL <code>`/`SKIP <reason>` per step, failures recorded without
  stopping the run, the VM steps reported SKIP with the missing prerequisite, and the
  logs plus `manifest.txt` kept under `build/monthly/<line>/` (`tests/test-monthly-build.sh`).
- `patches/qemu-server/0004-bound-cpu-flag-probe.patch` bounds the QEMU CPU-flag
  probe (SuperMox#12): the `query-cpu-model-expansion` QMP call gets a 30 s
  `timeout` and `noerr`, and the probe VM is killed by pidfile (SIGTERM, then
  SIGKILL) and force-stopped on every exit path, so pvestatd always returns to
  its status cycle instead of stalling in `do_select` and filing no RRD history.
  Verified offline by `tests/test-qmp-probe-bound.sh`; the first-boot-after-a-fresh-
  install, bare-metal and ISO runs stay open on the issue.
- pve-container's host-managed container DHCP ported to a maintained client (#9):
  `manage_dhclient` keeps `/sbin/dhclient` as the fallback and otherwise runs the
  container image's busybox `udhcpc6`/`udhcpc` one-shot through the new
  `/usr/share/lxc/hooks/pve-dhcp-client` adapter, which translates the client's
  environment into the `dhclient-script` contract (`reason`, `new_ip_address`,
  routers, DNS) and writes under `ROOTFS`; `patches/pve-container/0003-maintained-dhcp-client.patch`
  and the adapter's contract are checked offline by `tests/test-dhcp-client-port.sh`.
- Waydroid test VM and debugging notes for the Android layer.
- `init.d/waydroid-container` owns both halves of the Android layer under
  one `update-rc.d` entry: the container (`waydroid container start`,
  pid `/run/waydroid-container.pid`) and the session (`waydroid session
  start`, pid `/run/waydroid-session.pid`, the half that bind-mounts the
  Wayland socket and serves `waydroid app install`). `start` proves the
  container RUNNING and never starts a session; `session-start` refuses
  unless the container is RUNNING and a Wayland socket exists, naming the
  missing half; `stop` tears the session down first; `status` reports
  both halves. `tests/test-waydroid-session.sh` covers start, stop,
  reboot and the refusals offline (#7).
- SuperMox Manager: page registry (one module per page), every module shipped and
  smoke-tested by the gate, live test harness (`tests/manager-live.sh`), and native pages
  for VM creation, container creation from templates, storage content, node
  administration, network interfaces, disks with SMART health, users/groups/roles/ACLs/
  API tokens, scheduled backup jobs, resource pools, HA resources and rules, and firewall
  rules/options/aliases/IP sets. RFC 6455 websocket client and termproxy session for the
  node shell.
- Documentation: `docs/README.md` index, `docs/architecture.md`, `docs/development.md`;
  Manager coverage updated.

### Changed

- `rrdcached` and `isc-dhcp-client` are SuperMox's own packages, built from pinned Debian
  source: Devuan's `rrdcached` ships only systemd units, and Devuan dropped `isc-dhcp-client`,
  which `pve-container` used to depend on; the patched `pve-container` now wants
  `udhcpc | dhcpcd-base | isc-dhcp-client` and the `supermox-ve` pin keeps the fork for
  `/sbin/dhclient` on the host.
- The two DHCP answers of #9 landed together and are now one path: the patched
  `pve-container` one (`0003-maintained-dhcp-client.patch` runs the container image's
  own client through the `pve-container`-shipped `/usr/share/lxc/hooks/pve-dhcp-client`
  adapter) is what a host-managed container NIC calls directly, so
  `supermox-dhcp-client` no longer ships `/usr/sbin/dhclient`: it is a thin alias
  depending on `pve-container`, and without its old
  `Provides/Replaces/Conflicts: isc-dhcp-client` the interim `isc-dhcp` fork (kept,
  pins included) is the only package that can own `/usr/sbin/dhclient` until rhY
  drops it. Checked offline by `tests/test-dhcp-one-path.sh`.
- Every upstream component we rebuild carries a `+supermox1` version, and `supermox-ve`
  ships apt pins (`/etc/apt/preferences.d/supermox-origins`, `supermox-no-systemd`) so
  neither Proxmox's nor Devuan's builds can replace ours and systemd can never be pulled in.
- `pve-firewall` uses the nft backend for iptables/ebtables; Devuan kernels have no legacy
  ebtables module.

### Fixed

- The PC ISO no longer bakes the build machine's corosync identity into the image:
  corosync failed at boot and `/etc/pve` stayed read-only. The single-node config is
  written at every boot from the node's own name and address (`supermox-corosync`).
- `pvestatd` filed no node history: with pve-qemu-kvm 11.1 the CPU-flag probe kept its
  stderr open, timed out every two minutes and stalled the status loop (#12).
- `init.d/pve-cluster` can stop, report and restart pmxcfs without its pidfile; a
  restart no longer starts a second pmxcfs that hangs `/etc/pve`.
- The ISO install no longer fails on a libpve-network-perl version skew, and its image
  holds no systemd unit files. pve-manager ships the paid enterprise repository
  disabled, so `apt update` no longer fails with 401.
- Joining: the member that accepts a join adds the joiner to its own WireGuard tunnel;
  the join daemon listens on IPv6 (the overlay); the corosync key from PVE is decoded
  correctly; a failed join takes the half-added node out again; corosync is stopped
  before PVE's join; `supermox-join create` shows the 12 words before anything can fail.
- Stopping a test VM syncs its disk first, so test cleanups are not lost.
- The Manager websocket no longer dies when the socket has no `fileno`/`getpeername`:
  `_describe()` in `src/supermox_manager/ops/websocket.py` caught only `OSError`, so a
  sock without those methods raised `AttributeError` out of `WebSocket.__init__` and
  killed the session instead of degrading to an empty description.

- A fresh install maps the hostname to the node's own IP at every boot (`supermox-hosts`),
  so pve-cluster starts on first boot and after a DHCP address change.
- A joined node brings its WireGuard overlay up by itself at boot and when membership
  changes (`supermox-wg`); the config lives where WireGuard's AppArmor profile allows.
- A new cluster's founding node writes its overlay config too.
- Home sync works: the init script started Syncthing with flags it does not have, and
  `supermox-sync` spoke an API Syncthing does not serve.
- A crashed web UI or API daemon recovers on `start`: its orphaned workers no longer hold
  the port, and `start` no longer reports success when the daemon did not come up.
- `rrdcached` now runs under sysvinit, so the graphs have history.
- Service restarts from the web UI and the Manager work (they passed the wrong argument).
- The web UI shows the SuperMox logo and name instead of Proxmox's trademark.
- `pve-firewall` no longer logs an error every 10 seconds.
- The join daemon: limits on frame size, idle time and connections; failed attempts are
  throttled per source address; replayed requests are refused across restarts; the
  lockout warning is logged correctly; on a node that is not in a cluster it says so
  instead of reporting a start that then dies.
- The Waydroid container service reports failure when the container is not running.
- The SuperMox Manager fits small screens on every page; errors keep their HTTP status;
  a failed certificate check no longer leaks a socket.
- The ISO no longer ships a DHCP server or development packages, uses no systemd
  helpers, and refuses an image that contains systemd.
- Build tooling: patches must apply exactly (no fuzz), superseded packages are pruned,
  VMs can always be stopped and never start twice, and the gate builds and runs every test.
- `init.d/waydroid-container`: `start` reported success while the Android
  container was down - a live daemon pid next to a stopped container passed,
  and a missing pidfile passed too. It now waits for both the recorded pid
  and the container manager's LXC state (RUNNING), stops the container and
  exits non-zero when either is missing, and `tests/test-waydroid-container.sh`
  covers it (#7).
- Python test harness (`tests/test-python.sh`) runs every `tests/py/test_*.py` module
  in its own process, so a thread, socket or fd left behind by one module can neither
  break a later module nor hide a real failure (SuperMox#11).
- The websocket test server handles each connection in its own thread with its own
  10 s read deadline, and `test_abandoned_connection_does_not_delay_the_next_one`
  pins that an abandoned connection must not delay the next one.
- `WS_DEBUG=1` logs the client socket's fd number, its peer and the elapsed read
  time at connect, at each frame read and at close (stderr only, off by default,
  never a cookie, ticket or request path).
- `api.pinned_socket()` closes the socket it really owns when a pin check fails:
  `wrap_socket()` detaches the plain socket, so the failed handshake used to leave
  an open fd until garbage collection ran, closing an fd number that may by then
  belong to another socket.

### Known limitations

- The PC-edition ISO is built and boot-tested in a VM, but installing it to disk with
  its installer is not tested yet (issue #8).
- Installed systems have no update channel yet (issue #10 items 1, 3, 4): no signed
  SuperMox apt repository configured on installed systems, no `+supermoxN` version
  suffix on rebuilt components, no release routine. The pins are in place (item 2);
  what they pin to is not published yet.
- Android session layer: the handover is implemented and tested offline,
  but `Session: RUNNING` on a real amd64 VM with seatd and weston, the
  Lawnchair install and a compositor screenshot are still unverified (#7).
- Web UI still shows Proxmox branding (not yet rebranded in the running UI).
- ZFS is opt-in (requires `zfs-dkms` built against the installed kernel).
- Clustering is verified between two VMs on one virtual LAN, not yet between two
  physical machines. If a node fails after being admitted to the corosync cluster but
  before joining it, the member does not yet remove it again by itself.
- amd64 only so far; arm64 and other architectures planned but untested.
- Container DHCP (#9): the live test that creates an OCI application container with
  a host-managed network in the test VM is still open, and the interim
  `isc-dhcp-client` fork has not been dropped.
- Ceph storage built but untested.
- Container DHCP (#9): the live test that creates an OCI application container with
  a host-managed network in the test VM is still open, and the interim
  `isc-dhcp-client` fork has not been dropped.
- Manager node shell window (copy/paste) and guest consoles are not finished yet
  (parked tasks t70b and t71).
- The newest Manager pages are written by a local model and still await human review.
- `scripts/vm-start.sh` defaults `SUPERMOX_VM_DIR` to the maintainer's data disk; set it
  on other machines.
