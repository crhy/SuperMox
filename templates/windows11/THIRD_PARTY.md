# Third-party components in templates/windows11/

## Debloat approach
- **Raphire/Win11Debloat** — MIT License, Copyright (c) 2020 Raphire.
  https://github.com/Raphire/Win11Debloat — the debloat.ps1 here follows its
  approach (telemetry policies/services, scheduled-task disabling under
  Application Experience / CEIP / Feedback, advertising ID, ContentDeliveryManager
  tips/suggestions, consumer features, Edge first-run) rewritten as an
  idempotent first-logon script with its own logging.
- **ChrisTitusTech/winutil** — MIT License.
  https://github.com/ChrisTitusTech/winutil — consulted for the Recall/Copilot/
  Widgets policy keys (DisableAIDataCollection, TurnOffWindowsCopilot,
  DisableWidgetService).

## VM drivers and agent
- **virtio-win** (Red Hat / Fedora Project) — https://github.com/virtio-win/kvm-guest-drivers-windows
  viostor/vioscsi/netkvm drivers and qemu-ga from the virtio-win ISO
  (virtio-win-0.1.302-1, sha256 pinned in build.sh). Licensing per the ISO's
  own notices (drivers BSD-3-Clause / GPL dual, see the ISO LICENSE).

## Apps installed by install-apps.ps1 (see apps.txt for per-app detail)
- WezTerm — MIT — https://github.com/wezterm/wezterm
- Zed — GPL-3.0, dual-licensed with Apache-2.0 (LICENSE-GPL / LICENSE-APACHE) — https://github.com/zed-industries/zed
- bottom — MIT — https://github.com/ClementTsang/bottom
- ImageViewer (dragonofmercy/image-viewer) — BSD-3-Clause — https://github.com/dragonofmercy/image-viewer
- OmniSearch (Eul45/omni-search) — MIT — https://github.com/Eul45/omni-search
- HatchZip (xevrion/hatchzip) — Apache-2.0 — https://github.com/xevrion/hatchzip

## Windows itself
- Windows 11 Enterprise LTSC 2024 evaluation ISO (Microsoft). No unofficial
  activators anywhere in this template; activation uses the owner's own key
  from WIN11_PRODUCT_KEY, otherwise the 90-day evaluation applies.