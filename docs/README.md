# SuperMox documentation

Start with [architecture.md](architecture.md) for how the pieces fit, then
[development.md](development.md) to build and test.

| Document | About |
| --- | --- |
| [architecture.md](architecture.md) | Overview of everything that exists: base, packages, join, discovery, home sync, Android, PC edition, Manager. |
| [development.md](development.md) | Repository layout, the gate, build and test VMs, scripts, live tests, how tasks are done. |
| [PLAN.md](PLAN.md) | Milestones and plan. |
| [pxvirt-arch-changes.md](pxvirt-arch-changes.md) | What changes from PXVIRT/Proxmox VE and why. |
| [systemd-inventory.md](systemd-inventory.md) | Every systemd dependency and its sysvinit replacement. |
| [init-scripts.md](init-scripts.md) | The sysvinit scripts for each daemon. |
| [build-deps.md](build-deps.md) | Build dependencies per component. |
| [node-join-architecture.md](node-join-architecture.md) | 12-word phrase, QR invites, join protocol, WireGuard overlay, discovery layers. |
| [shared-home.md](shared-home.md) | One home folder on every device (Syncthing over the overlay). |
| [any-hardware.md](any-hardware.md) | Capability tiers and running on any architecture. |
| [android-port.md](android-port.md) | Phones as nodes: Waydroid, Lawnchair, first test phones. |
| [pc-edition.md](pc-edition.md) | The installable PC edition on the Spaced Linux desktop. |
| [RELEASE-CHECKLIST.md](RELEASE-CHECKLIST.md) | What a release must prove, from the measured state: build, boot, install, update, licence, and every open issue and blocker. |
| [ui-and-branding.md](ui-and-branding.md) | Look, branding and assets. |
| [supermox-manager.md](supermox-manager.md) | The SuperMox Manager desktop client: coverage, security, build and tests. |

Also in the repository root: [README.md](../README.md), [CHANGELOG.md](../CHANGELOG.md),
[AGENTS.md](../AGENTS.md), the [whitepaper](../supermox_white_paper_1.pdf) and the
[design document](../Design%20-%20SUPERMOX.pdf).
