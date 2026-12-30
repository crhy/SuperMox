# SuperMox Manager

SuperMox Manager is a standalone GTK 3 desktop client for the SuperMox/PXVIRT
management API. It has its own native navigation, dashboard, inventory and
management actions. It can run on a separate workstation without installing a
SuperMox server. Python sources and the `Architecture: all` Debian package do
not assume a CPU architecture; GTK packages must be available for the target.

This is the first native implementation, not complete native feature parity.
The optional **Full management** window embeds the existing server interface
for workflows that have not yet been rebuilt. This remains a client of an
existing server: it does not replace pveproxy or the cluster services.

## Try it

On a desktop with `python3-gi`, `python3-cryptography` and `gir1.2-gtk-3.0`:

```sh
./bin/supermox-manager --demo
```

Preview mode is explicitly marked, uses synthetic resources and makes no
network requests. Actions are simulated. Launch without `--demo` to connect
to a real server:

```sh
./bin/supermox-manager --url https://node.example:8006/ --fingerprint SHA256_HEX
```

Supply the real certificate fingerprint, then enter credentials in the
connection dialog (for example, `root@pam`). Obtain the fingerprint through a
trusted channel from the node administrator. Both options are needed for a
run that is not typed by hand: without `--fingerprint` the app opens the
connection dialog and waits for input, and there is no non-interactive mode
(`--demo` is the only mode that starts without a prompt). For a node's generated
certificate:

```sh
openssl x509 -in /etc/pve/local/pve-ssl.pem -noout -fingerprint -sha256
```

If pveproxy uses a custom certificate, inspect
`/etc/pve/local/pveproxy-ssl.pem` instead. Colons in fingerprints are accepted.
Local connections automatically use the installed node certificate when
available. The node picker uses root-owned, non-writable public membership
entries under `/etc/supermox`; it never reads private cluster keys.

## Current coverage

Native pages are separate modules under `src/supermox_manager/pages/` (registered in
`pages/__init__.py`), with the API logic in `src/supermox_manager/ops/`. Status as of
2026-11-01 (the newer pages were written by the local Strata model in tasks t65-t78 and are
committed as "pending review"):

| Workflow | Implementation |
| --- | --- |
| Cluster overview, node/machine counts, memory | Native GTK, live API |
| VM/container search, sorting and selection | Native GTK |
| Guest configuration inspection | Native GTK, read only |
| Start, shutdown, stop, reboot, suspend, resume | Native GTK, confirmation for disruptive actions |
| Migration, named snapshots, backup submission | Native GTK forms; advanced options use Full management |
| Recent tasks, status and log inspection | Native GTK |
| Guest creation, clone, convert-to-template, delete | Native GTK forms; live API |
| **Create** a virtual machine step by step (t66) | Native page `create.py`, `ops/create.py` |
| **Templates**: create containers from images (t67) | Native page `containers.py`, `ops/containers.py` |
| **Storage**: capacity, content, upload/delete ISOs and templates (t69) | Native page `storage.py`, `ops/storage.py` |
| **Node**: health, services, syslog, updates, DNS/hosts/time settings (t72) | Native page `node.py`, `ops/node.py` |
| **Network** interfaces and **Disks** with SMART health (t73) | Native pages `network.py`, `disks.py` |
| **Permissions**: users, groups, roles, ACLs, API tokens (t74) | Native page `permissions.py`, `ops/access.py`; token secrets shown once |
| **Backups** (scheduled vzdump jobs), **Pools**, **HA** resources and rules (t75) | Native pages `backups.py`, `pools.py`, `ha.py` |
| **Firewall**: rules, options, aliases, IP sets at datacenter, node and guest level (t76) | Native page `firewall.py`, `ops/firewall.py` |
| **Cluster management**: quorum, nodes, cluster log, datacenter options (t78) | Native page `cluster.py`, `ops/cluster.py` |
| **Graphs**: live CPU and memory curves for one machine or one node (t77) | Native `pages/graphs.py` over `ops/metrics.py`; embedded under Machines and under the Node page |
| Hardware inventory of a guest (t68) | Not in this build: the probes and the API shape are recorded in the task notes, the page was never committed; use Full management |
| Node shell over termproxy (t70) | Protocol done (`ops/websocket.py` RFC 6455 client with the same certificate pin, `ops/terminal.py`); the VTE terminal window with copy/paste is in progress (t70b, parked) |
| Guest consoles (VNC/SPICE, t71) | In progress (parked); use Full management |
| Restore, cluster-wide administration beyond the cluster page | Existing server interface in Full management |

All real operations require the connected user's server-side privileges.
Every page row above has a live test in `tests/manager-live/` for the API calls
it makes; the three rows marked "not in this build" have none.
Server versions and guest types may impose additional restrictions on actions.
Failures are displayed; the client does not claim successful completion merely
because an asynchronous task was submitted. Task details expose status and log.

Full management requires `gir1.2-webkit2-4.1` and a separate login. Its ephemeral
browser context supports same-origin console windows and explicit download
destinations. External identity-provider navigation is blocked, so external
SSO is not currently supported. Closing its window discards browser cookies.
The VTE terminal (t70b) and the VNC/SPICE console (t71) are not in this build, so
the package does not depend on `gir1.2-vte-2.91` or `gir1.2-gtk-vnc-2.0`.

## Session and TLS handling

The native API client checks the exact SHA256 leaf certificate fingerprint on
each connection **before sending credentials or requests**. Redirects are not
followed. Login tickets and CSRF tokens stay in memory; password/OTP fields are
discarded after login. Sign out clears the native session and closes Full
management windows. Window preferences are saved under the user's XDG config
directory using an allowlist that excludes credentials and connection secrets.

The compatibility browser checks the fingerprint before opening, then uses
WebKit's certificate validation and a host-specific exception for the checked
certificate. This is not the native client's per-request pin guarantee:
WebKit may also accept certificates trusted by its system CA store.

## Build and validation

With `dpkg-deb` and `rsvg-convert` installed:

```sh
bash scripts/build-manager.sh
```

The package is written under `build/`. Install the resulting `.deb` through the
system package manager to get the application menu entry and icons. WebKit is a
recommended dependency; the native screens work without it. This package has no
dependency on the server package or an init system.

```sh
bash scripts/check.sh
xvfb-run -a python3 tests/gui-manager.py
```

API tests use a local HTTPS fixture to check certificate rejection before
credentials, login/CSRF, expired sessions, TFA challenges, redirects, resource
queries and error handling. The GUI smoke check exercises native preview
navigation and machine selection and writes `build/supermox-manager-preview.png`.
Live operations are tested against a running test VM by `bash tests/manager-live.sh`
(t65): it reads the VM's certificate fingerprint over ssh, connects through the
forwarded API port (127.0.0.1:18006 -> 8006) and runs `tests/manager-live/test_*.py`
(create VM/CT, storage content, node, network, disks, pools, permissions, backup
jobs, backup and restore, HA, firewall, cluster, metrics/graphs, basics). Each
test creates the guest it needs through
`tests/manager-live/guestfixture.py` and removes it again, so the suite is repeatable
and leaves the node clean apart from the container template it keeps. It is not part
of the gate and skips when no test VM is running. Two live gaps are known and are
server-side, not client-side: starting a VM fails in `qemu-server`'s own
`systemd-wrapper` (an upstream call into systemd that this project does not install),
and starting a container fails on a missing `bridge` in the test image. WebKit console
workflows are not covered.

The client is rhY License 1.0 (`LicenseRef-rhY-1.0 OR GPL-3.0-or-later`). The
complete license is in `src/supermox_manager/COPYING` and is included in the
package. SuperMox's upstream lineage is PXVIRT/Proxmox VE (AGPL-3.0); upstream
trademarks are not used as the application's branding.
