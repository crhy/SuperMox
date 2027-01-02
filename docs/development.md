# Developing SuperMox

How to build, test and change SuperMox. For what the pieces are, see
[architecture.md](architecture.md).

## Repository layout

| Path | Contents |
| --- | --- |
| `src/supermox/` | Cluster join, discovery (gossip, DHT locator), home sync. Python 3, pure where possible. |
| `src/supermox_manager/` | SuperMox Manager desktop client: `api.py` (pinned HTTPS client), `app.py`, `pages/` (one module per native page), `ops/` (API logic). |
| `bin/` | `supermox-join`, `supermox-joind`, `supermox-sync`, `supermox-manager`. |
| `init.d/` | sysvinit scripts for every PVE daemon and SuperMox service. |
| `patches/` | Our changes to upstream components, as patch files. |
| `config/` | `upstream-overrides.txt`, `shipped-scripts.txt` (every file the packages ship), `init-scripts.txt`, the systemd allowlist and baseline, network and module-load settings. |
| `packaging/` | Debian packaging for SuperMox's own packages. |
| `scripts/` | Build, VM, check and helper scripts (table below). |
| `tests/` | Shell tests (`test-*.sh`), Python unit tests (`tests/py/`), the Manager GUI smoke test (`gui-manager.py`) and live tests (`manager-live.sh`, `manager-live/`). |
| `upstream/` | Fetched PXVIRT sources. Git-ignored and never edited. |
| `build/` | All build output and temporary files. Git-ignored. |
| `website/` | supermox.me (built by `scripts/build-website.sh`, which stages only public assets). |

## The gate

```sh
bash scripts/check.sh
```

Every change must leave it ending with `All checks passed.` It runs shellcheck on every
script, the shell and Python test suites, the no-systemd checks, the upstream-overrides
check, checks that every Manager module is listed in `config/shipped-scripts.txt`, and the
Manager GUI smoke test (every registered page, headless).

## Monthly build run

```sh
bash scripts/monthly-build.sh              # every step that works offline, VM steps reported SKIP
bash scripts/monthly-build.sh --list       # the step registry, offline steps first, VM steps marked vm
bash scripts/monthly-build.sh --only python-tests,repo-layout
bash scripts/monthly-build.sh --dry-run    # prints the plan, touches nothing
```

One monthly build command, steps in registry order, one status per step: `OK`, `FAIL
<exit code>` or `SKIP <reason>`. A failing step does not stop the run; the exit status
is non-zero only after every step was attempted, so a failed month blocks the release
and leaves evidence: each step's output in `build/monthly/<line>/<step>.log` plus
`build/monthly/<line>/manifest.txt` (step, status, log path, and the line name, the
PXVIRT commit pinned in `scripts/fetch-upstream.sh`, and a UTC timestamp). `<line>` is
the month line from [AGENTS.md](../AGENTS.md) (`11.26`, and after `12.26` comes `1.27`);
`--line NAME` and `--date YYYY-MM-DD` override it, `--state-dir DIR` moves the evidence.
Nothing outside `build/` is written.

| Step | Runs offline | Command |
| --- | --- | --- |
| `upstream-pins` | yes | `scripts/check-overrides.sh` |
| `no-systemd` | yes | `scripts/check-no-systemd.sh --source .` |
| `python-tests` | yes | `tests/test-python.sh` |
| `init-scripts` | yes | `tests/test-init-scripts.sh` |
| `repo-layout` | yes | `tests/test-repo-layout.sh` |
| `iso-prepare` | where a Spaced checkout exists | `scripts/build-iso.sh --prepare-only` (`SUPERMOX_SPACED_REPO`; SKIPs naming it when absent) |
| `vm-install` | no | `scripts/vm-test-install.sh` |
| `web-admin` | no | `tests/manager-live.sh` |
| `hardware-matrix` | yes | `scripts/hardware-matrix.sh` |

The last two need a VM and are reported `SKIP` with the concrete missing prerequisite
(`sshpass` missing, `SUPERMOX_TEST_DIR` absent, `scripts/vm-status.sh` reporting no VM),
never `OK`. `vm-install` also boots a nested-KVM test VM, so it only runs when the
operator sets `SUPERMOX_MONTHLY_VM=1` (one VM at a time). `hardware-matrix` is offline: it
prints one line per profile (amd64, arm64, armhf, riscv64, loong64) from
`scripts/arch.sh` plus a host line from `scripts/supermox-node-caps.sh`, and exits 1 naming
the profile when a targeted QEMU binary is absent. The physical half of the matrix — the
host checklist in [docs/any-hardware.md](any-hardware.md) — is still a manual step on each
real node; the nested-KVM install, the web/API VM lifecycle and the scheduled monthly trigger
stay open behind [#2](https://github.com/crhy/SuperMox/issues/2).

## Build and test VMs

All PVE work happens in KVM virtual machines, never on the host.

| VM | Data | ssh | Start |
| --- | --- | --- | --- |
| Build VM | `SUPERMOX_VM_DIR` (see [Local settings](#local-settings)) | port 2223 | `bash scripts/vm-start.sh --background` |
| Test VM | `SUPERMOX_VM_DIR=build/test-data` | port 2224, API forwarded to 127.0.0.1:18006 | `SUPERMOX_VM_DIR=... SUPERMOX_VM_SSH_PORT=2224 bash scripts/vm-start.sh --background` |

- Always pass BOTH `SUPERMOX_VM_DIR` and `SUPERMOX_VM_SSH_PORT` for the test VM: the port alone
  boots the build VM's disk.
- One VM at a time: the development PC runs out of RAM with two. `bash scripts/vm-status.sh`
  shows what is running; `scripts/vm-stop.sh` (with the same `SUPERMOX_VM_DIR`) stops it.
- On the development PC, start VMs with `SUPERMOX_VM_RAM=2048`: the local model and the
  desktop leave about 2 GB free.
- Run commands inside a VM with `bash scripts/vm-ssh.sh '<cmd>'`; wait for ssh with
  `scripts/vm-wait-ssh.sh` (at most 100 s).

Typical package build:

```sh
bash scripts/fetch-upstream.sh
bash scripts/build-rootfs.sh
bash scripts/vm-start.sh --background && bash scripts/vm-smoke.sh
bash scripts/vm-setup-proxmox-repos.sh
bash scripts/vm-build-pkg.sh pve-manager        # one component at a time
bash scripts/vm-test-install.sh                 # milestone 1 on a clean test VM
```

## Local settings

Machine-specific paths never live in the scripts. Every script that needs a path
sources `scripts/local-env.sh`, which reads `config/local.env` (git-ignored, never
committed) and then fills in portable defaults, so a fresh clone works with no setup
and keeps its VM data under `build/`. `config/local.env.example` documents the
variables; copy it to `config/local.env` and edit.

| Variable | Meaning | Default |
| --- | --- | --- |
| `SUPERMOX_VM_DIR` | build VM disk, kernel, initrd, pidfile | `$REPO/build/vm` |
| `SUPERMOX_TEST_DIR` | test VM disk | `$REPO/build/test-data` |
| `SUPERMOX_DEBS_DIR` | built `.deb` files | `$SUPERMOX_VM_DIR/debs` |
| `SUPERMOX_SPACED_REPO` | Spaced Linux checkout for `build-iso.sh` | `$REPO/../spaced` (a fresh clone has none: `build-iso.sh` stops and names this variable) |
| `SUPERMOX_SPACED_WORKTREE` | live-build worktree `build-iso.sh` creates in that checkout | `$REPO/build/spaced-iso` |

Precedence: an exported environment variable wins over `config/local.env`, which
wins over the default. So `SUPERMOX_VM_DIR=/data/vm bash scripts/vm-start.sh`
overrides everything, while `bash scripts/vm-start.sh` alone follows the file. `$REPO`
is the repo root, set by `scripts/local-env.sh` before it reads the file, so a value
may be written as `"$REPO/build/vm"` or as an absolute path. On the maintainer's
machine the root disk is nearly full, so his VM data stays on his data disk; his
`config/local.env` is kept outside the repo tree (the entry under `config/` is a
symlink to it), which is why no machine-specific path appears anywhere in the repo.

## Scripts

| Script | Purpose |
| --- | --- |
| `fetch-upstream.sh` | Clone PXVIRT and apply the pinned upstream overrides. |
| `apply-patches.sh`, `patch-workspace.sh`, `patch-save.sh` | Apply our patches, open a component for editing, save changes back as a patch. |
| `build-rootfs.sh`, `arch.sh` | Build the Devuan Ceres VM image for `SUPERMOX_ARCH`. |
| `vm-start.sh`, `vm-stop.sh`, `vm-status.sh`, `vm-ssh.sh`, `vm-wait-ssh.sh`, `vm-smoke.sh` | VM lifecycle and access. |
| `vm-setup-proxmox-repos.sh`, `vm-prepare-build.sh`, `vm-missing-build-deps.sh`, `vm-build-pkg.sh` | Build PVE packages inside the build VM. |
| `vm-test-install.sh` | Install our packages on a clean VM, start PVE under sysvinit, prove there is no systemd. |
| `release-audit.sh` | The live release-audit steps as a registry (see below); a failing step is recorded and the run continues. |
| `join-e2e.sh` | Real WireGuard join between network namespaces in the test VM. |
| `release-check.sh` | One command that proves a release candidate: the gate plus every live suite against a test VM it starts and stops. |
| `build-iso.sh` | PC edition ISO (needs a Spaced Linux checkout). |
| `build-manager.sh` | The architecture-neutral `supermox-manager` package. |
| `build-website.sh`, `branding-assets.sh` | Website and branding exports. |
| `check.sh`, `check-no-systemd.sh`, `check-overrides.sh`, `inventory-systemd.sh`, `build-deps-report.sh` | Gate and audits. |
| `monthly-build.sh` | One monthly build run: the offline checks in order, a status per step, the VM steps reported SKIP. |
| `supermox-node-caps.sh` | Node capability tier probe (KVM / LXC / TCG). |
| `supermox-android-setup.sh` | Prepare a node for the Android layer (Waydroid + Lawnchair). |
| `supermox-onion-setup.sh` | Give a node a Tor onion service rendezvous for its join daemon. |
| `supermox-logpipe` | Send a daemon's stderr to syslog under sysvinit. |

## Release audit

```sh
bash scripts/release-audit.sh --list
bash scripts/release-audit.sh --dry-run
bash scripts/release-audit.sh --only first-history
bash scripts/release-audit.sh          # every step, in registry order
```

One function per step. A step that fails is recorded and the run continues; the exit
status is non-zero only after every step has been attempted. That is what SuperMox#12
needs: on the first boot after a fresh install `pvestatd` can sit in its QEMU CPU-flag
probe and file no RRD history, and that must not stop the other live steps from running.

| Step | What it proves |
| --- | --- |
| `first-history` | a node archive appears under `/var/lib/rrdcached/db/`; if none does, the step prints pvestatd's wait, the defunct probe kvm and the QMP socket path, then fails alone |
| `check-no-systemd` | our tree stays inside `config/systemd-baseline.txt` |
| `check-overrides` | `config/upstream-overrides.txt` still matches the pinned upstream |
| `vm-smoke` | the booted VM: sysvinit PID 1, no systemd in the image, `/dev/kvm` present |

Live steps reach the VM through `scripts/vm-ssh.sh` only (`SUPERMOX_VM_SSH_PORT` picks
which VM); the harness never starts, stops or restarts a VM and never fixes anything.
`--dry-run` prints the plan and makes no VM call. Waits are bounded by
`SUPERMOX_RELEASE_HISTORY_TIMEOUT` (default 300 s) and `SUPERMOX_RELEASE_HISTORY_POLL`, so a
full run can take minutes: start it in the background and poll its log.
The bounded QEMU CPU-flag probe has landed in the qemu-server patch set (SuperMox#12):
`patches/qemu-server/0004-bound-cpu-flag-probe.patch` bounds the probe's start and its QMP
query and tears the probe VM down on every path, so `first-history` now checks that the
install actually files its history rather than reporting the stall.

## Live Manager tests

```sh
bash tests/manager-live.sh
```

Needs the booted test VM (ssh 2224, root password `supermox` in the test image). It reads the
VM's certificate fingerprint over ssh and runs `tests/manager-live/test_*.py` against the real
API. Not part of the gate; skips when no VM is running.

## Release check

```sh
bash scripts/release-check.sh            # the gate plus every live suite
bash scripts/release-check.sh --offline  # the gate only
```

The live suites are otherwise run by hand and get skipped, so this is the one
command that proves a release candidate. Steps, in order: the gate, `vm-status.sh`
(it refuses to start if a VM is already up, because the script owns the VM it
stops), boot the test VM from `SUPERMOX_TEST_DIR` (ssh 2224, RAM from
`SUPERMOX_VM_RAM` default 2048, host 18006 forwarded) and wait for ssh and for
`https://127.0.0.1:18006/`, `tests/manager-live.sh`, `scripts/join-e2e.sh`,
`check-no-systemd.sh --image /` inside the VM, and `status` on every enabled
`/etc/init.d` service. It always stops the VM it booted (trap, so a failure or
Ctrl-C leaves nothing running), prints `PASS:`/`FAIL:`/`SKIP:` per step and a
summary table, and exits 1 if anything FAILED — a SKIP of a step that applies
counts as a failure unless `--allow-skip`. `--help` documents the steps, the
flags and the `RELEASE_CHECK_*` overrides `tests/test-release-check.sh` uses to
exercise the step logic without a VM. The live tests need a prepared image,
so run `scripts/vm-test-install.sh` first.

## How work is done here

Most code is written by a local model ("Strata", Qwen3.8 Flash Next) through small task files
(`.strata/`, git-ignored): each task names exact files, functions and tests, runs the gate, and
is committed by a runner as `<task> (local model task, pending review)` on the `strata-m1`
branch. Tasks that fail the gate get one fix-up attempt and are otherwise parked on a
`failed/<task>` branch. Rules every task follows: no git operations, no sudo, no systemd, never
edit `upstream/`, temporary files under `build/`, one VM at a time. See [AGENTS.md](../AGENTS.md).
