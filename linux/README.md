# MoireDesk for Linux (X11)

Native Linux (X11 + OpenGL 3.3 Core) port of [MoireDesk](../README.md) with full feature parity:

- **Boulder Opal interactive wallpaper**: fractured ironstone with embedded crystal opal pools,
  fiery crack veins, and matrix pinfire sparks. Pre-baked once on launch; moving the pointer
  rolls Bragg-diffraction fire and parallax depth across the opal and pauses at **0% GPU** once
  the pointer rests.
- **Swirling Colour Moiré wallpaper**: **Colour**, **Black & White**, and **Custom** (2–8 picked
  colours + Edges slider), turning slowly everywhere and faster around the pointer over bare
  desktop.
- **Melt screensaver**: captures a pixel-exact still of every monitor from X11 with no black and
  no jump, melts the screen in vertical waterfalls, and reveals live tiny-pixel TV static,
  sparkling frost, and sunlit crystal suncatcher reflections (or your picked colours) pouring
  down from the top edge of the screen.
- **Native GTK3 Settings & System Tray**: **Boulder Opal Settings** (4 stone styles, 14 live
  sliders, **New Stone**, **Copy / Paste JSON** shared with `playground/boulder-opal.html`),
  **Colours** window, bottom-left hot corner (default on), and native Cinnamon tray icon
  (`XApp.StatusIcon`, with `Gtk.StatusIcon` fallback on other X11 desktops).

## Requirements

- Linux on **X11** with an **OpenGL 3.3+** GPU driver (tested on Linux Mint 22.3 Cinnamon with
  an NVIDIA RTX 3070; works on Cinnamon, XFCE, MATE, i3, and other X11 desktops).
- Python 3.10+, GTK3 / PyGObject, `python-xlib`, `Pillow`, and `pycairo`.

Install system packages first:

```bash
# Debian / Ubuntu / Linux Mint
sudo apt install python3-venv python3-gi python3-gi-cairo gir1.2-gtk-3.0 python3-xlib python3-pil
# Recommended on Cinnamon (native panel tray icon):
sudo apt install gir1.2-xapp-1.0
```

Fedora:
```bash
sudo dnf install python3-gobject python3-cairo gtk3 python3-xlib python3-pillow
```

Arch Linux:
```bash
sudo pacman -S python-gobject python-cairo gtk3 python-xlib python-pillow
```

## Install

```bash
git clone https://github.com/alyssa-adams/moiredesk.git
cd moiredesk
./linux/install.sh
```

This creates a local Python virtual environment in `linux/.venv` (installing `PyOpenGL` and
`numpy`), links `moiredesk` and `moiredesk-melt` into `~/.local/bin`, adds an application menu
entry and login autostart, wires Cinnamon's idle screensaver (when running on Cinnamon), and
starts MoireDesk.

Optional installer flags:

```bash
./linux/install.sh --no-screensaver   # don't modify Cinnamon's custom-screensaver-command
./linux/install.sh --no-autostart     # don't enable login autostart
./linux/install.sh --no-start         # install without starting right away
./linux/install.sh test               # render offscreen GPU verification frames to linux/build/test-out/
./linux/install.sh uninstall          # stop daemon, remove launchers/autostart, restore Cinnamon saver
./linux/install.sh uninstall --purge-config   # also remove ~/.config/moiredesk
```

## Use

Click the hexagon-grid icon in your system tray to:

- Switch wallpaper schemes: **Boulder Opal**, **Colour**, **Black & White**, or **Custom**.
- Open **Boulder Opal Settings…** or **Colours…**.
- Click **Start Screensaver Now**, toggle **Melt as Cinnamon Screensaver**, pick **Start When
  Idle** (1 min to 1 hour, or Never), or toggle **Hot Corner (Lower-Left)**.
- **Pause Wallpaper**, toggle **Start at Login**, or **Quit MoireDesk**.

### CLI usage

```bash
# Start wallpaper + tray daemon
moiredesk

# Run Melt screensaver fullscreen immediately (any key, click, scroll, or mouse move exits)
moiredesk-melt

# Preview Melt in a window (ESC or q quits)
moiredesk-melt --windowed
```

## Desktop notes & caveats

- **Cinnamon desktop icons**: On Cinnamon, `nemo-desktop` renders icons in a 32-bit transparent
  desktop layer. MoireDesk uses EWMH `_NET_RESTACK_WINDOW` to keep its click-through wallpaper
  strictly below `nemo-desktop` so icons and right-click menus stay visible and interactive.
- **No password lock in Cinnamon custom-screensaver mode**: Wiring Melt via
  `org.cinnamon.desktop.screensaver custom-screensaver-command` replaces Cinnamon's lock screen.
  If you rely on a password lock screen, run `./linux/install.sh --no-screensaver` (or uncheck
  **Melt as Cinnamon Screensaver** in the tray menu) and launch Melt from the hot corner or tray.
- **Wayland**: Native Wayland compositors disallow arbitrary X11 desktop-layer stacking and
  global pointer/root-window capture. Use an X11 session for full functionality.

### Revert Cinnamon screensaver manually

```bash
gsettings reset org.cinnamon.desktop.screensaver custom-screensaver-command
```

## Files

- `linux/install.sh` — setup, GPU test runner, and uninstaller
- `linux/bin/moiredesk`, `linux/bin/moiredesk-melt` — launcher scripts
- `linux/moiredesk/shaders_*.py`, `*_gpu.py` — OpenGL 3.3 Core shaders and renderers
- `linux/moiredesk/app.py`, `melt_app.py` — wallpaper/tray daemon and Melt screensaver host
- `linux/moiredesk/boulder_window.py`, `colours_window.py` — native GTK3 settings windows
- `linux/moiredesk/x11_helpers.py` — X11 stacking, pointer polling, screen capture, Cinnamon hooks
- Config file: `~/.config/moiredesk/config.json`
