"""X11, Cinnamon, screenshot, window-stacking, autostart, and IPC helpers."""

from __future__ import annotations

import fcntl
import os
import signal
import subprocess
import time
from typing import Sequence

import cairo
import gi
import numpy as np

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gtk

from Xlib import X, Xatom, display as xdisplay, protocol


RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR", "/tmp")
DAEMON_PID_PATH = os.path.join(RUNTIME_DIR, "moiredesk-daemon.pid")
DAEMON_LOCK_PATH = os.path.join(RUNTIME_DIR, "moiredesk-daemon.lock")
MELT_LOCK_PATH = os.path.join(RUNTIME_DIR, "moiredesk-melt.lock")

AUTOSTART_DIR = os.path.join(
    os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config")),
    "autostart",
)
AUTOSTART_FILE = os.path.join(AUTOSTART_DIR, "moiredesk.desktop")


# ---------------------------------------------------------------------------
# Process / IPC helpers
# ---------------------------------------------------------------------------

def acquire_lock(path: str):
    fh = open(path, "w")
    try:
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        fh.close()
        return None
    fh.write(str(os.getpid()))
    fh.flush()
    return fh


def is_lock_held(path: str) -> bool:
    if not os.path.exists(path):
        return False
    try:
        fh = open(path, "r+")
    except OSError:
        return False
    try:
        fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        fcntl.flock(fh, fcntl.LOCK_UN)
        return False
    except OSError:
        return True
    finally:
        fh.close()


def write_daemon_pid() -> None:
    try:
        with open(DAEMON_PID_PATH, "w", encoding="utf-8") as f:
            f.write(str(os.getpid()))
    except OSError:
        pass


def signal_daemon(sig: int) -> bool:
    try:
        with open(DAEMON_PID_PATH, "r", encoding="utf-8") as f:
            pid = int(f.read().strip())
        if pid > 1 and pid != os.getpid():
            os.kill(pid, sig)
            return True
    except Exception:
        pass
    return False


# ---------------------------------------------------------------------------
# X11 Stacking, Pointer, Occlusion, & Screen Capture
# ---------------------------------------------------------------------------

class X11DesktopBridge:
    """Thin Xlib helper for global pointer polling, desktop hit-testing, and stacking below nemo-desktop."""

    def __init__(self) -> None:
        self.dpy = xdisplay.Display()
        self.root = self.dpy.screen().root
        self._atom_client_stack = self.dpy.intern_atom("_NET_CLIENT_LIST_STACKING")
        self._atom_wm_state = self.dpy.intern_atom("_NET_WM_STATE")
        self._atom_state_hidden = self.dpy.intern_atom("_NET_WM_STATE_HIDDEN")
        self._atom_state_fullscreen = self.dpy.intern_atom("_NET_WM_STATE_FULLSCREEN")
        self._atom_wm_type = self.dpy.intern_atom("_NET_WM_WINDOW_TYPE")
        self._atom_type_desktop = self.dpy.intern_atom("_NET_WM_WINDOW_TYPE_DESKTOP")
        self._atom_type_dock = self.dpy.intern_atom("_NET_WM_WINDOW_TYPE_DOCK")
        self._atom_active_ws = self.dpy.intern_atom("_NET_CURRENT_DESKTOP")
        self._atom_wm_ws = self.dpy.intern_atom("_NET_WM_DESKTOP")
        self._atom_bypass = self.dpy.intern_atom("_NET_WM_BYPASS_COMPOSITOR")
        self._atom_restack = self.dpy.intern_atom("_NET_RESTACK_WINDOW")

        self._cache_at = 0.0
        self._cached_rects: list[tuple[int, int, int, int, bool]] = []  # (x, y, w, h, is_fullscreen)

    def close(self) -> None:
        try:
            self.dpy.close()
        except Exception:
            pass

    def pointer_pos(self) -> tuple[int, int]:
        q = self.root.query_pointer()
        return int(q.root_x), int(q.root_y)

    def find_nemo_desktop_xids(self) -> list[int]:
        xids: list[int] = []
        try:
            prop = self.root.get_full_property(self._atom_client_stack, Xatom.WINDOW)
            win_ids = list(prop.value) if prop else []
        except Exception:
            win_ids = []
        for wid in win_ids:
            try:
                w = self.dpy.create_resource_object("window", int(wid))
                cls = w.get_wm_class()
                if cls and any("nemo-desktop" in c.lower() for c in cls):
                    xids.append(int(wid))
            except Exception:
                continue
        return xids

    def stack_below_nemo(self, our_xids: Sequence[int]) -> None:
        """Keep our wallpaper windows strictly below nemo-desktop so icons stay visible and clickable."""
        nemo_ids = self.find_nemo_desktop_xids()
        if not nemo_ids:
            for xid in our_xids:
                if xid:
                    try:
                        self.dpy.create_resource_object("window", int(xid)).configure(stack_mode=X.Below)
                    except Exception:
                        pass
            try:
                self.dpy.flush()
            except Exception:
                pass
            return

        # Only send EWMH _NET_RESTACK_WINDOW if any of our windows is currently above nemo-desktop
        try:
            prop = self.root.get_full_property(self._atom_client_stack, Xatom.WINDOW)
            stack = [int(v) for v in prop.value] if prop else []
        except Exception:
            stack = []

        nemo_lowest = nemo_ids[0]
        nemo_idx = stack.index(nemo_lowest) if nemo_lowest in stack else -1
        changed = False
        for xid in our_xids:
            if not xid:
                continue
            xid_int = int(xid)
            our_idx = stack.index(xid_int) if xid_int in stack else -1
            if nemo_idx >= 0 and our_idx >= 0 and our_idx < nemo_idx:
                continue  # already strictly below nemo-desktop
            try:
                # EWMH _NET_RESTACK_WINDOW: [source_indication=2 (pager/tool), sibling, detail=Below, 0, 0]
                ev = protocol.event.ClientMessage(
                    window=xid_int,
                    client_type=self._atom_restack,
                    data=(32, [2, nemo_lowest, X.Below, 0, 0]),
                )
                self.root.send_event(ev, event_mask=X.SubstructureRedirectMask | X.SubstructureNotifyMask)
                changed = True
            except Exception:
                pass
        if changed:
            try:
                self.dpy.flush()
            except Exception:
                pass

    def set_bypass_compositor(self, xid: int, value: int = 1) -> None:
        if not xid:
            return
        try:
            w = self.dpy.create_resource_object("window", int(xid))
            w.change_property(self._atom_bypass, Xatom.CARDINAL, 32, [int(value)])
            self.dpy.flush()
        except Exception:
            pass

    def _refresh_window_rects(self, own_xids: set[int]) -> None:
        now = time.monotonic()
        if now - self._cache_at < 0.15:
            return
        self._cache_at = now
        rects: list[tuple[int, int, int, int, bool]] = []
        try:
            cur_ws_prop = self.root.get_full_property(self._atom_active_ws, Xatom.CARDINAL)
            cur_ws = int(cur_ws_prop.value[0]) if cur_ws_prop and len(cur_ws_prop.value) else 0
            stack_prop = self.root.get_full_property(self._atom_client_stack, Xatom.WINDOW)
            win_ids = list(stack_prop.value) if stack_prop else []
        except Exception:
            self._cached_rects = []
            return

        for wid in win_ids:
            wid = int(wid)
            if wid in own_xids:
                continue
            try:
                w = self.dpy.create_resource_object("window", wid)
                attrs = w.get_attributes()
                if attrs.map_state != X.IsViewable:
                    continue
                ws_prop = w.get_full_property(self._atom_wm_ws, Xatom.CARDINAL)
                if ws_prop and len(ws_prop.value):
                    ws = int(ws_prop.value[0])
                    if ws != 0xFFFFFFFF and ws != cur_ws:
                        continue
                wtype_prop = w.get_full_property(self._atom_wm_type, Xatom.ATOM)
                wtypes = set(wtype_prop.value) if wtype_prop else set()
                if self._atom_type_desktop in wtypes:
                    continue
                cls = w.get_wm_class()
                if cls and any("nemo-desktop" in c.lower() for c in cls):
                    continue
                state_prop = w.get_full_property(self._atom_wm_state, Xatom.ATOM)
                states = set(state_prop.value) if state_prop else set()
                if self._atom_state_hidden in states:
                    continue
                is_fs = self._atom_state_fullscreen in states
                geom = w.get_geometry()
                coords = self.root.translate_coords(w, 0, 0)
                rx, ry = int(coords.x), int(coords.y)
                rects.append((rx, ry, int(geom.width), int(geom.height), is_fs))
            except Exception:
                continue
        self._cached_rects = rects

    def over_desktop(self, px: int, py: int, own_xids: set[int]) -> bool:
        self._refresh_window_rects(own_xids)
        for rx, ry, rw, rh, _is_fs in self._cached_rects:
            if rx <= px < rx + rw and ry <= py < ry + rh:
                return False
        return True

    def is_monitor_fullscreen_covered(self, mx: int, my: int, mw: int, mh: int, own_xids: set[int]) -> bool:
        self._refresh_window_rects(own_xids)
        for rx, ry, rw, rh, is_fs in self._cached_rects:
            if is_fs and rx <= mx + 2 and ry <= my + 2 and rx + rw >= mx + mw - 2 and ry + rh >= my + mh - 2:
                return True
        return False

    def is_display_asleep(self) -> bool:
        try:
            if self.dpy.has_extension("DPMS"):
                info = self.dpy.dpms_info()
                # state == 1 means DPMS enabled; power_level 0 = On, 1 = Standby, 2 = Suspend, 3 = Off
                if info.state and info.power_level != 0:
                    return True
        except Exception:
            pass
        return False


def make_click_through(win: Gtk.Window) -> None:
    """Make a GTK3 window pass all mouse clicks through on X11."""
    gdk_win = win.get_window()
    if gdk_win is not None:
        gdk_win.input_shape_combine_region(cairo.Region(), 0, 0)


def capture_monitor_rgba_bottom_up(display: Gdk.Display, monitor_index: int) -> tuple[np.ndarray, Gdk.Rectangle, int]:
    """Grab a pixel-exact screenshot of monitor `monitor_index` from the X11 root window.

    Returns (rgba_bottom_up uint8 HxWx4, logical_geometry, scale_factor).
    """
    mon = display.get_monitor(monitor_index)
    geo = mon.get_geometry()
    scale = max(1, int(mon.get_scale_factor()))
    root = Gdk.get_default_root_window()
    pb = Gdk.pixbuf_get_from_window(root, geo.x, geo.y, geo.width, geo.height)
    if pb is None:
        arr = np.zeros((geo.height * scale, geo.width * scale, 4), dtype=np.uint8)
        arr[:, :, 3] = 255
        return arr, geo, scale

    w = pb.get_width()
    h = pb.get_height()
    ch = pb.get_n_channels()
    stride = pb.get_rowstride()
    raw = np.frombuffer(pb.get_pixels(), dtype=np.uint8)
    rows = raw.reshape((h, stride))[:, : w * ch].reshape((h, w, ch))
    if ch == 4:
        rgba = rows.copy()
        rgba[:, :, 3] = 255
    else:
        rgba = np.empty((h, w, 4), dtype=np.uint8)
        rgba[:, :, :3] = rows[:, :, :3]
        rgba[:, :, 3] = 255
    # Flip vertically so row 0 is screen bottom (OpenGL texture convention)
    return np.ascontiguousarray(rgba[::-1]), geo, scale


# ---------------------------------------------------------------------------
# Cinnamon gsettings & Autostart helpers
# ---------------------------------------------------------------------------

def _gsettings(*args: str) -> str:
    try:
        out = subprocess.check_output(["gsettings", *args], stderr=subprocess.DEVNULL, text=True)
        return out.strip()
    except Exception:
        return ""


def get_cinnamon_custom_saver() -> str:
    val = _gsettings("get", "org.cinnamon.desktop.screensaver", "custom-screensaver-command")
    if len(val) >= 2 and val[0] == "'" and val[-1] == "'":
        return val[1:-1]
    return val


def set_cinnamon_custom_saver(cmd: str | None) -> bool:
    try:
        if cmd:
            subprocess.check_call(
                ["gsettings", "set", "org.cinnamon.desktop.screensaver", "custom-screensaver-command", cmd]
            )
        else:
            subprocess.check_call(
                ["gsettings", "reset", "org.cinnamon.desktop.screensaver", "custom-screensaver-command"]
            )
        return True
    except Exception:
        return False


def get_cinnamon_idle_delay() -> int:
    val = _gsettings("get", "org.cinnamon.desktop.session", "idle-delay")
    # Format: "uint32 600"
    parts = val.split()
    try:
        return int(parts[-1])
    except Exception:
        return 0


def set_cinnamon_idle_delay(seconds: int) -> bool:
    try:
        subprocess.check_call(
            ["gsettings", "set", "org.cinnamon.desktop.session", "idle-delay", str(max(0, int(seconds)))]
        )
        return True
    except Exception:
        return False


def is_autostart_enabled() -> bool:
    return os.path.exists(AUTOSTART_FILE)


def set_autostart(enabled: bool, exec_path: str, icon_path: str) -> bool:
    try:
        if enabled:
            os.makedirs(AUTOSTART_DIR, exist_ok=True)
            content = (
                "[Desktop Entry]\n"
                "Type=Application\n"
                "Name=MoireDesk\n"
                "Comment=Interactive Boulder Opal & Colour Moiré desktop wallpaper\n"
                f"Exec={exec_path}\n"
                f"Icon={icon_path}\n"
                "Terminal=false\n"
                "X-GNOME-Autostart-enabled=true\n"
                "X-GNOME-Autostart-Delay=2\n"
            )
            with open(AUTOSTART_FILE, "w", encoding="utf-8") as f:
                f.write(content)
        else:
            if os.path.exists(AUTOSTART_FILE):
                os.remove(AUTOSTART_FILE)
        return True
    except Exception:
        return False


def ensure_tray_icon_svg(path: str) -> str:
    """Create a crisp hexagon-grid tray icon SVG matching macOS circle.hexagongrid."""
    if os.path.exists(path):
        return path
    svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24">
  <circle cx="12" cy="12" r="10.2" fill="none" stroke="#e6e6e6" stroke-width="1.6"/>
  <circle cx="12" cy="12" r="1.7" fill="#e6e6e6"/>
  <circle cx="12" cy="6.8" r="1.45" fill="#e6e6e6"/>
  <circle cx="12" cy="17.2" r="1.45" fill="#e6e6e6"/>
  <circle cx="7.5" cy="9.4" r="1.45" fill="#e6e6e6"/>
  <circle cx="16.5" cy="9.4" r="1.45" fill="#e6e6e6"/>
  <circle cx="7.5" cy="14.6" r="1.45" fill="#e6e6e6"/>
  <circle cx="16.5" cy="14.6" r="1.45" fill="#e6e6e6"/>
</svg>
"""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(svg)
    return path
