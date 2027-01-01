"""Melt screensaver GTK3 / OpenGL 3.3 host for Linux (X11 / Cinnamon).

Modes:
  (default)        Capture every monitor pixel-exact, melt fullscreen, exit on any input
  --windowed       Preview in a resizable window (ESC/q quits, r restarts)
  --dump T1,T2     Render melt frames at the given times to PNG files and exit
"""

from __future__ import annotations

import argparse
import math
import os
import random
import signal
import sys
import time

import gi
import numpy as np

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GLib, Gtk

from OpenGL.GL import (
    GL_CLAMP_TO_EDGE,
    GL_COLOR_ATTACHMENT0,
    GL_FRAMEBUFFER,
    GL_FRAMEBUFFER_BINDING,
    GL_FRAMEBUFFER_COMPLETE,
    GL_LINEAR,
    GL_NEAREST,
    GL_PACK_ALIGNMENT,
    GL_RGB,
    GL_RGB8,
    GL_TEXTURE_2D,
    GL_TEXTURE_MAG_FILTER,
    GL_TEXTURE_MIN_FILTER,
    GL_TEXTURE_WRAP_S,
    GL_TEXTURE_WRAP_T,
    GL_UNSIGNED_BYTE,
    glBindFramebuffer,
    glBindTexture,
    glCheckFramebufferStatus,
    glDeleteFramebuffers,
    glDeleteTextures,
    glFramebufferTexture2D,
    glGenFramebuffers,
    glGenTextures,
    glGetIntegerv,
    glPixelStorei,
    glReadPixels,
    glTexImage2D,
    glTexParameteri,
)

from .melt_gpu import MeltRenderer
from .settings import AppConfig, MeltSettings
from .x11_helpers import (
    MELT_LOCK_PATH,
    X11DesktopBridge,
    acquire_lock,
    capture_monitor_rgba_bottom_up,
    signal_daemon,
)


MOTION_EXIT_PX = 10.0


def _synthetic_desktop(w: int, h: int) -> np.ndarray:
    """Fallback synthetic desktop image for --demo or headless dump testing."""
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    u = xx / max(1.0, float(w - 1))
    v = yy / max(1.0, float(h - 1))  # 0 at bottom, 1 at top
    img = np.zeros((h, w, 4), dtype=np.uint8)
    # Gradient backdrop
    r = np.clip((0.12 + 0.78 * u) * 255, 0, 255)
    g = np.clip((0.30 + 0.45 * (1.0 - v) + 0.20 * u) * 255, 0, 255)
    b = np.clip((0.82 - 0.35 * u) * 255, 0, 255)
    img[:, :, 0] = r.astype(np.uint8)
    img[:, :, 1] = g.astype(np.uint8)
    img[:, :, 2] = b.astype(np.uint8)
    img[:, :, 3] = 255
    # Bright white "Notes" window + dark "Terminal" window + top bar
    img[int(h * 0.96) :, :, :3] = [235, 236, 242]
    img[int(h * 0.22) : int(h * 0.85), int(w * 0.08) : int(w * 0.50), :3] = [248, 248, 252]
    for row in range(int(h * 0.28), int(h * 0.78), max(12, h // 45)):
        img[row : row + max(3, h // 220), int(w * 0.11) : int(w * 0.44), :3] = [42, 46, 54]
    img[int(h * 0.14) : int(h * 0.72), int(w * 0.46) : int(w * 0.92), :3] = [28, 31, 38]
    for row in range(int(h * 0.20), int(h * 0.66), max(12, h // 45)):
        img[row : row + max(3, h // 220), int(w * 0.49) : int(w * 0.85), :3] = [212, 245, 194]
    # Bright orange/yellow accents
    img[int(h * 0.08) : int(h * 0.26), int(w * 0.10) : int(w * 0.22), :3] = [255, 224, 76]
    img[int(h * 0.10) : int(h * 0.30), int(w * 0.24) : int(w * 0.36), :3] = [255, 122, 47]
    return img


class MeltScreensaverApp:
    """Fullscreen or windowed Melt screensaver host."""

    def __init__(
        self,
        windowed: bool,
        win_size: tuple[int, int],
        duration: float,
        grace_s: float,
        settings: MeltSettings,
        use_demo: bool = False,
        seed: int | None = None,
    ) -> None:
        self.windowed = windowed
        self.duration = duration
        self.grace_s = grace_s
        self.settings = settings
        self.start_mono = time.monotonic()
        self.motion_origin: tuple[float, float] | None = None
        self.windows: list[Gtk.Window] = []
        self.renderers: list[MeltRenderer] = []
        self.areas: list[Gtk.GLArea] = []
        self._last_step_t: float | None = None
        self._first_frame_drawn = False
        self._rendered_areas: set[int] = set()
        self._revealed = False
        self._prev_keymap: bytes | None = None
        self._prev_buttons: int | None = None
        self._grab_retries = 0
        self._bridge: X11DesktopBridge | None = None
        try:
            self._bridge = X11DesktopBridge()
        except Exception:
            self._bridge = None

        display = Gdk.Display.get_default()
        n_mon = 1 if windowed else max(1, display.get_n_monitors())

        # Step 1: Capture every display BEFORE creating/showing any Melt window
        captures: list[tuple[np.ndarray, Gdk.Rectangle | None, int, int]] = []
        for i in range(n_mon):
            if use_demo:
                w, h = win_size if windowed else (1920, 1080)
                captures.append((_synthetic_desktop(w, h), None, i, 1))
            else:
                rgba, geo, scale = capture_monitor_rgba_bottom_up(display, i)
                captures.append((rgba, geo, i, scale))

        # Step 2: Create one window per monitor with its own MeltRenderer.
        # Fullscreen uses Gtk.WindowType.POPUP (X11 override-redirect), matching
        # cinnamon-screensaver's Stage, so Muffin never plays open/scale/close
        # animations. Opacity stays 0 until frame 0 finishes rendering so there
        # is zero black/grey flash before the pixel-exact desktop appears.
        base_seed = seed if seed is not None else random.randint(0, 90000)
        for idx, (rgba, geo, mon_i, scale) in enumerate(captures):
            # Simulation runs at 1 px per logical point (half res on 2x HiDPI, 1:1 on 1080p)
            renderer = MeltRenderer(rgba, settings, sim_scale=float(scale), seed=base_seed + idx * 137)
            win_type = Gtk.WindowType.TOPLEVEL if windowed else Gtk.WindowType.POPUP
            win = Gtk.Window(type=win_type)
            win.set_title("MoireDesk — Melt")
            win.set_app_paintable(True)
            area = Gtk.GLArea()
            area.set_required_version(3, 3)
            area.set_has_depth_buffer(False)
            area.set_has_stencil_buffer(False)
            area.connect("realize", self._on_realize, renderer)
            area.connect("render", self._on_render, renderer, idx)
            win.add(area)

            mask = (
                Gdk.EventMask.KEY_PRESS_MASK
                | Gdk.EventMask.BUTTON_PRESS_MASK
                | Gdk.EventMask.POINTER_MOTION_MASK
                | Gdk.EventMask.SCROLL_MASK
            )
            area.add_events(mask)
            win.add_events(mask)
            win.connect("key-press-event", self._on_key)
            win.connect("button-press-event", self._on_button)
            win.connect("motion-notify-event", self._on_motion)
            win.connect("scroll-event", self._on_scroll)
            win.connect("delete-event", lambda *_: Gtk.main_quit())

            if windowed:
                win.set_default_size(*win_size)
                win.set_position(Gtk.WindowPosition.CENTER)
            else:
                if geo is None:
                    geo = display.get_monitor(mon_i).get_geometry()
                win.set_decorated(False)
                win.set_skip_taskbar_hint(True)
                win.set_skip_pager_hint(True)
                win.set_keep_above(True)
                win.set_default_size(geo.width, geo.height)
                win.set_size_request(geo.width, geo.height)
                win.move(geo.x, geo.y)
                win.set_opacity(0.0)

            self.windows.append(win)
            self.renderers.append(renderer)
            self.areas.append(area)

        for win in self.windows:
            win.show_all()

        if not windowed:
            GLib.idle_add(self._setup_fullscreen_extras, display)

        # Drive all monitors in lockstep at target fps (30 fps -> 20 fps after 10 min)
        GLib.timeout_add(16, self._on_timer)
        if duration > 0:
            GLib.timeout_add(int(duration * 1000), Gtk.main_quit)

    def _setup_fullscreen_extras(self, display: Gdk.Display) -> bool:
        blank = Gdk.Cursor.new_for_display(display, Gdk.CursorType.BLANK_CURSOR)
        for win in self.windows:
            gdk_win = win.get_window()
            if gdk_win:
                gdk_win.set_cursor(blank)
                gdk_win.raise_()
        # Grab keyboard + pointer so keypresses/clicks don't leak to apps underneath.
        # Retry briefly if another menu/widget just released a grab.
        grab_ok = False
        try:
            seat = display.get_default_seat()
            gdk_win = self.windows[0].get_window()
            if gdk_win:
                status = seat.grab(gdk_win, Gdk.SeatCapabilities.ALL, True, blank, None, None, None)
                grab_ok = (status == Gdk.GrabStatus.SUCCESS)
        except Exception:
            grab_ok = False
        if not grab_ok and self._grab_retries < 10:
            self._grab_retries += 1
            GLib.timeout_add(40, self._setup_fullscreen_extras, display)
        if self._bridge is not None and self.motion_origin is None:
            try:
                self.motion_origin = self._bridge.pointer_pos()
                self._prev_keymap = bytes(self._bridge.dpy.query_keymap())
                self._prev_buttons = int(self._bridge.root.query_pointer().mask) & 0x1F00
            except Exception:
                pass
        return GLib.SOURCE_REMOVE

    def _reveal_windows(self) -> bool:
        if self._revealed:
            return GLib.SOURCE_REMOVE
        self._revealed = True
        for win in self.windows:
            gdk_win = win.get_window()
            if gdk_win:
                gdk_win.raise_()
            win.set_opacity(1.0)
        return GLib.SOURCE_REMOVE

    def _on_realize(self, area: Gtk.GLArea, renderer: MeltRenderer) -> None:
        area.make_current()
        err = area.get_error()
        if err is not None:
            print(f"Melt GL context error: {err}", file=sys.stderr)
            Gtk.main_quit()
            return
        try:
            renderer.realize()
        except Exception as e:
            print(f"Melt shader/init error: {e}", file=sys.stderr)
            Gtk.main_quit()

    def _on_render(self, area: Gtk.GLArea, _ctx, renderer: MeltRenderer, idx: int) -> bool:
        scale = max(1, int(area.get_scale_factor()))
        w = max(1, int(area.get_allocated_width()) * scale)
        h = max(1, int(area.get_allocated_height()) * scale)
        renderer.draw(w, h)
        if not self.windowed and not self._revealed:
            self._rendered_areas.add(idx)
            if len(self._rendered_areas) >= len(self.areas):
                GLib.idle_add(self._reveal_windows)
        return True

    def _on_timer(self) -> bool:
        now = time.monotonic()
        elapsed = now - self.start_mono

        # Poll global X11 pointer, mouse buttons, and keyboard state as an event-free
        # fallback (guarantees POPUP always exits on any input even if X11 refuses a grab).
        # Keep refreshing baselines during the initial grace window so slight hand
        # deceleration after pushing into a hot corner or clicking a menu never causes
        # an immediate false dismissal right when the grace window ends.
        if not self.windowed and self._bridge is not None:
            try:
                q = self._bridge.root.query_pointer()
                px, py = int(q.root_x), int(q.root_y)
                btns = int(q.mask) & 0x1F00
                km = bytes(self._bridge.dpy.query_keymap())
                if elapsed < self.grace_s or self.motion_origin is None:
                    self.motion_origin = (px, py)
                    self._prev_buttons = btns
                    self._prev_keymap = km
                else:
                    if math.hypot(px - self.motion_origin[0], py - self.motion_origin[1]) > MOTION_EXIT_PX:
                        self._bail()
                        return GLib.SOURCE_CONTINUE
                    if self._prev_buttons is not None and (btns & ~self._prev_buttons):
                        self._bail()
                        return GLib.SOURCE_CONTINUE
                    if self._prev_keymap is not None and any(a & ~b for a, b in zip(km, self._prev_keymap)):
                        self._bail()
                        return GLib.SOURCE_CONTINUE
                    self._prev_buttons = btns
                    self._prev_keymap = km
            except Exception:
                pass

        # Wait until frame 0 has been rendered and revealed at opacity 1.0 before stepping
        if not self.windowed and not self._revealed:
            return GLib.SOURCE_CONTINUE

        # Hold exact untouched frame 0 on first tick, then step at 30 fps (20 fps after restAfter)
        if not self._first_frame_drawn:
            self._first_frame_drawn = True
            self._last_step_t = now
            for area in self.areas:
                area.queue_render()
            return GLib.SOURCE_CONTINUE

        target_fps = self.settings.restFPS if elapsed >= self.settings.restAfter else self.settings.fps
        interval = 1.0 / max(1.0, target_fps)
        assert self._last_step_t is not None
        if now - self._last_step_t < interval * 0.92:
            return GLib.SOURCE_CONTINUE

        self._last_step_t = now
        # Fixed step size 1/fps (so dropping to restFPS also slows the melt smoothly)
        step_dt = 1.0 / max(1.0, self.settings.fps)
        for area, renderer in zip(self.areas, self.renderers):
            if area.get_realized():
                area.make_current()
                renderer.step(step_dt)
                area.queue_render()
        return GLib.SOURCE_CONTINUE

    def _bail(self) -> None:
        if time.monotonic() - self.start_mono >= self.grace_s:
            Gtk.main_quit()

    def _on_key(self, _win: Gtk.Window, event) -> bool:
        if self.windowed:
            if event.keyval in (Gdk.KEY_Escape, Gdk.KEY_q):
                Gtk.main_quit()
            return True
        self._bail()
        return True

    def _on_button(self, _win: Gtk.Window, _event) -> bool:
        if not self.windowed:
            self._bail()
        return True

    def _on_scroll(self, _win: Gtk.Window, _event) -> bool:
        if not self.windowed:
            self._bail()
        return True

    def _on_motion(self, _win: Gtk.Window, event) -> bool:
        if self.windowed:
            return False
        if time.monotonic() - self.start_mono < self.grace_s or self.motion_origin is None:
            self.motion_origin = (event.x_root, event.y_root)
            return True
        if math.hypot(event.x_root - self.motion_origin[0], event.y_root - self.motion_origin[1]) > MOTION_EXIT_PX:
            self._bail()
        return True

    def cleanup(self) -> None:
        for area, renderer in zip(self.areas, self.renderers):
            try:
                if area.get_realized():
                    area.make_current()
                    renderer.destroy()
            except Exception:
                pass
        if self._bridge is not None:
            self._bridge.close()


class MeltDumpApp:
    """Offscreen FBO renderer for verifying Melt frames as PNGs."""

    def __init__(self, times: list[float], size: tuple[int, int], outdir: str, settings: MeltSettings, use_demo: bool) -> None:
        self.times = sorted(times)
        self.w, self.h = size
        self.outdir = outdir
        self.settings = settings
        self.done = False

        if use_demo:
            rgba = _synthetic_desktop(self.w, self.h)
        else:
            display = Gdk.Display.get_default()
            rgba, _geo, _scale = capture_monitor_rgba_bottom_up(display, 0)
            self.h, self.w = int(rgba.shape[0]), int(rgba.shape[1])

        self.renderer = MeltRenderer(rgba, settings, sim_scale=1.0, seed=4242)
        os.makedirs(outdir, exist_ok=True)
        win = Gtk.Window(title="moiredesk melt dump")
        win.set_default_size(64, 64)
        area = Gtk.GLArea()
        area.set_required_version(3, 3)
        area.connect("realize", self._on_realize)
        area.connect("render", self._on_render)
        win.add(area)
        win.show_all()

    def _on_realize(self, area: Gtk.GLArea) -> None:
        area.make_current()
        if area.get_error() is not None:
            print(f"GL error: {area.get_error()}", file=sys.stderr)
            Gtk.main_quit()
            return
        self.renderer.realize()

    def _on_render(self, _area: Gtk.GLArea, _ctx) -> bool:
        if self.done:
            return True
        from PIL import Image

        prev_fbo = int(glGetIntegerv(GL_FRAMEBUFFER_BINDING))
        fbo = int(glGenFramebuffers(1))
        tex = int(glGenTextures(1))
        glBindTexture(GL_TEXTURE_2D, tex)
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGB8, self.w, self.h, 0, GL_RGB, GL_UNSIGNED_BYTE, None)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE)
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE)
        glBindFramebuffer(GL_FRAMEBUFFER, fbo)
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0)
        if glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE:
            print("Incomplete dump FBO", file=sys.stderr)
            Gtk.main_quit()
            return True

        dt = 1.0 / max(1.0, self.settings.fps)
        glPixelStorei(GL_PACK_ALIGNMENT, 1)
        for target_t in self.times:
            while self.renderer.time + 1e-6 < target_t:
                self.renderer.step(dt)
            glBindFramebuffer(GL_FRAMEBUFFER, fbo)
            self.renderer.draw(self.w, self.h)
            raw = glReadPixels(0, 0, self.w, self.h, GL_RGB, GL_UNSIGNED_BYTE)
            img = Image.frombytes("RGB", (self.w, self.h), raw).transpose(Image.FLIP_TOP_BOTTOM)
            out_path = os.path.join(self.outdir, f"melt_t{target_t:05.1f}.png")
            img.save(out_path)
            print(f"wrote {out_path}")

        glBindFramebuffer(GL_FRAMEBUFFER, prev_fbo)
        glDeleteFramebuffers(1, [fbo])
        glDeleteTextures(1, [tex])
        self.renderer.destroy()
        self.done = True
        GLib.idle_add(Gtk.main_quit)
        return True


def main(argv: list[str] | None = None) -> int:
    GLib.set_prgname("moiredesk-melt")
    GLib.set_application_name("MoireDesk Melt")
    ap = argparse.ArgumentParser(description="MoireDesk Melt screensaver for Linux")
    ap.add_argument("--windowed", action="store_true", help="preview in a window (ESC/q quits)")
    ap.add_argument("--win-size", default="1280x720", help="windowed preview size WxH")
    ap.add_argument("--duration", type=float, default=0.0, help="auto-exit after N seconds")
    ap.add_argument("--delay-capture", type=int, default=0, help="wait MS before capturing screen")
    ap.add_argument("--from-menu", action="store_true", help="use longer input grace after menu launch")
    ap.add_argument("--from-corner", action="store_true", help="use longer input grace after hot-corner launch")
    ap.add_argument("--demo", action="store_true", help="use synthetic desktop image instead of live capture")
    ap.add_argument("--dump", default="", help="comma-separated times (s) to render to PNG and exit")
    ap.add_argument("--size", default="1280x720", help="dump resolution when --demo is set")
    ap.add_argument("--out", default="/tmp", help="output directory for --dump")
    args = ap.parse_args(argv)

    signal.signal(signal.SIGINT, lambda *_: Gtk.main_quit())
    signal.signal(signal.SIGTERM, lambda *_: Gtk.main_quit())

    cfg = AppConfig.load()
    settings = MeltSettings(behind=cfg.saverColours)

    if args.dump:
        times = [float(x) for x in args.dump.split(",") if x.strip()]
        w, h = (int(v) for v in args.size.lower().split("x"))
        _dump = MeltDumpApp(times, (w, h), args.out, settings, use_demo=args.demo)
        Gtk.main()
        del _dump
        return 0

    lock = None
    paused_daemon = False
    if not args.windowed:
        lock = acquire_lock(MELT_LOCK_PATH)
        if lock is None:
            print("moiredesk-melt: another instance is already running", file=sys.stderr)
            return 0
        # Freeze running MoireDesk wallpaper daemon cleanly before capturing screen
        paused_daemon = signal_daemon(signal.SIGUSR1)

    if args.delay_capture > 0:
        time.sleep(args.delay_capture / 1000.0)
    elif paused_daemon:
        time.sleep(0.05)

    grace_s = 0.85 if args.from_menu else (0.55 if args.from_corner else 0.35)
    w, h = (int(v) for v in args.win_size.lower().split("x"))

    app: MeltScreensaverApp | None = None
    try:
        app = MeltScreensaverApp(
            windowed=args.windowed,
            win_size=(w, h),
            duration=args.duration,
            grace_s=grace_s,
            settings=settings,
            use_demo=args.demo,
        )
        Gtk.main()
    finally:
        if app is not None:
            app.cleanup()
        if paused_daemon:
            signal_daemon(signal.SIGUSR2)
        if lock is not None:
            try:
                lock.close()
            except Exception:
                pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
