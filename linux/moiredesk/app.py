"""MoireDesk Linux daemon: interactive Boulder Opal & Colour Moiré wallpaper + Cinnamon tray app.

Features:
  - Per-monitor click-through OpenGL 3.3 desktop windows stacked strictly below nemo-desktop icons
  - Boulder Opal wallpaper: pre-baked static stone/crystal maps + zero-noise hover pass (0% GPU at rest!)
  - Swirling colour moiré wallpaper: Colour, Black & White, and Custom (2..8 colours + Edges slider)
  - Native GTK3 Boulder Opal Settings & Colours windows
  - Native Cinnamon tray icon (XApp.StatusIcon) with scheme picker, settings, Start Screensaver Now,
    Cinnamon idle-saver toggle + idle delay submenu, Hot Corner toggle, Pause, Start at Login, Quit
  - Automatic pause (0% GPU) while Melt screensaver runs, monitors sleep (DPMS), or fullscreen app covers screen
"""

from __future__ import annotations

import argparse
from dataclasses import replace
import math
import os
import signal
import subprocess
import sys
import time

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, GLib, Gtk

try:
    gi.require_version("XApp", "1.0")
    from gi.repository import XApp
    HAS_XAPP = True
except Exception:
    XApp = None
    HAS_XAPP = False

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

from .boulder_gpu import BoulderOpalRenderer
from .boulder_window import BoulderOpalWindow
from .colours_window import ColoursWindow
from .moire_gpu import MoireRenderer
from .settings import AppConfig, MeltSettings, MoireSettings
from .x11_helpers import (
    DAEMON_LOCK_PATH,
    MELT_LOCK_PATH,
    X11DesktopBridge,
    acquire_lock,
    ensure_tray_icon_svg,
    get_cinnamon_custom_saver,
    get_cinnamon_idle_delay,
    is_autostart_enabled,
    is_lock_held,
    make_click_through,
    set_autostart,
    set_cinnamon_custom_saver,
    set_cinnamon_idle_delay,
    write_daemon_pid,
)


LINUX_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BIN_MOIREDESK = os.path.join(LINUX_ROOT, "bin", "moiredesk")
BIN_MELT = os.path.join(LINUX_ROOT, "bin", "moiredesk-melt")
ICON_PATH = os.path.join(LINUX_ROOT, "moiredesk", "icon.svg")

IDLE_CHOICES: list[tuple[str, int]] = [
    ("1 minute", 60),
    ("5 minutes", 300),
    ("10 minutes", 600),
    ("15 minutes", 900),
    ("30 minutes", 1800),
    ("1 hour", 3600),
    ("Never", 0),
]


class DeskMonitorWindow:
    """One borderless, click-through desktop OpenGL window bound to a monitor."""

    def __init__(self, app: "MoireDeskApp", monitor_index: int, geo: Gdk.Rectangle, scale: int) -> None:
        self.app = app
        self.monitor_index = monitor_index
        self.geo = geo  # logical screen geometry (top-left origin)
        self.scale = max(1, int(scale))
        self.xid = 0

        self.boulder = BoulderOpalRenderer()
        self.moire = MoireRenderer()
        self._pending_spin_amount = 0.0
        self._pending_cursor_gl = (0.0, 0.0)

        win = Gtk.Window(type=Gtk.WindowType.TOPLEVEL)
        win.set_title(f"MoireDesk Desktop {monitor_index}")
        win.set_role("moiredesk-wallpaper")
        win.set_type_hint(Gdk.WindowTypeHint.DESKTOP)
        win.set_decorated(False)
        win.set_accept_focus(False)
        win.set_focus_on_map(False)
        win.set_skip_taskbar_hint(True)
        win.set_skip_pager_hint(True)
        win.set_keep_below(True)
        win.stick()
        win.set_default_size(geo.width, geo.height)
        win.set_size_request(geo.width, geo.height)
        win.move(geo.x, geo.y)
        win.connect("map-event", self._on_map)

        area = Gtk.GLArea()
        area.set_required_version(3, 3)
        area.set_has_depth_buffer(False)
        area.set_has_stencil_buffer(False)
        area.connect("realize", self._on_realize)
        area.connect("render", self._on_render)
        win.add(area)

        self.win = win
        self.area = area
        win.show_all()

    def _on_map(self, _win: Gtk.Window, _event) -> bool:
        gdk_win = self.win.get_window()
        if gdk_win is not None:
            try:
                self.xid = int(gdk_win.get_xid())
            except Exception:
                self.xid = 0
            make_click_through(self.win)
            gdk_win.lower()
        self.win.move(self.geo.x, self.geo.y)
        self.win.resize(self.geo.width, self.geo.height)
        self.app.enforce_stacking()
        return False

    def _on_realize(self, area: Gtk.GLArea) -> None:
        area.make_current()
        err = area.get_error()
        if err is not None:
            print(f"MoireDesk GL error on monitor {self.monitor_index}: {err}", file=sys.stderr)
            return
        try:
            self.boulder.realize()
            self.moire.realize()
        except Exception as e:
            print(f"MoireDesk shader error: {e}", file=sys.stderr)

    def _on_render(self, area: Gtk.GLArea, _ctx) -> bool:
        scale = max(1, int(area.get_scale_factor()))
        w = max(2, int(area.get_allocated_width()) * scale)
        h = max(2, int(area.get_allocated_height()) * scale)
        self.scale = scale

        if self.app.config.scheme == "boulderOpal":
            lx_gl = (self.app.smooth_x - self.geo.x) * scale
            ly_gl = h - (self.app.smooth_y - self.geo.y) * scale
            self.boulder.draw(w, h, float(scale), lx_gl, ly_gl, self.app.config.boulderOpal)
        else:
            origin_x = float(self.geo.x)
            origin_y_bottom = float(-(self.geo.y + self.geo.height))
            cx_gl, cy_gl = self._pending_cursor_gl
            amt = self._pending_spin_amount
            self._pending_spin_amount = 0.0
            self.moire.draw_spin(
                w, h, float(scale),
                origin_x, origin_y_bottom,
                self.app.turn, cx_gl, cy_gl, amt,
                self.app.moire_settings,
            )
        return True

    def queue_boulder(self) -> None:
        self.area.queue_render()

    def queue_moire(self, cursor_root_x: float, cursor_root_y: float, amount: float) -> None:
        scale = self.scale
        h = max(2, int(self.area.get_allocated_height()) * scale)
        cx_gl = (cursor_root_x - self.geo.x) * scale
        cy_gl = h - (cursor_root_y - self.geo.y) * scale
        self._pending_cursor_gl = (cx_gl, cy_gl)
        self._pending_spin_amount += amount
        self.area.queue_render()

    def release_boulder_cache(self) -> None:
        if self.area.get_realized():
            self.area.make_current()
            self.boulder.release_cache()

    def release_moire_cache(self) -> None:
        if self.area.get_realized():
            self.area.make_current()
            self.moire.release_cache()

    def close(self) -> None:
        try:
            if self.area.get_realized():
                self.area.make_current()
                self.boulder.destroy()
                self.moire.destroy()
        except Exception:
            pass
        self.win.destroy()


class MoireDeskApp:
    """Main wallpaper daemon, live settings host, and Cinnamon tray icon."""

    def __init__(self, no_tray: bool = False) -> None:
        self.no_tray = no_tray
        self.config = AppConfig.load()
        self.moire_settings = MoireSettings()
        self._apply_moire_scheme()

        self.bridge = X11DesktopBridge()
        self.screens: list[DeskMonitorWindow] = []
        self.display = Gdk.Display.get_default()

        self.user_paused = False
        self.suspend_reasons: set[str] = set()
        self.boulder_dirty = True

        # Smoothed pointer state in X11 root logical coordinates (top-left origin)
        px, py = self.bridge.pointer_pos()
        self.raw_x, self.raw_y = float(px), float(py)
        self.smooth_x, self.smooth_y = float(px), float(py)
        self.last_seen_x, self.last_seen_y = float(px), float(py)
        self.active = 0.0
        self.hover = 0.0
        self.turn = 0.0
        self._last_tick = time.monotonic()
        self._last_draw = 0.0
        self._anim_source_id: int | None = None
        self._rebuild_pending = False

        # Hot corner state (must leave corner before re-arming so exiting Melt via key won't re-trigger)
        self._corner_entered_at: float | None = None
        self._corner_armed = True
        self._corner_cooldown_until = 0.0

        # Settings windows
        self.boulder_win: BoulderOpalWindow | None = None
        self.colours_win: ColoursWindow | None = None

        # Tray icon & menu
        self.tray_icon = None
        self.menu: Gtk.Menu | None = None
        self._scheme_items: dict[str, Gtk.CheckMenuItem] = {}
        self._pause_item: Gtk.CheckMenuItem | None = None
        self._login_item: Gtk.CheckMenuItem | None = None
        self._cinnamon_saver_item: Gtk.CheckMenuItem | None = None
        self._hotcorner_item: Gtk.CheckMenuItem | None = None
        self._idle_items: dict[int, Gtk.CheckMenuItem] = {}
        self._menu_syncing = False

        ensure_tray_icon_svg(ICON_PATH)
        if not no_tray:
            self._build_tray()

        self._rebuild_screens()

        # Watch monitor hotplug/resize changes
        screen = self.display.get_default_screen()
        screen.connect("monitors-changed", self._on_monitors_changed)
        screen.connect("size-changed", self._on_monitors_changed)

        # Lightweight pointer & state poller (50 ms: ~0.0% CPU, wakes Boulder Opal immediately on move)
        GLib.timeout_add(50, self._on_poll)
        # Gentle stacking & DPMS / melt-lock health check every 1.5 s
        GLib.timeout_add(1500, self._on_housekeeping)

        # Unix signals for external moiredesk-melt pause/resume
        GLib.unix_signal_add(GLib.PRIORITY_HIGH, signal.SIGUSR1, self._on_sigusr1)
        GLib.unix_signal_add(GLib.PRIORITY_HIGH, signal.SIGUSR2, self._on_sigusr2)
        GLib.unix_signal_add(GLib.PRIORITY_HIGH, signal.SIGINT, self._on_quit_signal)
        GLib.unix_signal_add(GLib.PRIORITY_HIGH, signal.SIGTERM, self._on_quit_signal)

    def _on_sigusr1(self) -> bool:
        self.suspend("melt", True)
        return GLib.SOURCE_CONTINUE

    def _on_sigusr2(self) -> bool:
        self.suspend("melt", False)
        return GLib.SOURCE_CONTINUE

    def _on_quit_signal(self) -> bool:
        self.quit()
        return GLib.SOURCE_REMOVE

    # ------------------------------------------------------------------
    # Screens & Stacking
    # ------------------------------------------------------------------

    def _on_monitors_changed(self, *_args) -> None:
        if self._rebuild_pending:
            return
        self._rebuild_pending = True
        GLib.timeout_add(500, self._do_rebuild)

    def _do_rebuild(self) -> bool:
        self._rebuild_pending = False
        self._rebuild_screens()
        return GLib.SOURCE_REMOVE

    def _rebuild_screens(self) -> None:
        for s in self.screens:
            s.close()
        self.screens = []

        n = max(1, self.display.get_n_monitors())
        for i in range(n):
            mon = self.display.get_monitor(i)
            geo = mon.get_geometry()
            scale = max(1, int(mon.get_scale_factor()))
            self.screens.append(DeskMonitorWindow(self, i, geo, scale))

        self.boulder_dirty = True
        GLib.timeout_add(200, self._post_map_stack)
        self._ensure_anim_running()

    def _post_map_stack(self) -> bool:
        self.enforce_stacking()
        return GLib.SOURCE_REMOVE

    def own_xids(self) -> set[int]:
        ids = {s.xid for s in self.screens if s.xid}
        for w in (self.boulder_win.window if self.boulder_win else None,
                  self.colours_win.window if self.colours_win else None):
            if w is not None and w.get_window() is not None:
                try:
                    ids.add(int(w.get_window().get_xid()))
                except Exception:
                    pass
        return ids

    def enforce_stacking(self) -> None:
        xids = [s.xid for s in self.screens if s.xid]
        if xids:
            self.bridge.stack_below_nemo(xids)

    # ------------------------------------------------------------------
    # Animation & Power-Saving Loop
    # ------------------------------------------------------------------

    def suspend(self, reason: str, on: bool) -> None:
        if on:
            self.suspend_reasons.add(reason)
            self._stop_anim()
        elif reason in self.suspend_reasons:
            self.suspend_reasons.discard(reason)
            if not self.suspend_reasons and not self.user_paused:
                self._ensure_anim_running()

    def _ensure_anim_running(self) -> None:
        if self.user_paused or self.suspend_reasons:
            return
        if self._anim_source_id is None:
            self._last_tick = time.monotonic() - 1.0 / 60.0
            self._anim_source_id = GLib.timeout_add(16, self._on_anim_tick)

    def _stop_anim(self) -> None:
        if self._anim_source_id is not None:
            GLib.source_remove(self._anim_source_id)
            self._anim_source_id = None

    def _on_poll(self) -> bool:
        px, py = self.bridge.pointer_pos()
        moved = (px != self.last_seen_x) or (py != self.last_seen_y)
        self.raw_x, self.raw_y = float(px), float(py)

        if moved:
            self.last_seen_x, self.last_seen_y = float(px), float(py)
            if not self.user_paused and not self.suspend_reasons:
                self._ensure_anim_running()

        self._check_hot_corner(px, py)
        return GLib.SOURCE_CONTINUE

    def _on_housekeeping(self) -> bool:
        self.enforce_stacking()

        # Auto-release "melt" suspend if the melt lock is no longer held
        if "melt" in self.suspend_reasons and not is_lock_held(MELT_LOCK_PATH):
            self.suspend("melt", False)

        # Suspend when monitor is asleep (DPMS)
        asleep = self.bridge.is_display_asleep()
        if asleep and "dpms" not in self.suspend_reasons:
            self.suspend("dpms", True)
        elif not asleep and "dpms" in self.suspend_reasons:
            self.suspend("dpms", False)

        return GLib.SOURCE_CONTINUE

    def _is_outer_corner(self, s: DeskMonitorWindow, corner: str) -> bool:
        """Ignore inner corners where the pointer can travel onto an adjacent monitor."""
        g = s.geo
        cx = g.x if corner in ("bl", "tl") else g.x + g.width - 1
        cy = g.y + g.height - 1 if corner in ("bl", "br") else g.y
        dx = -2 if corner in ("bl", "tl") else 2
        dy = 2 if corner in ("bl", "br") else -2
        for other in self.screens:
            if other is s:
                continue
            og = other.geo
            if (og.x <= cx + dx < og.x + og.width and og.y <= cy < og.y + og.height) or (
                og.x <= cx < og.x + og.width and og.y <= cy + dy < og.y + og.height
            ):
                return False
        return True

    def _check_hot_corner(self, px: int, py: int) -> None:
        corner = self.config.hotCorner
        if corner == "none":
            self._corner_entered_at = None
            self._corner_armed = True
            return

        if "melt" in self.suspend_reasons or is_lock_held(MELT_LOCK_PATH):
            self._corner_entered_at = None
            self._corner_armed = False
            return

        in_corner = False
        near_corner = False
        margin = 4
        rearm_margin = 20
        for s in self.screens:
            if not self._is_outer_corner(s, corner):
                continue
            g = s.geo
            if corner == "bl":
                cx, cy = g.x, g.y + g.height - 1
            elif corner == "br":
                cx, cy = g.x + g.width - 1, g.y + g.height - 1
            elif corner == "tl":
                cx, cy = g.x, g.y
            else:
                cx, cy = g.x + g.width - 1, g.y
            if abs(px - cx) <= margin and abs(py - cy) <= margin:
                in_corner = True
            if abs(px - cx) <= rearm_margin and abs(py - cy) <= rearm_margin:
                near_corner = True

        if not near_corner:
            self._corner_armed = True
            self._corner_entered_at = None
            return

        now = time.monotonic()
        if not self._corner_armed or now < self._corner_cooldown_until:
            self._corner_entered_at = None
            return

        if in_corner:
            if self._corner_entered_at is None:
                self._corner_entered_at = now
            elif now - self._corner_entered_at >= 0.15:
                self._corner_entered_at = None
                self._corner_armed = False
                self._corner_cooldown_until = now + 2.0
                self.launch_melt(from_corner=True)
        else:
            self._corner_entered_at = None

    def _on_anim_tick(self) -> bool:
        if self.user_paused or self.suspend_reasons:
            self._anim_source_id = None
            return GLib.SOURCE_REMOVE

        now = time.monotonic()
        dt = min(0.1, max(0.001, now - self._last_tick))
        self._last_tick = now

        px, py = self.bridge.pointer_pos()
        self.raw_x, self.raw_y = float(px), float(py)
        self.last_seen_x, self.last_seen_y = float(px), float(py)
        own = self.own_xids()
        desk = self.bridge.over_desktop(px, py, own)

        if self.config.scheme == "boulderOpal":
            f = 1.0 - pow(0.08, dt * 60.0)
            prev_x, prev_y = self.smooth_x, self.smooth_y
            self.smooth_x += (self.raw_x - self.smooth_x) * f
            self.smooth_y += (self.raw_y - self.smooth_y) * f
            speed = math.hypot(self.smooth_x - prev_x, self.smooth_y - prev_y) / dt
            rem = math.hypot(self.raw_x - self.smooth_x, self.raw_y - self.smooth_y)
            moving = rem > 0.12 or speed > 2.0

            if not moving and not self.boulder_dirty:
                self.smooth_x, self.smooth_y = self.raw_x, self.raw_y
                self._anim_source_id = None
                return GLib.SOURCE_REMOVE  # 0% GPU at rest!

            target_fps = 60.0 if desk else 30.0
            if not self.boulder_dirty and (now - self._last_draw) < (1.0 / target_fps) * 0.9:
                return GLib.SOURCE_CONTINUE

            shown = 0
            for s in self.screens:
                if not self.bridge.is_monitor_fullscreen_covered(s.geo.x, s.geo.y, s.geo.width, s.geo.height, own):
                    s.queue_boulder()
                    shown += 1
            if shown > 0:
                self.boulder_dirty = False
                self._last_draw = now
            if not moving and not self.boulder_dirty:
                self.smooth_x, self.smooth_y = self.raw_x, self.raw_y
                self._anim_source_id = None
                return GLib.SOURCE_REMOVE
            return GLib.SOURCE_CONTINUE

        # Swirling moiré spin mode
        ms = self.moire_settings
        f = 1.0 - pow(ms.follow, dt * 60.0) if ms.follow > 0 else 1.0
        prev_x, prev_y = self.smooth_x, self.smooth_y
        self.smooth_x += (self.raw_x - self.smooth_x) * f
        self.smooth_y += (self.raw_y - self.smooth_y) * f
        speed = math.hypot(self.smooth_x - prev_x, self.smooth_y - prev_y) / dt
        if speed > 5.0:
            self.active += (1.0 - self.active) * (1.0 - math.exp(-dt / 0.15))
        else:
            self.active *= math.exp(-dt / max(0.05, ms.settle))

        target_hover = 1.0 if desk else 0.0
        self.hover += (target_hover - self.hover) * (1.0 - math.exp(-dt / 0.12))
        if abs(self.hover - target_hover) < 0.002:
            self.hover = target_hover

        boost = ms.spinBoost * self.hover * (ms.spinRest + (1.0 - ms.spinRest) * self.active)
        self.turn = (self.turn + ms.spin * dt) % 1.0

        following = math.hypot(self.raw_x - self.smooth_x, self.raw_y - self.smooth_y) > 0.05 or speed > 5.0
        target_fps = ms.spinFPSWindows if not desk else (ms.spinFPSMoving if following else ms.spinFPSDesk)
        if (now - self._last_draw) < (1.0 / max(1.0, target_fps)) * 0.9:
            return GLib.SOURCE_CONTINUE

        for s in self.screens:
            if not self.bridge.is_monitor_fullscreen_covered(s.geo.x, s.geo.y, s.geo.width, s.geo.height, own):
                s.queue_moire(self.smooth_x, self.smooth_y, boost * dt)
        self._last_draw = now
        return GLib.SOURCE_CONTINUE

    # ------------------------------------------------------------------
    # Scheme & Settings Management
    # ------------------------------------------------------------------

    def _apply_moire_scheme(self) -> None:
        if self.config.scheme == "custom" and len(self.config.customColours) >= 2:
            self.moire_settings.pick_custom(self.config.customColours, self.config.customEdges)
        else:
            self.moire_settings.apply_scheme(self.config.scheme)

    def choose_scheme(self, scheme: str) -> None:
        if scheme == "custom" and len(self.config.customColours) < 2:
            return
        was_boulder = self.config.scheme == "boulderOpal"
        self.config.scheme = scheme
        self.config.save()

        if was_boulder and scheme != "boulderOpal":
            for s in self.screens:
                s.release_boulder_cache()
        elif not was_boulder and scheme == "boulderOpal":
            for s in self.screens:
                s.release_moire_cache()

        self._apply_moire_scheme()
        self.boulder_dirty = True
        self._redraw_once()
        if not self.user_paused and not self.suspend_reasons:
            self._ensure_anim_running()

        if self.colours_win is not None and self.colours_win.window is not None:
            shown, edges = self._shown_wallpaper()
            self.colours_win.set_wallpaper(shown, edges)

    def _redraw_once(self) -> None:
        if "melt" in self.suspend_reasons:
            return
        for s in self.screens:
            if self.config.scheme == "boulderOpal":
                s.queue_boulder()
            else:
                s.queue_moire(self.smooth_x, self.smooth_y, 0.0)

    def _shown_wallpaper(self) -> tuple[list[int], float]:
        if self.config.scheme == "custom" and len(self.config.customColours) >= 2:
            return list(self.config.customColours), self.config.customEdges
        if self.config.scheme == "blackAndWhite":
            return self.moire_settings.shown_palette, 0.0
        return self.moire_settings.shown_palette, 0.3

    def _saver_swatches(self) -> list[list[float]]:
        if self.config.saverColours:
            return [list(c) for c in self.config.saverColours]
        return MeltSettings().rainbow_rgb()

    def open_boulder_settings(self) -> None:
        if self.boulder_win is None:
            self.boulder_win = BoulderOpalWindow(self._on_boulder_changed)
        self.boulder_win.set_settings(self.config.boulderOpal)
        self.boulder_win.show()

    def _on_boulder_changed(self, updated, _needs_bake: bool) -> None:
        self.config.boulderOpal = replace(updated)
        self.config.save()
        if self.config.scheme != "boulderOpal":
            self.choose_scheme("boulderOpal")
        else:
            self.boulder_dirty = True
            self._redraw_once()
            if not self.user_paused and not self.suspend_reasons:
                self._ensure_anim_running()

    def open_colours_window(self) -> None:
        if self.colours_win is None:
            self.colours_win = ColoursWindow(
                on_wallpaper=self._on_custom_wallpaper,
                on_preset=self.choose_scheme,
                on_saver=self._on_saver_colours,
                on_preview=lambda: self.launch_melt(from_menu=True),
            )
        shown, edges = self._shown_wallpaper()
        self.colours_win.set_wallpaper(shown, edges)
        self.colours_win.set_saver(self._saver_swatches())
        self.colours_win.show()

    def _on_custom_wallpaper(self, hex_colours: list[int], edges: float) -> None:
        if len(hex_colours) < 2:
            return
        self.config.customColours = hex_colours[:8]
        self.config.customEdges = max(0.0, min(1.0, float(edges)))
        was_boulder = self.config.scheme == "boulderOpal"
        self.config.scheme = "custom"
        self.config.save()
        if was_boulder:
            for s in self.screens:
                s.release_boulder_cache()
        self._apply_moire_scheme()
        self._redraw_once()
        if not self.user_paused and not self.suspend_reasons:
            self._ensure_anim_running()

    def _on_saver_colours(self, rgb_list: list[list[float]] | None) -> None:
        self.config.saverColours = rgb_list
        self.config.save()
        if rgb_list is None and self.colours_win is not None:
            self.colours_win.set_saver(self._saver_swatches())

    def launch_melt(self, from_menu: bool = False, from_corner: bool = False) -> None:
        cmd = [BIN_MELT]
        if from_menu:
            cmd += ["--delay-capture", "250", "--from-menu"]
        elif from_corner:
            cmd += ["--from-corner"]
        try:
            subprocess.Popen(cmd, start_new_session=True)
        except Exception as e:
            print(f"Failed to launch Melt screensaver: {e}", file=sys.stderr)

    # ------------------------------------------------------------------
    # Cinnamon System Tray (XApp.StatusIcon)
    # ------------------------------------------------------------------

    def _build_tray(self) -> None:
        menu = Gtk.Menu()
        menu.connect("show", self._sync_menu)

        self._scheme_items = {}
        for key, title in (
            ("boulderOpal", "Boulder Opal"),
            ("colour", "Colour"),
            ("blackAndWhite", "Black & White"),
            ("custom", "Custom"),
        ):
            item = Gtk.CheckMenuItem(label=title)
            item.set_draw_as_radio(True)
            item.connect("toggled", self._on_menu_scheme, key)
            menu.append(item)
            self._scheme_items[key] = item

        bo_item = Gtk.MenuItem(label="Boulder Opal Settings…")
        bo_item.connect("activate", lambda *_: self.open_boulder_settings())
        menu.append(bo_item)

        col_item = Gtk.MenuItem(label="Colours…")
        col_item.connect("activate", lambda *_: self.open_colours_window())
        menu.append(col_item)

        menu.append(Gtk.SeparatorMenuItem())

        ss_now = Gtk.MenuItem(label="Start Screensaver Now")
        ss_now.connect("activate", lambda *_: self.launch_melt(from_menu=True))
        menu.append(ss_now)

        ss_cin = Gtk.CheckMenuItem(label="Melt as Cinnamon Screensaver")
        ss_cin.connect("toggled", self._on_toggle_cinnamon_saver)
        menu.append(ss_cin)
        self._cinnamon_saver_item = ss_cin

        idle_parent = Gtk.MenuItem(label="Start When Idle")
        idle_sub = Gtk.Menu()
        self._idle_items = {}
        for title, secs in IDLE_CHOICES:
            if secs == 0:
                idle_sub.append(Gtk.SeparatorMenuItem())
            it = Gtk.CheckMenuItem(label=title)
            it.set_draw_as_radio(True)
            it.connect("toggled", self._on_pick_idle, secs)
            idle_sub.append(it)
            self._idle_items[secs] = it
        idle_parent.set_submenu(idle_sub)
        menu.append(idle_parent)

        hc_item = Gtk.CheckMenuItem(label="Hot Corner (Lower-Left)")
        hc_item.connect("toggled", self._on_toggle_hot_corner)
        menu.append(hc_item)
        self._hotcorner_item = hc_item

        menu.append(Gtk.SeparatorMenuItem())

        pause_item = Gtk.CheckMenuItem(label="Pause Wallpaper")
        pause_item.connect("toggled", self._on_toggle_pause)
        menu.append(pause_item)
        self._pause_item = pause_item

        login_item = Gtk.CheckMenuItem(label="Start at Login")
        login_item.connect("toggled", self._on_toggle_login)
        menu.append(login_item)
        self._login_item = login_item

        menu.append(Gtk.SeparatorMenuItem())

        quit_item = Gtk.MenuItem(label="Quit MoireDesk")
        quit_item.connect("activate", lambda *_: self.quit())
        menu.append(quit_item)

        menu.show_all()
        self.menu = menu

        if HAS_XAPP and XApp is not None:
            icon = XApp.StatusIcon()
            icon.set_name("MoireDesk")
            icon.set_icon_name(ICON_PATH)
            icon.set_tooltip_text("MoireDesk — Interactive Wallpaper & Melt Screensaver")
            icon.set_primary_menu(menu)
            icon.set_secondary_menu(menu)
            icon.set_visible(True)
            self.tray_icon = icon
        else:
            icon = Gtk.StatusIcon.new_from_file(ICON_PATH)
            icon.set_tooltip_text("MoireDesk — Interactive Wallpaper & Melt Screensaver")
            icon.connect("popup-menu", self._on_gtk_status_popup)
            icon.connect("activate", lambda ic: menu.popup_at_pointer(None))
            icon.set_visible(True)
            self.tray_icon = icon

    def _on_gtk_status_popup(self, _icon, button: int, act_time: int) -> None:
        if self.menu is not None:
            self._sync_menu()
            self.menu.popup(None, None, None, None, button, act_time)

    def _sync_menu(self, *_args) -> None:
        self._menu_syncing = True
        try:
            for key, item in self._scheme_items.items():
                item.set_active(key == self.config.scheme)
                if key == "custom":
                    item.set_visible(len(self.config.customColours) >= 2)
            if self._pause_item is not None:
                self._pause_item.set_active(self.user_paused)
            if self._login_item is not None:
                self._login_item.set_active(is_autostart_enabled())
            if self._cinnamon_saver_item is not None:
                cur_cmd = get_cinnamon_custom_saver()
                self._cinnamon_saver_item.set_active(os.path.realpath(cur_cmd) == os.path.realpath(BIN_MELT) if cur_cmd else False)
            if self._hotcorner_item is not None:
                self._hotcorner_item.set_active(self.config.hotCorner != "none")
            cur_idle = get_cinnamon_idle_delay()
            for secs, item in self._idle_items.items():
                item.set_active(cur_idle == secs)
        finally:
            self._menu_syncing = False

    def _on_menu_scheme(self, item: Gtk.CheckMenuItem, key: str) -> None:
        if self._menu_syncing or not item.get_active():
            return
        self.choose_scheme(key)

    def _on_toggle_pause(self, item: Gtk.CheckMenuItem) -> None:
        if self._menu_syncing:
            return
        self.user_paused = item.get_active()
        if self.user_paused:
            self._stop_anim()
        else:
            self._ensure_anim_running()

    def _on_toggle_login(self, item: Gtk.CheckMenuItem) -> None:
        if self._menu_syncing:
            return
        set_autostart(item.get_active(), BIN_MOIREDESK, ICON_PATH)

    def _on_toggle_cinnamon_saver(self, item: Gtk.CheckMenuItem) -> None:
        if self._menu_syncing:
            return
        if item.get_active():
            set_cinnamon_custom_saver(BIN_MELT)
        else:
            set_cinnamon_custom_saver(None)

    def _on_pick_idle(self, item: Gtk.CheckMenuItem, secs: int) -> None:
        if self._menu_syncing or not item.get_active():
            return
        set_cinnamon_idle_delay(secs)

    def _on_toggle_hot_corner(self, item: Gtk.CheckMenuItem) -> None:
        if self._menu_syncing:
            return
        self.config.hotCorner = "bl" if item.get_active() else "none"
        self.config.save()

    def quit(self) -> None:
        self._stop_anim()
        for s in self.screens:
            s.close()
        self.screens = []
        self.bridge.close()
        Gtk.main_quit()


class WallpaperDumpApp:
    """Offscreen FBO renderer to verify Boulder Opal & Moiré PNG outputs."""

    def __init__(self, mode: str, size: tuple[int, int], out_path: str) -> None:
        self.mode = mode
        self.w, self.h = size
        self.out_path = out_path
        self.done = False
        self.config = AppConfig.load()
        self.boulder = BoulderOpalRenderer()
        self.moire = MoireRenderer()

        win = Gtk.Window(title="moiredesk dump")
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
        self.boulder.realize()
        self.moire.realize()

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

        if self.mode == "boulder":
            self.boulder.draw(self.w, self.h, 1.0, self.w * 0.52, self.h * 0.54, self.config.boulderOpal)
        else:
            ms = MoireSettings()
            ms.apply_scheme("colour")
            self.moire.draw_spin(self.w, self.h, 1.0, 0.0, float(-self.h), 0.15, self.w * 0.5, self.h * 0.5, 0.25, ms)

        glBindFramebuffer(GL_FRAMEBUFFER, fbo)
        glPixelStorei(GL_PACK_ALIGNMENT, 1)
        raw = glReadPixels(0, 0, self.w, self.h, GL_RGB, GL_UNSIGNED_BYTE)
        img = Image.frombytes("RGB", (self.w, self.h), raw).transpose(Image.FLIP_TOP_BOTTOM)
        os.makedirs(os.path.dirname(os.path.abspath(self.out_path)), exist_ok=True)
        img.save(self.out_path)
        print(f"wrote {self.out_path}")

        glBindFramebuffer(GL_FRAMEBUFFER, prev_fbo)
        glDeleteFramebuffers(1, [fbo])
        glDeleteTextures(1, [tex])
        self.boulder.destroy()
        self.moire.destroy()
        self.done = True
        GLib.idle_add(Gtk.main_quit)
        return True


def main(argv: list[str] | None = None) -> int:
    GLib.set_prgname("moiredesk")
    GLib.set_application_name("MoireDesk")
    ap = argparse.ArgumentParser(description="MoireDesk interactive wallpaper & tray app for Linux")
    ap.add_argument("--no-tray", action="store_true", help="run without tray icon")
    ap.add_argument("--scheme", choices=["boulderOpal", "colour", "blackAndWhite", "custom"],
                    help="override starting wallpaper scheme")
    ap.add_argument("--open-boulder", action="store_true", help="open Boulder Opal Settings window on launch")
    ap.add_argument("--open-colours", action="store_true", help="open Colours window on launch")
    ap.add_argument("--dump-boulder", default="", help="render Boulder Opal offscreen to PNG path and exit")
    ap.add_argument("--dump-moire", default="", help="render Colour Moiré offscreen to PNG path and exit")
    ap.add_argument("--size", default="1920x1080", help="resolution WxH for --dump-*")
    args = ap.parse_args(argv)

    if args.dump_boulder or args.dump_moire:
        w, h = (int(v) for v in args.size.lower().split("x"))
        mode = "boulder" if args.dump_boulder else "moire"
        out = args.dump_boulder or args.dump_moire
        _d = WallpaperDumpApp(mode, (w, h), out)
        Gtk.main()
        del _d
        return 0

    lock = acquire_lock(DAEMON_LOCK_PATH)
    if lock is None:
        print("MoireDesk is already running.", file=sys.stderr)
        return 0
    write_daemon_pid()

    app = MoireDeskApp(no_tray=args.no_tray)
    if args.scheme:
        app.choose_scheme(args.scheme)
    if args.open_boulder:
        GLib.idle_add(app.open_boulder_settings)
    if args.open_colours:
        GLib.idle_add(app.open_colours_window)

    try:
        Gtk.main()
    finally:
        try:
            lock.close()
        except Exception:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
