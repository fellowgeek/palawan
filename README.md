# Palawan

Palawan generates a Philippine limestone coast from a seed. On macOS 13 and later it runs as a wallpaper behind the desktop icons. On tvOS 16 and later it plays full screen. Both apps generate their scenery locally with Metal. The Mac also exports PNG stills and MP4 loops. All scenery assets ship with the build.

## Quick start

Download the notarized builds from the [latest GitHub release](https://github.com/fellowgeek/palawan/releases/latest).

- For the **desktop wallpaper**, unzip `Palawan-Desktop.zip`, move `Palawan.app` to Applications, and open it. Use the sun icon in the menu bar to change the coast or save an image. The v1.0 desktop download requires macOS 14 or later.
- For the **command-line exporter** on macOS 13 or later, mount `Palawan-CLI.dmg` and copy the entire `Palawan CLI` folder to a writable location. In Terminal, change to that folder and run `./palawan-cli --image coast.png --seed 7210`.

### Run from Xcode

For Apple TV or the desktop **Efficiency Mode**, build from `main`. On an Apple silicon Mac, open [Palawan.xcodeproj](Palawan.xcodeproj), select a scheme and destination, and press **⌘R**.

| Product | Xcode target | Scheme | Destination |
| --- | --- | --- | --- |
| Mac wallpaper | `Palawan` | **Palawan Desktop** | My Mac |
| Apple TV app | `PalawanTV` | **Palawan TV** | Apple TV 4K simulator or paired Apple TV |
| Mac exporter | `palawan-cli` | **Palawan CLI** | My Mac |

The project bundles the scene assets and Metal shader through the local Swift package. The Run schemes use Release so procedural scene generation starts promptly. To run the fourth target, `PalawanTVUITests`, select **Palawan TV**, choose a tvOS 17 or later simulator, and press **⌘U**.

## Gallery

The CLI and the desktop wallpaper use the same Metal renderer. These stills and the loop were exported with `palawan-cli` at High quality.

![Clear shallows meet a sandy beach beneath two steep limestone towers dotted with trees.](docs/showcase/karst-lagoon.jpg)

**Karst lagoon** · Seed `1334722989969336370` at 0 seconds.

| Archipelago | Beach cove | Limestone passage |
| --- | --- | --- |
| ![An elevated view across turquoise reef shelves and tree-topped limestone islands.](docs/showcase/archipelago.jpg) | ![A curving strip of sand on the right borders clear water and a freestanding limestone tower.](docs/showcase/beach-cove.jpg) | ![A shaded central stack and a steep cliff enclose a narrow channel of rippled water.](docs/showcase/limestone-passage.jpg) |
| Seed `8316` at 32 seconds | Seed `7210` at 32 seconds | Seed `1337` at 18 seconds |

[Watch the 12-second beach cove loop (MP4)](docs/showcase/beach-cove-loop.mp4)

![A wide beach leads past palms and fluted cliffs toward a lone limestone stack in the sea.](docs/showcase/cove-panorama.jpg)

**Cove panorama** · Seed `346` at 1,350 seconds · 20:9.

| Reef channel | Limestone at water level |
| --- | --- |
| ![Blue water opens between two steep islands above a pale turquoise reef shelf.](docs/showcase/reef-channel.jpg) | ![Tree-covered stacks rise above clear shallows under scattered cumulus clouds.](docs/showcase/limestone-portrait.jpg) |
| Seed `320` at 1,350 seconds · 4:5 | Seed `73` at 450 seconds · 4:5 |

## Desktop app

Use the sun icon in the menu bar. **Displays** selects all monitors or one named monitor. A single-monitor choice follows that display when it reconnects. **Save as Image…** freezes the current view and saves a high-quality sRGB PNG. The save panel offers display size and a 4K long edge in the same proportions. Live quality and pause settings are independent of the image export.

**New Coast**, **Enter Seed…** and **Copy Seed** control the landscape. Try **8316** for an elevated archipelago or **7210** for a beach cove. A fresh installation chooses a random unsigned 64-bit seed. The app remembers its last seed, display, quality and pause state.

**Camera Speed** controls how quickly the camera moves along its path. **Subtle** is the default. **Slow**, **Medium** and **Fast** move at 2×, 4× and 8× that pace. The app remembers your selection.

### Efficiency Mode

Live rendering is the default. To use video playback, turn on **Efficiency Mode** in the sun menu. Choose **New Coast** to see the first frame as soon as Metal finishes drawing it. The frame stays on the desktop while the Mac encodes the rest of the 12-second, 30 fps H.264 movie. Once ready, the video player repeats the movie and Palawan releases the scene renderer. **Pause Animation** works during playback. Turn off **Efficiency Mode** to return to live rendering. The app remembers your choice between launches.

Movies follow each display’s aspect ratio and **Render Quality** setting. They target at least 1080 pixels on the short edge and fit within 4096 × 2304 in either orientation. Displays with matching settings share one movie. When a new loop is ready, Palawan deletes superseded movies from its private cache and keeps the formats requested by the selected displays. Reopening the current coast reuses its movie when the seed, output size, quality, ray-tracing setting and camera speed match.

On one Mac at **3456 × 2234**, generating a new coast took **360 Metal scene draws**, one per movie frame. During a 30-second playback observation, the player crossed three loop boundaries at normal speed with **zero additional scene draws**. macOS can still use graphics hardware for video playback and desktop composition.

<details>
<summary>Verify desktop playback and Metal draw counts</summary>

From the repository root, run the desktop check in a logged-in Mac session. It uses a temporary movie cache and preserves your wallpaper preferences.

```sh
./scripts/build-app.sh
./dist/Palawan.app/Contents/MacOS/Palawan --check-efficiency --seed 8316
```

The check observes the first-frame preview, a complete playback loop, pause and resume, release of live rendering resources, switching back to live rendering, reopening the cached movie, and removing it after a new coast is ready.

To count scene draws yourself, run **Palawan Desktop** from Xcode, enable **Efficiency Mode**, and wait for the movie to start. Pause the process in Xcode. In the debugger console, set two breakpoints that count calls and automatically continue execution.

```lldb
breakpoint set -r '^CoastRenderer\.MetalCoast\.encode\(_.*timing:' -G true
breakpoint set -r '^Palawan\.WallpaperDisplay\.draw\(in:' -G true
continue
```

Choose **New Coast** from the sun menu. After playback begins, pause the debugger and enter `breakpoint list`. On one display, the expected hit counts are 360 for the scene encoder and zero for the live wallpaper draw method. Continue playback for 30 seconds, then pause and read the counts again. Both should stay at their previous values.

</details>

## Apple TV

To run on a paired Apple TV, select your development team under **Signing & Capabilities** for the **PalawanTV** target. Choose the device as the **Palawan TV** scheme’s destination and press **⌘R**. The layered Home Screen icon and Top Shelf artwork use the archipelago from seed `8316`. [Artwork details](ASSETS.md#apple-tv-icon)

On first launch, the TV generates a local **1920 × 1080, 30 FPS** H.264 movie. Its first frame appears beneath **Generating the coast** while the remaining frames render. Once ready, the native video player repeats the 12-second loop. The TV keeps the current movie for the next launch. Once a new coast or resolution finishes generating, it deletes the previous movie from its cache.

Press the Siri Remote clickpad for **New Coast** or the 1080p and 4K movie options. **Play/Pause** freezes and resumes playback. The app remembers the last coast and resolution. Under **Clock & Date**, enable the time and date independently and choose 12-hour (AM/PM) or 24-hour time. Both overlays are off on first launch. They follow the TV’s local clock and update during paused playback.

To repeat a timing run, add the following launch arguments under **Product → Scheme → Edit Scheme → Run → Arguments**. The Xcode console reports generation or cache-load time and the wall-clock interval between loop completions. It includes dropped-frame counts when the player supplies them.

```text
--benchmark -coastSeed 8316 -renderHeight 1080
```

Add `--live` to compare continuous Metal rendering at 720p, 1080p or 2160p. This mode updates the camera, opaque landscape and reflection twice per second and targets 30 FPS for the water. After a three-second warm-up, it samples Metal command completions over 20 seconds and reports FPS and the 95th-percentile frame interval.

## Command line

In Xcode, select the **Palawan CLI** scheme and press **⌘R** to see the help in the console. Set export arguments under **Product → Scheme → Edit Scheme → Run → Arguments**.

Run `./scripts/build-app.sh` to package the app and a standalone CLI under `dist/` for use outside Xcode.

```sh
./dist/palawan-cli
./dist/palawan-cli --image coast.png
./dist/palawan-cli --image lagoon.png --seed 1334722989969336370 --time 0 --size 1728x1117 --quality high
./dist/palawan-cli --seed 8316 --4k --quality high -o archipelago.png
./dist/palawan-cli --image portrait.png --seed 7210 --width 1440 --height 2560
./dist/palawan-cli --video cove.mp4 --seed 7210 --time 32
```

The standalone executable prints all options, defaults and ranges when run without arguments or with `--help`. Exports default to 1920 × 1080, balanced quality and a fresh random seed printed before rendering. Supplying only a seed, size or quality exports a PNG. Omit the filename to save `Palawan-<seed>.png` or `.mp4` in the current directory. To distribute the CLI independently, copy the contents of `dist/cli/` together.

| Option | Values |
| --- | --- |
| `--seed` | Decimal integer from 0 to 18446744073709551615 |
| `--1080p`, `--4k` | 1920 × 1080 or 3840 × 2160 |
| `--size WxH`, `--width W`, `--height H` | PNG dimensions from 16 to 8192 pixels per axis |
| `--quality` | `low`, `balanced` or `high`. Adjusts shadow resolution, edge sampling and water rendering while preserving output size |
| `--time` | Starting camera time in seconds from 0 to 31536000, including fractions |
| `--video` | H.264 MP4. Both dimensions must be even and fit within 4096 × 2304 in either orientation |
| `--duration`, `--fps` | 2–120 whole seconds and 1–60 fps. Defaults to one 24-second loop at 24 fps |

Video starts at the specified view and advances the waves continuously through the loop seam. The camera makes a gentle closed excursion under the starting sunlight. Ctrl-C cancels an export and preserves any previous destination file.

## License

Palawan’s source code is available under the [MIT License](LICENSE). Asset sources, licensing terms and optional development tools are documented in [ASSETS.md](ASSETS.md).
