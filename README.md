# MoireDesk

A small menu-bar / system-tray app for **macOS** and **Linux (X11)** that is two things at once:

- **an interactive wallpaper**: either a colour moiré across the whole desktop (which turns
  slowly everywhere and faster around the pointer), or **Boulder Opal** (fractured ironstone
  rock with embedded crystal opal whose play-of-color shifts as your cursor moves the light
  source);
- **a screensaver that melts your screen**, starting from the live screen with no black and
  no jump.

Both can be customised with your own colours or live sliders.

## The wallpaper

![The colours turn slowly everywhere, and faster around the pointer as it moves](docs/demo.gif)

*Rendered offscreen by MoireDesk's own GPU code, with a pointer drawn in, at half size (a
full-size GIF would be about 60 MB). Shrinking softens the finest stripes. Here is a piece at
actual pixels:*

![Part of the screen at actual pixels, after a few seconds of moving the pointer](docs/moiredesk.png)

The colours turn slowly everywhere, and faster around the pointer while it moves over the
desktop. The faster part fades out with distance, so there is no visible edge, and each spot
keeps the extra turn the pointer gave it. The wallpaper sits behind your desktop icons and lets
every click through.

### Boulder Opal

![Boulder Opal wallpaper: fractured golden-ochre ironstone with embedded crystal opal pools, fiery crack veins, and matrix pinfire sparks](docs/boulder-opal.png)

*Rendered offscreen by MoireDesk's own Metal shaders.*

Choose **Boulder Opal** in the menu bar for a polished fractured-ironstone slab filled with
embedded crystal opal pools, fiery crack veins, and matrix pinfire flecks. The stone stays
evenly lit and calm while moving your pointer shifts the light angle on the opal alone, rolling
its Bragg-diffraction fire and parallax depth across the stone. Once the pointer stops moving,
it pauses completely at 0% GPU.

Open **Boulder Opal Settings…** in the menu bar to switch between four stone styles
(*Lightning Ironstone*, *Breccia Blue-Emerald*, *Spiderweb Cobalt*, and *Ochre Fire Matrix*),
tune every hover-light, fire, and stone slider live on your desktop, generate a new stone
layout (**New Stone**), or **Copy / Paste JSON** presets shared with
`playground/boulder-opal.html`.

## The screensaver

![The melt on a made-up desktop: waterfalls of paint pour down over the windows, with a rainbow showing through the tears](docs/melt.gif)

*30 seconds of melt at 3× speed, rendered by MoireDesk's own code. The desktop is a made-up
picture, not a real screen.*

When it starts, MoireDesk takes a still of each display and slowly melts it without shifting the
colours of your screen. Bright parts drip down in waterfalls, and as the screen tears open and
falls away, a live shimmering static backdrop with sparkling rainbow suncatcher light reflections
(or your own colours) comes into view behind it. Every start places the waterfalls differently.

- **It begins on the live screen.** The first frame is the screen exactly as it was a moment
  before, pixel for pixel, on every display in the same step. Then it melts.
- It starts after an idle time you choose in the menu, when you push the pointer into the
  lower-left corner of the screen, or from the menu.
- It ends at the first key, click, scroll or mouse movement.
- One melt per display, drawn with Metal on the graphics chip that already drives that display.
  30 frames per second, then 20 after 10 minutes (the melt slows down to match), so it can
  run all night.
- No network access. The picture of the screen stays in memory and is never saved or sent
  anywhere. Besides its own settings, the only file MoireDesk writes is a small text log: when
  each melt started and ended, and why.

## Requirements

### macOS

- macOS 14 (Sonoma) or newer.
- For the screensaver: Screen Recording permission (see [below](#screen-recording-permission)).
  The wallpaper needs no permission.
- Tested on one Mac only: an Intel MacBook Pro 16-inch (Intel UHD 630 and AMD Radeon Pro 5300M)
  with macOS 26. Not tried yet:
  - Apple Silicon (the app is built for it);
  - the screensaver with two displays (the wallpaper has run on two);
  - locking the screen as the melt ends, for Macs that ask for the password after the
    screensaver (see [The lock screen](#the-lock-screen));
  - macOS's own screensaver set to a time as well (see [Idle time](#idle-time)).

  If you try one of these, an issue saying how it went is very welcome.

### Linux (X11)

- Linux running an **X11** desktop session (tested on Linux Mint 22.3 Cinnamon with an NVIDIA
  GeForce RTX 3070) with an **OpenGL 3.3+** GPU driver.
- Python 3.10+, GTK3 / PyGObject, `python-xlib`, `Pillow`, and `pycairo` (plus `gir1.2-xapp-1.0`
  for a native Cinnamon tray icon). No Screen Recording permission prompt is needed on X11.
- Full details and distro commands: [linux/README.md](linux/README.md).

## Install

### Linux (X11)

Install the system packages (Debian / Ubuntu / Linux Mint example; see
[linux/README.md](linux/README.md) for Fedora and Arch):

```
sudo apt install python3-venv python3-gi python3-gi-cairo gir1.2-gtk-3.0 python3-xlib python3-pil gir1.2-xapp-1.0
git clone https://github.com/alyssa-adams/moiredesk.git
cd moiredesk
./linux/install.sh
```

This sets up a local `.venv` (`PyOpenGL`, `numpy`), installs `moiredesk` and `moiredesk-melt`
into `~/.local/bin`, enables login autostart, wires Cinnamon's idle screensaver (when on
Cinnamon), and starts MoireDesk with Boulder Opal and the bottom-left hot corner enabled. Run
`./linux/install.sh uninstall` to remove it cleanly.

### macOS: Download

1. Download `MoireDesk.zip` from the [latest release](../../releases/latest) and double-click it.
2. Move `MoireDesk.app` to your Applications folder.
3. Open it. The first time, macOS refuses: the app isn't notarized (notarization is Apple's paid
   malware check for developers), so macOS can't check it. To allow it once:
   1. Close the message.
   2. Open System Settings → Privacy & Security and scroll down to the message about MoireDesk.
   3. Click **Open Anyway** and confirm.
4. For the screensaver, give the permission in the next section.

### macOS: Build it yourself

You need Apple's Command Line Tools (`xcode-select --install`), not Xcode.

```
git clone https://github.com/alyssa-adams/moiredesk.git
cd moiredesk
./build.sh install
```

This builds the app for Intel and Apple Silicon Macs (a few minutes), copies it to
`~/Applications` and starts it. An app built on your own Mac opens without the Privacy & Security
step.

### Screen Recording permission

To melt what is on the screen, MoireDesk has to take a picture of it, and macOS allows that only
with Screen Recording permission. MoireDesk asks for it the first time it runs:

1. Open **System Settings → Privacy & Security → Screen & System Audio Recording**.
2. Turn **MoireDesk** on.
3. Choose **Quit & Reopen**.

Until then the wallpaper works and the screensaver stays off; the menu shows **Allow Screen
Recording…**, which opens that page of System Settings.

- macOS 15 and newer may ask again from time to time whether MoireDesk may go on recording the
  screen.
- If you build the app yourself, every new build needs the permission again: the build has no
  developer signature, so to macOS it is a new program each time. `./build.sh install` makes
  macOS forget the old permission, so that it asks again.

### Two macOS settings to check

- **System Settings → Lock Screen → Start Screen Saver when inactive: Never.** MoireDesk has
  its own idle time, in its menu. See [Idle time](#idle-time).
- **System Settings → Desktop & Dock → Hot Corners: lower left "–".** MoireDesk uses that
  corner only if macOS has no action of its own there.

## Use

A hexagon-grid icon appears in the menu bar. Its menu has:

- **Colour**, **Black & White**, **Boulder Opal**, or **Custom**: the wallpaper's look.
  Custom appears once you have picked moiré colours.
- **Colours…**: opens the [Colours window](#your-own-colours).
- **Boulder Opal Settings…**: opens the live sliders window for the four Boulder Opal stone
  styles, opal-only hover light, fire/parallax optics, stone mix, **New Stone**, and
  **Copy / Paste JSON**.
- **Start Screensaver Now**
- **Screensaver**: switches the screensaver on or off.
- **Start When Idle**: after 1, 5, 10 or 30 minutes, after 1 hour, or never.
- A grey line that says what starts the screensaver, or what is missing.
- **Pause**: stops drawing the wallpaper. The current picture stays.
- **Start at Login**
- **Quit MoireDesk**: your normal wallpaper comes back. There is no screensaver while MoireDesk
  is not running.

### Your own colours

**Colours…** opens a window with two rows of colour swatches. Click a swatch to change it with
the macOS colour picker. **+** adds a colour next to the swatch whose picker is open (or at the
end), **−** takes that one away (or the last one).

- **Wallpaper**: 2 to 8 colours, and **Edges**, from sharp to soft: how wide the ramp between
  two colours is. Picked colours become the scheme **Custom**, and the desktop follows every
  change at once. They are shown exactly as picked: the strong contrast that the scheme Colour
  puts on its own colours would turn a pastel white, so picked colours skip it. **Default
  Colours** and **Black & White** go back to the two ready-made schemes; your colours stay
  under **Custom** in the menu.
- **Screensaver**: 1 to 8 colours for the colour screen behind the melting picture. They follow
  one another slowly. **Default Colours** brings back the rainbow. **Preview** starts the
  screensaver.

### Idle time

**Start When Idle** in the menu sets after how long without a key or the mouse the screensaver
starts. Until you choose something there, MoireDesk follows macOS's own setting (System Settings
→ Lock Screen → Start Screen Saver when inactive).

It is best to set macOS's own screensaver to **Never**: then the menu alone decides, and the
screen only ever melts. If macOS's own screensaver has a time and that time is the shorter one,
the melt starts then, a few seconds ahead of it, and MoireDesk tells macOS that the display is
in use so that macOS's screensaver does not start on top. The grey line in the menu says so.
With **Never** in the menu, MoireDesk starts nothing by itself.

Like macOS's own screensaver, the melt does not start by itself while something keeps the
display awake, such as a film or a call.

### The hot corner

Push the pointer into the lower-left corner of a screen: the melt starts at once. (With two
displays, a corner through which the pointer can go on to the other display does not count.)
To use another corner or none:

```
defaults write io.github.alyssa-adams.moiredesk saverCorner br
```

with `bl`, `br`, `tl`, `tr` or `none`, then quit and reopen MoireDesk.

### The lock screen

MoireDesk follows macOS's setting **Require password after screen saver begins or display is
turned off** (System Settings → Lock Screen).

- If that is **Never**, the melt ends on your desktop.
- Otherwise MoireDesk locks the screen as the melt ends, once the melt has shown for the time
  chosen there (immediately, after 5 seconds, …). It takes its windows away only once the
  lock screen is up, so the desktop does not show unlocked. While the melt shows, the Mac is
  not locked yet: the first input brings the lock screen. This path has not been tried on a
  real Mac yet.

Two ends come without the lock on purpose: input in the first tenth of a second after the melt
appears (you were still there), and a **Preview** from the Colours window, unless it ran for
longer than the idle time. To never lock:

```
defaults write io.github.alyssa-adams.moiredesk saverLock never
```

## Uninstall

1. In the menu, turn off **Start at Login**, then choose **Quit MoireDesk**.
2. Delete `MoireDesk.app`. Or run `./build.sh uninstall` in the repository folder, which also
   deletes its saved settings, its log and its Screen Recording permission.

## Power use

**Wallpaper.** The colours of the whole screen change on every frame, so MoireDesk redraws
every screen on every frame:

- 60 frames per second while the pointer moves over the desktop,
- 30 while it rests on the desktop,
- 15 while it is over app windows.

It draws nothing while the screens sleep or are locked, the screensaver runs, a screen is fully
covered by windows, or it is paused. Each screen is drawn by the graphics chip that already
drives it, so a second chip isn't woken up.

On the test Mac, one frame of the built-in Retina screen takes about 6–8 ms of GPU time on the
Intel graphics (the GPU is about a fifth to a quarter busy at 30 frames per second) and about
1–2 ms on the AMD. On battery, use **Pause**, switch to **Boulder Opal**, or lower the frame
rates (`spinFPS…` in `Sources/MoireSettings.swift`).

**Boulder Opal wallpaper.** All stone fractures, rock lighting, and crystal orientation fields
are pre-baked into GPU textures once on launch (or when style/vein/pool/seed change). Moving
the pointer runs a zero-noise FP16 pass (60 fps over bare desktop, 30 fps over app windows)
and pauses completely at **0% GPU and 0% CPU** once the pointer stops. On the test Mac at full
Retina (`3584×2240`), one hover frame takes **5.05 ms** median on Intel UHD 630 (30% at 60 fps,
15% at 30 fps, 0% idle) and **1.03 ms** median on AMD Radeon Pro 5300M (6% at 60 fps, 3% at
30 fps, 0% idle); plain rock pixels (~74% of the screen) exit after a single texture read.

**Screensaver.** 30 frames per second for the first 10 minutes, then 20. The melt is simulated
at one pixel per point (half resolution on a Retina display). It ends when the display goes to
sleep.

## Change the look

### Wallpaper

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
   - Not in the playground: the Colours window's flat colours with a ramp between them (`palEdge`).
4. Run `./build.sh install`.

### Boulder Opal

You can tune every Boulder Opal setting live inside the app via **Boulder Opal Settings…** in
the menu bar (saved automatically). To explore in a browser first or share presets:

1. Open `playground/boulder-opal.html` in a browser with WebGL2 (Safari, Chrome and Firefox
   have it). It runs the same pre-baked stone and opal shaders with all four stone styles and
   live sliders.
2. Click **Copy settings** to copy the JSON.
3. Either click **Paste JSON** inside MoireDesk's **Boulder Opal Settings…** window to apply
   it immediately without rebuilding, or copy the values into `Sources/BoulderOpalSettings.swift`
   as your new defaults and run `./build.sh install`.

### Screensaver

Open `playground/melt.html` in a browser with WebGL2 (Safari, Chrome and Firefox have it). It
runs the same melt and shimmering static/suncatcher backdrop with live sliders:

1. Press **B** (or click **Backdrop only**) to preview the static and rainbow suncatcher
   reflections full-screen while tuning, and press **B** again to see them revealed behind the
   falling desktop.
2. Drop a screenshot of your own screen onto the page (or click **Load screenshot…**).
3. Tune the **Tiny-pixel TV static**, **Background static**, **Suncatcher reflections**,
   **Rainbow colours**, **Waterfalls**, **Liquid**, and **Colour of the whole melt** sliders to
   find your preferred look.
4. Click **Copy settings** and copy the values into `Sources/MeltSettings.swift` (all names are
   the same; `pixel`, `gloss`, `bump`, `refract`, and `blow` are playground-only). Rebuild with
   `./build.sh install`.

Test with a screenshot of what is really on your screen: "Only bright drips" decides how much
dark areas melt, and a mostly dark screen hardly moves at high values. The playground always
shows the rainbow behind; picked colours are only in the app.

## Check the GPU code

```
./build.sh test
```

This compiles every shader on every graphics chip of the Mac and saves pictures and two reports
to `build/test-out`:

- `report.txt`, the wallpaper: the spinning colours line up with the still background, the extra
  turn near the pointer is right, picked colours show exactly as picked, and how long
  whole-screen frames take.
- `melt-report.txt`, the screensaver: the first frame is the picture itself, pixel for pixel;
  20 seconds of melt of a made-up desktop, with the rainbow and with picked colours behind; and
  how long the frames take.

## Remake the animations

The wallpaper's:

```
./build.sh demo
python3 tools/make_demo.py
```

The first renders 9 seconds of a piece of a non-Retina screen to `build/demo-frames`, 20 frames
per second, with the app's own rules for the pointer. The second draws the pointer in and writes
`docs/demo.gif`. It needs Pillow (`pip3 install pillow`) and ffmpeg.

The screensaver's:

```
./build.sh meltdemo
tools/make_melt_gif.sh
```

The first draws a made-up desktop and renders 30 seconds of its melt to `build/melt-frames`.
The second writes `docs/melt.gif`. It needs ffmpeg.

## How it works

It's Swift and Metal. The shaders are compiled when the app starts, from source in
`Sources/MoireShaders.swift` and `Sources/MeltShaders.swift`, so building needs no Xcode and no
`metal` compiler.

### Wallpaper

- The pattern is a swirled noise field cut into many thin bands. Where the bands are finer than
  a pixel or two, they fall unevenly on the pixel grid, and that aliasing is the moiré. The
  band value of each pixel is computed once per screen and kept.
- Every frame recolours the kept values with a colour loop that turns slowly. Near the pointer, a
  small compute pass adds an extra turn to each pixel's own offset, weighted by
  exp(−3 (distance / size)²), so the faster part has no edge.
- Colours can blend straight (sRGB), in OKLab or in OKLCh ([OKLab by Björn
  Ottosson](https://bottosson.github.io/posts/oklab/)). Then mid-tones, contrast, brightness and
  saturation are applied. Picked colours skip that grading.
- On a non-Retina screen the pattern is drawn with the pixels of a Retina screen, so it looks
  the same, only larger.

### Screensaver

- **Why it is in an app and not a screensaver module.** macOS starts every screensaver module
  with an animation of its own: the desktop shrinks and fades through black, and the screen
  stays black until the module has drawn. A module cannot cover that. So MoireDesk shows the
  melt itself, in its own windows, and macOS's screensaver never has to start.
- **The start.** The wallpaper stands still, and a picture of each display is taken, as the
  display shows it. A borderless window over each display, above everything else, then shows
  that same picture: all displays in one step. From there it melts. The colours are kept in
  each display's own colour space, so nothing shifts. The whole start takes about a quarter of
  a second.
- **The melt.** Each pixel has a speed. Inside the waterfalls, bright paint gains speed and dim
  paint is held back by drag. Where moving paint tears away from slower paint above it, the
  desktop falls away to reveal live tiny-pixel TV static, twinkling frost flecks, and sunlit
  crystal suncatcher rainbow reflections behind it. Unmelted and falling desktop pixels keep
  their exact original colours with no hue shift or fringe.
- **The end.** A key, a click, scrolling, or the mouse moving more than 6 points. (After a
  start by hand the mouse may still move for a moment: 0.4 s after the hot corner, 1 s after
  the menu.) A second thread also watches for input: if the app itself is stuck, that thread
  takes the windows away and restarts the app, so the screen can never stay covered.
- **Calls that are not in Apple's public SDK.** A few are used, each looked up by name and each
  optional: the picture of the screen (`CGWindowListCreateImage`), locking the screen, hiding
  the pointer while another app is in front, and removing the windows from the second thread.
  A macOS update can change them. If the picture can't be taken, the screensaver doesn't start.
- **The log** is `~/Library/Logs/MoireDesk/screensaver.log`: every start and end, with times.
  It starts over past 256 KB.

### Settings without a menu item

```
defaults write io.github.alyssa-adams.moiredesk <key> <value>
```

| Key | Values | What |
|---|---|---|
| `saverCorner` | `bl`, `br`, `tl`, `tr`, `none` | the hot corner (default `bl`) |
| `saverIdle` | seconds | the menu's Start When Idle; any number of seconds, `0` = never |
| `saverLock` | `system`, `never` | lock as the melt ends when macOS asks for the password (default `system`) |
| `saverTrace` | `true`, `false` | hold the still 0.6 s longer and log a check of each start: small patches of the screen, with the melt's window up, against the picture taken before (default `false`) |

Quit and reopen MoireDesk after changing one.

## Known limits

- While the melt shows, the Mac is not locked. If MoireDesk is killed or crashes then, its
  windows go at once and the desktop shows.
- After a start from the hot corner the pointer can stay visible.
- A start from the menu waits 0.7 s for the menu to fade, so that the menu isn't in the picture.

## Files

| Path | What |
|---|---|
| `Sources/MoireApp.swift` | the app: screens, menu, frame timing, sleep and lock handling |
| `Sources/MoireGPU.swift`, `MoireShaders.swift` | the moiré wallpaper on the GPU |
| `Sources/MoireSettings.swift` | every setting of the moiré wallpaper's look |
| `Sources/BoulderOpalGPU.swift`, `BoulderOpalShaders.swift` | the Boulder Opal wallpaper on the GPU (pre-baked stone/crystal maps + zero-noise live hover pass) |
| `Sources/BoulderOpalSettings.swift` | Boulder Opal presets, defaults, persistence, and JSON import/export |
| `Sources/BoulderOpalWindow.swift` | the native Boulder Opal Settings window |
| `Sources/Screensaver.swift` | the screensaver: starts, the windows, input, lock, log |
| `Sources/MeltRenderer.swift`, `MeltShaders.swift` | the melt on the GPU |
| `Sources/MeltSettings.swift` | every setting of the melt's look |
| `Sources/ColoursWindow.swift` | the Colours window |
| `Sources/Info.plist` | the app's bundle info |
| `playground/index.html`, `playground/boulder-opal.html`, `playground/melt.html` | the moiré wallpaper, Boulder Opal wallpaper, and melt in WebGL2, with sliders |
| `tools/moiretest.swift`, `tools/melttest.swift` | the offscreen GPU tests |
| `tools/demo.swift`, `tools/make_demo.py` | render the wallpaper's README animation |
| `tools/meltdemo.swift`, `tools/make_melt_gif.sh` | render the screensaver's README animation |
| `docs/` | the README's pictures |
| `linux/` | Linux (X11 / OpenGL 3.3 / GTK3) distribution, installer (`install.sh`), shaders, and Cinnamon integration (see [linux/README.md](linux/README.md)) |
| `build.sh` | macOS build, install, uninstall, test, zip, and the animations' frames |

## License

MIT, see [LICENSE](LICENSE).
