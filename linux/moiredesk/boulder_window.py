"""Native GTK3 settings panel for the Boulder Opal wallpaper.

Matches Sources/BoulderOpalWindow.swift:
  - 4 stone style presets (2x2 grid)
  - 14 live sliders (Cursor Hover Light, Opal Fire & Optics, Stone & Opal Mix)
  - New Stone, Copy JSON, Paste JSON (compatible with playground/boulder-opal.html), Reset
"""

from __future__ import annotations

from dataclasses import replace
import random
from typing import Callable

import gi

gi.require_version("Gdk", "3.0")
gi.require_version("Gtk", "3.0")
from gi.repository import Gdk, Gtk

from .settings import BOULDER_STYLES, BoulderOpalSettings


SLIDER_GROUPS: list[tuple[str, list[tuple[str, str, float, float, float, str, bool]]]] = [
    (
        "Cursor Hover Light (Opal Only)",
        [
            ("Hover radius",      "hoverSize",   0.05, 0.70, 0.01, "{:.2f}", False),
            ("Hover brightness",  "hoverBright", 0.00, 1.00, 0.02, "{:.2f}", False),
            ("Hover angle shift", "hoverShift",  0.00, 1.00, 0.02, "{:.2f}", False),
            ("Light tilt height", "lightZ",      0.08, 0.95, 0.01, "{:.2f}", False),
        ],
    ),
    (
        "Opal Fire & Optics",
        [
            ("Opal fire strength",  "fireGain", 0.40, 1.80, 0.02, "{:.2f}", False),
            ("Opal glass gloss",    "polish",   0.00, 2.00, 0.05, "{:.2f}", False),
            ("Opal depth parallax", "parallax", 0.00, 32.0, 1.00, "{:.0f}", False),
            ("Opal resting glow",   "ambient",  0.00, 0.80, 0.01, "{:.2f}", False),
            ("Hue shift",           "hueShift", -0.50, 0.50, 0.01, "{:.2f}", False),
        ],
    ),
    (
        "Stone & Opal Mix",
        [
            ("Stone brightness (fixed)", "stoneLight", 0.35, 1.35, 0.01, "{:.2f}", False),
            ("Crystal pool size",        "poolBias",  -0.12, 0.18, 0.01, "{:.2f}", True),
            ("Crack opal veins",         "veinBoost",  0.00, 1.80, 0.05, "{:.2f}", True),
            ("Matrix pinfire sparks",    "pinScale",   0.00, 2.00, 0.05, "{:.2f}", False),
            ("Milky vs dark potch",      "milkyScale", 0.00, 1.60, 0.05, "{:.2f}", False),
        ],
    ),
]


class BoulderOpalWindow:
    """Live settings window for Boulder Opal."""

    def __init__(self, on_change: Callable[[BoulderOpalSettings, bool], None]) -> None:
        self.on_change = on_change
        self.settings = BoulderOpalSettings()
        self._syncing = False
        self.window: Gtk.Window | None = None
        self.style_buttons: list[Gtk.ToggleButton] = []
        self.sliders: dict[str, tuple[Gtk.Scale, Gtk.Label, str, bool]] = {}
        self.status_label: Gtk.Label | None = None

    def set_settings(self, s: BoulderOpalSettings) -> None:
        self.settings = replace(s)
        self._sync_ui()

    def show(self) -> None:
        if self.window is None:
            self._build()
        self._sync_ui()
        assert self.window is not None
        self.window.show_all()
        self.window.present()

    def _build(self) -> None:
        win = Gtk.Window(title="Boulder Opal Settings")
        win.set_default_size(450, 610)
        win.set_resizable(False)
        win.set_position(Gtk.WindowPosition.CENTER)
        win.connect("delete-event", self._on_delete)

        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        outer.set_margin_top(14)
        outer.set_margin_bottom(14)
        outer.set_margin_start(16)
        outer.set_margin_end(16)
        win.add(outer)

        heading = Gtk.Label(xalign=0.0)
        heading.set_markup("<b>Stone Style</b>")
        outer.pack_start(heading, False, False, 0)

        grid = Gtk.Grid(column_spacing=8, row_spacing=6)
        grid.set_column_homogeneous(True)
        self.style_buttons = []
        for idx, st in enumerate(BOULDER_STYLES):
            btn = Gtk.ToggleButton(label=st["title"])
            btn.connect("toggled", self._on_style_toggled, idx)
            grid.attach(btn, idx % 2, idx // 2, 1, 1)
            self.style_buttons.append(btn)
        outer.pack_start(grid, False, False, 2)

        self.sliders = {}
        for group_title, items in SLIDER_GROUPS:
            outer.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 4)
            sec = Gtk.Label(xalign=0.0)
            sec.set_markup(f"<span size='small' weight='bold' alpha='70%'>{group_title.upper()}</span>")
            outer.pack_start(sec, False, False, 2)

            for title, attr, lo, hi, step, fmt, needs_bake in items:
                row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
                lbl = Gtk.Label(label=title, xalign=0.0)
                lbl.set_size_request(175, -1)
                adj = Gtk.Adjustment(value=getattr(self.settings, attr), lower=lo, upper=hi,
                                     step_increment=step, page_increment=step * 5)
                scale = Gtk.Scale(orientation=Gtk.Orientation.HORIZONTAL, adjustment=adj)
                scale.set_draw_value(False)
                scale.set_hexpand(True)
                scale.connect("value-changed", self._on_slider_changed, attr)
                val_lbl = Gtk.Label(label=fmt.format(getattr(self.settings, attr)), xalign=1.0)
                val_lbl.set_width_chars(5)
                row.pack_start(lbl, False, False, 0)
                row.pack_start(scale, True, True, 0)
                row.pack_start(val_lbl, False, False, 0)
                outer.pack_start(row, False, False, 0)
                self.sliders[attr] = (scale, val_lbl, fmt, needs_bake)

        outer.pack_start(Gtk.Separator(orientation=Gtk.Orientation.HORIZONTAL), False, False, 4)

        actions = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=6)
        actions.set_homogeneous(True)
        for label, cb in (
            ("New Stone", self._on_new_stone),
            ("Copy JSON", self._on_copy_json),
            ("Paste JSON", self._on_paste_json),
            ("Reset", self._on_reset),
        ):
            b = Gtk.Button(label=label)
            b.connect("clicked", cb)
            actions.pack_start(b, True, True, 0)
        outer.pack_start(actions, False, False, 2)

        status = Gtk.Label(
            label="Hover light affects only the opal; stone lighting stays fixed.",
            xalign=0.0,
        )
        status.set_line_wrap(True)
        status.get_style_context().add_class("dim-label")
        outer.pack_start(status, False, False, 2)
        self.status_label = status
        self.window = win

    def _on_delete(self, win: Gtk.Window, _event) -> bool:
        win.hide()
        return True

    def _sync_ui(self) -> None:
        if self.window is None:
            return
        self._syncing = True
        try:
            for idx, btn in enumerate(self.style_buttons):
                btn.set_active(idx == self.settings.style)
            for attr, (scale, val_lbl, fmt, _nb) in self.sliders.items():
                v = float(getattr(self.settings, attr))
                scale.set_value(v)
                val_lbl.set_text(fmt.format(v))
        finally:
            self._syncing = False

    def _flash(self, msg: str) -> None:
        if self.status_label is not None:
            self.status_label.set_text(msg)

    def _on_style_toggled(self, btn: Gtk.ToggleButton, idx: int) -> None:
        if self._syncing:
            return
        if not btn.get_active():
            if idx == self.settings.style:
                self._syncing = True
                btn.set_active(True)
                self._syncing = False
            return
        self.settings.style = idx
        self._sync_ui()
        self._flash(f"Switched to {BOULDER_STYLES[idx]['title']}.")
        self.on_change(replace(self.settings), True)

    def _on_slider_changed(self, scale: Gtk.Scale, attr: str) -> None:
        if self._syncing:
            return
        val = float(scale.get_value())
        setattr(self.settings, attr, val)
        _sc, val_lbl, fmt, needs_bake = self.sliders[attr]
        val_lbl.set_text(fmt.format(val))
        self.on_change(replace(self.settings), needs_bake)

    def _on_new_stone(self, _btn: Gtk.Button) -> None:
        self.settings.seedX = float(random.randint(0, 5000))
        self.settings.seedY = float(random.randint(0, 5000))
        self._flash(f"Generated a new stone layout (seed {int(self.settings.seedX)}, {int(self.settings.seedY)}).")
        self.on_change(replace(self.settings), True)

    def _on_copy_json(self, _btn: Gtk.Button) -> None:
        cb = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
        cb.set_text(self.settings.export_json(), -1)
        cb.store()
        self._flash("Copied settings JSON to clipboard.")

    def _on_paste_json(self, _btn: Gtk.Button) -> None:
        cb = Gtk.Clipboard.get(Gdk.SELECTION_CLIPBOARD)
        text = cb.wait_for_text()
        if not text:
            self._flash("Clipboard is empty.")
            return
        parsed = BoulderOpalSettings.import_json(text, base=self.settings)
        if parsed is None:
            self._flash("Clipboard doesn't contain valid Boulder Opal JSON.")
            return
        needs_bake = parsed.bake_key != self.settings.bake_key
        self.settings = parsed
        self._sync_ui()
        self._flash("Applied settings from clipboard.")
        self.on_change(replace(self.settings), needs_bake)

    def _on_reset(self, _btn: Gtk.Button) -> None:
        default = BoulderOpalSettings()
        needs_bake = default.bake_key != self.settings.bake_key
        self.settings = default
        self._sync_ui()
        self._flash("Restored default Ochre Fire Matrix settings.")
        self.on_change(replace(self.settings), needs_bake)
