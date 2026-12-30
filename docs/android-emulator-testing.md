# SuperMox on an Android emulator: testing the web/admin client

Status: harness landed (issue #4). Harness: `scripts/android-emulator-test.sh`,
offline guard: `tests/test-android-emulator.sh`, fixture stand-in:
`tests/fixtures/android-emulator/supermox-home.html`.

## What the emulator tests

The Android emulator tests the **SuperMox web/admin client** - the pveproxy-served
interface (SuperMox Home and the Advanced full interface), exactly what a phone's
browser renders. It does **not** run the SuperMox host or the hypervisor: no
pveproxy/pvedaemon, no KVM/LXC guests inside the emulator. The host stays on a real
node (or, offline, the fixture stand-in below); the emulator is only the phone's
browser layer. This matches `docs/android-port.md`, where Android is the UI layer
on top of the host.

Issue #2 ("Almost done!") owns the stable authenticated web interface. Until a
live node serves it, the harness runs against the fixture, which mirrors the
SuperMox Home contract in `docs/ui-and-branding.md`: ticket+CSRF login form,
device cards, guest cards with start/stop/migrate and a console link, reconnect
banner, nav toggle. When #2's interface is live, point the harness at it with
`--url https://node:8006/` and the same checks run against the real client.

## Supported matrix

| layer | supported | how recorded |
|-------|-----------|--------------|
| Android API | 33-36 (test image: `system-images;android-36;google_apis;x86_64`, SDK emulator 37.x) | `config.txt`: device-sdk/release/model/abi |
| Browser | Chrome/Chromium from the image; host fallback google-chrome headless | `config.txt`: chrome version |
| Phone portrait | 411x891 @ 420dpi (Pixel-class) | `wm size`/`wm density` per run |
| Phone compact | 360x640 @ 320dpi | same |
| Tablet | 800x1280 @ 320dpi | same |

## The checks (issue #4 list, in harness order)

1. **login** - login form with username/password and a CSRFPreventionToken field renders at phone width.
2. **responsive-nav** - `width=device-width` viewport, no horizontal overflow at every size, nav toggle opens.
3. **console-access** - every guest card carries a console link (noVNC path); the console view renders.
4. **vm-lifecycle** - start/stop/migrate controls present and tappable at >= 48px touch targets.
5. **reconnect** - a session loss (`?session=lost`) shows the reconnect banner and returns to login, no white screen.
6. **clipboard-input** (clipboard/input) - login fields focusable and typeable (emulator mode types `xx4proof` and screenshots it).
7. **interrupted-session** - `?session=interrupted` reloads to a clean login plus banner; no stale-token crash.

## Recording

The harness records the emulator configuration (versions, device props, wm
size/density) and one screenshot per size per view under `build/xx4-android-emulator/`
(gitignored scratch). CI recording of screenshots is a remaining slice: this repo
has no CI workflow yet; when one lands, the job should run
`scripts/android-emulator-test.sh --mode emulator --keep` and upload `out/shots/`.

## Remaining slices, in order

1. Run the harness against a live pveproxy node once #2 is stable (needs a node; hardware/rhY step).
2. Clipboard paste into the noVNC console (host clipboard bridging), not just typing into the login form.
3. Waydroid-on-phone runs (the real device path of `docs/android-port.md`), not only the x86_64 emulator.
4. CI job that records emulator config and screenshots per release candidate.