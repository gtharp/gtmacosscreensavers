<img src="assets/icon.svg" width="64" height="64" alt="">

# GT Savers

Two native macOS screensavers, PIPES and RAIN, in Swift and Metal 4. Apple silicon, macOS 26 or later.

**Status:** step 2 of 5. RAIN installs as a real screensaver. PIPES runs in `GT Savers.app` only, for now.

RAIN has two modes, chosen in the app. Plain is only rain. In Time the time and date pulse from one display to the next every 12 seconds, with a city about every 3 minutes and a machine skull about every 7. PIPES uses the Midnight palette.

Stills: `GT Savers --still <folder> --saver rain|pipes --time 60 --seed 7 --show none|city|machine --strength 0.55 --palette 0`. `--show` brings up the time, with that beside it. Add `--frames 90` to time the GPU. `--clip out.mp4 --seconds 20` makes a movie instead.

## Layout

| Folder | What it holds |
|---|---|
| `Engine/` | All rendering, timing and canvas layout. Knows nothing about screensaver formats. |
| `Shaders/` | Metal shaders, compiled into each bundle |
| `Shells/` | The thin app-extension wrapper around the engine |
| `App/` | The host app that carries the extensions |
| `project.yml` | Source for the Xcode project. Run `xcodegen` after changing it. |

## Scripts

Building needs Xcode, its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) and XcodeGen.

- `Scripts/install.sh` builds, installs to `/Applications`, and leaves one registered copy. Add `--adhoc` to sign without an Apple account.
- `Scripts/logs.sh 10m` shows recent log lines, including frame rate and GPU time.
- `Scripts/cycle.sh 10 3 2` starts and stops the selected screensaver 10 times.

## Things macOS does that shaped the code

- It keeps the extension process and some views alive between runs, so views release everything when idle.
- A Settings preview can already be running when the real screensaver starts, so `didstart` begins a new session.
- That preview then stays, full size, behind the real one. Only the newest view on each display draws.
- A layer drawing slower than its display, such as 30 fps on 60 Hz, loses frames when sent straight to the screen. A tiny, nearly invisible layer on top prevents that.
- Drawables from `CAMetalDisplayLink` throw if presented at a set time.
- A sandboxed extension cannot see the app's settings. They share an app group, whose name starts with the team ID so that it needs no provisioning profile.
- A sandbox folder belongs to whoever first signed that bundle ID, so the no-account build uses its own ID.
