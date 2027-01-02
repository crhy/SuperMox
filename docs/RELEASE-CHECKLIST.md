# SuperMox release checklist

What a release must prove, from the measured state of `master` @ `966d88d`
(2027-01-02). The release line is named for the month it opened in
([CHANGELOG.md](../CHANGELOG.md): 11.26, unreleased). SysVinit only: no systemd
package, unit, `systemctl` call, `sd_notify` or libsystemd ships
([AGENTS.md](../AGENTS.md)). The three proof commands:

- `bash scripts/check.sh` — the offline gate; must end "All checks passed."
- `bash scripts/release-check.sh` — the gate plus every live suite against a
  test VM it starts and always stops (vm-boot, manager-live, join-e2e,
  no-systemd, services).
- `bash scripts/release-audit.sh` — the live steps on the build VM (first
  history, check-no-systemd, check-overrides, vm-smoke).

## Build

- **Debs: DONE on master.** The 12 pinned components build in the build VM into
  15 `+supermox` debs with zero systemd units (smx04; table in
  `build/smx04-debs.txt` on `strata/smx04-supermox-build-new-pins`); pve-rs
  0.16.8, pve-ha-manager 5.2.8 and pve-manager 9.3.1 close the crate gap (smx05b,
  on master via the mg-supermox-3 line). Tools: `scripts/vm-build-pkg.sh`,
  `scripts/vm-build-crate.sh`, `scripts/vm-probe-build-deps.sh`.
- **ISO: OPEN.** `scripts/build-iso.sh --prepare-only` is proven (smx07a staged
  31 debs; proxmox-ve skipped by `config/iso-exclude-debs.txt`, replaced by
  supermox-ve 0.1.28). The three fixes for the 2026-12-30 failure (dead LAN
  mirror, Devuan-only keyring vs Debian's parent keys, package list lost when
  `make prepare` died) and `scripts/iso-boot-test.sh` sit on the unmerged
  `strata/smx4-supermox-pc-iso-build-ready` (refute accepted 2027-01-02). No
  SuperMox ISO exists under `/media/rhy/data` yet; the root run is owed (see
  Notes for the exact command). `/media/rhy/data` has 74 GB free; the build
  needs 12-14 GB.

## Boot test

- **Tooling: DONE, on unmerged `strata/smx4`.** `scripts/iso-boot-test.sh` boots
  the ISO in QEMU/KVM without root: UEFI proof, BIOS serial install onto qcow2,
  web UI check on 8006. `tests/test-iso-boot-test.sh` passes end-to-end with a
  fake ISO; real artifacts in `/media/rhy/data/smx4-iso-boot-test/`
  (`bios-serial.log`, `SUPERMOX_INSTALL_DONE rc=0`, `supermox-fake.iso`).
- **Real ISO boot: OPEN**, blocked on the root ISO build above. Next step: build
  the ISO, then `bash scripts/iso-boot-test.sh <iso>` for BIOS_BOOT_OK and
  UEFI_BOOT_OK with serial-log evidence.

## Install test

- **DONE on master (deb path).** `scripts/vm-test-install.sh` installs rootfs +
  supermox-ve from the local debs; `scripts/release-check.sh` proves the live
  suite on the booted test VM (ssh, https on 18006 answering, node settled,
  every PVE service running, first history filed). `scripts/vm-test-install.sh`
  installs from local debs, NOT from the ISO's own installer — say so in any
  proof.
- **ISO installer path: OPEN** with the real ISO (smx07b's step: unattended
  install from the ISO, reboot from disk, `WEBUI_OK`, pvestatd history within
  5 min).

## Update test

- **Channel code: DONE on master** (smx06). The SuperMox apt origin is pinned at
  1001 so installed nodes take SuperMox packages over Proxmox's; no numeric
  `Pin: version` hold remains under `packaging/`; supermox-ve ships
  `sources.list.d` + keyring. `scripts/vm-update-check.sh` proves on the build
  VM that an installed node takes updates from SuperMox and never from Proxmox
  (`NO_REPLACEMENTS` + `UPDATE_SEEN`; artifact recorded in the smx06 notes, the
  `out/` file since cleaned).
- **Test: DONE as of this task.** `scripts/vm-update-check.sh` had no test on
  any ref; `tests/test-vm-update-check.sh` (ported from `strata/xx2` here) is
  the offline contract test: 35 OK lines, the script's md5
  `bebcdb5fb0a850bb4dccb266cea05975` re-checked at the end.
- **Publish: OPEN — rhY's step.** `crhy/supermox-apt` is never published (empty,
  Pages 404), so installed systems still get no update channel. Next step:
  rebuild the debs, run `scripts/build-apt-repo.sh` with the archive key, push
  `crhy/supermox-apt` main, verify the Pages `InRelease`.

## Licence

- **DONE on master (issue #5 core).** `LICENSE` carries the full AGPL-3.0 text
  (since f206), README has a `## License` section, every
  `packaging/*/debian/copyright` states `AGPL-3.0-or-later`.
- **OPEN:** the `NOTICE` listing every upstream project (PXVIRT/Proxmox VE,
  librust-proxmox-systemd, rrdtool, ISC DHCP, Syncthing, the Android port's
  LineageOS/Lawnchair/Waydroid, Devuan Ceres, Spaced) and `tests/test-license.sh`
  sit on the unmerged `strata/smx3-supermox-license-agpl` (refute accepted).
  rhY's rhY-License-1.0 decision is pending: option A (the split, parked `xx5`
  commits) or option B (keep all-AGPL, what smx3 does). Closing #5 is rhY's call.

## Issue and blocker state

RELEASE BLOCKER issues: #5 (licence), #8 (PC ISO), #10 (updates). All open.

| Issue | About | State | Next step |
| --- | --- | --- | --- |
| #2 | Fork Proxmox: Devuan Ceres SuperMox (long-term) | OPEN | Triage done except the compatibility-test list: install/boot live via `release-check.sh`; upgrade half now tested (`tests/test-vm-update-check.sh`, this task); VM lifecycle via `test-vm-start/stop/boot-iso.sh` |
| #3 | Monthly builds with VM testing (long-term) | OPEN | Routine DONE on master (`scripts/monthly-build.sh`, `cron/supermox-monthly-build`); hardware matrix (xx3) on unmerged `strata/smx2`; VM boot behind `SUPERMOX_MONTHLY_VM=1`; publishing and the cron trigger are rhY's |
| #4 | Test on Android Emulator (long-term) | OPEN | Offline contracts DONE on master (`test-android-setup.sh`, `test-waydroid-*`); no emulator run yet (parked `xx4`) |
| #5 | BLOCKER: no LICENSE file | OPEN | Core DONE on master (LICENSE since f206, README, copyrights); NOTICE + `test-license.sh` on unmerged `smx3`; rhY's licence decision pending, then merge smx3 (option B) or cherry-pick xx5 (option A) |
| #6 | arm64: no packages, no boot proof (long-term) | OPEN | Branch `strata/xx6` unmerged; `scripts/arch.sh` is architecture-neutral; no arm64 debs built, no boot/install proof |
| #7 | Android/Waydroid GUI session (long-term) | OPEN | Container runs; GUI session never verified (parked `xx7`) |
| #8 | BLOCKER: PC-edition ISO never built or boot-tested | OPEN | Tooling DONE on unmerged `smx4` (fake-ISO proof passes); real ISO needs the root run (Notes), then `iso-boot-test.sh` |
| #9 | isc-dhcp-client fork (planned) | OPEN | ISC DHCP is EOL; supermox-dhcp-client packaging + `test-dhcp-client-port.sh`/`test-dhcp-one-path.sh` DONE on master; port to a maintained client planned (parked `xx9`) |
| #10 | BLOCKER: installed systems get no updates | OPEN | Items 2/3/4 DONE on master (smx06, evidence `NO_REPLACEMENTS` + `UPDATE_SEEN`); item 1's publish is rhY's step (`crhy/supermox-apt` empty) |
| #11 | Websocket handshake test loses its live connection in the full suite | OPEN | Mitigation DONE on unmerged `smx1` (xx11 `_EchoServer` per-connection threads, `stop()` joins handshake threads); the flake did not reproduce (30 full-suite runs clean); merge smx1 |
| #13 | Preserve each architecture when publishing apt packages | OPEN | Fix DONE on unmerged `smx2` (xx13: per-(package,arch) publish + atomic metadata switch, `test-apt-repo-multilib.sh`); rhY's client-perspective verification across two publishes is owed |

## Notes

- Unmerged branches awaiting merge (all refutes accepted 2027-01-02):
  `strata/smx1` (xx10/xx11/xx12), `strata/smx2` (xx13+xx3 on smx1),
  `strata/smx3` (licence), `strata/smx4` (ISO tooling). Parked: `xx3`, `xx4`,
  `xx5`, `xx7`, `xx9`, `smx08`. Nothing here is on main until merged.
- `tests/test-monthly-build.sh`: 14 failures identical on pristine
  `origin/master` (missing `../upstream/pxvirt/packages`), proven with a
  throwaway worktree (smx2 notes) — environment, not a regression.
- Root-only steps are written down for Claude/rhY to run; tasks never run as
  root and never touch the host. The exact ISO root chain (from the smx4 notes):

```bash
cd <worktree>
export SUPERMOX_SPACED_REPO=/media/rhy/data/spaced-12263
export SUPERMOX_SPACED_WORKTREE=/media/rhy/data/supermox-spaced-iso
export SUPERMOX_DEBS_DIR=/media/rhy/data/supermox-debs-xx8
export SPACED_DEVUAN_MIRROR=http://pkgmaster.devuan.org/merged
bash scripts/build-iso.sh --prepare-only
unshare -Umr bash -c 'bash build/iso-pre-clean.sh \
  && cd /media/rhy/data/supermox-spaced-iso \
  && ROOT_RUN= HOST_RUN= make prepare \
  && bash build/iso-post-prepare.sh \
  && cd build/live-build \
  && env MKSQUASHFS_OPTIONS="-b 1M -Xbcj x86 -Xdict-size 100%" lb build'
bash scripts/build-iso.sh --collect-only
bash scripts/iso-boot-test.sh <collected ISO>
```

  `lb build` debootstraps ~175 packages: run it in the background and poll. If
  pkgmaster is slow, set `SPACED_DEVUAN_MIRROR` to a live mirror first. Live ISO
  creds: user/`1`, root/`spaced`; installed system root/user password `supermox`.
- Machines and ports: build VM ssh 2223, test VM ssh 2224 (web 18006 forwarded);
  `/media/rhy/data` is the only place for big artifacts (`/tmp` is RAM).
- Ten-minute view: the gate runs on every commit (~1 min); the update check runs
  per publish, not per boot; the ISO build is a one-off root run, not a routine.