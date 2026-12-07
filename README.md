# MoireDesk

An interactive wallpaper for the Mac: a colour moiré across the whole desktop. The colours turn
slowly everywhere, and faster around the pointer while it moves over the desktop. The faster part
fades out with distance, so there is no visible edge, and each spot keeps the extra turn the
pointer gave it. MoireDesk lives in the menu bar, sits behind your desktop icons, and lets every
click through.

![The colours turn slowly everywhere, and faster around the pointer as it moves](docs/demo.gif)

*Rendered offscreen by MoireDesk's own GPU code, with a pointer drawn in, at half size (a
full-size GIF would be about 60 MB). Shrinking softens the finest stripes. Here is a piece at
actual pixels:*

![Part of the screen at actual pixels, after a few seconds of moving the pointer](docs/moiredesk.png)

## Requirements

- macOS 14 (Sonoma) or newer.
- Tested only on an Intel MacBook Pro 16-inch (Intel UHD 630 and AMD Radeon Pro 5300M) with
  macOS 26, on its built-in Retina screen and an external monitor. The app is also built for
  Apple Silicon, but it hasn't been tried on one yet. If you run it on one, an issue saying how
  it went is very welcome.

## Install

### Download

1. Download `MoireDesk.zip` from the [latest release](../../releases/latest) and double-click it.
2. Move `MoireDesk.app` to your Applications folder.
3. Open it. The first time, macOS refuses: the app isn't notarized (notarization is Apple's paid
   malware check for developers), so macOS can't check it. To allow it once:
   1. Close the message.
   2. Open System Settings → Privacy & Security and scroll down to the message about MoireDesk.
   3. Click **Open Anyway** and confirm.

### Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`), not Xcode.

```
git clone https://github.com/alyssa-adams/moiredesk.git
cd moiredesk
./build.sh install
```

This builds the app, copies it to `~/Applications` and starts it. An app built on your own Mac
opens without the Privacy & Security step.

## Use

A hexagon-grid icon appears in the menu bar. Its menu has:

- **Colour** or **Black & White**: the colour scheme. The pattern and the motion stay the same.
- **Pause**: stops drawing. The current picture stays.
- **Start at Login**
- **Quit MoireDesk**: your normal wallpaper comes back.

## Uninstall

1. In the menu, turn off **Start at Login**, then choose **Quit MoireDesk**.
2. Delete `MoireDesk.app`. Or run `./build.sh uninstall` in the repository folder, which also
   deletes its saved settings.

## Power use

The colours of the whole screen change on every frame, so MoireDesk redraws every screen on
every frame:

- 60 frames per second while the pointer moves over the desktop,
- 30 while it rests on the desktop,
- 15 while it is over app windows.

It draws nothing while the screens sleep or are locked, the screensaver runs, a screen is fully
covered by windows, or it is paused. Each screen is drawn by the graphics chip that already
drives it, so a second chip isn't woken up.

On the test Mac, one frame of the built-in Retina screen takes about 6–8 ms of GPU time on the
Intel graphics (the GPU is about a fifth to a quarter busy at 30 frames per second) and about
1–2 ms on the AMD. On battery, use **Pause**, or lower the frame rates (`spinFPS…` in
`Sources/MoireSettings.swift`).

## Change the look

1. Open `playground/index.html` in a browser with WebGL2 (Safari, Chrome and Firefox have it).
   It is the same wallpaper with sliders. The colour sliders are open; **Show all sliders**
   opens the pattern, pointer and spin ones.
2. Click **Copy settings**. You get the values as JSON.
3. Put them into `Sources/MoireSettings.swift`:
   - The colours and their grading (`palShift`, `palSmooth`, `blend`, `gap`, `sat`, `contrast`,
     `bright`, `gamma`) and the colour list go in `apply(_:)`, under `case .colour`. This is
     applied at launch, over the defaults at the top of the file. Write a colour such as
     `#ff3df8` as `0xff3df8`.
   - The other settings are the fields at the top of the file. Most names are the same. These
     differ:

     | Playground | `MoireSettings.swift` |
     |---|---|
     | `style` 0, 1, 2 | `style` `.shift`, `.opal`, `.spin` |
     | `shape` 0, 1 | `shape` `.circle`, `.contours` |
     | `sBoost`, `sSize`, `sRest` | `spinBoost`, `spinSize`, `spinRest` |
     | `cWidth`, `cSoft` | `contourWidth`, `contourSoft` |
     | `oSize`, `oRise`, `oPlay`, `oSpread` | `lightSize`, `lightRise`, `play`, `rings` |
     | `oBump`, `oHeight`, `oSheen`, `oShine` | `relief`, `lightHeight`, `sheen`, `sheenSharpness` |
     | `oShimmer`, `oContour` | `shimmer`, `lightFollowsBand` |

   - Not in the app yet: `sCatch` below 60 (the app always uses 60, "never"), `linger` and
     `settleTo`.
4. Run `./build.sh install`.

## Check the GPU code

```
./build.sh test
```

This compiles the shaders on every graphics chip of the Mac, checks that the spinning colours line
up with the still background, checks the extra turn near the pointer, times whole-screen frames,
and saves pictures and `report.txt` to `build/test-out`.

## Remake the animation

```
./build.sh demo
python3 tools/make_demo.py
```

The first renders 9 seconds of a piece of a non-Retina screen to `build/demo-frames`, 20 frames
per second, with the app's own rules for the pointer. The second draws the pointer in and writes
`docs/demo.gif`. It needs Pillow (`pip3 install pillow`) and ffmpeg.

## How it works

- It's Swift and Metal. The shaders are compiled when the app starts, from source in
  `Sources/MoireShaders.swift`, so building needs no Xcode and no `metal` compiler.
- The pattern is a swirled noise field cut into many thin bands. Where the bands are finer than
  a pixel or two, they fall unevenly on the pixel grid, and that aliasing is the moiré. The
  band value of each pixel is computed once per screen and kept.
- Every frame recolours the kept values with a colour loop that turns slowly. Near the pointer, a
  small compute pass adds an extra turn to each pixel's own offset, weighted by
  exp(−3 (distance / size)²), so the faster part has no edge.
- Colours can blend straight (sRGB), in OKLab or in OKLCh ([OKLab by Björn
  Ottosson](https://bottosson.github.io/posts/oklab/)). Then mid-tones, contrast, brightness and
  saturation are applied.
- On a non-Retina screen the pattern is drawn with the pixels of a Retina screen, so it looks
  the same, only larger.

## Files

| Path | What |
|---|---|
| `Sources/MoireApp.swift` | the app: screens, menu, frame timing, sleep and lock handling |
| `Sources/MoireGPU.swift` | Metal setup and drawing |
| `Sources/MoireShaders.swift` | the Metal shaders |
| `Sources/MoireSettings.swift` | every setting of the look |
| `Sources/Info.plist` | the app's bundle info |
| `playground/index.html` | the same wallpaper in WebGL2, with sliders |
| `tools/moiretest.swift` | the offscreen GPU test |
| `tools/demo.swift`, `tools/make_demo.py` | render the README animation |
| `docs/` | the README's pictures |
| `build.sh` | build, install, uninstall, test, zip, and the demo frames |

## License

MIT, see [LICENSE](LICENSE).
