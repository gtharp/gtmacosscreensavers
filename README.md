<img src="assets/icon.svg" width="64" height="64" alt="">

# GT Savers

Two free screensavers for the Mac, RAIN and PIPES, in Swift and Metal 4. They need an Apple silicon Mac with macOS 26 or later. The download is under 1 MB.

## Install

1. Download the latest `GT-Savers` zip from [Releases](https://github.com/gtharp/gtmacosscreensavers/releases/latest) and open the app.
2. Click **Move to Applications**.
3. Click **Open System Settings**, then **Screen Saver**, and choose RAIN or PIPES.

The app has the settings, a live preview, and **Uninstall** under **More**. It looks for a new version on GitHub weekly, monthly or never, as you choose. The request says nothing about you or your Mac, and nothing keeps running in between.

## The savers

RAIN has two modes, chosen in the app. Plain is only rain. In Time the rain slowly fills in the time and date on one display, carries them off, then does the same on the next, every 14 seconds. The New York skyline joins them about every 3 minutes and a machine skull about every 7. PIPES uses the Midnight palette. It grows pipes for about a minute, lets them dissolve, then starts again.

On several displays, the app offers one wide picture, the same on each, or a different one on each.

**Status:** step 4 of 5. The first download is not out yet. Left to do: Apple's check of the app, and a long overnight test.

## Development

Stills: `GT Savers --still <folder> --saver rain|pipes --time 60 --seed 7 --show none|city|machine --strength 0.55 --palette 0`. `--show` brings up the time, with that beside it. Add `--frames 90` to time the GPU. `--clip out.mp4 --seconds 20` makes a movie instead. `--arrangement span|mirror|independent` tries a display setting.

`--try-update feed.json` runs the updater against a local copy of GitHub's answer, and `--verify <app>` says whether an update would be accepted. None of these options are in the download.

### Layout

| Folder | What it holds |
|---|---|
| `Engine/` | All rendering, timing and canvas layout. Knows nothing about screensaver formats. |
| `Shaders/` | Metal shaders. Each saver gets its own folder and the shared files. |
| `Shells/` | The thin app-extension wrapper around the engine, and one line per saver |
| `App/` | The app: preview, settings, updates, and putting the savers in place |
| `project.yml` | Source for the Xcode project. Run `xcodegen` after changing it. |

### Scripts

Building needs Xcode, its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) and XcodeGen.

- `Scripts/install.sh` builds, installs to `/Applications`, and leaves one registered copy. Add `--adhoc` to sign without an Apple account.
- `Scripts/release.sh 1.0` makes the signed download and has Apple check it. It publishes nothing by itself.
- `Scripts/logs.sh 10m` shows recent log lines, including frame rate and GPU time.
- `Scripts/cycle.sh 10 3 2` starts and stops the selected screensaver 10 times.

### Things macOS does that shaped the code

- It keeps the extension process and some views alive between runs, so views release everything when idle.
- A Settings preview can already be running when the real screensaver starts, so `didstart` begins a new session.
- That preview then stays, full size, behind the real one. Only the newest view on each display draws.
- A layer drawing slower than its display, such as 30 fps on 60 Hz, loses frames when sent straight to the screen. A tiny, nearly invisible layer on top prevents that.
- Drawables from `CAMetalDisplayLink` throw if presented at a set time.
- A sandboxed extension cannot see the app's settings. They share an app group, whose name starts with the team ID so that it needs no provisioning profile.
- A sandbox folder belongs to whoever first signed that bundle ID, so the no-account build uses its own ID.

## License

[MIT](LICENSE)
